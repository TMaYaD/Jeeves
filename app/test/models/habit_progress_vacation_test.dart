/// A Habit across a Vacation: the days away neither keep nor break a streak
/// and stay out of the rates, and a Check-in made while away still counts.
///
/// Pure, like the engine it reads: histories are hand-built and the Vacation
/// arrives as day keys.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart'
    show Habit, HabitCheckIn, HabitInactivePeriod;
import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/models/habit_for_day.dart';
import 'package:jeeves/models/habit_for_day_facts.dart';
import 'package:jeeves/models/habit_progress.dart';

// Calendar used throughout: Monday 2026-11-02 starts a week; Friday
// 2026-11-20 is the "later" today some tests use.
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
  HabitRepeatKind repeatKind = HabitRepeatKind.everyDay,
  List<int>? chosenWeekdays,
  int? timesPerPeriod,
  int? intervalDays,
}) =>
    HabitCommitment(
      id: id,
      habitId: 'habit-1',
      chosenOn: chosenOn,
      createdAt: DateTime.utc(2026, 11, 2, 9, 0, _sequence++),
      repeatKind: repeatKind,
      chosenWeekdays: chosenWeekdays,
      timesPerPeriod: timesPerPeriod,
      intervalDays: intervalDays,
    );

HabitCheckIn checkIn(String day) => HabitCheckIn(
      id: 'ci-${_sequence++}',
      userId: 'user-1',
      habitId: 'habit-1',
      countsForDay: day,
      checkedInAt: '${day}T12:00:00.000Z',
    );

HabitInactivePeriod pause(String startsOn, String? endsBefore) =>
    HabitInactivePeriod(
      id: 'ip-${_sequence++}',
      userId: 'user-1',
      habitId: 'habit-1',
      kind: 'paused',
      startsOn: startsOn,
      endsBefore: endsBefore,
    );

DateTime day(int dayOfMonth) => DateTime.utc(2026, 11, dayOfMonth);

String key(int dayOfMonth) =>
    '2026-11-${dayOfMonth.toString().padLeft(2, '0')}';

/// Every day key from [fromDay] to [toDay] (November), both included.
Set<String> away(int fromDay, int toDay) => {
      for (var d = fromDay; d <= toDay; d++) key(d),
    };

List<HabitCheckIn> checkInsOn(Iterable<int> days) =>
    [for (final d in days) checkIn(key(d))];

HabitHistory history(
  List<HabitCommitment> commitments, {
  List<HabitCheckIn> checkIns = const [],
  List<HabitInactivePeriod> inactivePeriods = const [],
  Set<String> vacationDays = const {},
}) =>
    HabitHistory(
      habit: habitRow,
      commitments: commitments,
      checkIns: checkIns,
      inactivePeriods: inactivePeriods,
    ).withVacationDays(vacationDays);

double? rateOf(HabitProgress progress, int windowLength) =>
    progress.rates.firstWhere((rate) => rate.windowLength == windowLength).value;

