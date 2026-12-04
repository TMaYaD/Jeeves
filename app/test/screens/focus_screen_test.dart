/// Widget tests for FocusScreen pre-plan and post-plan states (issues #225,
/// #460).
///
/// The screen must be unconditionally accessible and must display a prominent
/// "Plan the Day" CTA when no active session exists, rather than relying on a
/// router redirect to force the user into planning. "Planning done" derives
/// from persistent session data — an open FocusSession exists — not an
/// in-memory notifier, so it survives process death (ADR-0020).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:drift/native.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_settings.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/widgets/day_timeline/day_timeline.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/focus_settings_provider.dart';
import 'package:jeeves/providers/nudge_triggers.dart';
import 'package:jeeves/providers/system_trust_provider.dart';
import 'package:jeeves/providers/timeboxed_limit_provider.dart';
import 'package:jeeves/widgets/timeboxed_glyph.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:jeeves/widgets/priority_label.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/active_focus_harness.dart';
import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// Mock notifiers
// ---------------------------------------------------------------------------

class _MockFocusSessionPlanningNotifier extends FocusSessionPlanningNotifier {
  @override
  FocusSessionPlanningState build() {
    // Skip _preloadRolloverIds microtask so databaseProvider is not needed.
    return const FocusSessionPlanningState();
  }
}

class _MockFocusSettingsNotifier extends FocusSettingsNotifier {
  @override
  FocusSettings build() => const FocusSettings();
}

// ---------------------------------------------------------------------------
// Test helper
// ---------------------------------------------------------------------------

/// A Plan row's title. The same title also names the Outcome's tile on the day
/// timeline, so a bare `find.text` would find two.
Finder _rowTitle(String title) => find.descendant(
    of: find.byType(OutcomeRow), matching: find.text(title));

/// The limit edge drawn over a day timeline tile's bottom, or null when the
/// tile has none.
///
/// A Timeboxed Outcome's tile draws the heavier edge (issue #923); every
/// other tile keeps the ordinary one.
bool _hasLimitEdge(WidgetTester tester, String outcomeId) =>
    find.byKey(Key('day_timeline_limit_edge_${outcomeId}_1')).evaluate().isNotEmpty;

/// Pumps until [done] holds, or gives up after ten frames.
///
/// Which Outcomes are Timeboxed reaches the screen through a stream, so the
/// state lands a frame or two after the first build. The test waits for the
/// state rather than counting the frames it takes.
Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 10 && !done(); i++) {
    await tester.pump();
  }
}

FocusSession _openSession() => FocusSession(
      id: 'test-session',
      userId: 'test-user',
      startedAt: DateTime.now().toIso8601String(),
      endedAt: null,
      currentTaskId: null,
    );

Todo _todo(String id, String title, {String? doneAt, int? priority}) => Todo(
      id: id,
      title: title,
      createdAt: DateTime.now(),
      doneAt: doneAt,
      intent: 'next',
      priority: priority,
      userId: 'test-user',
    );

