/// Widget tests for the Close Day step's *and-then-plan* intent consumption
/// (issue #460, ADR-0020, ruling 4).
///
/// This is the other half of the sequenced-entry flow pinned by
/// `planning_blocked_start_gate_test.dart`: that test carries the intent
/// from the blocked-start interstitial into `shutdownThenPlanProvider`; this
/// one drives the Close Day step's `_onCloseDay` handler and asserts it (a)
/// clears the intent, (b) resets the planning draft via `reEnterPlanning`,
/// and (c) routes into `/focus-session-planning` instead of exiting the app
/// — with the negative asserted too: no intent means no route into planning.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/screens/shutdown/shutdown_copy.dart';
import 'package:jeeves/screens/shutdown/steps/close_day_step.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../../test_helpers.dart';

class _FailTwiceShutdown extends EveningShutdownNotifier {
  int _failures = 0;

  @override
  Future<CloseDayResult> closeDay({
    DateTime? now,
    String? sessionId,
    bool requireCompletedSurface = false,
  }) async {
    if (_failures < 2) {
      _failures++;
      throw StateError('write failed');
    }
    return super.closeDay(
      now: now,
      sessionId: sessionId,
      requireCompletedSurface: requireCompletedSurface,
    );
  }
}

class _CountingShutdown extends EveningShutdownNotifier {
  int closeDayCallCount = 0;

  @override
  Future<CloseDayResult> closeDay({
    DateTime? now,
    String? sessionId,
    bool requireCompletedSurface = false,
  }) {
    closeDayCallCount++;
    return super.closeDay(
      now: now,
      sessionId: sessionId,
      requireCompletedSurface: requireCompletedSurface,
    );
  }
}

/// A commit that refuses: the minutes the user stated cannot be written, or
/// the session the ritual is for has ended.
class _RefusingShutdown extends EveningShutdownNotifier {
  _RefusingShutdown(this.refusal);

  final Object refusal;

  @override
  Future<CloseDayResult> closeDay({
    DateTime? now,
    String? sessionId,
    bool requireCompletedSurface = false,
  }) async {
    throw refusal;
  }
}

class _FailingReEnterPlanningNotifier extends FocusSessionPlanningNotifier {
  int reEnterCallCount = 0;

  @override
  Future<void> reEnterPlanning() async {
    reEnterCallCount++;
    throw StateError('planning preload failed');
  }
}

(Widget, ProviderContainer) _app(GtdDatabase db,
    {bool failTwice = false,
    Object? refusal,
    _CountingShutdown? countingShutdown,
    FocusSessionPlanningNotifier Function()? planningNotifierFactory}) {
  final container = ProviderContainer(overrides: [
    if (failTwice)
      eveningShutdownProvider.overrideWith(_FailTwiceShutdown.new),
    if (refusal != null)
      eveningShutdownProvider.overrideWith(() => _RefusingShutdown(refusal)),
    if (countingShutdown != null)
      eveningShutdownProvider.overrideWith(() => countingShutdown),
    if (planningNotifierFactory != null)
      focusSessionPlanningProvider.overrideWith(planningNotifierFactory),
    databaseProvider.overrideWithValue(db),
    notificationServiceProvider.overrideWithValue(StubNotificationService()),
  ]);
  final router = GoRouter(
    initialLocation: '/shutdown-close-day',
    routes: [
      GoRoute(
        path: '/shutdown-close-day',
        // The step stands outside the wizard, so it carries no Scaffold of
        // its own: a refusal is told in the screen, above the control that
        // answers it.
        builder: (_, _) => const CloseDayStep(),
      ),
      GoRoute(
        path: '/focus-session-planning',
        builder: (_, _) => const Scaffold(body: Text('focus-session-planning')),
      ),
      GoRoute(
        path: '/focus',
        builder: (_, _) => const Scaffold(body: Text('focus')),
      ),
    ],
  );
  final widget = UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(routerConfig: router),
  );
  return (widget, container);
}

