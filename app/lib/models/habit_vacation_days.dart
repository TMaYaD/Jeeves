/// The Vacation days the Habit streak engine reads.
///
/// A Vacation is stored as days; the Habits are never given a pause. This file
/// turns the stored Vacations — past ones included — into the day keys the
/// engine takes, so a day away is neither kept nor missed, a Check-in made on
/// it still counts, and a Habit the user paused by hand keeps its own pause.
///
/// Vocabulary: `Vacation` in CONTEXT.md; what goes quiet in
/// docs/CEREMONIES.md.
library;

import 'habit_commitment.dart' show habitDayKey;
import 'vacation.dart';

/// The most days one Vacation may add to the set.
///
/// A synced row with a far-off last day would otherwise build millions of
/// keys on every rebuild. The bound is the same walk the Habit reminder
/// planner uses, so a real Vacation is never cut short.
const int kMaxHabitVacationDays = 400;

/// The day keys (`yyyy-MM-dd`) every Vacation in [vacations] covers.
///
/// A Vacation covers its first day to its last day, both included. When it was
/// ended early, the days stop the day before the day it was ended on. Days are
/// built with the [DateTime] constructor, never by adding 24 hours, so a clock
/// change cannot shift one. Overlapping Vacations merge into one set. One
/// Vacation adds at most [kMaxHabitVacationDays] days.
Set<String> habitVacationDayKeys(Iterable<Vacation> vacations) {
  final keys = <String>{};
  for (final vacation in vacations) {
    var lastDay = vacation.lastDay;
    final endedEarlyAt = vacation.endedEarlyAt;
    if (endedEarlyAt != null) {
      final endedOn = endedEarlyAt.toLocal();
      final dayBefore = DateTime.utc(
          endedOn.year, endedOn.month, endedOn.day - 1);
      if (dayBefore.isBefore(lastDay)) lastDay = dayBefore;
    }
    var days = 0;
    for (var day = vacation.firstDay;
        !day.isAfter(lastDay) && days < kMaxHabitVacationDays;
        day = DateTime.utc(day.year, day.month, day.day + 1)) {
      keys.add(habitDayKey(day));
      days++;
    }
  }
  return keys;
}
