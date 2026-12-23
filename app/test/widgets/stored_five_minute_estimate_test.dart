/// A stored five-minute estimate (issue #1383).
///
/// Two minutes replaced five as the smallest pick, but an estimate already in
/// the database is still that estimate: it shows as "5m", and opening a picker
/// does not change it. No picker offers a 5m *preset* any more, so the
/// clarify pickers draw a chip for the stored value itself and light it
/// (#1504), while Task detail and Peek read the stored value as "5m" on the
/// stepper. Nothing is written until the user taps a chip.
///
/// The reads run against a real in-memory drift database — no mocks.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/outcome_peek_sheet.dart';
import 'package:jeeves/widgets/outcome_plan_section.dart';

import '../test_helpers.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

const _userId = 'test-user';

/// The account the writes land under.
class _FixedUserId extends CurrentUserIdNotifier {
  _FixedUserId(this.userId);

  final String userId;

  @override
  String build() => userId;
}

Todo _todo({
  required String id,
  String title = 'Ship the release',
  int? timeEstimate,
}) {
  final now = DateTime.now();
  return Todo(
    id: id,
    title: title,
    intent: 'next',
    createdAt: now,
    updatedAt: now,
    userId: _userId,
    timeEstimate: timeEstimate,
  );
}

Future<void> _insertTodo(GtdDatabase db, Todo todo) async {
  await db.into(db.todos).insert(
        TodosCompanion(
          id: Value(todo.id),
          title: Value(todo.title),
          userId: Value(todo.userId),
          intent: Value(todo.intent),
          createdAt: Value(todo.createdAt),
          updatedAt: Value(todo.updatedAt),
          timeEstimate: Value(todo.timeEstimate),
        ),
      );
}

Future<Action?> _readAction(GtdDatabase db, String actionId) async {
  final rows = await db.select(db.actions).get();
  for (final row in rows) {
    if (row.id == actionId) return row;
  }
  return null;
}

Future<int?> _todoEstimate(GtdDatabase db, String todoId) async {
  final rows = await db.select(db.todos).get();
  for (final row in rows) {
    if (row.id == todoId) return row.timeEstimate;
  }
  return null;
}

void main() {
  setUpAll(configureSqliteForTests);

  group('a stored five-minute estimate (#1383)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('the planned-action sheet lights a chip for a stored five',
        (tester) async {
      await _insertTodo(db, _todo(id: 't1', timeEstimate: 5));
      await seedPlannedAction(
        db,
        outcomeId: 't1',
        text: 'Call the broker',
        userId: _userId,
        id: 'a1',
        position: 0,
        timeEstimate: 5,
      );
      final planned = await _readAction(db, 'a1');

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            currentUserIdProvider.overrideWith(() => _FixedUserId(_userId)),
            currentActionProvider('t1').overrideWith((_) => Stream.value(null)),
            plannedActionsProvider('t1')
                .overrideWith((_) => Stream.value([planned!])),
          ],
          child: const MaterialApp(
            home: Scaffold(body: OutcomePlanSection(outcomeId: 't1')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Call the broker'), findsOneWidget);

      await tester.tap(find.text('Call the broker'));
      await tester.pumpAndSettle();

      // The picker offers 2m to 8h plus the stored 5m, and the stored one is
      // the chosen chip (#1504).
      final chips = tester
          .widgetList<ClarifyEstimateChip>(
            find.descendant(
              of: find.byKey(const Key('plan_action_estimate')),
              matching: find.byType(ClarifyEstimateChip),
            ),
          )
          .toList();
      expect(chips, hasLength(8));
      expect(
        chips.where((chip) => chip.selected).map((chip) => chip.label),
        ['5m'],
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('plan_action_estimate')),
          matching: find.text('5m'),
        ),
        findsOneWidget,
      );

      // Dismissing the sheet writes nothing.
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      expect((await _readAction(db, 'a1'))?.timeEstimate, 5);
      expect(await _todoEstimate(db, 't1'), 5);
    });

    testWidgets('the Outcome peek shows a stored five as "5m"', (tester) async {
      final todo = _todo(id: 't1', timeEstimate: 5);
      await _insertTodo(db, todo);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            taskDetailTodoProvider('t1').overrideWith((_) => Stream.value(todo)),
            taskTagsProvider('t1').overrideWith((_) => Stream.value([])),
            currentActionProvider('t1').overrideWith((_) => Stream.value(null)),
            plannedActionsProvider('t1')
                .overrideWith((_) => Stream.value(const <Action>[])),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => OutcomePeekSheet.show(context, todo),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const Key('outcome_peek_time')),
          matching: find.text('5m'),
        ),
        findsOneWidget,
      );
    });
  });
}
