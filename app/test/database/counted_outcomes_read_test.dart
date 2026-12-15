/// The estimate ledger's read: the counted Outcomes, and the two derivations
/// behind their figures (issue #51).
///
/// The rules under test: a counted Outcome is Done, not trashed, estimated and
/// timed; the estimate is the current Action's when there is one; the logged
/// time is the summed stints; and the whole history is read, not a window.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

final _ts = DateTime.utc(2026, 12, 1, 9);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = GtdDatabase(NativeDatabase.memory());
  });
  tearDown(() async => db.close());

  /// An Outcome, Done or not, with an estimate of its own.
  Future<void> seedOutcome(
    String id, {
    int? estimateMinutes,
    String? doneAt,
    String intent = 'next',
  }) async {
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value('outcome $id'),
          userId: const Value(_userId),
          timeEstimate: Value(estimateMinutes),
          doneAt: Value(doneAt),
          intent: Value(intent),
          createdAt: Value(_ts),
          updatedAt: Value(_ts),
        ));
  }

  /// A closed stint of [minutes] against [taskId].
  Future<void> seedStint(
    String taskId, {
    required int minutes,
    String? id,
  }) async {
    final started = DateTime.utc(2026, 12, 2, 9);
    await db.into(db.timeLogs).insert(TimeLogsCompanion(
          id: Value(id ?? 'log-$taskId-$minutes'),
          userId: const Value(_userId),
          taskId: Value(taskId),
          startedAt: Value(started.toIso8601String()),
          endedAt: Value(
            started.add(Duration(minutes: minutes)).toIso8601String(),
          ),
        ));
  }

  test('a Done Outcome with an estimate and a stint counts', () async {
    await seedOutcome('a', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');
    await seedStint('a', minutes: 45);

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted, hasLength(1));
    expect(counted.first.outcomeId, 'a');
    expect(counted.first.title, 'outcome a');
    expect(counted.first.estimateMinutes, 30);
    expect(counted.first.loggedMinutes, 45);
  });

  test('an Outcome that is not Done does not count', () async {
    await seedOutcome('a', estimateMinutes: 30);
    await seedStint('a', minutes: 45);

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted, isEmpty);
  });

  test('a trashed Outcome does not count', () async {
    await seedOutcome(
      'a',
      estimateMinutes: 30,
      doneAt: '2026-12-02T09:00:00.000Z',
      intent: 'trash',
    );
    await seedStint('a', minutes: 45);

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted, isEmpty);
  });

  test('an Outcome without an estimate does not count', () async {
    await seedOutcome('a', doneAt: '2026-12-02T09:00:00.000Z');
    await seedStint('a', minutes: 45);

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted, isEmpty);
  });

  test('an Outcome without a stint does not count', () async {
    await seedOutcome('a', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted, isEmpty);
  });

  test('the current Action\'s estimate wins over the Outcome\'s own', () async {
    await seedOutcome('a', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');
    await db.into(db.actions).insert(ActionsCompanion(
          id: const Value('action-a'),
          outcomeId: const Value('a'),
          userId: const Value(_userId),
          actionText: const Value('write it'),
          role: const Value('current'),
          timeEstimate: const Value(45),
          createdAt: Value(_ts),
        ));
    await seedStint('a', minutes: 45);

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted.first.estimateMinutes, 45);
  });

  test('the logged time is every stint against the Outcome', () async {
    await seedOutcome('a', estimateMinutes: 60, doneAt: '2026-12-02T09:00:00.000Z');
    await seedStint('a', minutes: 20, id: 'log-1');
    await seedStint('a', minutes: 25, id: 'log-2');

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted.first.loggedMinutes, 45);
  });

  test('the logged time agrees with the batched per-Outcome totals', () async {
    await seedOutcome('a', estimateMinutes: 60, doneAt: '2026-12-02T09:00:00.000Z');
    await seedOutcome('b', estimateMinutes: 30, doneAt: '2026-12-02T10:00:00.000Z');
    await seedStint('a', minutes: 20, id: 'log-a1');
    await seedStint('a', minutes: 25, id: 'log-a2');
    await seedStint('b', minutes: 15, id: 'log-b');

    final counted = await db.todoDao.watchCountedOutcomes().first;
    final totals = await db.timeLogDao.watchTotalMinutesByTask().first;

    // The ledger reads the minutes in one grouped pass; the batched totals
    // are the same arithmetic, read the other way round. The two must agree.
    for (final outcome in counted) {
      expect(outcome.loggedMinutes, totals[outcome.outcomeId]);
    }
  });

  test('a stint against another Outcome is not counted', () async {
    await seedOutcome('a', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');
    await seedOutcome('b', estimateMinutes: 30, doneAt: '2026-12-02T10:00:00.000Z');
    await seedStint('b', minutes: 45, id: 'log-b');

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted.map((o) => o.outcomeId), ['b']);
    expect(counted.first.loggedMinutes, 45);
  });

  test('each Outcome carries its own logged time', () async {
    await seedOutcome('a', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');
    await seedOutcome('b', estimateMinutes: 30, doneAt: '2026-12-02T10:00:00.000Z');
    await seedStint('a', minutes: 45, id: 'log-a');
    await seedStint('b', minutes: 15, id: 'log-b');

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted.map((o) => o.outcomeId), ['b', 'a']);
    expect(counted.map((o) => o.loggedMinutes), [15, 45]);
  });

  test('the completion time is read as UTC', () async {
    await seedOutcome('a', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');
    await seedStint('a', minutes: 45);

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted.first.doneAtUtc, DateTime.utc(2026, 12, 2, 9));
    expect(counted.first.doneAtUtc.isUtc, isTrue);
  });

  test('the whole history is read, not a window', () async {
    await seedOutcome('old', estimateMinutes: 30, doneAt: '2020-01-01T09:00:00.000Z');
    await seedStint('old', minutes: 45, id: 'log-old');
    await seedOutcome('new', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');
    await seedStint('new', minutes: 45, id: 'log-new');

    final counted = await db.todoDao.watchCountedOutcomes().first;

    expect(counted.map((o) => o.outcomeId), ['new', 'old']);
  });

  test('the one-shot read agrees with the live read', () async {
    await seedOutcome('a', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');
    await seedStint('a', minutes: 45);

    final watched = await db.todoDao.watchCountedOutcomes().first;
    final read = await db.todoDao.countedOutcomes();

    expect(
      read
          .map((o) => (
                o.outcomeId,
                o.title,
                o.estimateMinutes,
                o.loggedMinutes,
                o.doneAtUtc,
              ))
          .toList(),
      watched
          .map((o) => (
                o.outcomeId,
                o.title,
                o.estimateMinutes,
                o.loggedMinutes,
                o.doneAtUtc,
              ))
          .toList(),
    );
  });

  test('a logged stint re-emits the ledger', () async {
    await seedOutcome('a', estimateMinutes: 30, doneAt: '2026-12-02T09:00:00.000Z');

    final emissions = <int>[];
    final subscription =
        db.todoDao.watchCountedOutcomes().listen((rows) => emissions.add(rows.length));
    await pumpEventQueue();
    expect(emissions, [0]);

    await seedStint('a', minutes: 45);
    await pumpEventQueue();
    expect(emissions, [0, 1]);

    await subscription.cancel();
  });
}
