/// Whether a Habit is for a given day — the one rule the Habit notification
/// and the arrival notification share, so the two cannot disagree.
///
/// The rule reads a [HabitForDayFacts], not the store: the arrival path runs
/// in a headless engine that may not open the store, so what the rule needs
/// travels in the arrival snapshot instead.
library;

import 'habit_commitment.dart';
import 'habit_days.dart';

/// A stretch of days on which a Habit is not asked for it: a pause or an
/// archive. From [startsOn] up to — but not including — [endsBefore].
typedef HabitInactiveSpan = ({String startsOn, String? endsBefore});

/// What the "is this Habit for this day" rule needs to know about one Habit.
///
/// The facts are taken on one day — [todayKey] — and hold only what can still
/// matter on that day or on a later one: the commitments, the stretches of
/// days the Habit is not asked for, and the days it was checked in or is on
/// Vacation from that day on.
class HabitForDayFacts {
  HabitForDayFacts({
    required this.todayKey,
    required this.openToday,
    required Iterable<HabitCommitment> commitments,
    Iterable<HabitInactiveSpan> inactiveSpans = const [],
    Set<String> checkInDayKeys = const {},
    Set<String> vacationDayKeys = const {},
    this.periodCountToday,
  })  : commitments = List.unmodifiable(commitments),
        inactiveSpans = List.unmodifiable(inactiveSpans),
        checkInDayKeys = Set.unmodifiable(checkInDayKeys),
        vacationDayKeys = Set.unmodifiable(vacationDayKeys) {
    if (parseHabitDay(todayKey) == null) {
      throw ArgumentError.value(
        todayKey,
        'todayKey',
        'The day the facts were taken must be a day key (YYYY-MM-DD).',
      );
    }
  }

  /// The day the facts were taken, a day key (`YYYY-MM-DD`).
  final String todayKey;

  /// Whether the Habit is still open today: due, and not yet checked in.
  final bool openToday;

  /// How many times the Habit has been done in today's week or month, for a
  /// per-week or per-month Habit. Null for the day-based ones.
  final int? periodCountToday;

  /// Every commitment the Habit has ever had. The list is not trimmed: a
  /// commitment's own start depends on the ones before it.
  final List<HabitCommitment> commitments;

  /// The stretches of days the Habit is not asked for it.
  final List<HabitInactiveSpan> inactiveSpans;

  /// The days the Habit was checked in on, from the day the facts were taken
  /// on.
  final Set<String> checkInDayKeys;

  /// The days the Habit is on Vacation, from the day the facts were taken on.
  final Set<String> vacationDayKeys;
}

/// Whether an inactive stretch covers the day with [dayKey].
///
/// A stretch covers a day from its first day up to — but not including — the
/// day the Habit is active again.
bool isHabitInactiveOn(Iterable<HabitInactiveSpan> spans, String dayKey) {
  for (final span in spans) {
    if (span.startsOn.compareTo(dayKey) > 0) continue;
    final endsBefore = span.endsBefore;
    if (endsBefore == null || dayKey.compareTo(endsBefore) < 0) return true;
  }
  return false;
}

/// Whether the Habit these [facts] were taken from is for [day].
///
/// A paused or archived Habit is for no day it covers. The day the facts
/// were taken on is the streak engine's own answer: done, not due and paused
/// do not count. A later day is judged by the commitment in force then — due
/// for the day-based kinds, and its period not yet met for the per-week and
/// per-month ones.
///
/// [day] is a UTC calendar day, as is the day the facts were taken on.
///
/// A day before the day the facts were taken on is for no day: the facts say
/// nothing about it, and a Check-in or a pause that covered it was taken off
/// them.
bool isHabitForDay(HabitForDayFacts facts, {required DateTime day}) {
  final dayKey = habitDayKey(day);
  if (dayKey.compareTo(facts.todayKey) < 0) return false;
  if (isHabitInactiveOn(facts.inactiveSpans, dayKey)) return false;
  if (facts.vacationDayKeys.contains(dayKey)) return false;
  if (dayKey == facts.todayKey) return facts.openToday;
  // A Check-in already made for that day means the day is done.
  if (facts.checkInDayKeys.contains(dayKey)) return false;
  final commitment = commitmentInForceOn(facts.commitments, dayKey);
  if (commitment == null) return false;
  switch (commitment.repeatKind) {
    case HabitRepeatKind.everyDay:
    case HabitRepeatKind.chosenWeekdays:
    case HabitRepeatKind.everyNDays:
      return isDueOn(commitment, day);
    case HabitRepeatKind.timesPerWeek:
    case HabitRepeatKind.timesPerMonth:
      return _periodStillOpen(facts, commitment, day);
  }
}

/// Whether a per-week or per-month Habit's period is still open on [day].
///
/// The period is open while the Habit has not reached N yet. A day in a later
/// period than the day the facts were taken on is open — nothing has been done
/// in it yet — and a day in that day's period is open while its count is below
/// N.
bool _periodStillOpen(
  HabitForDayFacts facts,
  HabitCommitment commitment,
  DateTime day,
) {
  final target = commitment.timesPerPeriod;
  if (target == null) return false;
  final span = periodSpan(commitment, day);
  if (span == null) return false;
  final today = parseHabitDay(facts.todayKey);
  if (today == null) return false;
  final todaySpan = periodSpan(commitment, today);
  if (todaySpan == null) return false;
  if (span.start.isAfter(todaySpan.start)) return true;
  if (span.start.isBefore(todaySpan.start)) return false;
  final count = facts.periodCountToday ?? 0;
  return count < target;
}
