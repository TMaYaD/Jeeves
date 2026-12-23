/// Widget tests for the [PlanSummaryStep] multi-select flow (#247).
///
/// The three list streams ([nextForFocusSessionPlanningProvider],
/// [focusSessionPlanningSelectedTasksProvider], and
/// [skippedNextForFocusSessionPlanningProvider]) are overridden with
/// single-value streams over an in-memory todo source so the test does not
/// subscribe to drift's `StreamQueryStore` — that store leaves a pending
/// `markAsClosed` timer behind on widget-tree teardown, tripping
/// `!timersPending`. The overrides preserve the production filter logic so
/// task movement between sections (Up Next ↔ Today's Plan ↔ Skipped)
/// still flows through the real focusSessionPlanning state.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:jeeves/widgets/meta_chip.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/place_gate_provider.dart';
import 'package:jeeves/providers/habit_progress_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/time_gate_provider.dart';
import 'package:jeeves/widgets/outcome_peek_sheet.dart';
import 'package:jeeves/screens/planning/steps/plan_summary_step.dart';

import '../../../test_helpers.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// In-memory source of truth for the test's todo population. The harness
/// overrides this with the per-test list; consumers read it via
/// `ref.watch` so the stream-provider overrides re-emit when the planning
/// state changes (mutating reviewed/selected ids).
final _testTodosProvider = Provider<List<Todo>>((_) => const []);

/// The rows the harness shows in Up Next. `null` shows every row; a set
/// shows only those ids — what a filter does to the list, without the
/// filter's machinery.
final _visibleIdsProvider =
    NotifierProvider<_VisibleIds, Set<String>?>(_VisibleIds.new);

class _VisibleIds extends Notifier<Set<String>?> {
  @override
  Set<String>? build() => null;

  void showOnly(Set<String>? ids) => state = ids;
}

/// Narrows the harness's Up Next list, as a filter would.
void _showOnly(WidgetTester tester, Set<String>? ids) {
  ProviderScope.containerOf(tester.element(find.byType(PlanSummaryStep)))
      .read(_visibleIdsProvider.notifier)
      .showOnly(ids);
}

Todo _todo({
  required String id,
  required String title,
  int? timeEstimate,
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
  );
}

