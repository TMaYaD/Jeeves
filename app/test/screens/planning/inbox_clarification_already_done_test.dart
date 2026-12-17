/// Widget tests for the Daily Planning ritual's Clarify Inbox step, proving
/// the "Already done" destination (#1068).
///
/// A Capture that is already finished can be recorded in one tap: the
/// routing bar offers "Already done" between Someday and the closing
/// verdict, and tapping it creates an Outcome with its Completion recorded
/// and no Action.
///
/// In 1-1 mode that Outcome ends the Capture: it leaves the Inbox, the
/// ceremony records the routing and the cursor moves on. In n-m mode the
/// Outcome is only carved — the Capture stays in the Inbox and the cursor
/// stays where it is, because in that mode only the user's own verdict ends
/// a Capture.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/daos/capture_dao.dart' show CarvedOutcome;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';

import '../../helpers/clarify_card.dart';
import '../../helpers/settle.dart';
import '../../support/planning_ceremony_test_helpers.dart';
import '../../test_helpers.dart';

/// An Inbox item is a Capture with `clarified_at IS NULL` (ADR-0006).
Future<void> _insertInbox(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value('Inbox item $id'),
    userId: const Value('local'),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

/// The clarify mode the ritual renders in.
///
/// Pinned rather than taken from the synced preferences, so the test says
/// which mode it exercises.
class _FixedClarifyMode extends ClarifyModeNotifier {
  _FixedClarifyMode(this.mode);
  final ClarifyMode mode;
  @override
  ClarifyMode build() => mode;
}

(Widget, ProviderContainer) _app(GtdDatabase db, ClarifyMode mode) {
  final container = ProviderContainer(
    overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      clarifyModeProvider.overrideWith(() => _FixedClarifyMode(mode)),
      // The n-m body subscribes to the carved Outcomes. The real provider is
      // a live drift watch that leaves a pending timer behind on dispose, so
      // the n-m case feeds it a one-shot stream.
      if (mode == ClarifyMode.nToM)
        carvedOutcomesProvider('i1')
            .overrideWith((_) => Stream.value(const <CarvedOutcome>[])),
    ],
  );
  final router = GoRouter(
    initialLocation: '/focus-session-planning',
    routes: [
      GoRoute(
        path: '/focus',
        builder: (_, _) => const Scaffold(body: Text('execution home')),
      ),
      GoRoute(
        path: '/focus-session-planning',
        builder: (_, _) => const FocusSessionPlanningScreen(),
      ),
    ],
  );
  final widget = UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(routerConfig: router),
  );
  return (widget, container);
}

/// The ritual loads its inbox snapshot through a drift watch-stream, which
/// only emits inside the real async zone. Drain that queue (no wall-clock
/// sleep) before settling the frame — see [settleWithRealAsync].
Future<void> _settle(WidgetTester tester) => settleWithRealAsync(tester);

/// Unmounts the tree so streaming providers dispose before the end-of-test
/// pending-timer check.
Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

/// Names the Outcome the n-m form is about to carve.
Future<void> nameOutcome(WidgetTester tester, String title) async {
  final field = find.byKey(const Key('outcome_title'));
  await tester.ensureVisible(field);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.enterText(field, title);
  await tester.pump();
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Daily Planning — Already done on the Clarify Inbox step', () {
    late GtdDatabase db;

    setUp(() => db = GtdDatabase(NativeDatabase.memory()));
    tearDown(() async {
      await db.close();
    });

    testWidgets('completes the Capture and moves the cursor on', (tester) async {
      await _insertInbox(db, 'i1');
      await _insertInbox(db, 'i2');
      final (widget, container) = _app(db, ClarifyMode.oneToOne);
      addTearDown(container.dispose);
      await tester.pumpWidget(widget);
      await _settle(tester);
      await advancePastIntro(tester, container);

      await tapClarifyCardButton(tester, 'Already done');
      await drainRealAsync(tester);

      // One Outcome, already complete, and no Action: there is no next step
      // left to take.
      final todos = await db.select(db.todos).get();
      expect(todos, hasLength(1));
      expect(todos.single.doneAt, isNotNull);
      expect(await db.select(db.actions).get(), isEmpty);

      // The Capture leaves the Inbox…
      expect((await db.captureDao.getCapture('i1'))!.clarifiedAt, isNotNull);

      // …and the ceremony records the routing and moves on.
      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxRoutings[0], RoutingKind.done);
      expect(state.inboxNav.index, 1,
          reason: 'the second Capture is on screen');

      await _dispose(tester);
    });

    testWidgets('carves a completed Outcome and leaves the Capture in the '
        'Inbox', (tester) async {
      await _insertInbox(db, 'i1');
      await _insertInbox(db, 'i2');
      final (widget, container) = _app(db, ClarifyMode.nToM);
      addTearDown(container.dispose);
      await tester.pumpWidget(widget);
      await _settle(tester);
      await advancePastIntro(tester, container);

      await nameOutcome(tester, 'Inbox item i1');
      await tapClarifyCardButton(tester, 'Already done');
      await drainRealAsync(tester);

      // One carved Outcome, already complete.
      final todos = await db.select(db.todos).get();
      expect(todos, hasLength(1));
      expect(todos.single.title, 'Inbox item i1');
      expect(todos.single.doneAt, isNotNull);
      expect(await db.select(db.actions).get(), isEmpty);

      // The Capture stays in the Inbox, and the ceremony does not move on:
      // in n-m only the user's own verdict ends a Capture.
      expect((await db.captureDao.getCapture('i1'))!.clarifiedAt, isNull);
      expect(container.read(focusSessionPlanningProvider).inboxNav.index, 0);

      await _dispose(tester);
    });
  });
}
