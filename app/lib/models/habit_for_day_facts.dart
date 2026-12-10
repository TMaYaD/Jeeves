/// The facts the "is this Habit for this day" rule needs, taken from the
/// store's history for a Habit.
///
/// The rule itself runs without the store (see `habit_for_day.dart`); this is
/// the one place that reads the store to fill the rule's inputs in. The
/// arrival snapshot carries the same facts, so the foreground and the
/// background judge a Habit by one rule.
library;

import 'habit_commitment.dart' show habitDayKey;
import 'habit_for_day.dart';
import 'habit_progress.dart';

/// Whether a stretch of days the Habit is not asked for reaches past
/// [todayKey]. A stretch with no end reaches past every day.
bool _reachesPastToday(String? endsBefore, String todayKey) =>
    endsBefore == null || endsBefore.compareTo(todayKey) > 0;

/// The facts about the Habit in [history] on [today].
///
/// Only what can still matter on [today] or on a later day is kept: the
/// stretches of days the Habit is not asked for that reach past [today], and
/// the days it was checked in or is on Vacation from [today] on. The
/// commitments are all of them — a commitment's own start depends on the ones
/// before it, so trimming the list could pick the wrong commitment.
HabitForDayFacts habitForDayFactsOf(
  HabitHistory history,
  HabitProgress todayProgress,
  DateTime today,
) {
  final todayKey = habitDayKey(today);
  return HabitForDayFacts(
    todayKey: todayKey,
    openToday: todayProgress.todayState == HabitTodayState.notYet,
    periodCountToday: todayProgress.periodCount,
    commitments: history.commitments,
    inactiveSpans: [
      for (final period in history.inactivePeriods)
        if (_reachesPastToday(period.endsBefore, todayKey))
          (startsOn: period.startsOn, endsBefore: period.endsBefore),
    ],
    checkInDayKeys: {
      for (final checkIn in history.checkIns)
        if (checkIn.countsForDay.compareTo(todayKey) >= 0) checkIn.countsForDay,
    },
    vacationDayKeys: {
      for (final day in history.vacationDays)
        if (day.compareTo(todayKey) >= 0) day,
    },
  );
}
