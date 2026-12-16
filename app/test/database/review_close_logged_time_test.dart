/// The time spent typed with a Disposition that is not Done (issue #1348):
/// Close Day writes one closed TimeLog of that many minutes against the
/// Outcome's current Action, attributed to the session being closed.
///
/// The Disposition the user chose is written exactly as it is today — a
/// duration rides along with it and changes nothing about it. A manual log is
/// an ordinary `time_logs` row, written closed in one go because there is no
/// stint to run.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'review-user';
final _t0 = DateTime.utc(2026, 7, 1, 9);
DateTime _at(int minutes) => _t0.add(Duration(minutes: minutes));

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

  /// Seeds an Outcome owned by [_userId].
  Future<void> seedOutcome(
    String id, {
    String title = 'Ship the release',
    DateTime? doneAt,
  }) async {
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(title),
          userId: const Value(_userId),
          intent: const Value('next'),
          doneAt: Value(doneAt?.toIso8601String()),
          createdAt: Value(_t0),
        ));
  }

  Future<List<TimeLog>> logs() => db.select(db.timeLogs).get();

  /// The Disposition recorded for [taskId] in the session's Plan rows.
  Future<String?> planDisposition(String sessionId, String taskId) async {
    final rows = await db.customSelect(
      'SELECT disposition FROM focus_session_tasks '
      'WHERE focus_session_id = ? AND task_id = ?',
      variables: [Variable(sessionId), Variable(taskId)],
    ).get();
    return rows.single.read<String?>('disposition');
  }

  group('a duration typed with a Disposition', () {
    test('writes one closed row of exactly that many minutes, on the '
        'Outcome\'s current Action, attributed to the closed session',
        () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'o1': 40},
        now: _at(120),
      );

      final rows = await logs();
      expect(rows, hasLength(1));
      final log = rows.single;
      expect(log.endedAt, _at(120).toIso8601String());
      expect(log.startedAt, _at(80).toIso8601String(),
          reason: 'the stint is exactly as long as the user typed');
      expect(log.taskId, 'o1');
      expect(log.actionId, 'action-o1');
      expect(log.userId, _userId, reason: 'the Outcome owns its own time');
      expect(log.focusSessionId, sessionId,
          reason: 'the log belongs to the session being reviewed');
    });

    test('leaves the chosen Disposition and the Action alone', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'o1': 40},
        now: _at(120),
      );

      expect(await planDisposition(sessionId, 'o1'), 'rollover',
          reason: 'a duration rides along with the Disposition');
      final actions = await db.select(db.actions).get();
      expect(actions.single.role, 'current',
          reason: 'a Disposition does not complete the Action');
    });

    test('ends at the open stint\'s start, and that stint is closed as today',
        () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );
      // The user engaged the Outcome, so the session holds an open stint.
      await db.focusSessionDao.setCurrentTask(
        sessionId: sessionId,
        taskId: 'o1',
        now: _at(60),
      );

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'leave'},
        loggedMinutes: {'o1': 40},
        now: _at(120),
      );

      final rows = await logs();
      final manual = rows.firstWhere((r) => r.endedAt != null && r.actionId != null
          && r.startedAt == _at(20).toIso8601String());
      expect(manual.endedAt, _at(60).toIso8601String(),
          reason: 'it ends where the open stint begins');
      final open = rows.firstWhere((r) => r.id != manual.id);
      expect(open.endedAt, _at(120).toIso8601String(),
          reason: 'the open stint is closed at the moment of the review');
    });

    test('on an Actionless Outcome, the title becomes the Action and the log '
        'lands on it', () async {
      await seedOutcome('o1', title: 'Ship the release');
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'maybe'},
        loggedMinutes: {'o1': 15},
        now: _at(120),
      );

      final actions = await db.select(db.actions).get();
      expect(actions, hasLength(1));
      expect(actions.single.role, 'current');
      expect(actions.single.actionText, 'Ship the release');
      final log = (await logs()).single;
      expect(log.actionId, actions.single.id);
      expect(log.startedAt, _at(105).toIso8601String());
      final todo = await (db.select(db.todos)
            ..where((t) => t.id.equals('o1')))
          .getSingle();
      expect(todo.intent, 'maybe',
          reason: 'the Disposition still decides where the Outcome goes');
    });

    test('goes to the session being reviewed, not to another open one',
        () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );
      // A rival session, opened on another device while this one was open:
      // two open sessions is a reachable state (ADR-0020).
      await db.into(db.focusSessions).insert(FocusSessionsCompanion(
            id: const Value('rival'),
            userId: const Value(_userId),
            startedAt: Value(_at(60).toIso8601String()),
            endedAt: const Value(null),
          ));

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'o1': 40},
        now: _at(120),
      );

      expect((await logs()).single.focusSessionId, sessionId);
    });

    test('the captured op carries the end and the session it belongs to',
        () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'o1': 40},
        now: _at(120),
      );

      final ops = capture.forCollection(timeLogsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.fields['started_at'], _at(80).toIso8601String());
      expect(ops.single.fields['ended_at'], _at(120).toIso8601String());
      expect(ops.single.fields['focus_session_id'], sessionId);
      expect(ops.single.fields['action_id'], 'action-o1');
      expect(ops.single.fields['task_id'], 'o1');
    });
  });

  group('a duration that is not written', () {
    test('an Outcome that is not on the Review surface', () async {
      await seedOutcome('o1');
      await seedOutcome('other');
      await seedCurrentAction(
          db, outcomeId: 'other', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );

      final result = await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'other': 40},
        now: _at(120),
      );

      expect(await logs(), isEmpty);
      expect(result.unsavedDurationOutcomeIds, {'other'},
          reason: 'the minutes the user typed are reported, not dropped '
              'without a word');
    });

    test('an Outcome with no Disposition', () async {
      await seedOutcome('o1');
      await seedOutcome('other');
      await seedCurrentAction(
          db, outcomeId: 'other', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1', 'other'],
        now: _t0,
      );

      final result = await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'other': 40},
        now: _at(120),
      );

      expect(await logs(), isEmpty,
          reason: 'the duration has no choice to go with');
      expect(result.unsavedDurationOutcomeIds, {'other'},
          reason: 'the minutes the user typed are reported, not dropped '
              'without a word');
    });

    test('an Outcome that was completed elsewhere before Close Day',
        () async {
      await seedOutcome('o1', doneAt: _at(30));
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );

      final result = await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'o1': 40},
        now: _at(120),
      );

      expect(await logs(), isEmpty,
          reason: 'a completed Outcome gets no time, and no minted Action');
      expect(await db.select(db.actions).get(), hasLength(1),
          reason: 'the Action it already had is the only one');
      expect(result.unsavedDurationOutcomeIds, {'o1'},
          reason: 'the minutes the user typed are reported, not dropped '
              'without a word');
    });

    test('an Outcome with no Action and no name to mint one from',
        () async {
      await seedOutcome('o1', title: '');
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );

      final result = await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'o1': 40},
        now: _at(120),
      );

      expect(await logs(), isEmpty,
          reason: 'there is no Action to hold the stint');
      expect(result.unsavedDurationOutcomeIds, {'o1'});
      final session = await (db.select(db.focusSessions)
            ..where((s) => s.id.equals(sessionId)))
          .getSingle();
      expect(session.endedAt, isNotNull,
          reason: 'the rest of the review is still saved');
      expect(await planDisposition(sessionId, 'o1'), 'rollover',
          reason: 'the Disposition the user chose is written as it is');
    });

    test('zero minutes', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {'o1': 'rollover'},
        loggedMinutes: {'o1': 0},
        now: _at(120),
      );

      expect(await logs(), isEmpty);
    });
  });

  group('a session that was closed elsewhere', () {
    test('the commit says it wrote nothing', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['o1'],
        now: _t0,
      );
      // Closed on another device while this one was still open.
      await db.focusSessionDao.closeSession(sessionId: sessionId, now: _at(60));

      // The session is gone: the close refuses and rolls back, so the caller
      // must not treat it as a review that was saved.
      await expectLater(
        db.focusSessionDao.reviewAndCloseSession(
          sessionId: sessionId,
          dispositions: {'o1': 'rollover'},
          loggedMinutes: {'o1': 40},
          now: _at(120),
        ),
        throwsA(isA<SessionAlreadyClosed>()),
        reason: 'the session was already closed, so nothing was written',
      );
      expect(await logs(), isEmpty);
      expect(await planDisposition(sessionId, 'o1'), isNull,
          reason: 'no Disposition was written either');
    });
  });
}
