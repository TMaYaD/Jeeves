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

import 'package:jeeves/database/daos/focus_session_dao.dart'
    show focusSessionDispositionIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/time_choice.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/ids.dart'
    show focusSessionTaskIdFor;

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

  group('a Disposition held for an Outcome completed on another device', () {
    Future<Todo> outcome(String id) async => (await db.todoDao.getTodo(id))!;

    test('is not written to the Plan row', () async {
      await seedOutcome(_plan);
      final actionId = await seedOutcome('X');
      final sessionId = await openSession();
      await syncedStint('X', actionId, sessionId);
      await markDone(_plan);
      capture.clear();

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'rollover', 'X': 'rollover'},
        now: _close,
      );

      expect(await planDisposition(sessionId, _plan), isNull);
      expect(planOps(sessionId, _plan), isEmpty);
      expect((await dispositions()).single.taskId, 'X');
      expect((await dispositions()).single.disposition, 'rollover');
      final session = await (db.select(db.focusSessions)
            ..where((s) => s.id.equals(sessionId)))
          .getSingle();
      expect(session.endedAt, isNotNull);
    });

    test('leaves a Disposition already on the row as it is', () async {
      await seedOutcome(_plan);
      final sessionId = await openSession();
      await (db.update(db.focusSessionTasks)
            ..where((fst) => fst.taskId.equals(_plan)))
          .write(const FocusSessionTasksCompanion(
        disposition: Value('leave'),
      ));
      await markDone(_plan);
      capture.clear();

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'rollover'},
        now: _close,
      );

      expect(await planDisposition(sessionId, _plan), 'leave');
      expect(planOps(sessionId, _plan), isEmpty);
    });

    test('is not written off the Plan', () async {
      await seedOutcome(_plan);
      final actionId = await seedOutcome('X');
      final sessionId = await openSession();
      await syncedStint('X', actionId, sessionId);
      await markDone('X');
      capture.clear();

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {'X': 'rollover'},
        now: _close,
      );

      expect(await dispositions(), isEmpty);
      expect(
        capture.forCollection(focusSessionDispositionsCollection),
        isEmpty,
      );
    });

    test('does not move the Intent when it is maybe', () async {
      await seedOutcome(_plan);
      final sessionId = await openSession();
      await markDone(_plan);
      final before = await outcome(_plan);
      capture.clear();

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'maybe'},
        now: _close,
      );

      final after = await outcome(_plan);
      expect(after.intent, 'next');
      expect(after.lastClarifiedAt, before.lastClarifiedAt);
      expect(capture.forCollection(todosCollection), isEmpty);
    });

    test('writes no deferred time', () async {
      final actionId = await seedOutcome(_plan);
      final sessionId = await openSession();
      await markDone(_plan);
      capture.clear();

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'leave'},
        deferredTimes: {
          _plan: (
            actionId: actionId,
            time: OneTimeDraft(
                TimeContext.create(fromDate: DateTime(2026, 7, 3))!),
          ),
        },
        now: _close,
      );

      final action = (await db.actionDao.getCurrentAction(_plan))!;
      expect(action.timeContext, isNull);
      expect(capture.forCollection(actionsCollection), isEmpty);
    });

    test('does not carry over when the Outcome is restored', () async {
      await seedOutcome(_plan);
      final sessionId = await openSession();
      await markDone(_plan);
      capture.clear();

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'rollover'},
        now: _close,
      );
      await db.todoDao.applyRouting(_plan, to: RoutingKind.nextAction);

      expect(
        await db.focusSessionDao.getLastClosedSessionRolloverTaskIds(),
        isEmpty,
      );
    });
  });

  group('implied Dispositions', () {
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

    /// An off-Plan Disposition another device wrote, arrived through sync.
    Future<void> syncedOffPlanRow(
      String outcomeId,
      String sessionId,
      String disposition,
    ) {
      return db
          .into(db.focusSessionDispositions)
          .insert(FocusSessionDispositionsCompanion(
            id: Value(focusSessionDispositionIdFor(sessionId, outcomeId)),
            focusSessionId: Value(sessionId),
            taskId: Value(outcomeId),
            disposition: Value(disposition),
            userId: const Value(_userId),
          ));
    }

    Future<Map<String, String?>> planDispositions() async => {
          for (final row in await db.select(db.focusSessionTasks).get())
            row.taskId: row.disposition,
        };

    Future<Map<String, String?>> offPlanDispositions() async => {
          for (final row in await dispositions()) row.taskId: row.disposition,
        };

    List<CapturedOp> planOps(String sessionId, String taskId) => [
          for (final op in capture.forCollection(focusSessionTasksCollection))
            if (op.entityId == focusSessionTaskIdFor(sessionId, taskId) &&
                op.fields['disposition'] != null)
              op,
        ];

    List<CapturedOp> offPlanOps(String sessionId, String taskId) => [
          for (final op
              in capture.forCollection(focusSessionDispositionsCollection))
            if (op.entityId == focusSessionDispositionIdFor(sessionId, taskId))
              op,
        ];

    test('are written for an undecided Plan member and an undecided off-Plan '
        'Outcome, each in its own table', () async {
      await seedOutcome(_plan);
      final actionId = await seedOutcome('X');
      final sessionId = await openSession();
      await syncedStint('X', actionId, sessionId);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        impliedDispositions: const {_plan: 'rollover', 'X': 'rollover'},
        now: _close,
      );

      expect(await planDispositions(), {_plan: 'rollover'});
      expect(await offPlanDispositions(), {'X': 'rollover'});
      expect(planOps(sessionId, _plan).single.fields['disposition'],
          'rollover');
      expect(offPlanOps(sessionId, 'X').single.fields['disposition'],
          'rollover');
    });

    test('never replace a Disposition already on a Plan row', () async {
      await seedOutcome(_plan);
      await seedOutcome('Y');
      final sessionId = await openSession();
      await syncedPlanRow('Y', sessionId, disposition: 'leave');

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        impliedDispositions: const {'Y': 'rollover'},
        now: _close,
      );

      expect((await planDispositions())['Y'], 'leave');
      expect(planOps(sessionId, 'Y'), isEmpty);
    });

    test('never replace an existing off-Plan Disposition', () async {
      await seedOutcome(_plan);
      final actionId = await seedOutcome('X');
      final sessionId = await openSession();
      await syncedStint('X', actionId, sessionId);
      await syncedOffPlanRow('X', sessionId, 'leave');

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        impliedDispositions: const {'X': 'rollover'},
        now: _close,
      );

      expect(await offPlanDispositions(), {'X': 'leave'});
      expect(offPlanOps(sessionId, 'X'), isEmpty);
    });

    for (final minutes in [null, 15]) {
      test(
          'an existing off-Plan rollover stands when nothing is implied '
          '(stated minutes: $minutes)', () async {
        await seedOutcome(_plan);
        final actionId = await seedOutcome('X');
        final sessionId = await openSession();
        await syncedStint('X', actionId, sessionId);
        await syncedOffPlanRow('X', sessionId, 'rollover');

        await db.focusSessionDao.reviewAndCloseSession(
          sessionId: sessionId,
          dispositions: const {},
          offPlanLoggedMinutes: {'X': ?minutes},
          now: _close,
        );

        expect(await offPlanDispositions(), {'X': 'rollover'});
        expect(offPlanOps(sessionId, 'X'), isEmpty);
      });
    }

    test('give a completed Outcome no Disposition, on the Plan or off it',
        () async {
      await seedOutcome(_plan);
      final actionId = await seedOutcome('X');
      await markDone(_plan);
      await markDone('X');
      final sessionId = await openSession();
      await syncedStint('X', actionId, sessionId);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        impliedDispositions: const {_plan: 'rollover', 'X': 'rollover'},
        now: _close,
      );

      expect(await planDispositions(), {_plan: null});
      expect(await dispositions(), isEmpty);
    });

    test('lose to the user\'s choice, which still replaces a value already on '
        'the row', () async {
      await seedOutcome(_plan);
      await seedOutcome('Y');
      final actionId = await seedOutcome('X');
      final sessionId = await openSession();
      await syncedPlanRow('Y', sessionId, disposition: 'rollover');
      await syncedStint('X', actionId, sessionId);
      await syncedOffPlanRow('X', sessionId, 'rollover');

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {_plan: 'leave', 'Y': 'leave', 'X': 'leave'},
        impliedDispositions: const {
          _plan: 'rollover',
          'Y': 'rollover',
          'X': 'rollover',
        },
        now: _close,
      );

      expect(await planDispositions(), {_plan: 'leave', 'Y': 'leave'});
      expect(await offPlanDispositions(), {'X': 'leave'});
    });

    test('apply to an off-Plan Outcome the user stated minutes for', () async {
      await seedOutcome(_plan);
      await seedOutcome('X');
      final sessionId = await openSession();

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        impliedDispositions: const {'X': 'rollover'},
        offPlanLoggedMinutes: const {'X': 15},
        now: _close,
      );

      expect(await offPlanDispositions(), {'X': 'rollover'});
      expect(offPlanOps(sessionId, 'X'), hasLength(1));
      final stint = await db.select(db.timeLogs).getSingle();
      expect(stint.taskId, 'X');
      expect(stint.focusSessionId, sessionId);
    });
  });
}
