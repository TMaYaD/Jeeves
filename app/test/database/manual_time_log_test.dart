/// The manual TimeLog (issue #1347): time the user types by hand when they
/// mark an Outcome done in Evening Shutdown.
///
/// A manual log is an ordinary `time_logs` row, written closed in one go
/// because there is no stint to run. These tests pin the things that make it
/// safe: the row is exactly the length the user typed, it never overlaps an
/// open stint (two devices can each leave one open), it lands on the Action
/// the Done then completes, a repeated completion writes nothing, and a
/// duration that cannot be written is reported instead of lost.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'manual-user';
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
  }) async {
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(title),
          userId: const Value(_userId),
          intent: const Value('next'),
          createdAt: Value(_t0),
        ));
  }

  /// Seeds an open stint, as a device that ran Focus Mode leaves it.
  Future<void> seedOpenLog({
    required String id,
    required String taskId,
    String? actionId,
    required DateTime startedAt,
  }) async {
    await db.into(db.timeLogs).insert(TimeLogsCompanion(
          id: Value(id),
          userId: const Value(_userId),
          taskId: Value(taskId),
          actionId: Value(actionId),
          startedAt: Value(startedAt.toIso8601String()),
        ));
  }

  Future<List<TimeLog>> logs() => db.select(db.timeLogs).get();

  group('a duration typed by hand', () {
    test('writes one closed row of exactly that many minutes, ending at now',
        () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);

      final rows = await logs();
      expect(rows, hasLength(1));
      final log = rows.single;
      expect(log.endedAt, isNotNull,
          reason: 'the row is closed as it is written');
      expect(log.endedAt, _at(120).toIso8601String());
      expect(log.startedAt, _at(95).toIso8601String(),
          reason: 'the stint is exactly as long as the user typed');
      expect(log.taskId, 'o1');
      expect(log.actionId, 'action-o1');
      expect(log.userId, _userId, reason: 'the Outcome owns its own time');
    });

    test('is attributed to the open FocusSession', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['o1'], now: _t0);

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);

      expect((await logs()).single.focusSessionId, sessionId);
    });

    test('carries no session when none is open — ad-hoc engagement is normal',
        () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);

      expect((await logs()).single.focusSessionId, isNull);
    });

    test('counts in the Outcome\'s time invested', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);

      expect(await db.timeLogDao.totalMinutesForTask('o1'), 25);
    });

    test('the captured op carries the end, so it syncs as a closed row',
        () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);

      final ops = capture.forCollection(timeLogsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.fields['started_at'], _at(95).toIso8601String());
      expect(ops.single.fields['ended_at'], _at(120).toIso8601String());
      expect(ops.single.fields['action_id'], 'action-o1');
      expect(ops.single.fields['task_id'], 'o1');
    });
  });

  group('never overlaps an open stint', () {
    test('ends at the open row\'s start and leaves that row alone', () async {
      await seedOutcome('o1');
      await seedOutcome('o2');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      await seedOpenLog(
          id: 'open-1',
          taskId: 'o2',
          actionId: 'action-o2',
          startedAt: _at(60),
      );

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);

      final rows = await logs();
      final manual = rows.firstWhere((r) => r.id != 'open-1');
      expect(manual.endedAt, _at(60).toIso8601String(),
          reason: 'it ends where the open stint begins');
      expect(manual.startedAt, _at(35).toIso8601String());
      final open = rows.firstWhere((r) => r.id == 'open-1');
      expect(open.endedAt, isNull, reason: 'the open stint is untouched');
      expect(open.startedAt, _at(60).toIso8601String());
    });

    test('ends at the earlier start when two stints are open', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      await seedOpenLog(
          id: 'open-1', taskId: 'o1', startedAt: _at(90));
      await seedOpenLog(
          id: 'open-2', taskId: 'o2', startedAt: _at(45));

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);

      final manual = (await logs())
          .firstWhere((r) => r.id != 'open-1' && r.id != 'open-2');
      expect(manual.endedAt, _at(45).toIso8601String());
      expect(manual.startedAt, _at(20).toIso8601String());
    });
  });

  group('no duration', () {
    test('writes nothing when the field was left empty', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);

      await db.actionDao.completeCurrentAction('o1', now: _at(120));

      expect(await logs(), isEmpty);
    });

    test('writes nothing for zero minutes', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 0);

      expect(await logs(), isEmpty);
    });
  });

  group('an Actionless Outcome', () {
    test('gets its title as the Action, the log lands on it, and Done '
        'completes it', () async {
      await seedOutcome('o1', title: 'Ship the release');

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);

      final actions = await db.actionDao.getPlannedActions('o1');
      expect(actions, isEmpty);
      final rows = await db.select(db.actions).get();
      expect(rows, hasLength(1));
      expect(rows.single.role, 'done',
          reason: 'Done completes the Action the fallback minted');
      expect(rows.single.actionText, 'Ship the release');

      final log = (await logs()).single;
      expect(log.actionId, rows.single.id);
      expect(log.endedAt, _at(120).toIso8601String());
    });

    test('without a duration leaves the Outcome Actionless, as it was',
        () async {
      await seedOutcome('o1', title: 'Ship the release');

      await db.actionDao.completeCurrentAction('o1', now: _at(120));

      expect(await db.select(db.actions).get(), isEmpty);
      expect(await logs(), isEmpty);
    });
  });

  group('a repeated completion', () {
    test('writes no second stint and no second Action', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);
      await expectLater(
        db.actionDao
            .completeCurrentAction('o1', now: _at(180), loggedMinutes: 25),
        throwsA(isA<ManualTimeLogRefused>()
            .having((r) => r.alreadyLogged, 'alreadyLogged', isTrue)),
      );

      expect(await logs(), hasLength(1),
          reason: 'the replay writes no second stint');
      final actions = await db.select(db.actions).get();
      expect(actions, hasLength(1), reason: 'the replay mints no second Action');
      expect(actions.single.role, 'done');
    });

    test('of an Actionless Outcome mints no second Action', () async {
      await seedOutcome('o1', title: 'Ship the release');

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);
      await expectLater(
        db.actionDao
            .completeCurrentAction('o1', now: _at(180), loggedMinutes: 25),
        throwsA(isA<ManualTimeLogRefused>()
            .having((r) => r.alreadyLogged, 'alreadyLogged', isTrue)),
      );

      final actions = await db.select(db.actions).get();
      expect(actions, hasLength(1), reason: 'the replay mints no second Action');
      expect(actions.single.role, 'done');
      expect(await logs(), hasLength(1),
          reason: 'the replay writes no second stint');
    });

    test('in a later session writes a second stint', () async {
      await seedOutcome('o1');
      await seedCurrentAction(
          db, outcomeId: 'o1', text: 'call the plumber', userId: _userId);
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['o1'], now: _t0);

      await db.actionDao
          .completeCurrentAction('o1', now: _at(120), loggedMinutes: 25);
      await db.focusSessionDao
          .closeSession(sessionId: sessionId, now: _at(150));
      await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['o1'], now: _at(150));

      await db.actionDao
          .completeCurrentAction('o1', now: _at(180), loggedMinutes: 25);

      expect(await logs(), hasLength(2),
          reason: 'a later session is a later span of time');
    });
  });

  group('a duration that cannot be written', () {
    test('refuses it when the Outcome is gone', () async {
      await expectLater(
        db.actionDao
            .completeCurrentAction('gone', now: _at(120), loggedMinutes: 25),
        throwsA(isA<ManualTimeLogRefused>()
            .having((r) => r.alreadyLogged, 'alreadyLogged', isFalse)),
      );

      expect(await logs(), isEmpty, reason: 'nothing is written');
      expect(await db.select(db.actions).get(), isEmpty);
    });

    test('leaves a completion with no duration alone', () async {
      await db.actionDao.completeCurrentAction('gone', now: _at(120));

      expect(await logs(), isEmpty);
    });
  });
}
