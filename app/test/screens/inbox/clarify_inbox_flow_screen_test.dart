/// Widget tests for [ClarifyInboxFlowScreen] — the Inbox's
/// one-step clarify flow (#1166).
///
/// The flow is a sitting over a snapshot of the Inbox: one Capture at a
/// time, oldest first, on the **shared** clarify step that Daily Planning and
/// the Weekly Review already use. It is not a Ceremony: no intro, no step
/// counter, and its state lives in the screen, because every opening is a new
/// sitting with a new snapshot.
///
/// These tests drive it over a real in-memory database and a real router.
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/daos/capture_dao.dart' show CarvedOutcome;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/action_draft.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/inbox_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/screens/inbox/clarify_inbox_flow_screen.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/widgets/ceremony/wizard.dart';
import 'package:jeeves/models/sublist_choice.dart';

import '../../helpers/clarify_card.dart';
import '../../helpers/settle.dart';
import '../../test_helpers.dart';

const _userId = 'local';

/// An Inbox Capture: `clarified_at` NULL.
CapturesCompanion _captureCompanion(String id, String title) {
  final now = DateTime.now();
  return CapturesCompanion(
    id: Value(id),
    title: Value(title),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  );
}

/// A [ClarificationService] whose Capture-clarify write parks on [gate], so a
/// test can observe the flow mid-write.
///
/// **Extends** the real [DaoClarificationService] rather than implementing the
/// interface: every other method is the production one.
class _BlockingClarificationService extends DaoClarificationService {
  _BlockingClarificationService(super.db, this.gate);

  final Future<void> gate;

  @override
  Future<String> clarifyCaptureToOutcome(
    String captureId, {
    required RoutingKind to,
    required String userId,
    required String title,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  }) async {
    await gate;
    return super.clarifyCaptureToOutcome(
      captureId,
      to: to,
      userId: userId,
      title: title,
      notes: notes,
      dueDate: dueDate,
      priority: priority,
      action: action,
      personTagIds: personTagIds,
      followUp: followUp,
      tagIds: tagIds,
      sublist: sublist,
      outcomeId: outcomeId,
      now: now,
    );
  }
}

/// Scrolls the routing bar into view and taps [label], then lets the write
/// land.
Future<void> _tapInCard(WidgetTester tester, String label) async {
  await tapClarifyCardButton(tester, label);
  await drainRealAsync(tester);
}

/// The card's title field, as the user sees it.
String _titleText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const Key('clarify_title')))
    .controller
    ?.text ??
    '';

/// The Capture the card is showing, read from its title field.
///
/// The list is scrolled back to the top first: the card's fields are built
/// only while they are near the viewport, so a card left scrolled down to
/// its routing bar has no title field in the tree.
Future<String> _currentCaptureTitle(WidgetTester tester) async {
  await scrollClarifyCardToTop(tester);
  return _titleText(tester);
}

/// How full the progress bar is.
double _fraction(WidgetTester tester) =>
    tester.widget<Wizard>(find.byType(Wizard)).steps.first.activeFraction;

/// The Captures still in the Inbox, read with a plain select — awaiting a
/// live drift `watch()` inside `testWidgets` never completes under the test
/// binding's clock.
Future<List<String>> _inboxIds(GtdDatabase db) async {
  final rows =
      await (db.select(db.captures)..where((c) => c.clarifiedAt.isNull())).get();
  return [for (final r in rows) r.id];
}

/// The clarify mode the flow renders in.
///
/// Pinned rather than taken from the synced preferences, so a test can say
/// which mode it exercises. The default is the shipped one, and the real
/// notifier resolves to it as well on an empty preference store.
class _MutableClarifyMode extends ClarifyModeNotifier {
  _MutableClarifyMode(this._initial);

  final ClarifyMode _initial;

  @override
  ClarifyMode build() => _initial;