void main() {
  group('a daily Habit across a Vacation', () {
    test('the streak survives ten days away and continues from the next '
        'Check-in', () {
      final withVacation = history(
        [commitment(chosenOn: '2026-11-02')],
        checkIns: checkInsOn([2, 3, 4, 5, 6]),
        vacationDays: away(7, 16),
      );
      final dayBack = computeHabitProgress(withVacation, day(17));
      expect(dayBack.currentStreak, 5);
      expect(dayBack.bestStreak, 5);
      expect(dayBack.brokenStreakLength, isNull);
      expect(dayBack.todayState, HabitTodayState.notYet);

      final checkedIn = history(
        [commitment(chosenOn: '2026-11-02')],
        checkIns: [...checkInsOn([2, 3, 4, 5, 6]), checkIn(key(17))],
        vacationDays: away(7, 16),
      );
      final afterCheckIn = computeHabitProgress(checkedIn, day(17));
      expect(afterCheckIn.currentStreak, 6);
      expect(afterCheckIn.todayState, HabitTodayState.done);
    });

    test('a Check-in on a Vacation day extends the streak', () {
      final progress = computeHabitProgress(
        history(
          [commitment(chosenOn: '2026-11-02')],
          checkIns: checkInsOn([2, 3, 4, 5, 6, 9]),
          vacationDays: away(7, 16),
        ),
        day(17),
      );
      expect(progress.currentStreak, 6);
      expect(progress.bestStreak, 6);
    });

    test('a miss after the Vacation still breaks the streak', () {
      final progress = computeHabitProgress(
        history(
          [commitment(chosenOn: '2026-11-02')],
          checkIns: checkInsOn([2, 3, 4, 5, 6]),
          vacationDays: away(7, 16),
        ),
        day(18),
      );
      expect(progress.currentStreak, 0);
      expect(progress.brokenStreakLength, 5);
    });

    test('the Vacation days are in neither part of a rate', () {
      // The 7-day window is 11..17: three missed days, three away days and
      // today, which is not settled yet.
      final progress = computeHabitProgress(
        history(
          [commitment(chosenOn: '2026-11-02')],
          vacationDays: away(14, 16),
        ),
        day(17),
      );
      expect(rateOf(progress, 7), 0);
      expect(rateOf(progress, 30), 0);
    });

    test('a Check-in while away is in both parts of a rate', () {
      final progress = computeHabitProgress(
        history(
          [commitment(chosenOn: '2026-11-02')],
          checkIns: checkInsOn([15]),
          vacationDays: away(14, 16),
        ),
        day(17),
      );
      // 11, 12, 13 missed; 14 and 16 away; 15 done.
      expect(rateOf(progress, 7), closeTo(1 / 4, 1e-12));
    });

    test('a window of nothing but away days has no rate', () {
      final progress = computeHabitProgress(
        history(
          [commitment(chosenOn: '2026-11-02')],
          vacationDays: away(11, 16),
        ),
        day(17),
      );
      expect(rateOf(progress, 7), isNull);
    });
  });

  group('the other day-based kinds', () {
    test('chosen weekdays run through a Vacation', () {
      // Mondays and Wednesdays: the 2nd, 4th, 9th, 11th, 16th and 18th.
      // A Vacation covers the 9th to the 13th.
      final progress = computeHabitProgress(
        history(
          [
            commitment(
              chosenOn: '2026-11-02',
              repeatKind: HabitRepeatKind.chosenWeekdays,
              chosenWeekdays: [1, 3],
            ),
          ],
          checkIns: checkInsOn([2, 4]),
          vacationDays: away(9, 13),
        ),
        day(16), // a Monday: due today, not yet
      );
      expect(progress.currentStreak, 2);
      expect(progress.brokenStreakLength, isNull);
    });

    test('every N days runs through a Vacation', () {
      // Due on the 2nd, 5th, 8th, 11th, 14th, 17th. The 8th, the 11th and
      // the 14th are away.
      final progress = computeHabitProgress(
        history(
          [
            commitment(
              chosenOn: '2026-11-02',
              repeatKind: HabitRepeatKind.everyNDays,
              intervalDays: 3,
            ),
          ],
          checkIns: checkInsOn([2, 5]),
          vacationDays: away(8, 14),
        ),
        day(17),
      );
      expect(progress.currentStreak, 2);
      expect(progress.brokenStreakLength, isNull);
    });
  });

  group('three times a week', () {
    final weekly = commitment(
      chosenOn: '2026-11-02',
      repeatKind: HabitRepeatKind.timesPerWeek,
      timesPerPeriod: 3,
    );

    test('a week with away days that reached N is met, and the streak runs '
        'through it', () {
      // Week of the 2nd: the 4th and the 5th are away.
      final withVacation = history(
        [weekly],
        checkIns: checkInsOn([2, 3, 6, 9, 10, 11]),
        vacationDays: away(4, 5),
      );
      final units = judgeUnits(withVacation, day(20));
      expect(units.first.result, HabitUnitResult.met);
      expect(units.first.isPartial, isTrue);
      expect(units[1].result, HabitUnitResult.met);
      expect(computeHabitProgress(withVacation, day(20)).currentStreak, 2);
    });

    test('a week with away days that fell short is skipped, never missed', () {
      final withVacation = history(
        [weekly],
        checkIns: checkInsOn([2, 3, 9, 10, 11]),
        vacationDays: away(4, 5),
      );
      final units = judgeUnits(withVacation, day(20));
      expect(units.first.result, HabitUnitResult.skipped);
      expect(units.first.isPartial, isTrue);
      expect(computeHabitProgress(withVacation, day(20)).currentStreak, 1);
      expect(computeHabitProgress(withVacation, day(20)).brokenStreakLength,
          isNull);
    });

    test('a Check-in on an away day counts towards N', () {
      final withVacation = history(
        [weekly],
        checkIns: checkInsOn([2, 3, 5]),
        vacationDays: away(4, 5),
      );
      expect(judgeUnits(withVacation, day(20)).first.result,
          HabitUnitResult.met);
    });
  });

  group('today on a Vacation day', () {
    final daily = [commitment(chosenOn: '2026-11-02')];

    test('is away when nothing is checked in', () {
      final progress = computeHabitProgress(
        history(daily, vacationDays: away(20, 23)),
        day(20),
      );
      expect(progress.todayState, HabitTodayState.away);
    });

    test('is done with a Check-in', () {
      final progress = computeHabitProgress(
        history(daily, checkIns: checkInsOn([20]), vacationDays: away(20, 23)),
        day(20),
      );
      expect(progress.todayState, HabitTodayState.done);
    });

    test('is paused when the user also paused the Habit by hand', () {
      final progress = computeHabitProgress(
        history(daily,
            inactivePeriods: [pause('2026-11-19', null)],
            vacationDays: away(20, 23)),
        day(20),
      );
      expect(progress.todayState, HabitTodayState.paused);
    });

    test('is away for a weekly Habit whose period is still open', () {
      final progress = computeHabitProgress(
        history(
          [
            commitment(
              chosenOn: '2026-11-02',
              repeatKind: HabitRepeatKind.timesPerWeek,
              timesPerPeriod: 3,
            ),
          ],
          vacationDays: away(20, 23),
        ),
        day(20),
      );
      expect(progress.todayState, HabitTodayState.away);
    });
  });

  group('a Habit that is not due today', () {
    // Mondays and Wednesdays: 2 November 2026 is a Monday, 3 November a
    // Tuesday.
    final twiceAWeek = [
      commitment(
        chosenOn: '2026-11-02',
        repeatKind: HabitRepeatKind.chosenWeekdays,
        chosenWeekdays: [1, 3],
      ),
    ];

    test('stays not due when a Check-in landed on the off day', () {
      final h = history(twiceAWeek, checkIns: checkInsOn([2, 3]));
      final progress = computeHabitProgress(h, day(3));
      expect(progress.todayState, HabitTodayState.notDue);
      expect(
        isHabitForDay(
          habitForDayFactsOf(h, progress, day(3)),
          day: day(3),
        ),
        isFalse,
      );
    });

    test('stays not due on an off day that is also a Vacation day', () {
      final progress = computeHabitProgress(
        history(twiceAWeek, checkIns: checkInsOn([2, 3]), vacationDays: away(3, 3)),
        day(3),
      );
      expect(progress.todayState, HabitTodayState.notDue);
    });

    test('is away on an off day that is a Vacation day without a Check-in', () {
      final progress = computeHabitProgress(
        history(twiceAWeek, checkIns: checkInsOn([2]), vacationDays: away(3, 3)),
        day(3),
      );
      expect(progress.todayState, HabitTodayState.away);
    });
  });

  group('a Habit paused by hand over the same days', () {
    test('keeps its skipped days and still ignores its Check-ins', () {
      final progress = computeHabitProgress(
        history(
          [commitment(chosenOn: '2026-11-02')],
          checkIns: checkInsOn([2, 3, 4, 5, 6, 9]),
          inactivePeriods: [pause('2026-11-07', '2026-11-17')],
        ),
        day(17),
      );
      expect(progress.currentStreak, 5);
      expect(progress.todayState, HabitTodayState.notYet);
      final units = judgeUnits(
        history(
          [commitment(chosenOn: '2026-11-02')],
          inactivePeriods: [pause('2026-11-07', '2026-11-17')],
        ),
        day(17),
      );
      expect(
        units.where((unit) => unit.firstDay == day(9)).single.result,
        HabitUnitResult.skipped,
      );
    });
  });

  group('withVacationDays', () {
    test('returns a copy and leaves the original alone', () {
      final original = HabitHistory(
        habit: habitRow,
        commitments: [commitment(chosenOn: '2026-11-02')],
      );
      final copy = original.withVacationDays(away(7, 16));
      expect(original.vacationDays, isEmpty);
      expect(copy.vacationDays, away(7, 16));
      expect(() => copy.vacationDays.add('2026-11-30'),
          throwsUnsupportedError);
    });
  });
}
