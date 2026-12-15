import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart'
    show Habit, HabitCheckIn, HabitInactivePeriod;
import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/models/habit_progress.dart';

// Calendar used throughout: Monday 2026-11-02 starts a week; Monday
// 2026-11-16 is a week start too.
final habitRow = Habit(
  id: 'habit-1',
  userId: 'user-1',
  title: 'Read',
  anchorKind: 'none',
  createdAt: '2026-11-02T09:00:00.000Z',
);

var _sequence = 0;

HabitCommitment commitment({
  String id = 'c1',
  required String chosenOn,
  DateTime? createdAt,
  HabitRepeatKind repeatKind = HabitRepeatKind.everyDay,
  List<int>? chosenWeekdays,
  int? timesPerPeriod,
  int? intervalDays,
  String? unitLabel,
  double? dailyTargetAmount,
  String? startsOn,
}) {
  return HabitCommitment(
    id: id,
    habitId: 'habit-1',
    chosenOn: chosenOn,
    createdAt: createdAt ?? DateTime.utc(2026, 11, 2, 9, 0, _sequence++),
    repeatKind: repeatKind,
    chosenWeekdays: chosenWeekdays,
    timesPerPeriod: timesPerPeriod,
    intervalDays: intervalDays,
    unitLabel: unitLabel,
    dailyTargetAmount: dailyTargetAmount,
    startsOn: startsOn,
  );
}

HabitCheckIn checkIn(String day, {double? amount}) => HabitCheckIn(
      id: 'ci-${_sequence++}',
      userId: 'user-1',
      habitId: 'habit-1',
      countsForDay: day,
      checkedInAt: '${day}T12:00:00.000Z',
      measuredAmount: amount,
    );

HabitInactivePeriod inactive(String kind, String startsOn, String? endsBefore) =>
    HabitInactivePeriod(
      id: 'ip-${_sequence++}',
      userId: 'user-1',
      habitId: 'habit-1',
      kind: kind,
      startsOn: startsOn,
      endsBefore: endsBefore,
    );

HabitHistory history(
  List<HabitCommitment> commitments, {
  List<HabitCheckIn> checkIns = const [],
  List<HabitInactivePeriod> inactivePeriods = const [],
}) =>
    HabitHistory(
      habit: habitRow,
      commitments: commitments,
      checkIns: checkIns,
      inactivePeriods: inactivePeriods,
    );

DateTime day(int month, int dayOfMonth) => DateTime.utc(2026, month, dayOfMonth);

List<HabitUnitResult> results(List<HabitJudgedUnit> units) =>
    [for (final unit in units) unit.result];


String key(int month, int dayOfMonth) =>
    '2026-${month.toString().padLeft(2, '0')}-${dayOfMonth.toString().padLeft(2, '0')}';

/// Check-ins on every day from [fromDay] to [toDay] (November), bar [except].
List<HabitCheckIn> everyDayCheckIns(int fromDay, int toDay,
        {Set<int> except = const {}}) =>
    [
      for (var d = fromDay; d <= toDay; d++)
        if (!except.contains(d)) checkIn(key(11, d)),
    ];

