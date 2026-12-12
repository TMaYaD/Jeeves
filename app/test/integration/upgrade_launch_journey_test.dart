/// Journey: the two launches a user sees — the first one after an update, and
/// an ordinary one.
///
/// The first launch after an update does work the app does not do on an
/// ordinary launch: the read model's schema moved, so the store migrates and
/// the whole store is re-projected from merge state. That work runs behind the
/// first frame, and every write the user makes while it runs waits for the
/// store's writer.
///
/// So the two launches are covered here, over a real store on disk:
///
/// - **The upgrade launch.** The work is under way, the app has not waited
///   for it, and an edit the user makes while it runs lands in the store
///   before the walk ends — and is still there once it has.
/// - **The ordinary launch.** Nothing is re-projected, the first frame is the
///   home route, and no loading screen is ever shown.
///
/// **The two widget journeys are pumped through the launch's work.** The work
/// runs behind the first frame, over real files, so a loading screen that
/// appeared while it ran would be on a frame the first-frame check never
/// looked at. So the frames are pumped through the work — the store's
/// re-projection and the conversions that follow it — and every one of those
/// frames is checked: the home route is on it, and nothing stands in front
/// of it.
///
/// The measurements behind the two are in `test/measurement/` (GitHub #1069);
/// this is the behaviour they rest on.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite_async/sqlite_async.dart'
    show SqliteDatabase, SqliteReadContext;

import 'package:jeeves/database/domain_store.dart';
import 'package:jeeves/database/store_schema.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:jeeves/screens/store_blocked/store_blocked_screen.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/widgets/state_surfaces.dart';

import '../helpers/settle.dart';
import '../measurement/store_profile.dart';
import '../test_helpers.dart';

/// How many Outcomes the store holds. Small enough to fit the suite's 60 s
/// budget, big enough for the re-projection to take several chunks.
const int _outcomeCount = 120;

/// The Outcome the edit is made on.
const String _editedOutcomeId = 'outcome-0';

/// The title the edit gives the Outcome.
const String _editedTitle = 'Edited during the upgrade';

/// How long one step of a wait costs in real time.
///
/// The stores are real files, so the work needs the machine's clock and not
/// the test's: a wait that counted frames measured the test's own clock and
/// gave a quick machine less time than the work needed.
const Duration _stepRealTime = Duration(milliseconds: 5);

/// How far the test's own clock moves in one step of a wait.
///
/// The clock's advance is what lets the continuations the real work started
/// in the test's own zone run.
const Duration _stepFakeTime = Duration(milliseconds: 5);

/// How long a wait may take in real time before it gives up.
///
/// The suite's budget is a minute per test, and the seeding before the wait
/// has taken part of it, so the wait gives up well before that and says what
/// it saw.
const Duration _waitDeadline = Duration(seconds: 30);

/// One launch of the app's own start-up wiring over the files in a directory.
class _Launch {
  _Launch(Directory directory, {LocalStoreVersions? versions}) {
    container = ProviderContainer(
      overrides: [
        // The app's own gate reads the versions before its first frame and
        // overrides the provider with what it read. A test that mounts the
        // app has to say the same thing, or the app falls back to reading
        // the versions from the device's own directory — which a test has
        // none of.
        if (versions != null)
          localStoreVersionsProvider.overrideWith((ref) async => versions),
        domainStoreProvider.overrideWith((ref) async {
          final opening = await openDomainStoreIn(directory.path);
          _domainFile = opening.database;
          return opening;
        }),
        syncDatabaseProvider.overrideWith((ref) async {
          return _sync = SyncDatabase(
            NativeDatabase(File(p.join(directory.path, 'jeeves_sync.sqlite'))),
          );
        }),
      ],
    );
  }

  late final ProviderContainer container;
  SqliteDatabase? _domainFile;
  SyncDatabase? _sync;
  bool _closed = false;
  bool _disposed = false;

  /// The store file the read model is open over.
  SqliteDatabase get store => _domainFile!;

  /// The app, running in this launch's container.
  ///
  /// The container is the test's and not the tree's, because the launch's own
  /// work is started in the machine's zone (see [startWork]) and the app has
  /// to run in the very container that work runs in: one launch, one
  /// container.
  Widget app(LocalStoreVersions versions) => UncontrolledProviderScope(
    container: container,
    child: JeevesApp(storeVersions: versions),
  );

