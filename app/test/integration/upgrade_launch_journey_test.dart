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
/// The measurements behind the two are in `test/measurement/` (GitHub #1069);
/// this is the behaviour they rest on.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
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
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:jeeves/sync/sync_database.dart';

import '../measurement/store_profile.dart';
import '../test_helpers.dart';

/// How many Outcomes the store holds. Small enough to fit the suite's 60 s
/// budget, big enough for the re-projection to take several chunks.
const int _outcomeCount = 120;

/// The Outcome the edit is made on.
const String _editedOutcomeId = 'outcome-0';

/// The title the edit gives the Outcome.
const String _editedTitle = 'Edited during the upgrade';

/// One launch of the app's own start-up wiring over the files in a directory.
class _Launch {
  _Launch(Directory directory) {
    container = ProviderContainer(overrides: [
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
    ]);
  }

  late final ProviderContainer container;
  SqliteDatabase? _domainFile;
  SyncDatabase? _sync;
  bool _closed = false;

  /// The store file the read model is open over.
  SqliteDatabase get store => _domainFile!;

  /// Shut both stores before the next launch opens the same files.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    container.read(hostedDomainOpCaptureProvider).detach();
    await container.read(databaseProvider).close();
    await _sync?.close();
    await _domainFile?.close();
    container.dispose();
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

void main() {
  setUpAll(configureSqliteForTests);

  late Directory directory;

  /// The stores the launches opened, and the closes that shut them.
  ///
  /// A close is real I/O, so it happens in the tear-down rather than in the
  /// test body: inside the test's fake-async zone it would wait for a
  /// microtask flush that never comes.
  final closers = <Future<void> Function()>[];

  setUp(() {
    // One store per launch, opened and closed over and over: drift's warning
    // about it is noise here.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    directory = Directory.systemTemp.createTempSync('jeeves_upgrade_launch_');
    addTearDown(() async {
      for (final close in closers.reversed) {
        await close();
      }
      closers.clear();
      try {
        directory.deleteSync(recursive: true);
      } on FileSystemException {
        // best-effort
      }
    });
  });

  /// The app itself, over the files in [directory].
  ///
  /// **The stores the overrides open are closed when the test is over.**
  /// Disposing the providers closes the drift wrapper over a store, but not
  /// the connection under it, so the connections are closed here as well.
  Future<void> pumpApp(
    WidgetTester tester,
    LocalStoreVersions versions,
  ) async {
    SqliteDatabase? domainFile;
    SyncDatabase? sync;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          domainStoreProvider.overrideWith((ref) async {
            final opening = await openDomainStoreIn(directory.path);
            domainFile = opening.database;
            return opening;
          }),
          syncDatabaseProvider.overrideWith((ref) async {
            return sync = SyncDatabase(
              NativeDatabase(
                  File(p.join(directory.path, 'jeeves_sync.sqlite'))),
            );
          }),
        ],
        child: JeevesApp(storeVersions: versions),
      ),
    );
    closers.add(() async {
      await sync?.close();
      await domainFile?.close();
    });
  }

  test('an upgrade launch re-projects the store behind the app, and an edit '
      'made while it runs lands before the walk ends and survives it',
      () async {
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
    expect(launch.container.read(domainStoreRebuildProvider),
        isA<AsyncLoading<int>>());

    // The walk is part-way: it has re-projected some rows and has others
    // still to go. A walk that writes the whole store in one transaction is
    // never seen like this — it goes from nothing done to everything done.
    await _untilBetweenWrites(
      launch.store,
      (queued) async {
        final rowsToGo = await _rowsNotYetReprojected(queued);
        if (rowsToGo == 0) {
          fail('the re-projection finished without the store ever being seen '
              'part-way: it kept the writer from its first row to its last');
        }
        return rowsToGo < _outcomeCount * 2;
      },
      what: 'the upgrade re-projection is part-way through the store',
    );

    // The edit the user makes while the walk is under way. The notifier is
    // read before the edit, so nothing sits between the look and the write.
    final outcome =
        launch.container.read(taskDetailNotifierProvider(_editedOutcomeId));
    final edit = outcome.updateTitle(_editedTitle);

    // **It lands, and it lands before the walk ends.** The write waits for the
    // chunk in flight and no more.
    late final int rowsToGoWhenTheEditLanded;
    await _untilBetweenWrites(
      launch.store,
      (queued) async {
        final edited = await queued.getOptional(
          'SELECT 1 FROM todos WHERE id = ? AND title = ?',
          [_editedOutcomeId, _editedTitle],
        );
        if (edited != null) {
          rowsToGoWhenTheEditLanded = await _rowsNotYetReprojected(queued);
        }
        return edited != null;
      },
      what: 'the edit is in the store',
    );
    expect(rowsToGoWhenTheEditLanded, greaterThan(0),
        reason: 'the edit must land while the re-projection is still walking '
            'the store, not after it has let go of the writer at the very end');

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

    await pumpApp(tester, versions);

    // **The first frame is the home route.** The app does not wait for the
    // store's work before it shows the user something.
    expect(find.byType(InboxScreen), findsOneWidget);
    expect(find.byType(AppShell), findsOneWidget);

    // **And no loading screen is shown in any frame.** This build adds no
    // loading screen at all, so the home route is what the user sees from the
    // first frame on.
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(InboxScreen), findsOneWidget);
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

    await pumpApp(tester, versions);

    // **The home route is there from the first frame**, and nothing stands in
    // front of it while the store is re-projected.
    expect(find.byType(InboxScreen), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(InboxScreen), findsOneWidget);
  });
}
