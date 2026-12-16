import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_actions_provider.dart';

import '../test_helpers.dart';

// currentUserIdProvider defaults to 'local' — no override needed.
const _userId = 'local';

Future<String> _insertOutcome(GtdDatabase db, String title) async {
  await db.into(db.todos).insert(TodosCompanion(
    title: Value(title),
    userId: Value(_userId),
    createdAt: Value(DateTime.now()),
  ));
  final rows = await db.select(db.todos).get();
  return rows.last.id;
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late DateTime now;

  setUp(() {
    now = DateTime.utc(2026, 12, 17, 9, 30);
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  FocusSessionActions actions() =>
      container.read(focusSessionActionsProvider);

  test('addOutcomesToPlan adds the Outcomes and answers how many joined',
      () async {
    final sessionId =
        await db.focusSessionDao.openSession(userId: _userId, taskIds: []);
    final first = await _insertOutcome(db, 'First');
    final second = await _insertOutcome(db, 'Second');

    final added = await actions().addOutcomesToPlan(sessionId, [first, second]);

    expect(added, 2);
    final plan = await db.focusSessionDao.getActiveSessionTasks();
    expect(plan.map((t) => t.id), containsAll(<String>[first, second]));
  });

  test('setPinnedStart sets and clears the pinned start', () async {
    final outcomeId = await _insertOutcome(db, 'Pinned');
    final sessionId = await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [outcomeId],
    );

    await actions().setPinnedStart(sessionId, outcomeId, now);
    var row = await (db.select(db.focusSessionTasks)
          ..where((t) => t.taskId.equals(outcomeId)))
        .getSingle();
    expect(row.pinnedStartAt, isNotNull);
    expect(row.pinnedStartAt!.toUtc(), now);

    await actions().setPinnedStart(sessionId, outcomeId, null);
    row = await (db.select(db.focusSessionTasks)
          ..where((t) => t.taskId.equals(outcomeId)))
        .getSingle();
    expect(row.pinnedStartAt, isNull);
  });

  test('acceptBatch writes a batch with the given starts', () async {
    final first = await _insertOutcome(db, 'First');
    final second = await _insertOutcome(db, 'Second');
    final sessionId = await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [first, second],
    );

    await actions().acceptBatch(
      sessionId,
      {first: now, second: now.add(const Duration(minutes: 5))},
    );

    final rows = await db.select(db.focusSessionTasks).get();
    expect(rows.map((r) => r.batchId).toSet(), hasLength(1));
    expect(rows.first.batchId, isNotNull);
    final firstRow = rows.firstWhere((r) => r.taskId == first);
    final secondRow = rows.firstWhere((r) => r.taskId == second);
    expect(firstRow.pinnedStartAt!.toUtc(), now);
    expect(
        secondRow.pinnedStartAt!.toUtc(), now.add(const Duration(minutes: 5)));
  });

  test('declineBatch records the decline at the clock time', () async {
    final outcomeId = await _insertOutcome(db, 'Declined');
    final sessionId = await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [outcomeId],
    );

    await actions().declineBatch(sessionId, [outcomeId]);

    final row = await (db.select(db.focusSessionTasks)
          ..where((t) => t.taskId.equals(outcomeId)))
        .getSingle();
    expect(row.batchSuggestionDeclinedAt, isNotNull);
    expect(row.batchSuggestionDeclinedAt!.toUtc(), now);
  });
}