  /// Start the launch's own work, in the zone this is called from.
  ///
  /// The work a launch does behind its first frame is real work over real
  /// files: the store is opened, and the whole store is re-projected. The file
  /// system does not run on the test's clock, so the work is started under
  /// `runAsync` — in the machine's zone — where its awaits are the machine's
  /// awaits.
  ///
  /// **Started in the machine's zone, the re-projection walks at the speed the
  /// disk gives it.** Started in the test's own zone, every one of the walk's
  /// file operations waits for the test's next frame, and a walk of a whole
  /// store takes thousands of frames.
  void startWork() {
    container.read(domainStoreRebuildProvider);
  }

  /// Shut the container down, so nothing it started keeps running.
  ///
  /// The tree comes down first (see the journeys below): the container holds
  /// the app's own timers, and a timer left running when the test ends is a
  /// failure of the test.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    container.read(hostedDomainOpCaptureProvider).detach();
    container.dispose();
  }

  /// Shut both stores before the next launch opens the same files.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_disposed) {
      container.read(hostedDomainOpCaptureProvider).detach();
      await container.read(databaseProvider).close();
      container.dispose();
      _disposed = true;
    }
    await _sync?.close();
    await _domainFile?.close();
  }
}

/// Read the store from inside its writer queue until a reading satisfies
/// [condition].
///
/// The walk takes the writer once per batch and the queue is first come, first
/// served. A reading asked for while a batch is being written is taken when
/// that batch commits and before the next one starts, so the walk cannot get
/// two batches in between two readings, and nothing is written while a
/// reading is being taken. A reading is therefore one consistent picture of
/// how far the walk has got *and* what the user's edits have done.
Future<void> _untilBetweenWrites(
  SqliteDatabase store,
  Future<bool> Function(SqliteReadContext queued) condition, {
  required String what,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (!await store.writeLock(condition)) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting until $what');
    }
  }
}

/// Rows of the read model the re-projection has not reached yet.
Future<int> _rowsNotYetReprojected(SqliteReadContext store) async {
  final row = await store.get(
    'SELECT (SELECT count(*) FROM todos WHERE notes = ?) + '
    '(SELECT count(*) FROM actions WHERE text = ?) AS remaining',
    [driftedRowMarker, driftedRowMarker],
  );
  return row['remaining'] as int;
}

/// The launch's own work, as the app's container sees it.
///
/// The app watches these at start-up and does not await them, so they are
/// what runs while the user is already looking at the app: the store's
/// re-projection, and the two one-off conversions that follow it.
List<AsyncValue<int>> _launchWork(ProviderContainer container) => [
  container.read(domainStoreRebuildProvider),
  container.read(timeContextTagConversionProvider),
  container.read(labelTagTypeFoldProvider),
];

/// What the user is looking at, in one frame.
///
/// The home route is what a launch shows, from its first frame on, and the
/// launch's own work never takes it away: a loading screen that appeared
/// while the store was opening, or while the store was being re-projected,
/// would replace the home route or be pushed over it, and both are caught
/// here.
///
/// **A screen drawn over the home route is caught too.** It leaves the home
/// route mounted underneath it, so the tree still holds it and nothing above
/// trips — but it takes the user's hand away, and the home route is no
/// longer what the user is looking at. So the home route is also looked for
/// where the user can touch it.
///
/// **The app's own spinner is not a loading screen.** The inbox list shows one
/// while its own rows are loading, and that is the home route's own state.
void _expectHomeRoute(WidgetTester tester) {
  expect(
    find.byType(InboxScreen),
    findsOneWidget,
    reason: 'the home route is what the user sees',
  );
  expect(
    find.byType(AppShell),
    findsOneWidget,
    reason: 'the app is on its shell',
  );
  expect(
    find.byType(StoreBlockedScreen),
    findsNothing,
    reason:
        'the app is not replaced by the screen about a store it cannot '
        'open',
  );
  for (final navigator in tester.stateList<NavigatorState>(
    find.byType(Navigator),
  )) {
    expect(
      navigator.canPop(),
      isFalse,
      reason: 'nothing is pushed over the home route',
    );
  }
  // **Nothing may stand in front of the home route.** A screen drawn over
  // the router leaves the home route mounted underneath it, so the checks
  // above are all satisfied while the user is looking at that screen
  // instead. What such a screen takes away is the user's hand: the home
  // route has to be the widget under the pointer, so a widget in front of
  // it that takes the hit is caught here whatever it is made of.
  expect(
    find.byType(InboxScreen).hitTestable(),
    findsOneWidget,
    reason: 'nothing stands in front of the home route',
  );
  _expectNoLaunchLoadingScreen(tester);
}