void main() {
  final today = day(11, 20); // a Friday

  group('streaks', () {
    test('an unfinished today does not break the streak (6.3)', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 19)),
          today);
      expect(progress.mainStreakKind, HabitUnitKind.day);
      expect(progress.currentStreak, 18);
      expect(progress.bestStreak, 18);
      expect(progress.brokenStreakLength, isNull);
      expect(progress.todayState, HabitTodayState.notYet);
    });

    test('a done today adds to the streak', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 20)),
          today);
      expect(progress.currentStreak, 19);
      expect(progress.todayState, HabitTodayState.done);
    });

    test('a miss ends the streak; best keeps the longer earlier run', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 19, except: {11, 17})),
          today);
      // Done 2-10 (9), miss 11, done 12-16 (5), miss 17, done 18-19 (2).
      expect(progress.currentStreak, 2);
      expect(progress.bestStreak, 9);
    });

    test('a pause skips days without breaking the streak (AC 4)', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 19, except: {10, 11, 12}),
              inactivePeriods: [inactive('paused', '2026-11-10', '2026-11-13')]),
          today);
      // 18 days, 3 of them paused and so not counted.
      expect(progress.currentStreak, 15);
      expect(progress.bestStreak, 15);
      expect(progress.brokenStreakLength, isNull);
    });

    test('a day streak counts done due days, across every_day then '
        'chosen_weekdays (6.3)', () {
      final progress = computeHabitProgress(
          history([
            commitment(id: 'daily', chosenOn: '2026-11-02'),
            commitment(
                id: 'weekdays',
                chosenOn: '2026-11-10',
                repeatKind: HabitRepeatKind.chosenWeekdays,
                chosenWeekdays: [DateTime.monday, DateTime.wednesday, DateTime.friday]),
          ], checkIns: [
            ...everyDayCheckIns(2, 9),
            checkIn(key(11, 11)),
            checkIn(key(11, 13)),
            checkIn(key(11, 16)),
            checkIn(key(11, 18)),
          ]),
          today);
      // 8 daily days, then Wed 11, Fri 13, Mon 16, Wed 18; Tue and Thu are
      // rest days. Friday 20 is still open.
      expect(progress.mainStreakKind, HabitUnitKind.day);
      expect(progress.currentStreak, 12);
      expect(progress.bestStreak, 12);
    });

    test('a streak resets across every_day then times_per_week (6.3)', () {
      final progress = computeHabitProgress(
          history([
            commitment(id: 'daily', chosenOn: '2026-11-02'),
            commitment(
                id: 'weekly',
                chosenOn: '2026-11-09',
                repeatKind: HabitRepeatKind.timesPerWeek,
                timesPerPeriod: 3),
          ], checkIns: [
            ...everyDayCheckIns(2, 8),
            checkIn(key(11, 9)),
            checkIn(key(11, 11)),
            checkIn(key(11, 13)),
            checkIn(key(11, 17)),
          ]),
          today);
      expect(progress.mainStreakKind, HabitUnitKind.week);
      // Week of the 9th met (3 of 3); the week of the 16th is still open.
      expect(progress.currentStreak, 1);
      expect(progress.bestStreak, 1);
      expect(progress.periodCount, 1);
      expect(progress.periodTarget, 3);
      expect(progress.todayState, HabitTodayState.notYet);
    });
  });

  group('broken streak', () {
    test('is the length the latest miss ended (6.4)', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 18)),
          today);
      // Yesterday (19) was missed after 17 done days; today is still open.
      expect(progress.currentStreak, 0);
      expect(progress.bestStreak, 17);
      expect(progress.brokenStreakLength, 17);
    });

    test('is null once a later unit is done', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 19, except: {19})),
          today);
      expect(progress.brokenStreakLength, 17);
      final recovered = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 20, except: {19})),
          today);
      expect(recovered.brokenStreakLength, isNull);
    });

    test('is null when no streak stood before the miss', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 10)),
          today);
      // 11-19 missed, but 11-18 was missed before it: run length was 0.
      expect(progress.brokenStreakLength, isNull);
    });

    test('is not reset by a skipped unit after the miss', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 16),
              inactivePeriods: [inactive('paused', '2026-11-18', '2026-11-20')]),
          today);
      // 17 missed after 15 done; 18 and 19 paused (skipped).
      expect(progress.brokenStreakLength, 15);
    });
  });

  group('rates', () {
    test('a day-based Habit uses 7, 30 and 90 days; done over done+missed '
        '(6.5)', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 19, except: {16})),
          today);
      expect([for (final rate in progress.rates) rate.windowLength],
          [7, 30, 90]);
      // Window 14..19: 5 done, 1 missed. Today is open and left out.
      expect(progress.rates[0].value, closeTo(5 / 6, 1e-9));
      expect(progress.rates[1].value, closeTo(17 / 18, 1e-9));
      expect(progress.rates[2].value, closeTo(17 / 18, 1e-9));
    });

    test('paused days are left out of the rate (AC 6)', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              checkIns: everyDayCheckIns(2, 19, except: {10, 11, 12}),
              inactivePeriods: [inactive('paused', '2026-11-10', '2026-11-13')]),
          today);
      expect(progress.rates[0].value, 1.0);
      expect(progress.rates[1].value, 1.0);
    });

    test('is null when there is nothing to count', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-20')]), today);
      for (final rate in progress.rates) {
        expect(rate.value, isNull);
      }
      expect(progress.currentStreak, 0);
    });

    test('a weekly Habit uses finished weeks: sum of min(count, N) over '
        'sum of N', () {
      final progress = computeHabitProgress(
          history([
            commitment(
                chosenOn: '2026-11-02',
                repeatKind: HabitRepeatKind.timesPerWeek,
                timesPerPeriod: 3)
          ], checkIns: [
            checkIn(key(11, 2)),
            checkIn(key(11, 4)),
            checkIn(key(11, 6)),
            checkIn(key(11, 6)),
            checkIn(key(11, 10)),
          ]),
          today);
      expect([for (final rate in progress.rates) rate.windowLength],
          [4, 12, 26]);
      // Week of the 2nd: 4 check-ins, counts as 3 of 3. Week of the 9th: 1 of
      // 3. The open week of the 16th is left out.
      expect(progress.rates[0].value, closeTo(4 / 6, 1e-9));
      expect(progress.currentStreak, 0);
      expect(progress.bestStreak, 1);
    });
  });

  group('an N-times-a-month Habit', () {
    String monthDay(int month, int dayOfMonth) => key(month, dayOfMonth);

    test('streaks and 1/3/6-month rates over finished months (AC 6)', () {
      // 2 a month since May. May, Jun, Jul met; Aug paused; Sep 1 of 2
      // (missed); Oct met; the open month (Nov) already has 2 Check-ins.
      final progress = computeHabitProgress(
          history([
            commitment(
                chosenOn: '2026-05-01',
                repeatKind: HabitRepeatKind.timesPerMonth,
                timesPerPeriod: 2)
          ], checkIns: [
            checkIn(monthDay(5, 3)), checkIn(monthDay(5, 20)),
            checkIn(monthDay(6, 3)), checkIn(monthDay(6, 20)),
            checkIn(monthDay(7, 3)), checkIn(monthDay(7, 20)),
            checkIn(monthDay(9, 5)),
            checkIn(monthDay(10, 3)), checkIn(monthDay(10, 4)),
            checkIn(monthDay(11, 2)), checkIn(monthDay(11, 3)),
          ], inactivePeriods: [
            inactive('paused', '2026-08-01', '2026-09-01'),
          ]),
          today);
      expect([for (final rate in progress.rates) rate.windowLength],
          [1, 3, 6]);
      // Oct: 2/2. Aug skipped, Sep 1/2, Oct 2/2: 3/4. May..Oct without Aug:
      // 2+2+2+1+2 of 10.
      expect(progress.rates[0].value, closeTo(1.0, 1e-9));
      expect(progress.rates[1].value, closeTo(3 / 4, 1e-9));
      expect(progress.rates[2].value, closeTo(9 / 10, 1e-9));
      // Sep was missed, so only October counts; November is still open.
      expect(progress.currentStreak, 1);
      // May, Jun, Jul; the paused August is passed over but Sep ends it.
      expect(progress.bestStreak, 3);
    });
  });

  group('a start date', () {
    final today = day(11, 20); // a Friday

    test('a Habit that starts in the future is not due today (AC 1)', () {
      final habit = history([commitment(
          chosenOn: '2026-11-20',
          repeatKind: HabitRepeatKind.everyNDays,
          intervalDays: 5,
          startsOn: '2026-11-23')]);

      final progress = computeHabitProgress(habit, today);
      expect(progress.todayState, HabitTodayState.notDue);
      expect(progress.currentStreak, 0);
      expect(judgeUnits(habit, today), isEmpty);
    });

    test('a monthly Habit that starts on the 5th of next month is not due '
        'this month (AC 2)', () {
      final habit = history([commitment(
          chosenOn: '2026-11-25',
          repeatKind: HabitRepeatKind.timesPerMonth,
          timesPerPeriod: 1,
          startsOn: '2026-12-05')]);
      final now = DateTime.utc(2026, 11, 25);

      expect(computeHabitProgress(habit, now).todayState, HabitTodayState.notDue);
      expect(judgeUnits(habit, now), isEmpty);

      // From the 5th of December the period runs to the 4th of January.
      final units = judgeUnits(habit, DateTime.utc(2026, 12, 6));
      expect(units.single.firstDay, DateTime.utc(2026, 12, 5));
      expect(units.single.lastDay, DateTime.utc(2026, 12, 6));
    });

    test('a weekly Habit with a Wednesday start date judges each week '
        'Wednesday to Tuesday (AC 3)', () {
      // 2026-10-14 is a Wednesday. The first week is missed, the four after
      // it are met.
      final habit = history([
        commitment(
            chosenOn: '2026-10-14',
            repeatKind: HabitRepeatKind.timesPerWeek,
            timesPerPeriod: 3,
            startsOn: '2026-10-14')
      ], checkIns: [
        checkIn(key(10, 21)), checkIn(key(10, 23)), checkIn(key(10, 26)),
        checkIn(key(10, 28)), checkIn(key(10, 30)), checkIn(key(11, 2)),
        checkIn(key(11, 4)), checkIn(key(11, 6)), checkIn(key(11, 9)),
        checkIn(key(11, 11)), checkIn(key(11, 13)), checkIn(key(11, 16)),
      ]);

      final units = judgeUnits(habit, today);
      expect([for (final unit in units) unit.firstDay], [
        DateTime.utc(2026, 10, 14),
        DateTime.utc(2026, 10, 21),
        DateTime.utc(2026, 10, 28),
        DateTime.utc(2026, 11, 4),
        DateTime.utc(2026, 11, 11),
        DateTime.utc(2026, 11, 18),
      ]);
      expect([for (final unit in units) unit.lastDay], [
        DateTime.utc(2026, 10, 20),
        DateTime.utc(2026, 10, 27),
        DateTime.utc(2026, 11, 3),
        DateTime.utc(2026, 11, 10),
        DateTime.utc(2026, 11, 17),
        DateTime.utc(2026, 11, 20),
      ]);

      final progress = computeHabitProgress(habit, today);
      expect(progress.currentStreak, 4);
      expect(progress.bestStreak, 4);
      // The four-week window opens on a Wednesday, so the missed week before
      // it is outside the window.
      expect(progress.rates[0].value, closeTo(1.0, 1e-9));
    });

    test('a new start date governs from its own day and leaves the earlier '
        'units alone (AC 4)', () {
      final habit = history([
        commitment(
            id: 'c1',
            chosenOn: '2026-11-02',
            repeatKind: HabitRepeatKind.timesPerWeek,
            timesPerPeriod: 3),
        commitment(
            id: 'c2',
            chosenOn: '2026-11-25',
            createdAt: DateTime.utc(2026, 11, 25, 9),
            repeatKind: HabitRepeatKind.timesPerWeek,
            timesPerPeriod: 3,
            startsOn: '2026-11-25'),
      ], checkIns: [
        checkIn(key(11, 2)), checkIn(key(11, 4)), checkIn(key(11, 6)),
        checkIn(key(11, 9)), checkIn(key(11, 11)), checkIn(key(11, 13)),
        checkIn(key(11, 16)), checkIn(key(11, 18)), checkIn(key(11, 20)),
      ]);
      final now = DateTime.utc(2026, 11, 25); // a Wednesday

      final units = judgeUnits(habit, now);
      expect([for (final unit in units) unit.firstDay], [
        DateTime.utc(2026, 11, 2),
        DateTime.utc(2026, 11, 9),
        DateTime.utc(2026, 11, 16),
        DateTime.utc(2026, 11, 23),
        DateTime.utc(2026, 11, 25),
      ]);
      expect([for (final unit in units) unit.lastDay], [
        DateTime.utc(2026, 11, 8),
        DateTime.utc(2026, 11, 15),
        DateTime.utc(2026, 11, 22),
        DateTime.utc(2026, 11, 24),
        DateTime.utc(2026, 11, 25),
      ]);
      // The week cut short by the new rule is neither met nor missed.
      expect(units[3].isPartial, isTrue);
      expect(units[3].result, HabitUnitResult.skipped);

      final progress = computeHabitProgress(habit, now);
      expect(progress.currentStreak, 3);
      expect(progress.bestStreak, 3);
    });
  });

  group('decimal amounts', () {
    test('0.7 + 0.1 reaches a target of 0.8 and 0.1 + 0.2 is not over 0.3', () {
      HabitProgress progressFor(double target, List<double> amounts) =>
          computeHabitProgress(
              history([
                commitment(
                    chosenOn: '2026-11-20',
                    unitLabel: 'l',
                    dailyTargetAmount: target)
              ], checkIns: [
                for (final amount in amounts) checkIn(key(11, 20), amount: amount)
              ]),
              today);

      final reached = progressFor(0.8, [0.7, 0.1]);
      expect(reached.todayState, HabitTodayState.done);
      final exact = progressFor(0.3, [0.1, 0.2]);
      expect(exact.isOverTarget, isFalse);
      expect(exact.todayState, HabitTodayState.done);
    });

    test('a tiny target is not reached with no Check-ins', () {
      final progress = computeHabitProgress(
          history([
            commitment(
                chosenOn: '2026-11-20', unitLabel: 'l', dailyTargetAmount: 1e-10)
          ]),
          today);
      expect(progress.todayState, isNot(HabitTodayState.done));
    });

    test('an accepted shortfall does not complete the target', () {
      final progress = computeHabitProgress(
          history([
            commitment(
                chosenOn: '2026-11-20', unitLabel: 'l', dailyTargetAmount: 0.8)
          ], checkIns: [
            checkIn(key(11, 20), amount: 0.7999999)
          ]),
          today);
      expect(progress.todayState, HabitTodayState.notYet);
    });

    test('a very large finite amount is over the target without throwing', () {
      final progress = computeHabitProgress(
          history([
            commitment(
                chosenOn: '2026-11-20', unitLabel: 'l', dailyTargetAmount: 8)
          ], checkIns: [
            checkIn(key(11, 20), amount: 1e303)
          ]),
          today);
      expect(progress.todayState, HabitTodayState.done);
      expect(progress.isOverTarget, isTrue);
    });
  });

  group('streak across a change of unit kind', () {
    test('a skipped weekly unit still ends the daily streak', () {
      final progress = computeHabitProgress(
          history([
            commitment(id: 'a', chosenOn: '2026-11-02'),
            commitment(
                id: 'b',
                chosenOn: '2026-11-09',
                repeatKind: HabitRepeatKind.timesPerWeek,
                timesPerPeriod: 3),
            commitment(id: 'c', chosenOn: '2026-11-12'),
          ], checkIns: [
            for (var d = 2; d <= 8; d++) checkIn(key(11, d)),
            for (var d = 12; d <= 19; d++) checkIn(key(11, d)),
          ]),
          today);
      // Nov 12-19 is eight done days; the earlier seven must not join them.
      expect(progress.currentStreak, 8);
    });
  });

  group('today', () {
    test('measurable: total, target, unit and over-target (6.6)', () {
      final progress = computeHabitProgress(
          history([
            commitment(
                chosenOn: '2026-11-02',
                unitLabel: 'pages',
                dailyTargetAmount: 10)
          ], checkIns: [
            checkIn(key(11, 20), amount: 8),
            checkIn(key(11, 20), amount: 5),
          ]),
          today);
      expect(progress.todayTotalAmount, 13);
      expect(progress.targetAmount, 10);
      expect(progress.unitLabel, 'pages');
      expect(progress.isOverTarget, isTrue);
      expect(progress.todayState, HabitTodayState.done);
    });

    test('measurable below the target is not done, and not over', () {
      final progress = computeHabitProgress(
          history([
            commitment(
                chosenOn: '2026-11-02',
                unitLabel: 'pages',
                dailyTargetAmount: 10)
          ], checkIns: [checkIn(key(11, 20), amount: 4)]),
          today);
      expect(progress.todayTotalAmount, 4);
      expect(progress.isOverTarget, isFalse);
      expect(progress.todayState, HabitTodayState.notYet);
    });

    test('a binary Habit exposes no amounts', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')]), today);
      expect(progress.todayTotalAmount, isNull);
      expect(progress.targetAmount, isNull);
      expect(progress.unitLabel, isNull);
    });

    test('is paused when a pause covers today', () {
      final progress = computeHabitProgress(
          history([commitment(chosenOn: '2026-11-02')],
              inactivePeriods: [inactive('paused', '2026-11-19', null)]),
          today);
      expect(progress.todayState, HabitTodayState.paused);
    });

    test('is notDue on a rest day', () {
      final progress = computeHabitProgress(
          history([
            commitment(
                chosenOn: '2026-11-02',
                repeatKind: HabitRepeatKind.chosenWeekdays,
                chosenWeekdays: [DateTime.monday])
          ]),
          today);
      expect(progress.todayState, HabitTodayState.notDue);
    });

    test('a weekly Habit is notDue once its week is met, done with a '
        'Check-in today', () {
      final weekly = commitment(
          chosenOn: '2026-11-02',
          repeatKind: HabitRepeatKind.timesPerWeek,
          timesPerPeriod: 2);
      final met = computeHabitProgress(
          history([weekly],
              checkIns: [checkIn(key(11, 16)), checkIn(key(11, 17))]),
          today);
      expect(met.todayState, HabitTodayState.notDue);
      expect(met.periodCount, 2);
      final withToday = computeHabitProgress(
          history([weekly], checkIns: [checkIn(key(11, 16)), checkIn(key(11, 20))]),
          today);
      expect(withToday.todayState, HabitTodayState.done);
    });

    test('no commitment gives an empty progress', () {
      final progress = computeHabitProgress(history([]), today);
      expect(progress.currentStreak, 0);
      expect(progress.bestStreak, 0);
      expect(progress.todayState, HabitTodayState.notDue);
    });
  });
}
