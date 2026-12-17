/// Date rules of the guided clarify flow: the planning day, the "Until when?"
/// rows and the follow-up rows. Pure functions of a clock reading, so every
/// weekday and both sides of the planning time are testable.
library;

import 'package:flutter/material.dart' show TimeOfDay;

/// The calendar day the user is *planning for* at [now].
///
/// The day rolls at [planningTime], not at midnight: before today's planning
/// time it is still yesterday's planning day.
DateTime planningDayOf(DateTime now, TimeOfDay planningTime) {
  final today = DateTime(now.year, now.month, now.day);
  final planningStartedToday =
      now.hour > planningTime.hour ||
      (now.hour == planningTime.hour && now.minute >= planningTime.minute);
  return planningStartedToday ? today : today.subtract(const Duration(days: 1));
}

/// One dated row of a guided question.
class GuidedDateOption {
  const GuidedDateOption({required this.label, required this.date});

  final String label;
  final DateTime date;
}

DateTime _addDays(DateTime day, int days) =>
    DateTime(day.year, day.month, day.day + days);

/// The "Until when?" rows (S6), without "Pick a date" and "Someday".
///
/// - Tomorrow: the day after [planningDay].
/// - This weekend: the coming Saturday; Sunday when [planningDay] is a
///   Saturday; hidden on a Sunday.
/// - Next week: the next Monday, always after [planningDay].
List<GuidedDateOption> deferOptions(DateTime planningDay) {
  final day = DateTime(planningDay.year, planningDay.month, planningDay.day);
  final weekday = day.weekday;
  return [
    GuidedDateOption(label: 'Tomorrow', date: _addDays(day, 1)),
    if (weekday != DateTime.sunday)
      GuidedDateOption(
        label: 'This weekend',
        date: weekday == DateTime.saturday
            ? _addDays(day, 1)
            : _addDays(day, DateTime.saturday - weekday),
      ),
    GuidedDateOption(
      label: 'Next week',
      date: _addDays(day, 8 - weekday),
    ),
  ];
}

/// The "When do you want to follow up?" rows (S13), without "Pick a date" and
/// "Don't remind me": Tomorrow, In three days, Next week.
List<GuidedDateOption> followUpOptions(DateTime planningDay) {
  final day = DateTime(planningDay.year, planningDay.month, planningDay.day);
  return [
    GuidedDateOption(label: 'Tomorrow', date: _addDays(day, 1)),
    GuidedDateOption(label: 'In three days', date: _addDays(day, 3)),
    GuidedDateOption(label: 'Next week', date: _addDays(day, 8 - day.weekday)),
  ];
}