/// The launch's own loading screen, if it puts one up.
///
/// The inbox list shows the shared loading surface while *its own* rows are
/// loading, and that is the home route's own state, not a screen the launch
/// put up. A loading screen the launch put up would stand outside the home
/// route — over it, or in front of it — and both are caught here.
void _expectNoLaunchLoadingScreen(WidgetTester tester) {
  final inboxSurfaces = find.descendant(
    of: find.byType(InboxScreen),
    matching: find.byKey(LoadingSurface.surfaceKey),
  );
  expect(
    find.byKey(LoadingSurface.surfaceKey).evaluate().length,
    inboxSurfaces.evaluate().length,
    reason: 'the only loading surface is the inbox list loading its own rows',
  );
  // **Every kind of progress indicator is counted, not only the round one.**
  // A loading screen with a bar in it is as much a loading screen as one
  // with a spinner, so the count is over every widget that is a
  // [ProgressIndicator] — round or bar — and none of them may stand
  // outside the inbox. [Finder.byType] matches a widget's own type and not
  // its subclasses, so the count is over the predicate:
  // `byType(ProgressIndicator)` would match neither the round spinner nor
  // the bar.
  final allIndicators = find.byWidgetPredicate(
    (widget) => widget is ProgressIndicator,
  );
  final inboxIndicators = find.descendant(
    of: find.byType(InboxScreen),
    matching: allIndicators,
  );
  expect(
    allIndicators.evaluate().length,
    inboxIndicators.evaluate().length,
    reason: 'no progress indicator stands in front of the home route',
  );
}

/// One step of a wait: real time passes, then the test's own clock moves.
///
/// The real time is what the work needs — the stores are real files — and the
/// clock's advance is what lets the continuations that work started in the
/// test's own zone run too.
///
/// The frames are pumped one at a time, never through `pumpAndSettle`: the
/// inbox list is a live Drift watch, and a live watch keeps the settle from
/// ever going quiet.
Future<void> _step(WidgetTester tester) async {
  await tester.runAsync(() async {
    // Real time: the timer is the root zone's, so it is the machine's clock
    // and not the test's.
    await Zone.root.run(() => Future<void>.delayed(_stepRealTime));
  });
  await tester.pump(_stepFakeTime);
}

/// Pump the app through the launch's work, checking every frame.
///
/// The work a launch does behind its first frame is real work over real
/// files, so the wait is bounded by the machine's clock and not by a count of
/// frames: a wait that counted frames gave a quick machine less time than the
/// work needed.
///
/// **Every frame is checked.** A loading screen that appeared after the first
/// frame — the frame the old check looked at — would be missed by a check
/// that looked at the first frame only, and a launch with real work behind it
/// is exactly where such a screen would appear.
Future<void> _pumpThroughLaunchWork(
  WidgetTester tester,
  ProviderContainer container, {
  required String what,
}) async {
  final started = DateTime.now();
  var rounds = 0;
  var seenUnderWay = false;
  while (true) {
    _expectHomeRoute(tester);
    final work = _launchWork(container);
    for (final piece in work) {
      if (piece.hasError) {
        fail("the launch's work failed: ${piece.error}");
      }
      if (piece.isLoading) seenUnderWay = true;
    }
    if (work.every((piece) => piece.hasValue)) break;
    if (DateTime.now().difference(started) > _waitDeadline) {
      fail(
        "the launch's work did not finish in time: $what\n"
        'after $rounds rounds and '
        '${DateTime.now().difference(started).inMilliseconds} ms of real '
        'time',
      );
    }
    await _step(tester);
    rounds++;
  }
  expect(
    seenUnderWay,
    isTrue,
    reason:
        "the launch's work must have been seen under way, or the frames "
        'checked are only the ones after it had finished',
  );
  // One more frame after the work is done: the frame the launch ends on is
  // checked too.
  await _step(tester);
  _expectHomeRoute(tester);
}

/// Close the launch's stores when the test ends.
///
/// **The tear-down is written in the machine's zone.** package:test runs a
/// tear-down in the zone it was written in, and the zone a widget test's body
/// runs in is the test's own — where a real file operation waits for a
/// microtask flush that never comes. The tear-off is made in the machine's
/// zone; the call to `addTearDown` stays in the test's, which is where
/// package:test looks for the test it belongs to.
void _closeWhenTheTestEnds(_Launch launch) {
  final close = Zone.root.run(() => launch.close);
  addTearDown(close);
}

