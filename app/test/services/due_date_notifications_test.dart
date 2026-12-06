import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/vacation.dart';
import 'package:jeeves/services/due_date_notifications.dart';

import '../test_helpers.dart';

/// Local midnight of the given day in [location], as the instant the date
/// pickers store.
DateTime dueDay(tz.Location location, int y, int m, int d) =>
    DateTime.fromMillisecondsSinceEpoch(
      tz.TZDateTime(location, y, m, d).millisecondsSinceEpoch,
      isUtc: true,
    );

void main() {
  // Before the groups below, whose bodies look up zones while being declared.
  tz_data.initializeTimeZones();
  setUpAll(configureSqliteForTests);

  group('dueDateNotificationId', () {
    test('is stable, in range, and differs between Outcomes', () {
      final id = dueDateNotificationId('3f2b6c1e-0000-4000-8000-000000000001');
      expect(id, dueDateNotificationId('3f2b6c1e-0000-4000-8000-000000000001'));
      expect(id, inInclusiveRange(10000, 0x7FFFFFFE));
      expect(id,
          isNot(dueDateNotificationId('3f2b6c1e-0000-4000-8000-000000000002')));
    });

    test('is pinned, so it cannot drift between releases', () {
      // FNV-1a 32-bit of "a" is 0xe40c292c.
      expect(dueDateNotificationId('a'),
          10000 + 0xe40c292c % (0x7FFFFFFF - 10000));
    });
  });

  group('dueDateNotificationFireAt', () {
    test('is 09:00 on the due day in Asia/Kolkata', () {
      final kolkata = tz.getLocation('Asia/Kolkata');
      final fireAt =
          dueDateNotificationFireAt(dueDay(kolkata, 2026, 11, 20), kolkata);
      expect(fireAt, tz.TZDateTime(kolkata, 2026, 11, 20, 9));
    });

    test('is 09:00 on the due day in America/Los_Angeles', () {
      final la = tz.getLocation('America/Los_Angeles');
      final fireAt = dueDateNotificationFireAt(dueDay(la, 2026, 11, 20), la);
      expect(fireAt, tz.TZDateTime(la, 2026, 11, 20, 9));
    });

    test('uses the day the device now sits in when the zone has changed', () {
      // Midnight in Kolkata is the previous evening in Los Angeles; the day the
      // device is in decides, since that is the day the UI shows.
      final kolkata = tz.getLocation('Asia/Kolkata');
      final la = tz.getLocation('America/Los_Angeles');
      final fireAt =
          dueDateNotificationFireAt(dueDay(kolkata, 2026, 11, 20), la);
      expect(fireAt, tz.TZDateTime(la, 2026, 11, 19, 9));
    });
  });

  group('outcomeIdFromNotificationPayload', () {
    test('round-trips and ignores other payloads', () {
      expect(outcomeIdFromNotificationPayload(dueDateNotificationPayload('x1')),
          'x1');
      expect(outcomeIdFromNotificationPayload('focus'), isNull);
      expect(outcomeIdFromNotificationPayload('nudge:planning'), isNull);
      expect(outcomeIdFromNotificationPayload('outcome:'), isNull);
      expect(outcomeIdFromNotificationPayload(null), isNull);
    });

    test('a recorded fire instant is read back and does not alter the id', () {
      final fireAt = DateTime.utc(2026, 11, 20, 3, 30);
      final payload = dueDateNotificationPayload('x1', fireAt: fireAt);
      expect(outcomeIdFromNotificationPayload(payload), 'x1');
      expect(fireAtMillisFromNotificationPayload(payload),
          fireAt.millisecondsSinceEpoch);
      expect(fireAtMillisFromNotificationPayload('outcome:x1'), isNull);
      expect(fireAtMillisFromNotificationPayload('focus'), isNull);
    });
  });

  group('with a database', () {
    late GtdDatabase db;
    setUp(() => db = GtdDatabase(NativeDatabase.memory()));
    tearDown(() async => db.close());

    Future<void> insert(String id, {DateTime? dueDate}) =>
        db.todoDao.insertOutcome(
            id: id, title: 'Title $id', userId: 'local', dueDate: dueDate);

    Future<List<Todo>> candidates() =>
        db.todoDao.watchDueDateNotificationCandidates().first;

    test('candidates are open due-dated Outcomes; the rest are excluded',
        () async {
      final due = DateTime.utc(2026, 11, 20);
      await insert('open', dueDate: due);
      await insert('undated');
      await insert('done', dueDate: due);
      await insert('trashed', dueDate: due);
      await insert('maybe', dueDate: due);
      await db.todoDao.markDone('done');
      await db.todoDao.setIntent('trashed', Intent.trash);
      await db.todoDao.setIntent('maybe', Intent.maybe);

      expect({for (final t in await candidates()) t.id}, {'open', 'maybe'});
    });

    group('planDueDateNotifications', () {
      final kolkata = tz.getLocation('Asia/Kolkata');
      final now = tz.TZDateTime(kolkata, 2026, 11, 10, 12);

      test('keeps, but does not schedule, an Outcome whose 09:00 has passed',
          () async {
        await insert('today', dueDate: dueDay(kolkata, 2026, 11, 10));
        final plan = planDueDateNotifications(await candidates(),
            location: kolkata, now: now);
        expect(plan.toSchedule, isEmpty);
        expect(plan.keepIds, {dueDateNotificationId('today')});
      });

      test('schedules only the nearest N, soonest first', () async {
        for (var day = 5; day >= 1; day--) {
          await insert('o$day', dueDate: dueDay(kolkata, 2026, 11, 10 + day));
        }
        final plan = planDueDateNotifications(await candidates(),
            location: kolkata, now: now, maxScheduled: 3);
        expect(plan.toSchedule.map((p) => p.outcomeId), ['o1', 'o2', 'o3']);
        expect(plan.keepIds, plan.toSchedule.map((p) => p.id).toSet());
      });
    });
  });

  group('planOutcomeNotifications during a Vacation', () {
    final kolkata = tz.getLocation('Asia/Kolkata');
    final now = tz.TZDateTime(kolkata, 2026, 11, 10, 12);

    /// Away 20 Nov to 22 Nov, quiet from [startHour] on the first day to
    /// [endHour] on the day after the last.
    List<VacationSilence> vacation({int startHour = 8, int endHour = 8}) {
      final away = Vacation(
        id: 'v',
        firstDay: DateTime.utc(2026, 11, 20),
        lastDay: DateTime.utc(2026, 11, 22),
      );
      return [
        VacationSilence(
          vacation: away,
          start: tz.TZDateTime(kolkata, 2026, 11, 20, startHour),
          end: tz.TZDateTime(kolkata, 2026, 11, 23, endHour),
        ),
      ];
    }

    DueDateNotificationPlan plan(
      List<(String, int)> dueDays, {
      List<VacationSilence> silences = const [],
      int maxScheduled = kMaxScheduledDueDateNotifications,
    }) =>
        planOutcomeNotifications(
          [
            for (final (id, day) in dueDays)
              OutcomeNotificationCandidate(
                outcomeId: id,
                title: 'Title $id',
                day: dueDay(kolkata, 2026, 11, day),
              ),
          ],
          kind: dueDateNotificationKind,
          location: kolkata,
          now: now,
          maxScheduled: maxScheduled,
          silences: silences,
        );

    test('an Outcome due inside the Vacation is left out completely', () {
      final p = plan([('inside', 21)], silences: vacation());

      expect(p.toSchedule, isEmpty);
      expect(p.keepIds, isEmpty);
      expect(p.passedFireTimes, isEmpty,
          reason: 'so the reconciler cancels it whether it is pending, late '
              'or in the tray');
    });

    test('the first day is inside too when the silence starts before 09:00',
        () {
      expect(plan([('first', 20)], silences: vacation()).toSchedule, isEmpty);
    });

    test('the day back is scheduled when the silence ends before 09:00', () {
      final p = plan([('back', 23)], silences: vacation());

      expect(p.toSchedule.map((e) => e.outcomeId), ['back']);
      expect(p.toSchedule.single.fireAt,
          tz.TZDateTime(kolkata, 2026, 11, 23, 9));
    });

    test('the day back fires at the end of the silence when it ends after '
        '09:00', () {
      final p =
          plan([('back', 23)], silences: vacation(startHour: 10, endHour: 10));

      expect(p.toSchedule.single.fireAt,
          tz.TZDateTime(kolkata, 2026, 11, 23, 10),
          reason: 'otherwise the first day back would lose its reminder');
    });

    test('a reminder moved to the end of one silence is not left inside '
        'another', () {
      // Two devices each set a Vacation while apart, so both are honoured: the
      // second starts on the day the first ends.
      final second = VacationSilence(
        vacation: Vacation(
          id: 'w',
          firstDay: DateTime.utc(2026, 11, 23),
          lastDay: DateTime.utc(2026, 11, 24),
        ),
        start: tz.TZDateTime(kolkata, 2026, 11, 23, 8),
        end: tz.TZDateTime(kolkata, 2026, 11, 25, 8),
      );

      final p = plan(
        [('back', 23)],
        silences: [...vacation(startHour: 10, endHour: 10), second],
      );

      expect(p.toSchedule, isEmpty);
      expect(p.keepIds, isEmpty);
      expect(p.passedFireTimes, isEmpty,
          reason: 'the end of the first silence lies inside the second');
    });

    test('an Outcome due after the Vacation keeps its alarm', () {
      final p = plan([('after', 25)], silences: vacation());

      expect(p.toSchedule.single.fireAt,
          tz.TZDateTime(kolkata, 2026, 11, 25, 9));
    });

    test('a passed fire time inside the silence is not kept', () {
      // 09:00 on 21 Nov has passed; 12:00 now is inside the silence.
      final p = planOutcomeNotifications(
        [
          OutcomeNotificationCandidate(
            outcomeId: 'late',
            title: 'Title late',
            day: dueDay(kolkata, 2026, 11, 21),
          ),
        ],
        kind: dueDateNotificationKind,
        location: kolkata,
        now: tz.TZDateTime(kolkata, 2026, 11, 21, 12),
        silences: vacation(),
      );

      expect(p.keepIds, isEmpty);
      expect(p.passedFireTimes, isEmpty);
    });

    test('silenced Outcomes do not take the places of ones due after the '
        'Vacation', () {
      final p = plan(
        [
          for (var i = 0; i < 60; i++) ('inside$i', 21),
          for (var i = 0; i < 5; i++) ('after$i', 25),
        ],
        silences: vacation(),
      );

      expect(p.toSchedule.map((e) => e.outcomeId),
          [for (var i = 0; i < 5; i++) 'after$i']);
    });
  });
}
