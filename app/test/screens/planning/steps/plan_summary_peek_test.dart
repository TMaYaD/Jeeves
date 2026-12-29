/// Widget tests for the Outcome peek affordance on the Plan Summary step (#462).
///
/// A plain tap on a card (outside multi-select) opens the editable
/// [OutcomePeekSheet]; the tap never selects/skips/undoes, and dismissal
/// restores scroll and selection. Inside multi-select, tap keeps its
/// selection meaning on Pending cards and is inert on Today/Skipped cards —
/// whose action buttons stay fully functional (call-site `onPeek` gating,
/// test 3b).
///
/// The last group covers the reconciliation a **Follow-up** edit triggers
/// (#1304): a wait the pre-selection carried over leaves the draft when the
/// peek editor moves its Follow-up past today.
///
/// Harness mirrors [plan_summary_scroll_test.dart]: the three list streams are
/// overridden with streams over an in-memory todo source (avoiding drift's
/// `StreamQueryStore` teardown timer), and emit asynchronously via
/// [_delayedStream] so the scroll-preservation test (5) exercises a real reload
/// window. The peek sheet's time-logged read hits the in-memory
/// [databaseProvider] and resolves to 0 (no `time_logs` rows) — enough to prove
/// the sheet opens.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/place_gate_provider.dart';
import 'package:jeeves/providers/habit_progress_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/time_gate_provider.dart';
import 'package:jeeves/screens/planning/steps/plan_summary_step.dart';
import 'package:jeeves/widgets/outcome_peek_sheet.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:jeeves/widgets/priority_label.dart';

import '../../../test_helpers.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

final _testTodosProvider = Provider<List<Todo>>((_) => const []);

const _reloadDelay = Duration(milliseconds: 300);

Stream<List<Todo>> _delayedStream(List<Todo> Function() compute) =>
    Stream.fromFuture(Future.delayed(_reloadDelay, compute));

Todo _todo({
  required String id,
  required String title,
  int? timeEstimate,
  int? priority,
}) {
  final now = DateTime.now();
  return Todo(
    id: id,
    title: title,
    intent: 'next',
    createdAt: now,
    updatedAt: now,
    userId: 'local',
    timeEstimate: timeEstimate,
    priority: priority,
  );
}

List<Todo> _manyTodos(int n) => [
      for (var i = 0; i < n; i++)
        _todo(
          id: 't${i.toString().padLeft(2, '0')}',
          title: 'Task ${i.toString().padLeft(2, '0')}',
          timeEstimate: 30,
        ),
    ];

Widget _harness(GtdDatabase db, List<Todo> todos,
    {DateTime Function()? clock}) {
  return ProviderScope(
    overrides: [
      if (clock != null) clockProvider.overrideWithValue(clock),
      // The Habits row watches live Drift streams; none of these tests are
      // about Habits, so keep it empty rather than leave a stream timer.
      activeHabitProgressProvider.overrideWithValue(const {}),
      habitsForTodayProvider.overrideWithValue(const {}),
      habitStackChainsProvider.overrideWithValue(const []),
      databaseProvider.overrideWithValue(db),
      // The step reads when each Outcome's time opens; that provider watches
      // drift's Time contexts, so stub it rather than hold a live watch
      // (TESTING.md).
      currentPlaceNamesProvider.overrideWithValue(const <String, String>{}),
      timeGateProvider(TimeGateMode.plannedDay).overrideWithValue((
        notOpenOutcomeIds: const <String>{},
        opensLaterAt: const <String, DateTime>{},
      )),
      // The peek watches its Outcome live; a real Drift watch hangs
      // pumpAndSettle (TESTING.md), so each row's streams are stubbed.
      for (final t in todos) ...[
        taskDetailTodoProvider(t.id).overrideWith((_) => Stream.value(t)),
        taskTagsProvider(t.id).overrideWith((_) => Stream.value([])),
        currentActionProvider(t.id).overrideWith((_) => Stream.value(null)),
        plannedActionsProvider(t.id).overrideWith((_) => Stream.value([])),
      ],
      _testTodosProvider.overrideWith((_) => todos),
      nextForFocusSessionPlanningProvider.overrideWith((ref) {
        final state = ref.watch(focusSessionPlanningProvider);
        final reviewed = {
          ...state.reviewedTaskIds,
          ...state.pendingSelectedTaskIds,
        };
        final all = ref.watch(_testTodosProvider);
        return _delayedStream(
          () => all.where((t) => !reviewed.contains(t.id)).toList(),
        );
      }),
      focusSessionPlanningSelectedTasksProvider.overrideWith((ref) {
        final ids = ref.watch(
          focusSessionPlanningProvider.select((s) => s.pendingSelectedTaskIds),
        );
        final all = ref.watch(_testTodosProvider);
        final indexById = {for (var i = 0; i < ids.length; i++) ids[i]: i};
        return _delayedStream(
          () => all.where((t) => ids.contains(t.id)).toList()
            ..sort((a, b) => indexById[a.id]!.compareTo(indexById[b.id]!)),
        );
      }),
      skippedNextForFocusSessionPlanningProvider.overrideWith((ref) {
        final state = ref.watch(focusSessionPlanningProvider);
        final skippedIds = state.reviewedTaskIds
            .where((id) => !state.pendingSelectedTaskIds.contains(id))
            .toSet();
        final all = ref.watch(_testTodosProvider);
        return _delayedStream(
          () => all.where((t) => skippedIds.contains(t.id)).toList(),
        );
      }),
    ],
    child: const MaterialApp(
      home: Scaffold(body: PlanSummaryStep()),
    ),
  );
}