/// Take the app's tree down, shut its container down, and close its stores.
///
/// The tree comes down first, because the container holds the app's own
/// timers: a timer left running when the test ends is a failure of the test.
///
/// **The store's last questions are still on their way.** The app's own
/// queries are answered on the machine's event loop, and a store that is
/// asked to close while a question of its own is still out waits for the
/// answer — so the answers are drained before the store is closed. Draining
/// them is what keeps the close from waiting for a test that has already
/// ended.
///
/// The container is shut down in the machine's zone. Closing it closes the
/// app's Drift watches, and drift closes a closed watch on a timer of its
/// own: a timer the test's own clock would never reach, because the test's
/// clock stops when the test does.
///
/// The stores are closed here and not left to a tear-down, because a close
/// that waits for an answer that never comes would hang the test for the
/// whole timeout. The wait here is bounded, and says what it was waiting
/// for.
Future<void> _windDown(WidgetTester tester, _Launch launch) async {
  await tester.pumpWidget(const SizedBox());
  await drainRealAsync(tester);
  await tester.runAsync(() async => launch.dispose());
  await tester.pump();
  await drainRealAsync(tester);

  // **The stores are closed with the test's clock still moving.** The store
  // waits for its last question to be answered before it closes, and the
  // answer is delivered to the test's own clock: a close that waits for it
  // with the clock stopped never finishes. So the close is waited for while
  // frames keep coming.
  final closing = launch.close();
  var closed = false;
  Object? failure;
  closing.then(
    (_) => closed = true,
    onError: (Object error) {
      failure = error;
      closed = true;
    },
  );
  final deadline = DateTime.now().add(_waitDeadline);
  while (!closed && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
  }
  if (failure != null) {
    throw failure!;
  }
  expect(
    closed,
    isTrue,
    reason: "the stores did not close in ${_waitDeadline.inSeconds} s",
  );
}

/// Run a journey, and wind the launch down whatever happens.
///
/// **A failed check has to report itself.** The wind-down is what takes the
/// app's tree down and closes the stores; without it, a failed check leaves
/// the tree mounted, and the stores' close waits for the app's own questions
/// — which never come while the tree is up — so the test hangs until the
/// suite's timeout and reports that timeout instead of the failure the
/// check found.
///
/// The body's own failure is the one that is reported. A wind-down that
/// fails while the body has already failed is noise, and it must not hide
/// the failure the check found.
Future<void> _withWindDown(
  WidgetTester tester,
  _Launch launch,
  Future<void> Function() journey,
) async {
  try {
    await journey();
  } catch (error, stack) {
    // The journey failed, and the wind-down still has to happen: the tree
    // has to come down before the stores can close.
    try {
      await _windDown(tester, launch);
    } catch (_) {
      // The journey's own failure is the one that is reported. A wind-down
      // that fails as well is not what the check found.
    }
    Error.throwWithStackTrace(error, stack);
  }
  await _windDown(tester, launch);
}