/// Pumps past the entrance animation (1600ms) so `_showButton` flips and the
/// Close Day button becomes hit-testable (it is wrapped in an `IgnorePointer`
/// gated on that flag).
Future<void> _revealButton(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 1700));
  await tester.pump();
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
      'Close Day is a structural capture exclusion: it renders no title bar, '
      'so the pinned capture action is absent (#458)', (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final (widget, container) = _app(db);
    addTearDown(container.dispose);

    await tester.pumpWidget(widget);
    await tester.pump();

    // The terminal Close Day screen is rendered standalone (not via the shared
    // Wizard), so it carries no AppTitleBar — capture is structurally absent,
    // no suppression logic required.
    expect(find.byType(AppTitleBar), findsNothing);
    expect(find.byKey(const Key('capture_action')), findsNothing);

    // Unmount before the entrance animation leaves a pending timer behind.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'and-then-plan intent set: no animation or button; commits at once, '
      'clears the intent, resets the planning draft and routes to '
      '/focus-session-planning', (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final (widget, container) = _app(db);
    addTearDown(container.dispose);

    container.read(shutdownThenPlanProvider.notifier).set(true);
    container.read(focusSessionPlanningProvider.notifier)
      ..selectTask('stale-task')
      ..goToStep(3);

    await tester.pumpWidget(widget);
    expect(find.text('Close Day'), findsNothing);
    expect(find.byIcon(Icons.nightlight_round), findsNothing);
    for (var i = 0; i < 8; i++) {
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
    }

    expect(container.read(shutdownThenPlanProvider), isFalse,
        reason: 'the and-then-plan intent is consumed, not left set');
    expect(
      container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
      isEmpty,
      reason: 'reEnterPlanning resets the stale planning draft',
    );
    expect(find.text('focus-session-planning'), findsOneWidget);
  });

  testWidgets(
      'and-then-plan intent set, commit fails twice: ordinary Close Day step '
      'with an enabled button after each failure; third try ends in planning', (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final (widget, container) = _app(db, failTwice: true);
    addTearDown(container.dispose);
    container.read(shutdownThenPlanProvider.notifier).set(true);

    await tester.pumpWidget(widget);
    for (var i = 0; i < 4; i++) {
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
    }
    await _revealButton(tester);

    expect(find.byIcon(Icons.nightlight_round), findsWidgets);
    expect(container.read(shutdownThenPlanProvider), isTrue,
        reason: 'the flag stays set so the retry still ends in planning');

    // The retry fails too: the button must stay usable, not strand the user.
    await tester.tap(find.text('Close Day'));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
    }
    await _revealButton(tester);
    expect(find.text('focus-session-planning'), findsNothing);
    expect(container.read(shutdownThenPlanProvider), isTrue);

    await tester.tap(find.text('Close Day'));
    for (var i = 0; i < 8; i++) {
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
    }
    expect(find.text('focus-session-planning'), findsOneWidget);
    expect(container.read(shutdownThenPlanProvider), isFalse);
  });

  testWidgets(
      'and-then-plan intent set, the commit is refused: the ordinary step '
      'with an enabled button comes back, the intent stays set and the user '
      'is told why', (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final (widget, container) = _app(db,
        refusal: const ManualTimeLogRefused.nothingToWrite());
    addTearDown(container.dispose);
    container.read(shutdownThenPlanProvider.notifier).set(true);

    await tester.pumpWidget(widget);
    for (var i = 0; i < 8; i++) {
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
    }

    // The sequenced path shows no button at all, so a refusal has to bring
    // the ordinary step back — otherwise the user is left on a blank screen
    // with no way forward.
    expect(find.byIcon(Icons.nightlight_round), findsWidgets,
        reason: 'the ordinary Close Day step is back');
    final ignore = tester.widget<IgnorePointer>(find
        .ancestor(
          of: find.text('Close Day'),
          matching: find.byType(IgnorePointer),
        )
        .first);
    expect(ignore.ignoring, isFalse,
        reason: 'the Close Day button is usable again');
    expect(find.text(shutdownOffPlanTimeRefusedText), findsOneWidget,
        reason: 'the user is told the minutes were not saved');
    expect(container.read(shutdownThenPlanProvider), isTrue,
        reason: 'the intent stays set, so a retry still ends in planning');
  });

  testWidgets(
      'and-then-plan intent set, the session has ended: the ordinary step '
      'comes back with the way out, and the user is told why',
      (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final (widget, container) = _app(db,
        refusal: const SessionAlreadyClosed('session-1'));
    addTearDown(container.dispose);
    container.read(shutdownThenPlanProvider.notifier).set(true);

    await tester.pumpWidget(widget);
    for (var i = 0; i < 8; i++) {
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
    }

    expect(find.byIcon(Icons.logout), findsWidgets,
        reason: 'the button offers the way out, not another close');
    expect(find.text('Close Day'), findsNothing,
        reason: 'no close is offered: none of them could be written');
    final ignore = tester.widget<IgnorePointer>(find
        .ancestor(
          of: find.text('Go to Now'),
          matching: find.byType(IgnorePointer),
        )
        .first);
    expect(ignore.ignoring, isFalse,
        reason: 'the way out is usable');
    expect(find.text(shutdownSessionAlreadyClosedText), findsOneWidget,
        reason: 'the user is told the session had already closed');
    expect(container.read(shutdownThenPlanProvider), isTrue,
        reason: 'the intent stays set until the user takes the way out');
  });

  testWidgets(
      'the session has ended: the way out leaves the ceremony for Now, and '
      'nothing is written', (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final (widget, container) = _app(db,
        refusal: const SessionAlreadyClosed('session-1'));
    addTearDown(container.dispose);

    await tester.pumpWidget(widget);
    await _revealButton(tester);

    // The close is refused: the session this ritual is for has ended.
    await tester.tap(find.text('Close Day'));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(find.text('Go to Now'), findsOneWidget,
        reason: 'the button offers the way out instead of another close');

    await tester.tap(find.text('Go to Now'));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }

    expect(find.text('focus'), findsOneWidget,
        reason: 'the ceremony is left for Now');
    expect(find.text('focus-session-planning'), findsNothing,
        reason: 'no intent means no route into planning');
  });

  testWidgets(
      'and-then-plan intent not set: Close Day does NOT route into planning',
      (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final (widget, container) = _app(db);
    addTearDown(container.dispose);

    // Intent is false by default; leave a planning draft in place to prove
    // reEnterPlanning is never invoked on this path either.
    container.read(focusSessionPlanningProvider.notifier).selectTask('kept-task');
    expect(container.read(shutdownThenPlanProvider), isFalse);

    await tester.pumpWidget(widget);
    await _revealButton(tester);

    await tester.tap(find.text('Close Day'));
    // Flush closeDay()'s await chain without letting the exit fade-out
    // animation (700ms) complete — it would invoke the real closeApp()
    // platform call, which this test has no need to exercise.
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }

    expect(find.text('focus-session-planning'), findsNothing,
        reason: 'no and-then-plan intent means no route into planning');
    expect(container.read(shutdownThenPlanProvider), isFalse);
    expect(
      container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
      contains('kept-task'),
      reason: 'reEnterPlanning is never called on the exit path',
    );

    // Unmount before the fade-out animation can complete, so the
    // AnimationController is disposed cleanly instead of racing closeApp().
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'and-then-plan intent set but reEnterPlanning throws: the user still '
      'reaches planning and the shutdown is committed exactly once (#874)',
      (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final sessionId = await db.focusSessionDao.openSession(
      userId: 'test-user',
      taskIds: const [],
    );

    final failingNotifier = _FailingReEnterPlanningNotifier();
    final countingShutdown = _CountingShutdown();
    final (widget, container) = _app(db,
        countingShutdown: countingShutdown,
        planningNotifierFactory: () => failingNotifier);
    addTearDown(container.dispose);

    container.read(shutdownThenPlanProvider.notifier).set(true);

    // The sequenced path commits automatically at mount: no button is shown.
    await tester.pumpWidget(widget);
    expect(find.text('Close Day'), findsNothing);
    for (var i = 0; i < 8; i++) {
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
    }

    expect(failingNotifier.reEnterCallCount, 1);
    expect(tester.takeException(), isNull,
        reason: 'the preload failure must not escape the handler');
    expect(find.text('focus-session-planning'), findsOneWidget,
        reason: 'a failed preload still routes into Daily Planning, whose '
            'mount re-runs the rollover preload');
    expect(container.read(shutdownThenPlanProvider), isFalse);
    expect(countingShutdown.closeDayCallCount, 1,
        reason: 'the shutdown commit is not repeated');

    final session = await (db.select(db.focusSessions)
          ..where((s) => s.id.equals(sessionId)))
        .getSingle();
    expect(session.endedAt, isNotNull,
        reason: 'the shutdown commit persisted despite the preload failure');
  });
}