Widget _harness(GtdDatabase db, List<Todo> todos) {
  return ProviderScope(
    overrides: [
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
      // pumpAndSettle (TESTING.md), so each row's peek streams are stubbed.
      for (final t in todos) ...[
        taskDetailTodoProvider(t.id).overrideWith((_) => Stream.value(t)),
        taskTagsProvider(t.id).overrideWith((_) => Stream.value([])),
        currentActionProvider(t.id).overrideWith((_) => Stream.value(null)),
        plannedActionsProvider(t.id).overrideWith((_) => Stream.value([])),
      ],
      _testTodosProvider.overrideWith((_) => todos),
      // Up Next: next-action todos minus anything already reviewed, minus
      // whatever the harness's filter has hidden.
      nextForFocusSessionPlanningProvider.overrideWith((ref) {
        final state = ref.watch(focusSessionPlanningProvider);
        final reviewed = {
          ...state.reviewedTaskIds,
          ...state.pendingSelectedTaskIds,
        };
        final visible = ref.watch(_visibleIdsProvider);
        final all = ref.watch(_testTodosProvider);
        return Stream.value(
          all
              .where((t) => !reviewed.contains(t.id))
              .where((t) => visible == null || visible.contains(t.id))
              .toList(),
        );
      }),
      // Today's Plan: pending selected, ordered by selection.
      focusSessionPlanningSelectedTasksProvider.overrideWith((ref) {
        final ids = ref.watch(
          focusSessionPlanningProvider
              .select((s) => s.pendingSelectedTaskIds),
        );
        final all = ref.watch(_testTodosProvider);
        final indexById = {for (var i = 0; i < ids.length; i++) ids[i]: i};
        final ordered = all.where((t) => ids.contains(t.id)).toList()
          ..sort((a, b) => indexById[a.id]!.compareTo(indexById[b.id]!));
        return Stream.value(ordered);
      }),
      // Skipped: reviewed but not selected.
      skippedNextForFocusSessionPlanningProvider
          .overrideWith((ref) {
        final state = ref.watch(focusSessionPlanningProvider);
        final skippedIds = state.reviewedTaskIds
            .where((id) => !state.pendingSelectedTaskIds.contains(id))
            .toSet();
        final all = ref.watch(_testTodosProvider);
        return Stream.value(
          all.where((t) => skippedIds.contains(t.id)).toList(),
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
  List<Todo> todos,
) async {
  await tester.pumpWidget(_harness(db, todos));
  await tester.pumpAndSettle();
}

Finder _cardWithTitle(String title) {
  return find.ancestor(
    of: find.text(title),
    matching: find.byType(Card),
  );
}

Future<void> _longPressCard(WidgetTester tester, String title) async {
  await tester.longPress(_cardWithTitle(title).first);
  await tester.pumpAndSettle();
}

/// A long press on a Today's Plan or Skipped card has no long-press handler,
/// so its release is a plain tap and opens the peek. The sheet is tall, so
/// close it before the next press.
Future<void> _closePeekIfOpen(WidgetTester tester) async {
  if (find.byType(OutcomePeekSheet).evaluate().isEmpty) return;
  await tester.tap(find.byTooltip('Close'));
  await tester.pumpAndSettle();
}

Future<void> _tapCard(WidgetTester tester, String title) async {
  await tester.tap(_cardWithTitle(title).first);
  await tester.pumpAndSettle();
}

/// The Select all / Deselect all box in the selection footer.
Finder _selectAllBox() => find.descendant(
      of: find.byKey(const Key('plan_summary_select_all')),
      matching: find.byType(Checkbox),
    );

/// Taps the footer's Select all / Deselect all box.
Future<void> _tapSelectAll(WidgetTester tester) async {
  await tester.tap(_selectAllBox());
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  group('PlanSummaryStep — multi-select (#247)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('long-press on a pending card enters selection mode',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one', timeEstimate: 30),
        _todo(id: 't2', title: 'Task two', timeEstimate: 45),
        _todo(id: 't3', title: 'Task three'),
      ]);

      expect(find.byType(OutcomeRow), findsNWidgets(3));
      // No bar before long-press.
      expect(find.text('Add to Today'), findsNothing);

      await _longPressCard(tester, 'Task one');

      expect(find.text('1 selected'), findsOneWidget);
      expect(find.text('Add to Today'), findsOneWidget);
      // Preview overlay reflects the planned cost.
      expect(find.text('+30m planned'), findsOneWidget);
      // Trailing icon slot is hidden in selection mode.
      expect(find.byTooltip('Select for today'), findsNothing);
      expect(find.byTooltip('Skip for today'), findsNothing);
      // Leading checkbox visible on every pending card (the footer's own
      // Select all box sits on no card).
      expect(
        find.descendant(
          of: find.byType(OutcomeRow),
          matching: find.byType(Checkbox),
        ),
        findsNWidgets(3),
      );
      // The footer's box shows the dash: one row of three is ticked.
      expect(tester.widget<Checkbox>(_selectAllBox()).value, isNull);
      expect(find.text('Select all'), findsOneWidget);
    });

    testWidgets('tap toggles selection while in mode', (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one', timeEstimate: 30),
        _todo(id: 't2', title: 'Task two', timeEstimate: 45),
      ]);

      await _longPressCard(tester, 'Task one');

      await _tapCard(tester, 'Task two');
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('+1h 15m planned'), findsOneWidget);

      await _tapCard(tester, 'Task two');
      expect(find.text('1 selected'), findsOneWidget);
    });

    testWidgets('Select all selects every visible pending task',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
        _todo(id: 't2', title: 'Task two'),
        _todo(id: 't3', title: 'Task three'),
      ]);

      await _longPressCard(tester, 'Task one');

      // The dash offers to select the rest of the visible rows.
      expect(tester.widget<Checkbox>(_selectAllBox()).value, isNull);
      expect(find.text('Select all'), findsOneWidget);

      await _tapSelectAll(tester);

      expect(find.text('3 selected'), findsOneWidget);
      // Every visible row is ticked, so the box is a tick and the label
      // offers to untick them again.
      expect(tester.widget<Checkbox>(_selectAllBox()).value, isTrue);
      expect(find.text('Deselect all'), findsOneWidget);
      expect(find.text('Select all'), findsNothing);
    });

    testWidgets('Deselect all clears the selection and leaves the mode',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
        _todo(id: 't2', title: 'Task two'),
        _todo(id: 't3', title: 'Task three'),
      ]);

      await _longPressCard(tester, 'Task one');
      await _tapSelectAll(tester);
      expect(find.text('3 selected'), findsOneWidget);

      await _tapSelectAll(tester);

      // The bar goes with the selection: no count, no commit button.
      expect(find.textContaining('selected'), findsNothing);
      expect(find.text('Add to Today'), findsNothing);
      // The rows carry their own actions again.
      expect(find.byTooltip('Select for today'), findsWidgets);
      expect(find.byTooltip('Skip for today'), findsWidgets);
    });

    testWidgets('Select all selects only the rows the filters left visible',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
        _todo(id: 't2', title: 'Task two'),
        _todo(id: 't3', title: 'Task three'),
      ]);

      // A filter hides one row before the selection starts.
      _showOnly(tester, {'t1', 't2'});
      await tester.pumpAndSettle();
      expect(find.text('UP NEXT (2)'), findsOneWidget);

      await _longPressCard(tester, 'Task one');
      await _tapSelectAll(tester);

      // The hidden row is neither selected nor listed.
      expect(find.text('2 selected'), findsOneWidget);
      expect(tester.widget<Checkbox>(_selectAllBox()).value, isTrue);
      expect(find.text('Task three'), findsNothing);
    });

    testWidgets('Add to Today commits the rows Select all took',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one', timeEstimate: 30),
        _todo(id: 't2', title: 'Task two', timeEstimate: 45),
        _todo(id: 't3', title: 'Task three'),
      ]);

      await _longPressCard(tester, 'Task one');
      await _tapSelectAll(tester);

      await tester.tap(find.text('Add to Today'));
      await tester.pumpAndSettle();

      // All three moved to Today's Plan; Up Next is empty.
      expect(find.text('TODAY\'S PLAN (3)'), findsOneWidget);
      expect(find.textContaining('UP NEXT'), findsNothing);
    });

    testWidgets('the footer fits a narrow phone', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one', timeEstimate: 30),
        _todo(id: 't2', title: 'Task two', timeEstimate: 45),
        _todo(id: 't3', title: 'Task three'),
      ]);

      await _longPressCard(tester, 'Task one');
      await _tapSelectAll(tester);

      // The longer label is the one on show.
      expect(find.text('Deselect all'), findsOneWidget);
      // Nothing spills out of the bar.
      expect(tester.takeException(), isNull);
      // Measured, not inferred: the box and the commit button stay on screen.
      final box = tester.getRect(
        find.byKey(const Key('plan_summary_select_all')),
      );
      final commit = tester.getRect(
        find.widgetWithText(FilledButton, 'Add to Today'),
      );
      expect(box.right, lessThanOrEqualTo(360.0));
      expect(commit.right, lessThanOrEqualTo(360.0));
      expect(box.width, greaterThan(0.0));
      expect(commit.width, greaterThan(0.0));
    });

    testWidgets('a row the filters hide leaves the selection',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
        _todo(id: 't2', title: 'Task two'),
        _todo(id: 't3', title: 'Task three'),
      ]);

      await _longPressCard(tester, 'Task one');
      await _tapCard(tester, 'Task two');
      expect(find.text('2 selected'), findsOneWidget);

      // A filter now hides one of the selected rows.
      _showOnly(tester, {'t1', 't3'});
      await tester.pumpAndSettle();

      expect(find.text('1 selected'), findsOneWidget);
    });

    testWidgets('hiding every selected row ends the selection', (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
        _todo(id: 't2', title: 'Task two'),
      ]);

      await _longPressCard(tester, 'Task one');
      expect(find.text('1 selected'), findsOneWidget);

      _showOnly(tester, {'t2'});
      await tester.pumpAndSettle();

      // Nothing selected is left to act on, so the bar goes with it.
      expect(find.textContaining('selected'), findsNothing);
      expect(find.text('Add to Today'), findsNothing);
    });

    testWidgets(
        'Add to Today commits selected tasks, moves them to Today\'s Plan, '
        'and exits selection mode', (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one', timeEstimate: 30),
        _todo(id: 't2', title: 'Task two', timeEstimate: 45),
        _todo(id: 't3', title: 'Task three'),
      ]);

      // Before commit: pending section shows all three, no Today's Plan section.
      // Section labels are rendered upper-cased by [_SectionLabel].
      expect(find.text('UP NEXT (3)'), findsOneWidget);
      expect(find.textContaining('TODAY\'S PLAN'), findsNothing);

      await _longPressCard(tester, 'Task one');
      await _tapCard(tester, 'Task two');
      expect(find.text('2 selected'), findsOneWidget);

      await tester.tap(find.text('Add to Today'));
      await tester.pumpAndSettle();

      // Selection bar gone, mode exited.
      expect(find.text('Add to Today'), findsNothing);
      expect(find.textContaining('selected'), findsNothing);

      // Two tasks moved to Today's Plan, one still pending.
      expect(find.text('TODAY\'S PLAN (2)'), findsOneWidget);
      expect(find.text('UP NEXT (1)'), findsOneWidget);

      // Capacity summary reflects the new totals.
      expect(find.textContaining('2 tasks · 1h 15m planned'), findsOneWidget);

      // Trailing icon slot is back for the remaining pending card.
      expect(find.byTooltip('Select for today'), findsWidgets);
    });

    testWidgets('Clear button exits selection mode without committing',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
        _todo(id: 't2', title: 'Task two'),
      ]);

      await _longPressCard(tester, 'Task one');
      await _tapCard(tester, 'Task two');
      expect(find.text('2 selected'), findsOneWidget);

      await tester.tap(find.byTooltip('Clear selection'));
      await tester.pumpAndSettle();

      expect(find.text('Add to Today'), findsNothing);
      expect(find.textContaining('TODAY\'S PLAN'), findsNothing);
      expect(find.text('UP NEXT (2)'), findsOneWidget);
    });

    testWidgets('deselecting the last item auto-exits selection mode',
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Task one'),
        _todo(id: 't2', title: 'Task two'),
      ]);

      await _longPressCard(tester, 'Task one');
      expect(find.text('1 selected'), findsOneWidget);

      // Tap the same card → deselect → mode exits.
      await _tapCard(tester, 'Task one');
      expect(find.text('Add to Today'), findsNothing);
      expect(find.byTooltip('Select for today'), findsWidgets);
    });

    testWidgets(
        "long-pressing a Today's Plan or Skipped card does not enter selection mode",
        (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Pending task'),
        _todo(id: 't2', title: 'Selected task'),
        _todo(id: 't3', title: 'Skipped task'),
      ]);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlanSummaryStep)),
      );
      container
          .read(focusSessionPlanningProvider.notifier)
          .selectTask('t2');
      container
          .read(focusSessionPlanningProvider.notifier)
          .skipTask('t3');
      await tester.pumpAndSettle();

      await _longPressCard(tester, 'Selected task');
      expect(find.text('Add to Today'), findsNothing);
      await _closePeekIfOpen(tester);

      await _longPressCard(tester, 'Skipped task');
      expect(find.text('Add to Today'), findsNothing);
      await _closePeekIfOpen(tester);

      await _longPressCard(tester, 'Pending task');
      expect(find.text('1 selected'), findsOneWidget);
    });

    testWidgets('empty pending list never shows the bar', (tester) async {
      await _pumpStep(tester, db, [
        _todo(id: 't1', title: 'Only task'),
      ]);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlanSummaryStep)),
      );
      container
          .read(focusSessionPlanningProvider.notifier)
          .skipTask('t1');
      await tester.pumpAndSettle();

      final metadata = tester.widget<OutcomeMetaLine>(find.byType(OutcomeMetaLine));
      expect(metadata.muted, isTrue,
          reason: 'Skipped rows pass the muted state to their metadata');
      expect(find.textContaining('UP NEXT'), findsNothing);
      expect(find.text('Add to Today'), findsNothing);
    });
  });
}
