/// time_opens_on_day — does an Outcome's time open on a given calendar day
/// (GitHub #1099)?
///
/// A named time window opens on a day when it has hours that start on that
/// day; a window that runs past midnight belongs to the day it starts. A Time
/// context opens on a day when its from-date and weekly days allow that day.
/// A named Place's hours open on a day when they start at some instant inside
/// that day, read on the Place's own clock.
///
/// Pure: it reads no clock and no store. Nothing is stored and nothing syncs.
library;

import 'action_place_and_time_window.dart';
import 'time_context.dart';
import 'time_window_hours.dart';

/// Whether the time opens on [day]'s calendar day, read in local time.
///
/// An Outcome with no time ([windowHours], [timeContext] and [placeHours] all
/// null) always opens. A named window wins over a Time context, and an
/// Action's own time wins over its Place's hours: an Action carries one time,
/// and the two are exclusive.
///
/// [placeHours] is read on the Place's own clock, so a Place in another time
/// zone opens on the phone's day its hours start in.
bool timeOpensOnDay({
  TimeWindowHours? windowHours,
  TimeContext? timeContext,
  PlaceHours? placeHours,
  required DateTime day,
}) {
  final local = day.toLocal();
  if (windowHours != null) {
    return windowHours.hoursForDay(local.weekday) != null;
  }
  if (timeContext != null) {
    return timeContext.allowedIntervalOn(local) != null;
  }
  if (placeHours != null) {
    // The phone's day, from one local midnight to the next: a Place opens on
    // it when its hours start somewhere inside it.
    final dayStart = DateTime(local.year, local.month, local.day);
    final nextDayStart = DateTime(local.year, local.month, local.day + 1);
    return placeHours.hours.opensBetween(
      dayStart,
      nextDayStart,
      location: placeHours.location,
    );
  }
  return true;
}
