/// The Bypassed Outcome's storage rules (#107): which pass-overs `openSession` and
/// the due-date write paths record, how they are captured, and what a hard
/// delete takes with it.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/focus_session_dao.dart'
    show focusSessionPlanningBypassIdFor, focusSessionRescheduleIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart' show Intent;
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'u1';
final _ts = DateTime.utc(2030, 1, 10, 9);

/// The day the Bypassed read asks "is this wait's Follow-up due?" against.
final _followUpDay = DateTime(2030, 1, 10);

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;

  setUp(() {
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() async => db.close());

  Future<void> outcome(String id,
      {DateTime? dueDate, bool withAction = true}) async {
    await db.todoDao.insertOutcome(
      id: id,
      title: 'Outcome $id',
      userId: _userId,
      dueDate: dueDate,
      now: _ts,
    );
    if (withAction) {
      await seedCurrentAction(db,
          outcomeId: id, text: 'work on $id', userId: _userId);
    }
  }

  Future<void> personBlock(String id) async {
    await db.into(db.tags).insert(TagsCompanion(
          id: Value('ptag-$id'),
          name: Value('Person $id'),
          type: const Value('person'),
          userId: const Value(_userId),
        ));
    await db.into(db.todoTags).insert(TodoTagsCompanion(
          id: Value('tt-$id'),
          todoId: Value(id),
          tagId: Value('ptag-$id'),
          userId: const Value(_userId),
        ));
  }

  Future<void> passOver(Set<String> ids) async {
    for (var i = 0; i < 3; i++) {
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [],
        skippedTaskIds: ids,
        now: _ts.add(Duration(hours: 2 * i)),
      );
      await db.focusSessionDao.closeSession(
          sessionId: sessionId, now: _ts.add(Duration(hours: 2 * i + 1)));
    }
  }

  Future<List<FocusSessionPlanningBypass>> bypasses() =>
      db.select(db.focusSessionPlanningBypasses).get();
  Future<List<FocusSessionReschedule>> reschedules() =>
      db.select(db.focusSessionReschedules).get();

  group('openSession records the Planning pass-overs', () {
    test('a skip is recorded, a planned Outcome is not', () async {
      await outcome('skip');
      await outcome('plan');
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: ['plan'],
        skippedTaskIds: {'skip', 'plan'},
        now: _ts,
      );
      final rows = await bypasses();
      expect(rows.map((r) => (r.taskId, r.focusSessionId)), [
        ('skip', sessionId),
      ]);
    });

    test('a skipped Outcome deleted before Start Day leaves no row and no op',
        () async {
      await outcome('gone');
      await outcome('kept');
      await db.todoDao.deleteOutcome('gone');
      capture.clear();
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [],
        skippedTaskIds: {'gone', 'kept'},
        now: _ts,
      );
      expect((await bypasses()).map((r) => r.taskId), ['kept']);
      expect(
          capture
              .forCollection(focusSessionPlanningBypassesCollection)
              .map((o) => o.entityId),
          [focusSessionPlanningBypassIdFor(sessionId, 'kept')]);
    });

    test('rows are captured under their pair-derived ids with exactly the '
        'codec columns', () async {
      await outcome('skip');
      capture.clear();
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [],
        skippedTaskIds: {'skip'},
        now: _ts,
      );
      final op = capture
          .forCollection(focusSessionPlanningBypassesCollection)
          .single;
      expect(op.entityId, focusSessionPlanningBypassIdFor(sessionId, 'skip'));
      expect(op.fields.keys.toSet(),
          collectionCodecs[focusSessionPlanningBypassesCollection]!.columns.keys.toSet());
    });
  });

  group('a due-date edit records a reschedule only when it pushes later', () {
    Future<String> openWith(String id) => db.focusSessionDao
        .openSession(userId: _userId, taskIds: [id], now: _ts);

    test('moving an existing due date later while on the open Plan counts',
        () async {
      await outcome('o', dueDate: DateTime.utc(2030, 2, 1));
      final sessionId = await openWith('o');
      capture.clear();
      await db.todoDao.rescheduleTask('o', DateTime.utc(2030, 3, 1));
      expect((await reschedules()).single.focusSessionId, sessionId);
      final op =
          capture.forCollection(focusSessionReschedulesCollection).single;
      expect(op.entityId, focusSessionRescheduleIdFor(sessionId, 'o'));
      expect(op.fields.keys.toSet(),
          collectionCodecs[focusSessionReschedulesCollection]!.columns.keys.toSet());
    });

    test('the same applies through updateFields', () async {
      await outcome('o', dueDate: DateTime.utc(2030, 2, 1));
      await openWith('o');
      await db.todoDao.updateFields('o', dueDate: DateTime.utc(2030, 2, 9));
      expect(await reschedules(), hasLength(1));
    });

    test('repeated edits in one session collapse onto one row', () async {
      await outcome('o', dueDate: DateTime.utc(2030, 2, 1));
      await openWith('o');
      await db.todoDao.rescheduleTask('o', DateTime.utc(2030, 3, 1));
      await db.todoDao.rescheduleTask('o', DateTime.utc(2030, 4, 1));
      expect(await reschedules(), hasLength(1));
    });

    test('a first due date, a clear, or an earlier date does not count',
        () async {
      await outcome('first');
      await outcome('earlier', dueDate: DateTime.utc(2030, 2, 1));
      await db.focusSessionDao.openSession(
          userId: _userId, taskIds: ['first', 'earlier'], now: _ts);
      await db.todoDao.rescheduleTask('first', DateTime.utc(2030, 3, 1));
      await db.todoDao.rescheduleTask('earlier', DateTime.utc(2030, 1, 20));
      await db.todoDao.updateFields('earlier', clearDueDate: true);
      expect(await reschedules(), isEmpty);
    });

    test('with two open sessions, only the active winner\'s Plan counts',
        () async {
      // Sync can land two open sessions; open them past the writer's guard.
      Future<void> project(String id, DateTime startedAt, List<String> plan) async {
        await db.into(db.focusSessions).insert(FocusSessionsCompanion(
              id: Value(id),
              userId: const Value(_userId),
              startedAt: Value(startedAt.toIso8601String()),
              endedAt: const Value(null),
            ));
        for (final taskId in plan) {
          await db.into(db.focusSessionTasks).insert(FocusSessionTasksCompanion(
                focusSessionId: Value(id),
                taskId: Value(taskId),
                position: const Value(0),
                userId: const Value(_userId),
              ));
        }
      }

      await outcome('onlyOlder', dueDate: DateTime.utc(2030, 2, 1));
      await outcome('onlyNewer', dueDate: DateTime.utc(2030, 2, 1));
      await project('older', _ts, ['onlyOlder']);
      await project('newer', _ts.add(const Duration(hours: 1)), ['onlyNewer']);

      await db.todoDao.rescheduleTask('onlyOlder', DateTime.utc(2030, 3, 1));
      expect(await reschedules(), isEmpty, reason: 'loser-only membership');

      await db.todoDao.rescheduleTask('onlyNewer', DateTime.utc(2030, 3, 1));
      expect((await reschedules()).single.focusSessionId, 'newer');
    });

    test('with no session open, or off the Plan, it does not count', () async {
      await outcome('o', dueDate: DateTime.utc(2030, 2, 1));
      await db.todoDao.rescheduleTask('o', DateTime.utc(2030, 3, 1));
      expect(await reschedules(), isEmpty, reason: 'no session open');

      await outcome('other', dueDate: DateTime.utc(2030, 2, 1));
      await openWith('o');
      await db.todoDao.rescheduleTask('other', DateTime.utc(2030, 3, 1));
      expect(await reschedules(), isEmpty, reason: 'not on the Plan');
    });
  });

  group('getBypassedOutcomes', () {
    test('a person-blocked Outcome counts only once its Follow-up is due; '
        'membership changes live', () async {
      await outcome('waiting', withAction: false);
      await personBlock('waiting');
      await outcome('blockedWithAction');
      await personBlock('blockedWithAction');
      await outcome('plain');
      await passOver({'waiting', 'blockedWithAction', 'plain'});

      Future<Set<String>> ids() async => (await db.focusSessionDao
              .getBypassedOutcomes(3, followUpDay: _followUpDay))
          .map((b) => b.outcome.id)
          .toSet();
      // The blocked Outcome's Follow-up has not arrived, so only the Outcome
      // that waits on no Person counts.
      expect(await ids(), {'plain'});

      final seen = <Set<String>>[];
      final sub = db.focusSessionDao
          .watchBypassedOutcomes(3, followUpDay: _followUpDay)
          .listen((rows) => seen.add(rows.map((b) => b.outcome.id).toSet()));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await db.actionDao.setTimeContext(
        'action-blockedWithAction',
        TimeContext.create(fromDate: DateTime(2030, 1, 8))!,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await sub.cancel();
      expect(seen.first, {'plain'});
      expect(seen.last, {'blockedWithAction', 'plain'});
    });

    test('Someday, Done and Trash Outcomes are never candidates', () async {
      await outcome('maybe');
      await outcome('done');
      await outcome('trash');
      for (var i = 0; i < 3; i++) {
        final id = await db.focusSessionDao.openSession(
          userId: _userId,
          taskIds: [],
          skippedTaskIds: {'maybe', 'done', 'trash'},
          now: _ts.add(Duration(hours: 2 * i)),
        );
        await db.focusSessionDao
            .closeSession(sessionId: id, now: _ts.add(Duration(hours: 2 * i + 1)));
      }
      await db.todoDao.setIntent('maybe', Intent.maybe);
      await db.todoDao.markDone('done');
      await db.todoDao.setIntent('trash', Intent.trash);
      expect(await db.focusSessionDao.getBypassedOutcomes(3), isEmpty);
    });

    test('a Bypassed decision is a floor: earlier pass-overs stop counting',
        () async {
      await outcome('o');
      for (var i = 0; i < 3; i++) {
        final id = await db.focusSessionDao.openSession(
          userId: _userId,
          taskIds: [],
          skippedTaskIds: {'o'},
          now: _ts.add(Duration(hours: 2 * i)),
        );
        await db.focusSessionDao
            .closeSession(sessionId: id, now: _ts.add(Duration(hours: 2 * i + 1)));
      }
      expect(await db.focusSessionDao.getBypassedOutcomes(3), hasLength(1));
      await db.into(db.outcomeBypassDecisions).insert(
            OutcomeBypassDecisionsCompanion.insert(
              taskId: 'o',
              decision: 'maybe',
              decidedAt: _ts.add(const Duration(days: 1)),
              userId: _userId,
            ),
          );
      expect(await db.focusSessionDao.getBypassedOutcomes(3), isEmpty);
    });

    test('the floor is when the engagement ended: a session that passed the '
        'Outcome over during the stint did not pass it over', () async {
      await outcome('o');
      // Two sessions passed it over before the user worked on it, and one
      // after. The middle session opened while the user was working on the
      // Outcome, so it did not pass it over.
      Future<String> passOverAt(DateTime at) async {
        final id = await db.focusSessionDao.openSession(
          userId: _userId,
          taskIds: [],
          skippedTaskIds: {'o'},
          now: at,
        );
        await db.focusSessionDao.closeSession(sessionId: id, now: at);
        return id;
      }

      await passOverAt(DateTime.utc(2030, 1, 10, 9));
      await passOverAt(DateTime.utc(2030, 1, 10, 10));
      // The user typed 40 minutes on the Outcome at 15:00, so the engagement
      // ran from 14:20 to 15:00.
      await db.capturing(() => db.timeLogDao.applyManualTimeLog(
            outcomeId: 'o',
            minutes: 40,
            ts: DateTime.utc(2030, 1, 10, 15),
          ));
      await passOverAt(DateTime.utc(2030, 1, 10, 14, 30));
      await passOverAt(DateTime.utc(2030, 1, 10, 16));

      // Only the session after the stint counts, so the Outcome is not
      // Bypassed: the stint is engagement until it ended.
      expect(await db.focusSessionDao.getBypassedOutcomes(2), isEmpty);
      expect(await db.focusSessionDao.getBypassedOutcomes(1), hasLength(1));
    });
  });

  group('excluded spans', () {
    final spanStart = _ts.add(const Duration(days: 1));
    final spanEnd = _ts.add(const Duration(days: 3));
    final span = (start: spanStart, end: spanEnd);
    final inside = _ts.add(const Duration(days: 2));

    Future<String> skipAt(DateTime at, {DateTime? closedAt}) async {
      final id = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [],
        skippedTaskIds: {'o'},
        now: at,
      );
      await db.focusSessionDao.closeSession(
          sessionId: id, now: closedAt ?? at.add(const Duration(minutes: 1)));
      return id;
    }

    Future<int> passCount(
        List<({DateTime start, DateTime end})> spans) async {
      final rows = await db.focusSessionDao.getBypassedOutcomes(1,
          followUpDay: _followUpDay, excludedSpans: spans);
      return rows.isEmpty ? 0 : rows.single.passedOverSessionCount;
    }

    test('a skip inside a span is not counted', () async {
      await outcome('o');
      await skipAt(inside);
      expect(await passCount([span]), 0);
      expect(await passCount(const []), 1);
    });

    test('an untouched Plan inside a span is not counted', () async {
      await outcome('o');
      final id = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['o'], now: inside);
      await db.focusSessionDao.closeSession(
          sessionId: id, now: inside.add(const Duration(hours: 1)));
      expect(await passCount([span]), 0);
      expect(await passCount(const []), 1);
    });

    test('a later due date recorded inside a span is not counted', () async {
      await outcome('o');
      final id = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [], now: _ts);
      await db.focusSessionDao.closeSession(sessionId: id, now: _ts);
      await db.into(db.focusSessionReschedules).insert(
            FocusSessionReschedulesCompanion.insert(
              id: focusSessionRescheduleIdFor(id, 'o'),
              focusSessionId: id,
              taskId: 'o',
              recordedAt: inside,
              userId: _userId,
            ),
          );
      expect(await passCount([span]), 0);
      expect(await passCount(const []), 1);
    });

    test('the start of a span is excluded from the count, its end is not',
        () async {
      await outcome('o');
      await skipAt(spanStart);
      expect(await passCount([span]), 0);
      await skipAt(spanEnd);
      expect(await passCount([span]), 1);
    });

    // Stored instants carry up to six fractional digits, a span bound three.
    test('a skip a microsecond after the start of a span is not counted',
        () async {
      await outcome('o');
      await skipAt(spanStart.add(const Duration(microseconds: 1)));
      expect(await passCount([span]), 0);
    });

    test('a skip a microsecond after the end of a span is counted', () async {
      await outcome('o');
      await skipAt(spanEnd.add(const Duration(microseconds: 1)));
      expect(await passCount([span]), 1);
    });

    test('an untouched Plan a microsecond after the end of a span is counted',
        () async {
      await outcome('o');
      final at = spanEnd.add(const Duration(microseconds: 1));
      final id = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['o'], now: at);
      await db.focusSessionDao.closeSession(
          sessionId: id, now: at.add(const Duration(hours: 1)));
      expect(await passCount([span]), 1);
    });

    test('two spans work together with the threshold', () async {
      await outcome('o');
      final second = (
        start: _ts.add(const Duration(days: 5)),
        end: _ts.add(const Duration(days: 6)),
      );
      await skipAt(_ts);
      await skipAt(inside);
      await skipAt(_ts.add(const Duration(days: 4)));
      await skipAt(second.start.add(const Duration(hours: 1)));
      final spans = [span, second];
      expect(
          await db.focusSessionDao.getBypassedOutcomes(2,
              followUpDay: _followUpDay, excludedSpans: spans),
          hasLength(1));
      expect(
          await db.focusSessionDao.getBypassedOutcomes(3,
              followUpDay: _followUpDay, excludedSpans: spans),
          isEmpty);
      final watched = await db.focusSessionDao
          .watchBypassedOutcomes(1,
              followUpDay: _followUpDay, excludedSpans: spans)
          .first;
      expect(watched.single.passedOverSessionCount, 2);
    });

    test('a session started before a span and closed after it counts',
        () async {
      await outcome('o');
      await skipAt(_ts, closedAt: spanEnd.add(const Duration(hours: 1)));
      expect(await passCount([span]), 1);
    });

    test('a TimeLog inside a span still resets the count', () async {
      await outcome('o');
      await skipAt(_ts);
      await db.capturing(() => db.timeLogDao.applyManualTimeLog(
            outcomeId: 'o',
            minutes: 10,
            ts: inside,
          ));
      expect(await passCount([span]), 0);
    });
  });

  test('deleteOutcome removes and tombstones the Bypassed rows', () async {
    await outcome('o', dueDate: DateTime.utc(2030, 2, 1));
    final sessionId = await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [],
      skippedTaskIds: {'o'},
      now: _ts,
    );
    await db.into(db.focusSessionReschedules).insert(
          FocusSessionReschedulesCompanion.insert(
            id: focusSessionRescheduleIdFor(sessionId, 'o'),
            focusSessionId: sessionId,
            taskId: 'o',
            recordedAt: _ts,
            userId: _userId,
          ),
        );
    await db.into(db.outcomeBypassDecisions).insert(
          OutcomeBypassDecisionsCompanion.insert(
            taskId: 'o',
            decision: 'maybe',
            decidedAt: _ts,
            userId: _userId,
          ),
        );
    capture.clear();

    await db.todoDao.deleteOutcome('o');

    expect(await bypasses(), isEmpty);
    expect(await reschedules(), isEmpty);
    expect(await db.select(db.outcomeBypassDecisions).get(), isEmpty);
    for (final collection in [
      focusSessionPlanningBypassesCollection,
      focusSessionReschedulesCollection,
      outcomeBypassDecisionsCollection,
    ]) {
      expect(capture.forCollection(collection).single.tombstone, isTrue,
          reason: collection);
    }
  });
}