Future<void> _pumpStep(
  WidgetTester tester,
  GtdDatabase db,
  List<Todo> todos, {
  // The app's clock, for the test that moves a date to tomorrow.
  DateTime Function()? clock,
}) async {
  await tester.pumpWidget(_harness(db, todos, clock: clock));
  await tester.pumpAndSettle();
}

Finder _cardWithTitle(String title) => find.ancestor(
      of: find.text(title),
      matching: find.byType(Card),
    );

FocusSessionPlanningState _planningState(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(PlanSummaryStep)))
        .read(focusSessionPlanningProvider);

FocusSessionPlanningNotifier _planningNotifier(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(PlanSummaryStep)))
        .read(focusSessionPlanningProvider.notifier);

/// The task list's scrollable. The search field's own `Scrollable` makes a
/// bare `byType(Scrollable)` ambiguous.
final _listScrollable = find.descendant(
  of: find.byType(ListView),
  matching: find.byType(Scrollable),
);

double _scrollOffset(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    )
    .position
    .pixels;

void main() {
  setUpAll(configureSqliteForTests);

  group('PlanSummaryStep — Outcome peek (#462)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets(
        'tapping a Pending card opens the peek sheet without selecting/skipping',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one', timeEstimate: 30, priority: 1),
        _todo(id: 't2', title: 'Task two'),
      ]);
      expect(find.byType(PriorityLabel), findsOneWidget);

      await tester.tap(find.text('Task one'));
      await tester.pumpAndSettle();

      expect(find.byType(OutcomePeekSheet), findsOneWidget);
      // No side effect on planning state.
      final state = _planningState(tester);
      expect(state.reviewedTaskIds, isEmpty);
      expect(state.pendingSelectedTaskIds, isEmpty);
    });

    testWidgets('tapping a Today\'s Plan card and a Skipped card opens the sheet',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Pending task'),
        _todo(id: 't2', title: 'Selected task'),
        _todo(id: 't3', title: 'Skipped task'),
      ]);

      _planningNotifier(tester).selectTask('t2');
      _planningNotifier(tester).skipTask('t3');
      await tester.pumpAndSettle();

      // Today's Plan card.
      await tester.tap(find.text('Selected task'));
      await tester.pumpAndSettle();
      expect(find.byType(OutcomePeekSheet), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(OutcomePeekSheet), findsNothing);

      // Skipped card.
      await tester.tap(find.text('Skipped task'));
      await tester.pumpAndSettle();
      expect(find.byType(OutcomePeekSheet), findsOneWidget);
    });

    testWidgets(
        'in multi-select mode, tap toggles a Pending card and does not peek; '
        'tap on a Today card is inert', (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Pending one'),
        _todo(id: 't2', title: 'Pending two'),
        _todo(id: 't3', title: 'Today task'),
      ]);

      _planningNotifier(tester).selectTask('t3');
      await tester.pumpAndSettle();

      // Enter multi-select via long-press on a pending card.
      await tester.longPress(_cardWithTitle('Pending one').first);
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);

      // Tap another pending card → toggles selection, no sheet.
      await tester.tap(_cardWithTitle('Pending two').first);
      await tester.pumpAndSettle();
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.byType(OutcomePeekSheet), findsNothing);

      // Tap the Today card → inert (no sheet, still 2 selected).
      await tester.tap(_cardWithTitle('Today task').first);
      await tester.pumpAndSettle();
      expect(find.byType(OutcomePeekSheet), findsNothing);
      expect(find.text('2 selected'), findsOneWidget);
    });

    testWidgets(
        'multi-select leaves Today/Skipped cards unchanged with working buttons '
        '(3b)', (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Pending task'),
        _todo(id: 't2', title: 'Today task'),
        _todo(id: 't3', title: 'Skipped task'),
      ]);

      _planningNotifier(tester).selectTask('t2');
      _planningNotifier(tester).skipTask('t3');
      await tester.pumpAndSettle();

      // Enter multi-select via the pending card.
      await tester.longPress(_cardWithTitle('Pending task').first);
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);

      // Only the single pending card grew a checkbox; Today/Skipped did not.
      // The footer's own Select all box sits on no card.
      expect(
        find.descendant(
          of: find.byType(OutcomeRow),
          matching: find.byType(Checkbox),
        ),
        findsOneWidget,
      );

      // Today card keeps its Undo + Skip buttons; Skipped keeps Select + Un-skip.
      final todayCard = _cardWithTitle('Today task');
      expect(
        find.descendant(
            of: todayCard, matching: find.byTooltip('Remove from today')),
        findsOneWidget,
      );
      expect(
        find.descendant(
            of: todayCard, matching: find.byTooltip('Skip for today')),
        findsOneWidget,
      );

      final skippedCard = _cardWithTitle('Skipped task');
      expect(
        find.descendant(
            of: skippedCard, matching: find.byTooltip('Select for today')),
        findsOneWidget,
      );

      // The Today card's Skip button still fires while multi-select is active.
      await tester.tap(
        find.descendant(
            of: todayCard, matching: find.byTooltip('Skip for today')),
      );
      await tester.pumpAndSettle();
      expect(_planningState(tester).reviewedTaskIds, contains('t2'));
      expect(find.byType(OutcomePeekSheet), findsNothing);
    });

    testWidgets('long-press still enters multi-select mode', (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
        _todo(id: 't2', title: 'Task two'),
      ]);

      await tester.longPress(_cardWithTitle('Task one').first);
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      expect(find.byType(OutcomePeekSheet), findsNothing);
    });

    testWidgets(
        'dismissing the peek restores scroll position and selection state',
        (tester) async {
      await _pumpStep(tester, db, _manyTodos(20));

      const target = 'Task 12';
      await tester.scrollUntilVisible(find.text(target), 120,
          scrollable: _listScrollable);
      await tester.pumpAndSettle();

      final before = _scrollOffset(tester);
      expect(before, greaterThan(0),
          reason: 'test must genuinely scroll away from the top');

      await tester.tap(find.text(target));
      await tester.pumpAndSettle();
      expect(find.byType(OutcomePeekSheet), findsOneWidget);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(OutcomePeekSheet), findsNothing);

      // Scroll offset preserved; nothing selected/skipped by the peek.
      final after = _scrollOffset(tester);
      expect(after, closeTo(before, 1));
      final state = _planningState(tester);
      expect(state.reviewedTaskIds, isEmpty);
      expect(state.pendingSelectedTaskIds, isEmpty);
    });

    testWidgets('editing in the peek leaves selection and scroll untouched',
        (tester) async {
      // The edit writes through the real database, so the row must exist; the
      // list itself is the stubbed one.
      await tester.runAsync(() => db.into(db.todos).insert(TodosCompanion(
            id: const Value('t12'),
            title: const Value('Task 12'),
            createdAt: Value(DateTime.now()),
            userId: const Value('local'),
          )));
      await _pumpStep(tester, db, _manyTodos(20));

      await tester.scrollUntilVisible(find.text('Task 12'), 120,
          scrollable: _listScrollable);
      await tester.pumpAndSettle();
      final before = _scrollOffset(tester);
      expect(before, greaterThan(0),
          reason: 'test must genuinely scroll away from the top');

      await tester.tap(find.text('Task 12'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('outcome_peek_time')));
      await tester.pumpAndSettle();
      // The estimate sheet is a stepper, not a list of options (issue #923):
      // it opens on the 30 minutes the Outcome carries, and two steps down
      // the ladder is 10 minutes.
      await tester.tap(find.byKey(const Key('estimate_sheet_less')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('estimate_sheet_less')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const Key('estimate_sheet_value'))).data,
        '10m',
      );
      await tester.tap(find.byKey(const Key('estimate_sheet_save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => pumpEventQueue());
      expect(find.byType(OutcomePeekSheet), findsNothing);

      final row = await tester.runAsync(() => (db.select(db.todos)
            ..where((t) => t.id.equals('t12')))
          .getSingle());
      expect(row!.timeEstimate, 10, reason: 'the edit must actually be saved');

      expect(_scrollOffset(tester), closeTo(before, 1));
      final state = _planningState(tester);
      expect(state.reviewedTaskIds, isEmpty);
      expect(state.pendingSelectedTaskIds, isEmpty);
    });

    testWidgets(
        'a Follow-up moved in the peek takes the carried-over default out of '
        "Today's Plan", (tester) async {
      // The step's clock, which today's and tomorrow's Follow-up count from.
      final now = DateTime(2026, 11, 23, 12);
      // The wait the pre-selection carries over: it waits on a Person whose
      // Follow-up is due today, so it rides along into the draft.
      await tester.runAsync(() async {
        await db.into(db.todos).insert(TodosCompanion(
          id: const Value('t1'),
          title: const Value('Task one'),
          intent: const Value('next'),
          createdAt: Value(now),
          userId: const Value('local'),
        ));
        await db.tagDao.upsertTag(const TagsCompanion(
          id: Value('alice'),
          name: Value('Alice'),
          type: Value('person'),
          userId: Value('local'),
        ));
        await db.tagDao.assignTag('t1', 'alice', 'local');
        await seedCurrentAction(
          db,
          outcomeId: 't1',
          text: 'Chase Alice',
          userId: 'local',
        );
        final action = (await db.actionDao.getCurrentAction('t1'))!;
        await db.actionDao
            .setTimeContext(action.id, TimeContext.create(fromDate: now)!);
        final sid = await db.focusSessionDao.openSession(
          userId: 'local',
          taskIds: ['t1'],
          now: now,
        );
        await db.focusSessionDao.reviewAndCloseSession(
          sessionId: sid,
          dispositions: {'t1': 'rollover'},
          now: now,
        );
      });

      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one', timeEstimate: 30),
      ], clock: () => now);

      // The pre-selection adds the carried-over wait to the draft.
      await tester
          .runAsync(() => _planningNotifier(tester).ensureRolloverPreload());
      await tester.pumpAndSettle();
      expect(_planningState(tester).pendingSelectedTaskIds, contains('t1'),
          reason: 'the carried-over wait arrives pre-selected.');

      // The user opens it from Today's Plan and moves its Follow-up to
      // tomorrow: the wait leaves Next.
      await tester.runAsync(() async {
        final action = (await db.actionDao.getCurrentAction('t1'))!;
        await db.actionDao.setTimeContext(
          action.id,
          TimeContext.create(
            fromDate: DateTime(now.year, now.month, now.day + 1),
          )!,
        );
      });

      await tester.tap(find.text('Task one'));
      await tester.pumpAndSettle();
      expect(find.byType(OutcomePeekSheet), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => pumpEventQueue());

      expect(
        _planningState(tester).pendingSelectedTaskIds,
        isNot(contains('t1')),
        reason:
            "the wait left Next, so the pre-selection's default is withdrawn "
            'when the peek closes.',
      );
    });

    testWidgets(
        'card-level tap does not shadow the Select/Skip icon buttons',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
      ]);

      // Tap the Select button → selects, and does NOT open the peek.
      await tester.tap(
        find.descendant(
          of: _cardWithTitle('Task one'),
          matching: find.byTooltip('Select for today'),
        ),
      );
      await tester.pumpAndSettle();

      expect(_planningState(tester).pendingSelectedTaskIds, contains('t1'));
      expect(find.byType(OutcomePeekSheet), findsNothing);
    });
  });
}
