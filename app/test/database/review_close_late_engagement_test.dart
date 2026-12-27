/// Close Day gives every non-completed Outcome on the Review surface a
/// Disposition, including one that joined the surface after the review was
/// taken: a stint that arrived through sync while the ritual was open (#1406).
///
/// The Plan half of the same gap (#1417): a Plan member another device added
/// while the ritual was open leaves the session with a Disposition too.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/ids.dart' show focusSessionTaskIdFor;

import '../test_helpers.dart';

const _userId = 'late-engagement-user';
final _t0 = DateTime.utc(2026, 7, 1, 9);
final _close = DateTime.utc(2026, 7, 1, 17);

const _plan = 'plan';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late RecordingDomainOpCapture capture;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() => db.close());

  Future<String> seedOutcome(String id, {String? title}) async {
    await db.todoDao.insertOutcome(
      id: id,
      title: title ?? 'Outcome $id',
      userId: _userId,
      now: _t0,
    );
    await db.actionDao.setCurrentAction(id, 'the next move for $id', now: _t0);
    return (await db.actionDao.getCurrentAction(id))!.id;
  }

  Future<String> openSession() => db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: const [_plan],
        now: _t0,
      );

  /// A stint on [outcomeId] that arrived through sync after the review was
  /// taken: written straight to the table, outside the close.
  Future<void> syncedStint(
      String outcomeId, String actionId, String sessionId) {
    return db.into(db.timeLogs).insert(TimeLogsCompanion(
          id: Value('synced-$outcomeId'),
          userId: const Value(_userId),
          taskId: Value(outcomeId),
          actionId: Value(actionId),
          startedAt: Value(_t0.toIso8601String()),
          endedAt:
              Value(_t0.add(const Duration(minutes: 10)).toIso8601String()),
          focusSessionId: Value(sessionId),
        ));
  }

  Future<List<FocusSessionDisposition>> dispositions() =>
      db.select(db.focusSessionDispositions).get();

  Future<void> markDone(String id) => db.customUpdate(
        'UPDATE todos SET done_at = ? WHERE id = ?',
        variables: [Variable(_t0.toIso8601String()), Variable(id)],
        updates: {db.todos},
      );

  test('a synced stint leaves the session with a leave Disposition, in the '
      'close, and the Outcome does not join the Plan', () async {
    await seedOutcome(_plan);
    final actionId = await seedOutcome('X');
    final sessionId = await openSession();
    await syncedStint('X', actionId, sessionId);

    await db.focusSessionDao.reviewAndCloseSession(
      sessionId: sessionId,
      dispositions: const {_plan: 'rollover'},
      now: _close,
    );

    final rows = await dispositions();
    expect(rows, hasLength(1));
    expect(rows.single.taskId, 'X');
    expect(rows.single.disposition, 'leave');
    expect(rows.single.focusSessionId, sessionId);

    final planRows = await db.select(db.focusSessionTasks).get();
    expect(planRows.map((r) => r.taskId), [_plan]);

    final ops = capture.forCollection(focusSessionDispositionsCollection);
    expect(ops, hasLength(1));
    expect(ops.single.fields['disposition'], 'leave');

    final session = await (db.select(db.focusSessions)
          ..where((s) => s.id.equals(sessionId)))
        .getSingle();
    expect(session.endedAt, isNotNull);
  });

  test('the Disposition the review gave stands', () async {
    await seedOutcome(_plan);
    final actionId = await seedOutcome('X');
    final sessionId = await openSession();
    await syncedStint('X', actionId, sessionId);

    await db.focusSessionDao.reviewAndCloseSession(
      sessionId: sessionId,
      dispositions: const {_plan: 'rollover', 'X': 'rollover'},
      now: _close,
    );

    final rows = await dispositions();
    expect(rows.single.taskId, 'X');
    expect(rows.single.disposition, 'rollover');
  });

  test('a completed Outcome gets no Disposition', () async {
    await seedOutcome(_plan);
    final actionId = await seedOutcome('X');
    await markDone('X');
    final sessionId = await openSession();
    await syncedStint('X', actionId, sessionId);

    await db.focusSessionDao.reviewAndCloseSession(
      sessionId: sessionId,
      dispositions: const {_plan: 'rollover'},
      now: _close,
    );

    expect(await dispositions(), isEmpty);
  });

  test('a close that rolls back writes no Disposition', () async {
    await seedOutcome(_plan);
    final actionId = await seedOutcome('X');
    final sessionId = await openSession();
    await syncedStint('X', actionId, sessionId);
    final opsBefore = capture.recorded.length;

    // The close succeeds and writes X's fallback `leave`; the outer scope then
    // fails, so the whole unit of work (including that write) rolls back.
    final forcedRollback = StateError('force rollback');
    await expectLater(
      db.capturing(() async {
        await db.focusSessionDao.reviewAndCloseSession(
          sessionId: sessionId,
          dispositions: const {_plan: 'rollover'},
          now: _close,
        );
        final inside = await dispositions();
        expect(inside, hasLength(1));
        expect(inside.single.taskId, 'X');
        expect(inside.single.disposition, 'leave');
        throw forcedRollback;
      }),
      throwsA(same(forcedRollback)),
    );

    expect(await dispositions(), isEmpty);
    expect(capture.recorded.length, opsBefore);
    final session = await (db.select(db.focusSessions)
          ..where((s) => s.id.equals(sessionId)))
        .getSingle();
    expect(session.endedAt, isNull);
  });

  test('a trashed Outcome with a synced stint gets a leave Disposition',
      () async {
    await seedOutcome(_plan);
    final actionId = await seedOutcome('X');
    await db.customUpdate(
      'UPDATE todos SET intent = ? WHERE id = ?',
      variables: [Variable('trash'), Variable('X')],
      updates: {db.todos},
    );
    final sessionId = await openSession();
    await syncedStint('X', actionId, sessionId);

    await db.focusSessionDao.reviewAndCloseSession(
      sessionId: sessionId,
      dispositions: const {_plan: 'rollover'},
      now: _close,
    );

    final rows = await dispositions();
    expect(rows.single.taskId, 'X');
    expect(rows.single.disposition, 'leave');
  });

  group('a Plan member that arrived through sync', () {
    /// A Plan row that arrived through sync after the review was taken:
    /// written straight to the table, outside the close, and carrying no
    /// captured op of its own.
    Future<void> syncedPlanRow(
      String outcomeId,
      String sessionId, {
      String? disposition,
    }) {
      return db.into(db.focusSessionTasks).insert(FocusSessionTasksCompanion(
            id: Value(focusSessionTaskIdFor(sessionId, outcomeId)),
            focusSessionId: Value(sessionId),
            taskId: Value(outcomeId),
            position: const Value(1),
            userId: const Value(_userId),
            addedDuringExecutionAt: Value(_t0),
            disposition: Value(disposition),
          ));
    }

    Future<String?> planDisposition(String sessionId, String taskId) async {
      final row = await (db.select(db.focusSessionTasks)
            ..where((fst) =>
                fst.focusSessionId.equals(sessionId) &
                fst.taskId.equals(taskId)))
          .getSingleOrNull();
      return row?.disposition;
    }

    /// The ops captured for one Plan row, by its derived entity id.
    List<CapturedOp> planOps(String sessionId, String taskId) => [
          for (final op in capture.forCollection(focusSessionTasksCollection))
            if (op.entityId == focusSessionTaskIdFor(sessionId, taskId)) op,
        ];

    test('leaves the session with a leave Disposition, written in the close',
        () async {
      await seedOutcome(_plan);
      await seedOutcome('Y');
      final sessionId = await openSession();
      await syncedPlanRow('Y', sessionId);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'rollover'},
        now: _close,
      );

      expect(await planDisposition(sessionId, 'Y'), 'leave');
      expect(await planDisposition(sessionId, _plan), 'rollover');
      expect(await dispositions(), isEmpty);

      final ops = planOps(sessionId, 'Y');
      expect(ops, hasLength(1));
      expect(ops.single.fields['disposition'], 'leave');

      final session = await (db.select(db.focusSessions)
            ..where((s) => s.id.equals(sessionId)))
          .getSingle();
      expect(session.endedAt, isNotNull);
    });

    test('the Disposition the review gave stands', () async {
      await seedOutcome(_plan);
      await seedOutcome('Y');
      final sessionId = await openSession();
      await syncedPlanRow('Y', sessionId);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'rollover', 'Y': 'rollover'},
        now: _close,
      );

      expect(await planDisposition(sessionId, 'Y'), 'rollover');

      final ops = planOps(sessionId, 'Y');
      expect(ops, hasLength(1));
      expect(ops.single.fields['disposition'], 'rollover');
    });

    test('a Disposition already on the row stands', () async {
      await seedOutcome(_plan);
      await seedOutcome('Y');
      final sessionId = await openSession();
      await syncedPlanRow('Y', sessionId, disposition: 'rollover');

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'rollover'},
        now: _close,
      );

      expect(await planDisposition(sessionId, 'Y'), 'rollover');
      expect(planOps(sessionId, 'Y'), isEmpty);
    });

    test('a completed Outcome gets no Disposition', () async {
      await seedOutcome(_plan);
      await seedOutcome('Y');
      await markDone('Y');
      final sessionId = await openSession();
      await syncedPlanRow('Y', sessionId);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'rollover'},
        now: _close,
      );

      expect(await planDisposition(sessionId, 'Y'), isNull);
      expect(planOps(sessionId, 'Y'), isEmpty);
    });

    test('a close that rolls back writes no Disposition', () async {
      await seedOutcome(_plan);
      await seedOutcome('Y');
      final sessionId = await openSession();
      await syncedPlanRow('Y', sessionId);
      final opsBefore = capture.recorded.length;

      // The close succeeds and writes Y's fallback `leave`; the outer scope
      // then fails, so the whole unit of work (including that write) rolls
      // back. The assertion inside the scope is what makes this a rollback
      // test: without it the close could refuse before the sweep ran, and Y
      // would be empty afterwards whatever the sweep does.
      final forcedRollback = StateError('force rollback');
      await expectLater(
        db.capturing(() async {
          await db.focusSessionDao.reviewAndCloseSession(
            sessionId: sessionId,
            dispositions: const {_plan: 'rollover'},
            now: _close,
          );
          expect(await planDisposition(sessionId, 'Y'), 'leave');
          throw forcedRollback;
        }),
        throwsA(same(forcedRollback)),
      );

      expect(await planDisposition(sessionId, 'Y'), isNull);
      expect(capture.recorded.length, opsBefore);
      final session = await (db.select(db.focusSessions)
            ..where((s) => s.id.equals(sessionId)))
          .getSingle();
      expect(session.endedAt, isNull);
    });

    test('a trashed Outcome gets a leave Disposition', () async {
      await seedOutcome(_plan);
      await seedOutcome('Y');
      await db.customUpdate(
        'UPDATE todos SET intent = ? WHERE id = ?',
        variables: [Variable('trash'), Variable('Y')],
        updates: {db.todos},
      );
      final sessionId = await openSession();
      await syncedPlanRow('Y', sessionId);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'rollover'},
        now: _close,
      );

      expect(await planDisposition(sessionId, 'Y'), 'leave');
    });
  });
}
