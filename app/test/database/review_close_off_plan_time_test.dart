/// Close Day writes the time the user spent on an Outcome that is not on the
/// Plan (issue #1349).
///
/// The Evening Shutdown ritual holds the time the user states for an Outcome
/// it never planned, and writes it here: one closed stint against the
/// Outcome's current Action, attributed to the session being closed, with a
/// `leave` Disposition — the Outcome is off the Plan and stays there.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'off-plan-user';
final _t0 = DateTime.utc(2026, 7, 1, 9);
final _close = DateTime.utc(2026, 7, 1, 17);

/// The Plan member: on the Plan, so it is not an off-Plan Outcome.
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

  /// Seeds an Outcome with a current Action, and returns that Action's id.
  Future<String> seedOutcome(String id, {String? title}) async {
    await db.todoDao.insertOutcome(
      id: id,
      title: title ?? 'Outcome $id',
      userId: _userId,
      now: _t0,
    );
    await db.actionDao.setCurrentAction(
      id,
      'the next move for $id',
      now: _t0,
    );
    return (await db.actionDao.getCurrentAction(id))!.id;
  }

  /// Seeds an Outcome that is already done.
  Future<void> seedDoneOutcome(String id) async {
    await db.todoDao.insertOutcome(
      id: id,
      title: 'Outcome $id',
      userId: _userId,
      now: _t0,
    );
    await db.customUpdate(
      'UPDATE todos SET done_at = ? WHERE id = ?',
      variables: [Variable(_t0.toIso8601String()), Variable(id)],
      updates: {db.todos},
    );
  }

  /// Opens a session whose Plan holds [planIds].
  Future<String> openSession(List<String> planIds) =>
      db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: planIds,
        now: _t0,
      );

  Future<List<TimeLog>> logs() => db.select(db.timeLogs).get();

  /// The Disposition rows the closed session carries.
  Future<List<FocusSessionDisposition>> dispositions() =>
      db.select(db.focusSessionDispositions).get();

  group('time spent on an Outcome that is not on the Plan', () {
    test('writes one closed row of exactly that many minutes, on its '
        'current Action, attributed to the closed session', () async {
      final actionId = await seedOutcome('X');
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      final rows = await logs();
      expect(rows, hasLength(1));
      final log = rows.single;
      expect(log.taskId, 'X');
      expect(log.actionId, actionId);
      expect(log.focusSessionId, sessionId);
      expect(log.endedAt, _close.toIso8601String());
      expect(log.startedAt,
          _close.subtract(const Duration(minutes: 30)).toIso8601String());
    });

    test('gives the Outcome a leave Disposition, and no Plan row', () async {
      await seedOutcome('X');
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      final rows = await dispositions();
      expect(rows, hasLength(1));
      expect(rows.single.taskId, 'X');
      expect(rows.single.disposition, 'leave');
      expect(rows.single.focusSessionId, sessionId);

      final planRows = await db.select(db.focusSessionTasks).get();
      expect(planRows.map((r) => r.taskId), isNot(contains('X')),
          reason: 'the Outcome does not join the Plan');
    });

    test('leaves the Outcome on Next', () async {
      await seedOutcome('X');
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      final todo = await db.todoDao.getTodo('X');
      expect(todo!.intent, 'next');
    });

    test('two entries write two rows and two leave Dispositions', () async {
      await seedOutcome('X');
      await seedOutcome('Y');
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30, 'Y': 15},
        now: _close,
      );

      expect(await logs(), hasLength(2));
      final rows = await dispositions();
      expect(rows.map((r) => r.taskId), unorderedEquals(['X', 'Y']));
      expect(rows.every((r) => r.disposition == 'leave'), isTrue);
    });

    test('the captured ops carry the end and the disposition fields',
        () async {
      final actionId = await seedOutcome('X');
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      final logOps = capture.forCollection(timeLogsCollection);
      expect(logOps, hasLength(1));
      expect(logOps.single.fields['task_id'], 'X');
      expect(logOps.single.fields['action_id'], actionId);
      expect(logOps.single.fields['focus_session_id'], sessionId);
      expect(logOps.single.fields['ended_at'], _close.toIso8601String());

      final dispositionOps =
          capture.forCollection(focusSessionDispositionsCollection);
      expect(dispositionOps, hasLength(1));
      expect(dispositionOps.single.fields['task_id'], 'X');
      expect(dispositionOps.single.fields['disposition'], 'leave');
    });
  });

  group('entries it refuses', () {
    test('a done Outcome gets no row', () async {
      await seedDoneOutcome('X');
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      expect(await logs(), isEmpty);
    });

    test('a trashed Outcome gets no row: it was thrown away, not worked on',
        () async {
      await db.todoDao.insertOutcome(
        id: 'X',
        title: 'Outcome X',
        userId: _userId,
        now: _t0,
      );
      await db.customUpdate(
        'UPDATE todos SET intent = ? WHERE id = ?',
        variables: [Variable('trash'), Variable('X')],
        updates: {db.todos},
      );
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      expect(await logs(), isEmpty);
      expect(await dispositions(), isEmpty,
          reason: 'a thrown-away Outcome takes no Disposition either');
    });

    test('zero minutes gets no row', () async {
      await seedOutcome('X');
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 0},
        now: _close,
      );

      expect(await logs(), isEmpty);
    });

    test('a Plan member gets no row: the Plan is not an off-Plan Outcome',
        () async {
      await seedOutcome(_plan);
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {_plan: 30},
        now: _close,
      );

      expect(await logs(), isEmpty);
    });
  });

  group('a stint with nowhere to go', () {
    test('refuses the close, and nothing is committed', () async {
      // A valid entry first, so the refusal has to roll back a batch that
      // would otherwise have written something: the batch writes the valid
      // entry's stint, mints its Action, writes the Plan's Disposition and
      // only then reaches the entry it cannot honour.
      await db.todoDao.insertOutcome(
        id: 'Y',
        title: 'Outcome Y',
        userId: _userId,
        now: _t0,
      );
      // An Outcome with no Action and no title: there is nothing to put the
      // minutes on, and none can be minted for it.
      await db.todoDao.insertOutcome(
        id: 'X',
        title: '',
        userId: _userId,
        now: _t0,
      );
      final sessionId = await openSession([_plan]);
      final opsBefore = capture.recorded.length;

      await expectLater(
        db.focusSessionDao.reviewAndCloseSession(
          sessionId: sessionId,
          dispositions: const {_plan: 'rollover'},
          offPlanLoggedMinutes: const {'Y': 20, 'X': 30},
          now: _close,
        ),
        throwsA(isA<ManualTimeLogRefused>()),
      );

      expect(await logs(), isEmpty,
          reason: 'the valid entry wrote no row either');
      expect(await dispositions(), isEmpty,
          reason: 'neither the off-Plan Disposition nor the Plan\'s own '
              'Disposition was committed');
      final planRows = await db.select(db.focusSessionTasks).get();
      expect(planRows.map((r) => r.disposition), everyElement(isNull),
          reason: 'the Plan Disposition the ritual decided is unchanged');
      expect(await db.select(db.actions).get(), isEmpty,
          reason: 'no Action was minted for the valid entry');
      expect(capture.recorded.length, opsBefore,
          reason: 'the captured operations match their pre-call baseline');
      final session = await (db.select(db.focusSessions)
            ..where((s) => s.id.equals(sessionId)))
          .getSingle();
      expect(session.endedAt, isNull,
          reason: 'the close rolled back: the session is still open');
    });
  });

  group('a session that is no longer open', () {
    test('refuses the close, and nothing is committed', () async {
      await seedOutcome('X');
      final sessionId = await openSession([_plan]);
      // The session was closed on another device, or by a sync that brought
      // its close in, while the ritual was open here.
      await db.focusSessionDao.closeSession(sessionId: sessionId);
      final opsBefore = capture.recorded.length;

      await expectLater(
        db.focusSessionDao.reviewAndCloseSession(
          sessionId: sessionId,
          dispositions: const {},
          offPlanLoggedMinutes: const {'X': 30},
          now: _close,
        ),
        throwsA(isA<SessionAlreadyClosed>()),
      );

      expect(await logs(), isEmpty);
      expect(await dispositions(), isEmpty);
      expect(capture.recorded.length, opsBefore,
          reason: 'the captured operations match their pre-call baseline');
      final session = await (db.select(db.focusSessions)
            ..where((s) => s.id.equals(sessionId)))
          .getSingle();
      expect(session.endedAt, isNotNull,
          reason: 'the session stays closed: the refusal did not reopen it');
    });
  });

  group('an Outcome already on the Review surface', () {
    test('keeps the Disposition it already has, and the log is still written',
        () async {
      final actionId = await seedOutcome('X');
      final sessionId = await openSession([_plan]);
      // The Outcome was engaged off-Plan during the session, so it is on the
      // Review surface and already carries a Disposition from the ritual.
      await db.into(db.timeLogs).insert(TimeLogsCompanion(
            id: const Value('engaged-1'),
            userId: const Value(_userId),
            taskId: const Value('X'),
            actionId: Value(actionId),
            startedAt: Value(_t0.toIso8601String()),
            endedAt: Value(_t0.add(const Duration(minutes: 10)).toIso8601String()),
            focusSessionId: Value(sessionId),
          ));

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {'X': 'rollover'},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      expect(await logs(), hasLength(2));
      final rows = await dispositions();
      expect(rows.single.disposition, 'rollover',
          reason: 'the Disposition the ritual decided stands');
    });

    test('an Outcome that joined the surface after the review was taken gets '
        'a leave Disposition', () async {
      final actionId = await seedOutcome('X');
      final sessionId = await openSession([_plan]);
      final engagedEnd = _t0.add(const Duration(minutes: 10));
      // The Outcome was engaged off-Plan during the session — a stint that
      // arrived through sync while the ritual was open — so it is on the
      // Review surface, and the review decided nothing about it.
      await db.into(db.timeLogs).insert(TimeLogsCompanion(
            id: const Value('engaged-1'),
            userId: const Value(_userId),
            taskId: const Value('X'),
            actionId: Value(actionId),
            startedAt: Value(_t0.toIso8601String()),
            endedAt: Value(engagedEnd.toIso8601String()),
            focusSessionId: Value(sessionId),
          ));

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      // Every Outcome on the Review surface leaves the session with a
      // Disposition, and surface membership is not proof of one: the review
      // never offered this Outcome, so it is 'leave'.
      final rows = await dispositions();
      expect(rows, hasLength(1));
      expect(rows.single.taskId, 'X');
      expect(rows.single.disposition, 'leave');

      final planRows = await db.select(db.focusSessionTasks).get();
      expect(planRows.map((r) => r.taskId), isNot(contains('X')),
          reason: 'the Outcome does not join the Plan');
    });
  });

  group('an open stint in the session', () {
    test('the row ends where the open stint begins', () async {
      final actionId = await seedOutcome('X');
      final sessionId = await openSession([_plan]);
      await db.into(db.timeLogs).insert(TimeLogsCompanion(
            id: const Value('open-1'),
            userId: const Value(_userId),
            taskId: const Value('X'),
            actionId: Value(actionId),
            startedAt: Value(_t0.toIso8601String()),
            focusSessionId: Value(sessionId),
          ));

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      final rows = await logs();
      final manual = rows.firstWhere((r) => r.id != 'open-1');
      expect(manual.endedAt, _t0.toIso8601String(),
          reason: 'it ends where the open stint begins');
      expect(manual.startedAt,
          _t0.subtract(const Duration(minutes: 30)).toIso8601String());
    });
  });

  group('an Actionless Outcome', () {
    test('gets its title as the Action, and the log lands on it', () async {
      await db.todoDao.insertOutcome(
        id: 'X',
        title: 'Fix the bike',
        userId: _userId,
        now: _t0,
      );
      final sessionId = await openSession([_plan]);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {},
        offPlanLoggedMinutes: const {'X': 30},
        now: _close,
      );

      final actions = await db.select(db.actions).get();
      expect(actions, hasLength(1));
      expect(actions.single.actionText, 'Fix the bike');

      final log = (await logs()).single;
      expect(log.actionId, actions.single.id);
      expect(log.endedAt, _close.toIso8601String());
    });
  });
}