void main() {
  setUpAll(configureSqliteForTests);

  late Directory directory;

  setUp(() {
    // One store per launch, opened and closed over and over: drift's warning
    // about it is noise here.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    directory = Directory.systemTemp.createTempSync('jeeves_upgrade_launch_');
    addTearDown(() async {
      try {
        directory.deleteSync(recursive: true);
      } on FileSystemException {
        // best-effort
      }
    });
  });

  test('an upgrade launch re-projects the store behind the app, and an edit '
      'made while it runs lands before the walk ends and survives it', () async {
    await seedStoreProfile(directory, outcomeCount: _outcomeCount);
    // The rows differ from merge state, so the walk's progress is visible.
    await driftReadModelRows(directory);
    await leaveDomainStoreOneVersionBehind(directory);

    final launch = _Launch(directory);
    addTearDown(launch.close);

    // The app's own start-up order (`main.dart`): the host, then the rebuild,
    // then the conversions. None of them is awaited — the first frame comes at
    // once and the work runs behind it.
    final hostFuture = launch.container.read(syncHostProvider.future);
    final rebuild = launch.container.read(domainStoreRebuildProvider.future);
    final host = await hostFuture;

    // **The app did not wait for the work.** The re-projection is still
    // loading, and the app is running.
    expect(
      launch.container.read(domainStoreRebuildProvider),
      isA<AsyncLoading<int>>(),
    );

    // The walk is part-way: it has re-projected some rows and has others
    // still to go. A walk that writes the whole store in one transaction is
    // never seen like this — it goes from nothing done to everything done.
    await _untilBetweenWrites(launch.store, (queued) async {
      final rowsToGo = await _rowsNotYetReprojected(queued);
      if (rowsToGo == 0) {
        fail(
          'the re-projection finished without the store ever being seen '
          'part-way: it kept the writer from its first row to its last',
        );
      }
      return rowsToGo < _outcomeCount * 2;
    }, what: 'the upgrade re-projection is part-way through the store');

    // The edit the user makes while the walk is under way. The notifier is
    // read before the edit, so nothing sits between the look and the write.
    final outcome = launch.container.read(
      taskDetailNotifierProvider(_editedOutcomeId),
    );
    final edit = outcome.updateTitle(_editedTitle);

    // **It lands, and it lands before the walk ends.** The write waits for the
    // chunk in flight and no more.
    late final int rowsToGoWhenTheEditLanded;
    await _untilBetweenWrites(launch.store, (queued) async {
      final edited = await queued.getOptional(
        'SELECT 1 FROM todos WHERE id = ? AND title = ?',
        [_editedOutcomeId, _editedTitle],
      );
      if (edited != null) {
        rowsToGoWhenTheEditLanded = await _rowsNotYetReprojected(queued);
      }
      return edited != null;
    }, what: 'the edit is in the store');
    expect(
      rowsToGoWhenTheEditLanded,
      greaterThan(0),
      reason:
          'the edit must land while the re-projection is still walking '
          'the store, not after it has let go of the writer at the very end',
    );

    expect(await edit, isTrue);
    expect(await rebuild, greaterThan(_outcomeCount));
    await host.drain();

    // **And it is still there once the walk has ended.** The walk writes merge
    // state's values over the read model's, and the user's edit has to survive
    // that.
    final todo = (await launch.container
        .read(databaseProvider)
        .todoDao
        .getTodo(_editedOutcomeId))!;
    expect(todo.title, _editedTitle);
  });

  testWidgets('an ordinary launch opens on the home route, and no loading '
      'screen is shown in any frame', (tester) async {
    await tester.runAsync(() async {
      await seedStoreProfile(directory, outcomeCount: _outcomeCount);
    });

    final versions = (await tester.runAsync(
      () => readLocalStoreVersionsIn(directory.path),
    ))!;
    expect(versions.refusal, isNull);

    final launch = _Launch(directory, versions: versions);
    _closeWhenTheTestEnds(launch);

    // The launch's own work, started in the machine's zone: the store open
    // and the re-projection are real work over real files, and the file
    // system does not run on the test's clock.
    await tester.runAsync(() async => launch.startWork());

    await tester.pumpWidget(launch.app(versions));

    await _withWindDown(tester, launch, () async {
      // **The first frame is the home route.** The app does not wait for the
      // store's work before it shows the user something.
      _expectHomeRoute(tester);

      // **And no loading screen is shown in any frame.** The launch's work
      // runs behind that first frame, over real files, so the frames are
      // pumped through it and every one of them is checked.
      await _pumpThroughLaunchWork(
        tester,
        launch.container,
        what: "the ordinary launch's work",
      );
    });
  });

  testWidgets('an upgrade launch shows no loading screen either: the work '
      'runs behind the home route', (tester) async {
    await tester.runAsync(() async {
      await seedStoreProfile(directory, outcomeCount: _outcomeCount);
      await driftReadModelRows(directory);
      await leaveDomainStoreOneVersionBehind(directory);
    });

    final versions = (await tester.runAsync(
      () => readLocalStoreVersionsIn(directory.path),
    ))!;
    expect(versions.refusal, isNull);

    final launch = _Launch(directory, versions: versions);
    _closeWhenTheTestEnds(launch);

    // The launch's own work, started in the machine's zone. The
    // re-projection walks the whole store, and a walk that waited for the
    // test's own frames would take thousands of them.
    await tester.runAsync(() async => launch.startWork());

    await tester.pumpWidget(launch.app(versions));

    await _withWindDown(tester, launch, () async {
      // **The home route is there from the first frame**, and nothing stands
      // in front of it while the store is re-projected. The re-projection is
      // real work over real files, so the frames are pumped through it — a
      // loading screen that appeared while it ran would be on one of those
      // frames, and every one of them is checked.
      _expectHomeRoute(tester);
      await _pumpThroughLaunchWork(
        tester,
        launch.container,
        what: "the upgrade launch's work",
      );
    });
  });
}
