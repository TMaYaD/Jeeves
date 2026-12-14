/// Day and period arithmetic for Habits.
///
/// A day is a UTC calendar day (`DateTime.utc(y, m, d)`, midnight): never a
/// local `DateTime`, so a clock change cannot make a day 23 or 25 hours long
/// or shift it to its neighbour. The day key (`YYYY-MM-DD`) is the stored form
/// and `habitDayKey` / `effectiveStartOf` in `habit_commitment.dart` own the
/// rest of the vocabulary; this file adds only what the streak engine needs on
/// top of them.
library;

import 'habit_commitment.dart';

/// The UTC calendar day of [dayKey], or null when it is not `YYYY-MM-DD`.
///
/// The inverse of `habitDayKey`.
DateTime? parseHabitDay(String dayKey) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(dayKey);
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  // UTC parts, so a date a device's zone skipped (Pacific/Apia, 2011-12-30)
  // still parses; a rolled-over date such as 02-30 is not a day.
  final parsed = DateTime.utc(year, month, day);
  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    return null;
  }
  return parsed;
}

/// The UTC calendar day with the same year, month and day as [date],
/// whatever its time zone or time of day.
DateTime _asUtcDay(DateTime date) => DateTime.utc(date.year, date.month, date.day);

/// The first day of the week [day] is in: the [habitWeekStartsOn] day.
DateTime weekStart(DateTime day) {
  final offset = (day.weekday - habitWeekStartsOn + 7) % 7;
  // Calendar arithmetic on the parts: DateTime.utc rolls a day below 1 into
  // the previous month.
  return DateTime.utc(day.year, day.month, day.day - offset);
}

/// The first day of the month [day] is in.
DateTime monthStart(DateTime day) => DateTime.utc(day.year, day.month);

/// Whole calendar days from [from] to [to], negative when [to] is earlier.
int _daysBetween(DateTime from, DateTime to) =>
    _asUtcDay(to).difference(_asUtcDay(from)).inDays;

/// Whether [commitment] makes [day] a due day.
///
/// Only the three day-based kinds have due days; a per-week or per-month
/// commitment is judged over a period (see [periodSpan]), so asking it throws
/// an [ArgumentError] rather than quietly answering "no".
///
/// A day before the commitment's effective start is not due.
///
/// An "every N days" commitment counts from its start date, when it has one:
/// the due days are that day and every N days after it. Without a start date
/// it counts from the day the rule was chosen.
bool isDueOn(HabitCommitment commitment, DateTime day) {
  final start = _asUtcDay(effectiveStartOf(commitment));
  final target = _asUtcDay(day);
  switch (commitment.repeatKind) {
    case HabitRepeatKind.everyDay:
      return !target.isBefore(start);
    case HabitRepeatKind.chosenWeekdays:
      return !target.isBefore(start) &&
          commitment.chosenWeekdays!.contains(target.weekday);
    case HabitRepeatKind.everyNDays:
      final anchor = commitment.startsOn == null
          ? start
          : _asUtcDay(habitDateFromDayKey(commitment.startsOn!)!);
      final elapsedDays = _daysBetween(anchor, target);
      return !target.isBefore(start) &&
          elapsedDays >= 0 &&
          elapsedDays % commitment.intervalDays! == 0;
    case HabitRepeatKind.timesPerWeek:
    case HabitRepeatKind.timesPerMonth:
      throw ArgumentError.value(
          commitment.repeatKind,
          'commitment',
          'A per-week or per-month commitment has no due days; use periodSpan.');
  }
}

/// A run of consecutive days, [start] and [end] both included.
class HabitPeriodSpan {
  const HabitPeriodSpan({required this.start, required this.end});

  /// The first day, a UTC calendar day.
  final DateTime start;

  /// The last day, a UTC calendar day, included.
  final DateTime end;

  /// How many days the span holds.
  int get dayCount => _daysBetween(start, end) + 1;

  /// Whether [day] falls inside the span.
  bool contains(DateTime day) {
    final target = _asUtcDay(day);
    return !target.isBefore(start) && !target.isAfter(end);
  }

  @override
  bool operator ==(Object other) =>
      other is HabitPeriodSpan && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'HabitPeriodSpan($start..$end)';
}

/// The whole week or month of [commitment] that [day] is in, or null for a
/// day-based commitment.
///
/// The span is the whole period: a week running from the weekday of the
/// commitment's start date, or a month running from the day of the month of
/// it. Without a start date they are the calendar week (Monday to Sunday)
/// and the calendar month. Clipping the span to a commitment run or to the
/// first judged day is the engine's job.
HabitPeriodSpan? periodSpan(HabitCommitment commitment, DateTime day) {
  switch (commitment.repeatKind) {
    case HabitRepeatKind.timesPerWeek:
    case HabitRepeatKind.timesPerMonth:
      final start = periodStartOf(commitment, day);
      return HabitPeriodSpan(start: start, end: periodEndOf(commitment, day)!);
    case HabitRepeatKind.everyDay:
    case HabitRepeatKind.chosenWeekdays:
    case HabitRepeatKind.everyNDays:
      return null;
  }
}