  void switchTo(ClarifyMode mode) => state = mode;
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;
  late _MutableClarifyMode clarifyMode;

  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    clarifyMode = _MutableClarifyMode(ClarifyMode.oneToOne);
    container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      clarifyModeProvider.overrideWith(() => clarifyMode),
      // The card binds to the Capture live. A one-shot read is enough for the
      // card to render, and leaves no pending drift timer behind.
      captureProvider.overrideWith(
        (ref, id) => Stream.fromFuture(db.captureDao.getCapture(id)),
      ),
      captureTagHintsProvider.overrideWith(
        (ref, id) => Stream.value(const <Tag>[]),
      ),
      // The n-m body subscribes to the carved Outcomes. The real provider is
      // a live drift watch that leaves a pending timer behind on dispose, so
      // an n-m test has to feed it a one-shot stream.
      carvedOutcomesProvider('c1')
          .overrideWith((_) => Stream.value(const <CarvedOutcome>[])),
      carvedOutcomesProvider('c2')
          .overrideWith((_) => Stream.value(const <CarvedOutcome>[])),
      personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
    ]);
    router = GoRouter(
      initialLocation: '/origin',
      routes: [
        GoRoute(
          path: '/origin',
          builder: (context, _) => const Scaffold(body: Text('Origin')),
        ),
        GoRoute(
          path: ClarifyInboxFlowScreen.routePath,
          builder: (context, _) => const ClarifyInboxFlowScreen(),
        ),
      ],
    );
  });

  tearDown(() async {
    await db.close();
  });

  /// Runs [body] and always tears the app down.
  ///
  /// A live Drift watch leaves a pending timer behind, and Flutter checks for
  /// pending timers once the test's tree is disposed — so the tree is
  /// replaced and the container disposed **inside** the test, not after it.
  void flowTest(
      String description, Future<void> Function(WidgetTester tester) body) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        // The tree goes first, then the container — inside the real event
        // loop, so Drift's cleanup timers can finish. Flutter checks for
        // pending timers once the test body ends, and `tearDown` is too late
        // for that. The last pump moves the clock, so the zero-duration timer
        // Drift schedules when the last listener cancels can fire.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          router.dispose();
          container.dispose();
          await pumpEventQueue();
        });
        await tester.pump(const Duration(milliseconds: 10));
      }
    });
  }

  Future<void> insertCapture(String id, {String? title}) async {
    await db.captureDao.insertCapture(
      _captureCompanion(id, title ?? 'Capture $id'),
    );
  }

  /// Mounts the app on the origin page, with the flow one push away.
  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await drainRealAsync(tester);
  }

  /// Opens the flow from the origin page, as the Inbox too full Banner does.
  Future<void> openFlow(WidgetTester tester) async {
    unawaited(router.push(ClarifyInboxFlowScreen.routePath));
    await drainRealAsync(tester);
  }

  group('ClarifyInboxFlowScreen — the sitting', () {
    flowTest('opens on the oldest Capture and counts the snapshot',
        (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await insertCapture('c3');
      await pumpApp(tester);
      await openFlow(tester);

      expect(_titleText(tester), 'Capture c1',
          reason: 'the oldest Capture comes first');
      expect(find.text('0 of 3 clarified'), findsOneWidget);
      expect(find.textContaining('Step 1 of 1'), findsNothing,
          reason: 'the flow is not a numbered wizard step');
      expect(
        tester.widget<Wizard>(find.byType(Wizard)).progressSegmentCount,
        1,
        reason: 'the bar counts Captures, not steps',
      );
    });

    flowTest('a routing and a discard advance the count and the bar',
        (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await insertCapture('c3');
      await pumpApp(tester);
      await openFlow(tester);

      await _tapInCard(tester, 'Someday');
      expect(find.text('1 of 3 clarified'), findsOneWidget);
      expect(_fraction(tester), closeTo(1 / 3, 0.001));

      await _tapInCard(tester, 'Discard Capture');
      expect(find.text('2 of 3 clarified'), findsOneWidget);
      expect(_fraction(tester), closeTo(2 / 3, 0.001));
      expect(_titleText(tester), 'Capture c3');
    });

    flowTest('Already done completes a Capture and fills the bar',
        (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await pumpApp(tester);
      await openFlow(tester);

      await _tapInCard(tester, 'Already done');

      // One Outcome, already complete, and no Action: there is no next step
      // left to take.
      final todos = await db.select(db.todos).get();
      expect(todos, hasLength(1));
      expect(todos.single.doneAt, isNotNull);
      expect(await db.select(db.actions).get(), isEmpty);

      // The Capture leaves the Inbox, so the sitting counts it.
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
      expect(find.text('1 of 2 clarified'), findsOneWidget);
    });

    flowTest('Already done carves a completed Outcome in n-m mode',
        (tester) async {
      // The notifier has to exist before its state can be set, and reading
      // the provider is what creates it.
      container.read(clarifyModeProvider);
      clarifyMode.switchTo(ClarifyMode.nToM);
      await insertCapture('c1');
      await insertCapture('c2');
      await pumpApp(tester);
      await openFlow(tester);

      // Name the Outcome the form is about to carve.
      final field = find.byKey(const Key('outcome_title'));
      await tester.ensureVisible(field);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.enterText(field, 'Capture c1');
      await tester.pump();

      await _tapInCard(tester, 'Already done');

      // One carved Outcome, already complete.
      final todos = await db.select(db.todos).get();
      expect(todos, hasLength(1));
      expect(todos.single.title, 'Capture c1');
      expect(todos.single.doneAt, isNotNull);
      expect(await db.select(db.actions).get(), isEmpty);

      // The Capture stays in the Inbox: in n-m only the user's own verdict
      // ends it, so the sitting has not counted it.
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
      expect(find.text('0 of 2 clarified'), findsOneWidget);
    });

    flowTest('a Capture deleted during the sitting does not fill the bar',
        (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await insertCapture('c3');
      await pumpApp(tester);
      await openFlow(tester);

      await _tapInCard(tester, 'Someday');
      expect(_fraction(tester), closeTo(1 / 3, 0.001));

      // Deleted elsewhere (another device, via sync): it is neither clarified
      // nor still waiting, so the bar must not count it as done.
      // A raw statement does not tell Drift, so notify the watched tally
      // explicitly, as a sync write would.
      await tester.runAsync(() async {
        await db.customStatement("DELETE FROM captures WHERE id = 'c3'");
        db.notifyUpdates({
          const TableUpdate('captures', kind: UpdateKind.delete),
        });
      });
      await drainRealAsync(tester);

      final refreshedTally = await tester.runAsync(
        () => db.captureDao.watchClarifyTally(['c1', 'c2', 'c3']).first,
      );
      expect(refreshedTally!.clarifiedCount, 1);
      expect(refreshedTally.skippedCount, 1);

      // The tally now reads one clarified and one still in the Inbox (c3 is
      // in neither), so the bar is 1/3. Counting the Captures no longer waiting as clarified
      // would read 2/3.
      expect(_fraction(tester), closeTo(1 / 3, 0.001));
    });

    flowTest('Skip sets the rest aside, and Back returns to it',
        (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await insertCapture('c3');
      await pumpApp(tester);
      await openFlow(tester);

      await _tapInCard(tester, 'Someday');
      await _tapInCard(tester, 'Discard Capture');
      expect(_fraction(tester), closeTo(2 / 3, 0.001));

      // Type into the third Capture, then Skip.
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Capture c3 edited');
      await tester.pump();
      await tester.tap(find.byKey(const Key('inbox_clarify_skip')));
      await drainRealAsync(tester);

      expect(find.byKey(const Key('clarify_last_page_remaining')),
          findsOneWidget,
          reason: 'a Capture was set aside, and the page says so');
      expect(find.text('2 clarified · 1 skipped'), findsOneWidget);
      expect(_fraction(tester), closeTo(2 / 3, 0.001),
          reason: 'a Skip does not fill the bar');
      expect(await _inboxIds(db), ['c3'],
          reason: 'the skipped Capture keeps its place in the Inbox');

      // Back from the last page returns to the Capture the user skipped from,
      // with the typing still in it.
      await tester.tap(find.byKey(const Key('inbox_clarify_back')));
      await drainRealAsync(tester);
      expect(_titleText(tester), 'Capture c3 edited');
    });

    flowTest('clarifying every Capture fills the bar and ends the sitting',
        (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await insertCapture('c3');
      await pumpApp(tester);
      await openFlow(tester);

      for (final id in ['c1', 'c2', 'c3']) {
        expect(_titleText(tester), 'Capture $id');
        await _tapInCard(tester, 'Someday');
      }

      expect(find.byKey(const Key('clarify_last_page_remaining')),
          findsNothing,
          reason: 'nothing was set aside, so there is nothing to reassure '
              'about');
      expect(_fraction(tester), 1.0);
      expect(await _inboxIds(db), isEmpty);

      // Done returns to where the flow was opened from.
      await tester.tap(find.byKey(const Key('inbox_clarify_next_step')));
      await drainRealAsync(tester);
      expect(find.text('Origin'), findsOneWidget);
      expect(router.routeInformationProvider.value.uri.path, '/origin');
    });

    flowTest('a Capture captured during the sitting changes neither the '
        'count nor the bar', (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await insertCapture('c3');
      await pumpApp(tester);
      await openFlow(tester);

      await insertCapture('c4');

      expect(find.text('0 of 3 clarified'), findsOneWidget,
          reason: 'the snapshot is the one this sitting opened with');
      expect(_fraction(tester), 0.0);
      expect(find.text('Capture c4'), findsNothing,
          reason: 'a Capture captured mid-sitting waits for the next one');
    });

    flowTest('Back from the first Capture leaves the flow, by button and '
        'by system back', (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await pumpApp(tester);

      await openFlow(tester);
      await tester.tap(find.byKey(const Key('inbox_clarify_back')));
      await drainRealAsync(tester);
      expect(find.text('Origin'), findsOneWidget);
      expect(router.routeInformationProvider.value.uri.path, '/origin');

      await openFlow(tester);
      await tester.binding.handlePopRoute();
      await drainRealAsync(tester);
      expect(find.text('Origin'), findsOneWidget);
      expect(router.routeInformationProvider.value.uri.path, '/origin');
    });

    flowTest('Back and Skip do nothing while a write is in flight',
        (tester) async {
      final gate = Completer<void>();
      final service = _BlockingClarificationService(db, gate.future);
      container.dispose();
      container = ProviderContainer(overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        captureProvider.overrideWith(
          (ref, id) => Stream.fromFuture(db.captureDao.getCapture(id)),
        ),
        captureTagHintsProvider.overrideWith(
          (ref, id) => Stream.value(const <Tag>[]),
        ),
        personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        clarificationServiceProvider.overrideWithValue(service),
      ]);

      await insertCapture('c1');
      await insertCapture('c2');
      await pumpApp(tester);
      await openFlow(tester);

      await _tapInCard(tester, 'Someday');
      // The write is parked: the sitting has not moved on.

      await tester.tap(find.byKey(const Key('inbox_clarify_back')));
      await drainRealAsync(tester);
      expect(await _currentCaptureTitle(tester), 'Capture c1',
          reason: 'Back must not leave while a write is in flight');
      expect(find.text('Origin'), findsNothing);

      await tester.tap(find.byKey(const Key('inbox_clarify_skip')));
      await drainRealAsync(tester);
      expect(await _currentCaptureTitle(tester), 'Capture c1',
          reason: 'Skip must not end the walk while a write is in flight');
      expect(find.byKey(const Key('clarify_last_page_remaining')),
          findsNothing);

      gate.complete();
      await drainRealAsync(tester);
      expect(find.text('1 of 2 clarified'), findsOneWidget,
          reason: 'the write lands once it is allowed to');
    });

    flowTest(
        'adding a Capture to an existing Outcome keeps that Outcome when the '
        'Capture is routed afterwards (#1191)', (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Floor the hallway',
        userId: _userId,
        notes: 'Measured: 12 m2',
        now: DateTime.utc(2026, 1, 1, 9),
      );
      await pumpApp(tester);
      await openFlow(tester);

      await _tapInCard(tester, 'Add to an existing Outcome');
      await tester.enterText(
        find.byKey(const Key('outcome_picker_search')),
        'hall',
      );
      await drainRealAsync(tester);
      await tester.tap(find.byKey(const Key('outcome_match_o1')));
      await drainRealAsync(tester);
      await tester.tap(find.text('Save'));
      await drainRealAsync(tester);

      // Saving completes the Capture, so the sitting counts it and moves on.
      expect(find.text('1 of 2 clarified'), findsOneWidget);
      expect(await _currentCaptureTitle(tester), 'Capture c2');
      expect((await db.todoDao.getTodo('o1'))!.notes,
          'Measured: 12 m2\n\nCapture c1');

      // Back onto the Capture the user just finished, then route it again.
      await tester.tap(find.byKey(const Key('inbox_clarify_back')));
      await drainRealAsync(tester);
      await _tapInCard(tester, 'Someday');

      // The Outcome that already existed survives the re-route, with its
      // notes.
      final kept = await db.todoDao.getTodo('o1');
      expect(kept, isNotNull);
      expect(kept!.notes, 'Measured: 12 m2\n\nCapture c1');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isNot(contains('o1')));
    });

    flowTest('a failed snapshot read offers Retry, and Retry loads',
        (tester) async {
      await insertCapture('c1');
      await pumpApp(tester);

      // Make the read fail for real: the table the snapshot is read from is
      // not there.
      await db.customStatement('ALTER TABLE captures RENAME TO captures_gone');
      await openFlow(tester);

      expect(find.text("Couldn't load the inbox"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      await db.customStatement(
          'ALTER TABLE captures_gone RENAME TO captures');
      await tester.tap(find.text('Retry'));
      await drainRealAsync(tester);

      expect(find.text("Couldn't load the inbox"), findsNothing);
      expect(_titleText(tester), 'Capture c1');
      expect(find.text('0 of 1 clarified'), findsOneWidget);
    });

    flowTest('a second Retry while a read is pending starts no second read',
        (tester) async {
      await insertCapture('c1');
      await insertCapture('c2');

      // A loader the test controls: the first read fails, the second parks
      // on a gate. Counting calls is the only way to see a read that was
      // started and then ignored.
      var reads = 0;
      final gate = Completer<List<String>>();
      container = ProviderContainer(overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        captureProvider.overrideWith(
          (ref, id) => Stream.fromFuture(db.captureDao.getCapture(id)),
        ),
        captureTagHintsProvider.overrideWith(
          (ref, id) => Stream.value(const <Tag>[]),
        ),
        personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        inboxSnapshotLoaderProvider.overrideWithValue(() {
          reads++;
          if (reads == 1) return Future.error(StateError('first read fails'));
          return gate.future;
        }),
      ]);
      await pumpApp(tester);
      await openFlow(tester);
      expect(find.text('Retry'), findsOneWidget);
      expect(reads, 1);

      await tester.tap(find.text('Retry'));
      await drainRealAsync(tester);
      expect(reads, 2);

      await tester.tap(find.text('Retry'));
      await drainRealAsync(tester);
      expect(reads, 2, reason: 'a read is already pending');

      gate.complete(['c1', 'c2']);
      await drainRealAsync(tester);
      expect(_titleText(tester), 'Capture c1');
      expect(find.text('0 of 2 clarified'), findsOneWidget);
    });
  });
}