Widget _buildScreen({
  List<Todo> tasks = const [],
  FocusSession? activeSession,
  List<Todo> rolloverTasks = const [],
  Map<String, SessionSettlement> settlements = const {},
  NudgeSurfaceHead? head,
  List<Todo>? reviewSurface,
  Stream<List<Todo>>? reviewSurfaceStream,
  Map<String, bool> timeboxed = const {},
  // The domain store the screen reads, when a test drives a path that writes.
  GtdDatabase? db,
  // The Outcome in Focus, when a test drives the live Focus nudge.
  String? focusedOutcomeId,
  // A fixed Sprint timer, when a test needs one running.
  SprintTimerState? sprintState,
}) {
  final router = GoRouter(
    initialLocation: '/focus',
    routes: [
      GoRoute(
        path: '/focus',
        builder: (_, _) => const FocusScreen(),
      ),
      GoRoute(
        path: '/focus-session-planning',
        builder: (_, _) => const Scaffold(body: Text('planning')),
      ),
      // Where a started Sprint lands (issue #923's gate opens in front of it).
      GoRoute(
        path: '/focus/active',
        builder: (_, _) => const Scaffold(body: Text('focus-active')),
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      if (db != null) databaseProvider.overrideWithValue(db),
      activeSessionTasksProvider.overrideWith(
        (_) => Stream.value(tasks),
      ),
      activeSessionReviewSurfaceProvider.overrideWith(
        (_) => reviewSurfaceStream ?? Stream.value(reviewSurface ?? tasks),
      ),
      activeSessionProvider.overrideWith(
        (_) => Stream.value(activeSession),
      ),
      activeSessionAddedDuringExecutionTaskIdsProvider.overrideWith(
        (_) => Stream.value(const <String>{}),
      ),
      lastClosedSessionRolloverTasksProvider.overrideWith(
        (_) => Stream.value(rolloverTasks),
      ),
      // The Weekly Review empty state reads both; unoverridden they build a
      // real database.
      weeklyReviewDaysLateProvider.overrideWith((ref) => null),
      unfinishedReviewTriggerProvider.overrideWith((ref) => TriggerState.idle),
      // `Stream.value` is the documented override shape for a StreamProvider
      // backed by a live Drift watch (docs/TESTING.md § Frontend).
      activeSessionSettlementsProvider.overrideWith(
        (_) => Stream.value(settlements),
      ),
      focusSessionPlanningProvider
          .overrideWith(() => _MockFocusSessionPlanningNotifier()),
      focusSettingsProvider.overrideWith(() => _MockFocusSettingsNotifier()),
      nudgeSurfaceHeadProvider.overrideWith((ref) => head),
      if (sprintState != null)
        sprintTimerProvider
            .overrideWith(() => FixedSprintTimerNotifier(sprintState)),
      if (focusedOutcomeId != null)
        focusModeProvider
            .overrideWith(() => ActiveFocusModeNotifier(focusedOutcomeId)),
      // The live Focus nudge names its Outcome; stubbed so no Drift watch is
      // reached.
      taskDetailTodoProvider.overrideWith(
        (ref, id) => Stream.value(_todo(id, 'Focused $id')),
      ),
      nowTimelineExtrasProvider.overrideWithValue(const NowTimelineExtras()),
      // The Inbox too full empty state reads the Capture count; unoverridden
      // it reaches the live Drift-backed inbox provider.
      unprocessedCaptureCountProvider.overrideWith((ref) => 51),
      // Which Outcomes are Timeboxed (issue #923). Stubbed: a live Drift
      // watch would outlive the test.
      currentTimeboxedProvider.overrideWith((_) => Stream.value(timeboxed)),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'FocusScreen renders without auto-navigating when no session is open',
      (tester) async {
    await tester.pumpWidget(_buildScreen());
    await tester.pump();

    // Must stay on /focus — no automatic redirect to /focus-session-planning.
    expect(find.text('planning'), findsNothing);
    expect(find.byType(FocusScreen), findsOneWidget);
  });

  testWidgets('FocusScreen shows Plan the Day button when no active session',
      (tester) async {
    await tester.pumpWidget(_buildScreen());
    await tester.pump();

    expect(find.text('Plan the Day'), findsOneWidget);
  });

  testWidgets('FocusScreen shows empty task hint when no tasks are selected',
      (tester) async {
    await tester.pumpWidget(_buildScreen());
    await tester.pump();

    expect(find.textContaining('No tasks selected'), findsOneWidget);
  });

  testWidgets('tapping Plan the Day navigates to /focus-session-planning',
      (tester) async {
    await tester.pumpWidget(_buildScreen());
    await tester.pump();

    await tester.tap(find.text('Plan the Day'));
    await tester.pumpAndSettle();

    expect(find.text('planning'), findsOneWidget);
  });

  testWidgets(
      'the Now timeline lays out the Plan in Plan order, not due-date order',
      (tester) async {
    Todo planned(String id, DateTime? due) => Todo(
          id: id, title: id, userId: 'test-user', createdAt: DateTime(2030),
          intent: 'next', dueDate: due, timeEstimate: 30,
        );
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [
        planned('first in Plan', DateTime(2030, 3, 16)),
        planned('second in Plan', DateTime(2030, 3, 15)),
      ],
    ));
    await tester.pump();
    await tester.pump();

    final timeline = tester.widget<DayTimeline>(find.byType(DayTimeline));
    expect(timeline.entries.map((e) => e.outcomeId),
        ['first in Plan', 'second in Plan']);
    // The rows below keep their due-date presentation.
    final rows = tester.widgetList<OutcomeRow>(find.byType(OutcomeRow));
    expect(rows.map((r) => r.title), ['second in Plan', 'first in Plan']);
  });

  testWidgets('Focus row metadata fits a narrow screen beside Start', (tester) async {
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [Todo(
        id: 'long', title: 'Write the report', userId: 'test-user',
        createdAt: DateTime(2030), intent: 'next',
        timeEstimate: 125, dueDate: DateTime(2030, 3, 15),
      )],
    ));
    await tester.pump();
    await tester.pump();
    // Exercise the actual Focus row without the independent shutdown footer.
    final row = tester.widget<OutcomeRow>(find.byType(OutcomeRow));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      home: Scaffold(body: SizedBox(width: 272, child: row)),
    )));
    expect(find.text('2h 5m'), findsOneWidget);
    // 125 minutes of 20-minute Sprints rounds up to 7 — a hint, not a target.
    expect(find.textContaining('about 7 sprints'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Timeboxed Outcome carries the limit mark on its row',
      (tester) async {
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [Todo(
        id: 't1', title: 'Bounded work', userId: 'test-user',
        createdAt: DateTime(2030), intent: 'next', timeEstimate: 30,
      )],
      timeboxed: {'t1': true},
    ));
    await tester.pump();
    await tester.pump();

    expect(find.byType(TimeboxedGlyph), findsOneWidget);
  });

  testWidgets('a plain estimate carries no limit mark', (tester) async {
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [Todo(
        id: 't1', title: 'Open work', userId: 'test-user',
        createdAt: DateTime(2030), intent: 'next', timeEstimate: 30,
      )],
    ));
    await tester.pump();
    await tester.pump();

    expect(find.byType(TimeboxedGlyph), findsNothing);
  });

  testWidgets('a Timeboxed Outcome carries the limit edge on its day tile',
      (tester) async {
    // The Now timeline's tile of a Timeboxed Outcome draws the heavier
    // bottom edge (issue #923). The state comes from the Action, so the
    // screen has to hand it to the timeline: this is that wiring.
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [Todo(
        id: 't1', title: 'Bounded work', userId: 'test-user',
        createdAt: DateTime(2030), intent: 'next', timeEstimate: 30,
      )],
      timeboxed: {'t1': true},
    ));
    await tester.pump();
    await tester.pump();
    await _pumpUntil(tester, () => _hasLimitEdge(tester, 't1'));

    expect(_hasLimitEdge(tester, 't1'), isTrue);
  });

  testWidgets('a plain estimate carries the ordinary edge on its day tile',
      (tester) async {
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [Todo(
        id: 't1', title: 'Open work', userId: 'test-user',
        createdAt: DateTime(2030), intent: 'next', timeEstimate: 30,
      )],
    ));
    await tester.pump();
    await tester.pump();

    expect(_hasLimitEdge(tester, 't1'), isFalse);
  });

  testWidgets(
      'planning-done derives from an open session: tasks render as today\'s '
      'plan, not carried over (issue #460)', (tester) async {
    // An open session exists with a planned task → the screen shows it as
    // today's plan, with the Shutdown callout, and no "Carried over" section.
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [_todo('t1', 'Planned task', priority: 1)],
      // Even with a stale last-closed rollover, an open session suppresses it.
      rolloverTasks: [_todo('r1', 'Old rollover')],
    ));
    await tester.pump();

    expect(find.byType(OutcomeRow), findsOneWidget);
    expect(_rowTitle('Planned task'), findsOneWidget);
    expect(find.text('CARRIED OVER FROM LAST SESSION'), findsNothing);
    expect(find.text('Old rollover'), findsNothing);
    expect(find.text('Plan the Day'), findsNothing);
    expect(find.text('Begin Evening Shutdown'), findsOneWidget);
    expect(find.byType(PriorityLabel), findsOneWidget);
  });

  testWidgets(
      'carried-over section shows last-closed rollover tasks with the new '
      'copy only when no session is open (issue #460)', (tester) async {
    await tester.pumpWidget(_buildScreen(
      activeSession: null,
      rolloverTasks: [_todo('r1', 'Carried task', priority: 1)],
    ));
    // Two pumps: one for the active-session/tasks streams, one for the
    // rollover stream to emit into the carried-over section.
    await tester.pump();
    await tester.pump();

    expect(find.text('CARRIED OVER FROM LAST SESSION'), findsOneWidget);
    expect(find.byType(OutcomeRow), findsOneWidget);
    expect(find.text('Carried task'), findsOneWidget);
    // No session ⇒ the plan CTA, not the shutdown callout.
    expect(find.text('Plan the Day'), findsOneWidget);
    expect(find.text('Begin Evening Shutdown'), findsNothing);
    expect(find.byType(PriorityLabel), findsOneWidget);
  });

  testWidgets(
      'FocusScreen shows End Session button when session is active and all '
      'tasks are done', (tester) async {
    // The shutdown footer only appears once a session is open with at least
    // one task on it. The "End Session" variant requires every task done;
    // otherwise the screen surfaces "Begin Evening Shutdown".
    final doneTask =
        _todo('task-1', 'Done task', doneAt: DateTime.now().toUtc().toIso8601String());

    await tester.pumpWidget(
      _buildScreen(tasks: [doneTask], activeSession: _openSession()),
    );
    await tester.pump();

    expect(find.text('End Session'), findsOneWidget);
    expect(find.text('Plan the Day'), findsNothing);
  });

  // ---------------------------------------------------------------------------
  // Settlement strike-off (#693)
  // ---------------------------------------------------------------------------

  testWidgets(
      'a task Settled to a non-done verdict is struck off and offers no '
      'Start button (#693 AC1/AC2)', (tester) async {
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [_todo('t1', 'Resolved task'), _todo('t2', 'Untouched task')],
      settlements: const {'t1': SessionSettlement.next},
    ));
    await tester.pump();

    // Strike-off is the acceptance criterion itself — a state signal on the
    // row, not a design token — so it is asserted directly.
    final struck = tester.widget<Text>(_rowTitle('Resolved task'));
    expect(struck.style?.decoration, TextDecoration.lineThrough);
    final untouched = tester.widget<Text>(_rowTitle('Untouched task'));
    expect(untouched.style?.decoration, isNot(TextDecoration.lineThrough));

    // A Settled row is handled for this session: exactly one Start remains,
    // and it belongs to the untouched task.
    expect(find.text('Start'), findsOneWidget);
  });

  testWidgets(
      'an Outcome-completed task still strikes off as it does today '
      '(#693 AC4)', (tester) async {
    final doneAt = DateTime.now().toUtc().toIso8601String();
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [_todo('t1', 'Achieved task', doneAt: doneAt)],
      // Deliberately empty: Completion alone has to strike the row off, with
      // no help from the settlement map. Seeding `t1: done` here would only
      // re-test the Settlement path above and would hide a regression on the
      // frames before the settlement stream has emitted.
      settlements: const {},
    ));
    await tester.pump();

    final struck = tester.widget<Text>(_rowTitle('Achieved task'));
    expect(struck.style?.decoration, TextDecoration.lineThrough);
    expect(find.text('Start'), findsNothing);
  });

  testWidgets(
      'a session whose Plan is entirely Settled but not all done still routes '
      'through Evening Shutdown (#693 AC3)', (tester) async {
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [_todo('t1', 'Waiting task'), _todo('t2', 'Re-planned task')],
      settlements: const {
        't1': SessionSettlement.waitingFor,
        't2': SessionSettlement.next,
      },
    ));
    await tester.pump();

    // The day is finished, but Dispositions still have to be committed —
    // so the destination is the wizard, and the label says so.
    expect(find.text('Begin Evening Shutdown'), findsOneWidget);
    expect(find.text('End Session'), findsNothing);
  });

  testWidgets(
      'open session with an empty Plan shows End Session, not Plan the Day',
      (tester) async {
    await tester.pumpWidget(_buildScreen(activeSession: _openSession()));
    await tester.pump();

    expect(find.text('End Session'), findsOneWidget);
    expect(find.text('Plan the Day'), findsNothing);
  });

  testWidgets(
      'Plan all done but an unfinished off-Plan Outcome on the Review surface '
      '→ Begin Evening Shutdown, never End Session (#885)', (tester) async {
    final done = DateTime.now().toUtc().toIso8601String();
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [_todo('a', 'Planned', doneAt: done)],
      reviewSurface: [
        _todo('a', 'Planned', doneAt: done),
        _todo('z', 'Off-Plan'),
      ],
    ));
    await tester.pump();

    expect(find.text('Begin Evening Shutdown'), findsOneWidget);
    expect(find.text('End Session'), findsNothing);
  });

  testWidgets(
      'a Review surface that has not emitted yet never reads as empty → '
      'Begin Evening Shutdown, not End Session (#885)', (tester) async {
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      reviewSurfaceStream: StreamController<List<Todo>>().stream,
    ));
    await tester.pump();

    expect(find.text('Begin Evening Shutdown'), findsOneWidget);
    expect(find.text('End Session'), findsNothing);
  });

  group('focusCalloutKindFor', () {
    Todo offPlan(String id, {String? doneAt}) =>
        _todo(id, 'Off $id', doneAt: doneAt);

    test('Plan done + unfinished un-Settled off-Plan Outcome → beginShutdown',
        () {
      final done = DateTime.now().toUtc().toIso8601String();
      expect(
        focusCalloutKindFor(
          [_todo('a', 'A', doneAt: done), offPlan('z')],
          const {'a': SessionSettlement.done},
        ),
        FocusCalloutKind.beginShutdown,
      );
    });

    test('Plan done + off-Plan Outcome Settled but not done → wrapUp', () {
      final done = DateTime.now().toUtc().toIso8601String();
      expect(
        focusCalloutKindFor(
          [_todo('a', 'A', doneAt: done), offPlan('z')],
          const {'a': SessionSettlement.done, 'z': SessionSettlement.next},
        ),
        FocusCalloutKind.wrapUp,
      );
    });

    test('whole surface done → endSession', () {
      final done = DateTime.now().toUtc().toIso8601String();
      expect(
        focusCalloutKindFor(
          [_todo('a', 'A', doneAt: done), offPlan('z', doneAt: done)],
          const {},
        ),
        FocusCalloutKind.endSession,
      );
    });

    test('surface not loaded → beginShutdown', () {
      expect(focusCalloutKindFor(null, const {}),
          FocusCalloutKind.beginShutdown);
    });

    test('an empty Plan → endSession (nothing to dispose)', () {
      expect(focusCalloutKindFor(const [], const {}),
          FocusCalloutKind.endSession);
    });

    Todo task(String id, {String? doneAt}) => _todo(id, 'Task $id', doneAt: doneAt);
    final done = DateTime.now().toUtc().toIso8601String();

    test('every task achieved → endSession, the only closeSession state', () {
      expect(
        focusCalloutKindFor([task('a', doneAt: done)], const {
          'a': SessionSettlement.done,
        }),
        FocusCalloutKind.endSession,
      );
    });

    test('every task Settled, not all done → wrapUp', () {
      expect(
        focusCalloutKindFor(
          [task('a', doneAt: done), task('b')],
          const {'a': SessionSettlement.done, 'b': SessionSettlement.next},
        ),
        FocusCalloutKind.wrapUp,
      );
    });

    test('anything outstanding → beginShutdown', () {
      expect(
        focusCalloutKindFor(
          [task('a'), task('b')],
          const {'a': SessionSettlement.next},
        ),
        FocusCalloutKind.beginShutdown,
      );
    });
  });

  testWidgets(
      'FocusScreen no longer renders its own Re-plan ⋮ menu — Re-plan moved '
      'to the shared title bar (issue #499)', (tester) async {
    // Even in the shutdown-callout state (open session + tasks), the screen
    // itself carries no bespoke overflow menu or Re-plan affordance; the
    // Re-plan action is supplied by AppShell to the shared title bar.
    await tester.pumpWidget(_buildScreen(
      activeSession: _openSession(),
      tasks: [_todo('t1', 'Planned task')],
    ));
    await tester.pump();

    expect(find.byIcon(Icons.more_vert), findsNothing);
    expect(find.text('Re-plan'), findsNothing);
  });

  group('Today\'s Tasks empty state carries the nudge head', () {
    Future<void> pump(WidgetTester tester, NudgeSurfaceHead? head,
        {List<Todo> tasks = const [], FocusSession? session}) async {
      await tester.pumpWidget(
          _buildScreen(head: head, tasks: tasks, activeSession: session));
      await tester.pumpAndSettle();
    }

    testWidgets('Daily Planning head: its Bertie button opens Daily Planning',
        (tester) async {
      await pump(tester, const RitualHead(RitualId.dailyPlanning));
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
      expect(find.text('Plan the Day'), findsNothing);
      expect(find.byType(Dismissible), findsNothing);
      await tester.tap(find.byKey(const Key('nudge_empty_state_button')));
      await tester.pumpAndSettle();
      expect(find.text('planning'), findsOneWidget);
    });

    testWidgets('Weekly Review head shows its own button', (tester) async {
      await pump(tester, const RitualHead(RitualId.weeklyReview));
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
      expect(find.text('Plan the Day'), findsNothing);
    });

    testWidgets('Inbox too full head shows its count', (tester) async {
      await pump(tester, const InboxTooFullHead());
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
      expect(find.text('At once  →'), findsOneWidget);
    });

    testWidgets('no head keeps the Plan the Day button', (tester) async {
      await pump(tester, null);
      expect(find.byKey(const Key('nudge_empty_state')), findsNothing);
      expect(find.text('Plan the Day'), findsOneWidget);
    });

    testWidgets('an Evening Shutdown head keeps the existing content',
        (tester) async {
      await pump(tester, const RitualHead(RitualId.eveningShutdown));
      expect(find.byKey(const Key('nudge_empty_state')), findsNothing);
      expect(find.text('Plan the Day'), findsOneWidget);
    });

    testWidgets(
        'a live Focus head holds the empty state, names its Outcome and opens '
        'Focus Mode', (tester) async {
      await tester.pumpWidget(_buildScreen(
        head: const LiveFocusHead('f1'),
        focusedOutcomeId: 'f1',
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
      expect(find.text('Focused f1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('nudge_empty_state_button')));
      await tester.pumpAndSettle();
      expect(find.text('focus-active'), findsOneWidget);
    });

    testWidgets('a live Focus off the listed Plan leads the Plan rows',
        (tester) async {
      await pump(tester, const LiveFocusHead('off-plan'),
          tasks: [_todo('t1', 'Write report')], session: _openSession());
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
      expect(find.text('Write report'), findsWidgets);
    });

    testWidgets(
        'a live Focus on a Settled Plan row, which offers no Start, leads the '
        'rows', (tester) async {
      await tester.pumpWidget(_buildScreen(
        head: const LiveFocusHead('t1'),
        tasks: [_todo('t1', 'Write report')],
        activeSession: _openSession(),
        settlements: const {'t1': SessionSettlement.next},
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
    });

    testWidgets('a live Focus on a listed Plan row adds no nudge',
        (tester) async {
      await pump(tester, const LiveFocusHead('t1'),
          tasks: [_todo('t1', 'Write report')], session: _openSession());
      expect(find.byKey(const Key('nudge_empty_state')), findsNothing);
    });

    testWidgets('an open session with tasks shows no nudge', (tester) async {
      await pump(tester, const InboxTooFullHead(),
          tasks: [_todo('t1', 'Write report')], session: _openSession());
      expect(find.byKey(const Key('nudge_empty_state')), findsNothing);
    });
  });

  group('wide layout', () {
    Future<void> pumpAtWidth(WidgetTester tester, double width) async {
      tester.view.physicalSize = Size(width, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_buildScreen(
        activeSession: _openSession(),
        tasks: [
          Todo(
            id: 'a', title: 'Write the report', userId: 'test-user',
            createdAt: DateTime(2030), intent: 'next', timeEstimate: 30,
          ),
        ],
      ));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('a wide screen shows the Plan rows beside the timeline',
        (tester) async {
      await pumpAtWidth(tester, 1200);
      expect(find.byKey(const ValueKey('plan-timeline-two-panes')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('plan-timeline-stacked')), findsNothing);
      final row = tester.getTopLeft(find.byType(OutcomeRow));
      final timeline = tester.getTopLeft(find.byType(DayTimeline));
      expect(row.dx, lessThan(timeline.dx));
      // Two panes, not a third: nothing but the Plan and the timeline.
      expect(find.byType(DayTimeline), findsOneWidget);
    });

    testWidgets('a narrow screen stacks the timeline above the Plan rows',
        (tester) async {
      await pumpAtWidth(tester, 600);
      expect(find.byKey(const ValueKey('plan-timeline-stacked')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('plan-timeline-two-panes')),
          findsNothing);
      final row = tester.getTopLeft(find.byType(OutcomeRow));
      final timeline = tester.getTopLeft(find.byType(DayTimeline));
      expect(timeline.dy, lessThan(row.dy));
    });
  });

  // ---------------------------------------------------------------------------
  // The Timeboxed gate in front of a Sprint started from this list
  // ---------------------------------------------------------------------------

  group('the Timeboxed gate on the Focus list', () {
    /// A Timeboxed Action whose limit has been passed: 30 minutes estimated,
    /// 50 logged.
    Future<GtdDatabase> seedPastLimit() async {
      final db = GtdDatabase(NativeDatabase.memory());
      final now = DateTime.now().toUtc();
      await db.todoDao.insertOutcome(
        id: 't1',
        title: 'Bounded work',
        userId: 'local',
        now: now,
      );
      await db.actionDao.setCurrentAction(
        't1',
        'Draft the work',
        timeEstimate: 30,
        now: now,
      );
      await db.todoDao.updateFields('t1', timeboxed: true, now: now);
      // Work already done: the limit is behind the user.
      await db.timeLogDao.openLog(
        taskId: 't1',
        userId: 'local',
        now: now.subtract(const Duration(minutes: 50)),
      );
      await db.timeLogDao.closeLog(taskId: 't1', now: now);
      return db;
    }

    /// The TimeLogs still running.
    Future<int> openLogCount(GtdDatabase db) async {
      final rows = await db.customSelect(
        'SELECT COUNT(*) AS c FROM time_logs WHERE ended_at IS NULL',
      ).get();
      return rows.first.read<int>('c');
    }

    /// Lets the gate's real database reads and writes finish, then settles the
    /// sheet's animation.
    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpAndSettle();
      await tester.pump();
    }

    Future<void> pumpPastLimit(WidgetTester tester, GtdDatabase db) async {
      await tester.pumpWidget(_buildScreen(
        db: db,
        activeSession: _openSession(),
        tasks: [Todo(
          id: 't1', title: 'Bounded work', userId: 'test-user',
          createdAt: DateTime(2030), intent: 'next', timeEstimate: 30,
        )],
      ));
      await tester.pump();
      await tester.pump();
    }

    Finder startButton() => find.descendant(
          of: find.byType(OutcomeRow),
          matching: find.text('Start'),
        );

    testWidgets('a Sprint past the limit asks before the list starts it', (
      tester,
    ) async {
      final db = await seedPastLimit();
      addTearDown(db.close);
      await pumpPastLimit(tester, db);

      // The day timeline is taller now, so the row may be below the fold.
      await tester.ensureVisible(startButton());
      await tester.tap(startButton());
      await settle(tester);

      // Jeeves advises before the Sprint starts, and nothing has started.
      expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);
      expect(await openLogCount(db), 0);
    });

    testWidgets('"Right ho" starts nothing', (tester) async {
      final db = await seedPastLimit();
      addTearDown(db.close);
      await pumpPastLimit(tester, db);

      // The day timeline is taller now, so the row may be below the fold.
      await tester.ensureVisible(startButton());
      await tester.tap(startButton());
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_stop')));
      await settle(tester);

      // The sheet closes and no Sprint was started: no TimeLog was opened.
      expect(find.byKey(const Key('timeboxed_gate_stop')), findsNothing);
      expect(await openLogCount(db), 0);
    });

    testWidgets('confirming starts the Sprint', (tester) async {
      final db = await seedPastLimit();
      addTearDown(db.close);
      await pumpPastLimit(tester, db);

      // The day timeline is taller now, so the row may be below the fold.
      await tester.ensureVisible(startButton());
      await tester.tap(startButton());
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_regardless')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_confirm')));
      await settle(tester);

      // The Sprint runs: the engagement opened its TimeLog.
      expect(await openLogCount(db), 1);
    });
  });

  group('Start on a Sprint a restart left running', () {
    testWidgets('resumes the Focus from the open stint before Focus Mode opens',
        (tester) async {
      final db = GtdDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now().toUtc();
      await db.todoDao.insertOutcome(
          id: 't1', title: 'Write report', userId: 'local', now: now);
      await db.timeLogDao.openLog(taskId: 't1', userId: 'local', now: now);

      await tester.pumpWidget(_buildScreen(
        db: db,
        activeSession: _openSession(),
        tasks: [_todo('t1', 'Write report')],
        // The Sprint runs on t1; the in-memory Focus is empty.
        sprintState: const SprintTimerState(
            phase: SprintPhase.focus, activeTaskId: 't1'),
      ));
      await tester.pump();
      await tester.pump();

      final start = find.descendant(
          of: find.byType(OutcomeRow), matching: find.byType(FilledButton));
      // The day timeline is taller now, so the row may be below the fold.
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pump();
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpAndSettle();

      final container =
          ProviderScope.containerOf(tester.element(find.byType(Navigator).first));
      expect(container.read(focusModeProvider).activeTodoId, 't1',
          reason: 'Focus Mode leaves at once when no Focus is active');
      expect(find.text('focus-active'), findsOneWidget);
    });
  });
}
