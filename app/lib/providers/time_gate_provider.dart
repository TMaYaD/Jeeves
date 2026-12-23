/// One gate for time: which Outcomes' time is not open, and when it opens.
///
/// Next, Daily Planning's Up Next and Add to Today's Plan all read this one
/// gate, each in its own mode ([TimeGateMode]), so two surfaces can never
/// disagree about what an Outcome's time allows.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/action_place_and_time_window.dart';
import '../models/planned_day.dart';
import '../models/time_context.dart';
import 'clock_provider.dart';
import 'place_hours_provider.dart';
import 'shutdown_settings_provider.dart' show shutdownSettingsProvider;
import 'time_context_provider.dart';
import 'time_window_provider.dart';

/// Which instant the gate judges an Outcome's time against.
enum TimeGateMode {
  /// This instant: a time that is not open now is not open.
  now,

  /// The day being planned: a time that opens later in that day is open for
  /// the purpose of planning, though it cannot be done yet.
  plannedDay,
}

/// What the gate says about the Outcomes it judges.
///
/// [notOpenOutcomeIds] holds the Outcome ids whose time does not open in the
/// mode's day. [opensLaterAt] holds the ids whose time opens later in that
/// day, with the instant it opens.
typedef TimeGate = ({
  Set<String> notOpenOutcomeIds,
  Map<String, DateTime> opensLaterAt,
});

/// The gate, in [mode].
///
/// [TimeGateMode.plannedDay] is the day being planned: it runs from now to
/// today's Evening Shutdown time, or to the next midnight when the planning
/// runs after that time. An Outcome whose time opens inside that day can be
/// picked, even though it cannot be done yet.
///
/// [TimeGateMode.now] ends the day at this instant, so only a time that is
/// open now passes and [TimeGate.opensLaterAt] is always empty. It does not
/// watch the shutdown time and arms no day-end timer.
///
/// Both modes watch the clock and the two boundary ticks, and both run the
/// same [plannedDayTimesFor] on the same facts.
final timeGateProvider = Provider.family<TimeGate, TimeGateMode>((ref, mode) {
  ref.watch(timeContextBoundaryTickProvider);
  ref.watch(timeWindowBoundaryTickProvider);
  final now = ref.watch(clockProvider)();
  final contexts = ref.watch(currentTimeContextsProvider).value ?? const {};
  final windows = ref.watch(currentTimeWindowsProvider).value ?? const {};
  final placeHours = ref.watch(currentPlaceHoursProvider);
  if (mode == TimeGateMode.now) {
    return plannedDayTimesFor(
      contexts: contexts,
      windows: windows,
      placeHours: placeHours,
      now: now,
      dayEnd: now,
    );
  }
  final shutdownTime =
      ref.watch(shutdownSettingsProvider.select((s) => s.shutdownTime));
  final dayEnd = plannedDayEnd(now: now, shutdownTime: shutdownTime);
  // The day being planned ends at [dayEnd], and then it changes: at the
  // Evening Shutdown time it runs on to the next midnight, and at midnight it
  // becomes the next day's shutdown time. Nothing else moves that end, so one
  // timer there is enough. It is armed again on every rebuild, which keeps it
  // right when the clock or the shutdown time changes. A Dart Timer does not
  // count time the process was suspended, so a late timer only delays the
  // refresh; the rule is read from the clock on every rebuild, so it never
  // shows wrong data.
  final dayEndTimer = Timer(dayEnd.difference(now), ref.invalidateSelf);
  ref.onDispose(dayEndTimer.cancel);
  return plannedDayTimesFor(
    contexts: contexts,
    windows: windows,
    placeHours: placeHours,
    now: now,
    dayEnd: dayEnd,
  );
});

/// The day being planned, and when each Outcome's time opens inside it.
///
/// [TimeGate.notOpenOutcomeIds] holds the Outcome ids whose time does not open
/// in that day. [TimeGate.opensLaterAt] holds the ids whose time opens later
/// in that day, with the instant it opens.
///
/// A Time context, a named time window and a named Place's hours are the same
/// rule: each answers for itself. An Action's own time replaces the Place's
/// hours, so an Outcome is judged by one time only. An instant that comes from
/// a Place carries the Place's own clock, and one that comes from a Time
/// context or a named window carries the phone's.
///
/// A top-level function, so the live provider and Close Day run the same
/// calculation on the same facts. A second version of this rule would drift
/// from the first, and the summary and the Disposition would disagree.
TimeGate plannedDayTimesFor({
  required Map<String, TimeContext> contexts,
  required Map<String, ActionTimeWindow> windows,
  required Map<String, ActionPlaceHours> placeHours,
  required DateTime now,
  required DateTime dayEnd,
}) {
  final notOpenOutcomeIds = <String>{};
  final opensLaterAt = <String, DateTime>{};
  for (final entry in contexts.entries) {
    final timeContext = entry.value;
    _applyPlannedDay(
      id: entry.key,
      isOpenAt: timeContext.isSatisfiedAt,
      nextTransitionAfter: timeContext.nextTransitionAfter,
      now: now,
      dayEnd: dayEnd,
      notOpenOutcomeIds: notOpenOutcomeIds,
      opensLaterAt: opensLaterAt,
    );
  }
  for (final entry in windows.entries) {
    final hours = entry.value.hours;
    _applyPlannedDay(
      id: entry.key,
      isOpenAt: hours.isOpenAt,
      nextTransitionAfter: hours.nextTransitionAfter,
      now: now,
      dayEnd: dayEnd,
      notOpenOutcomeIds: notOpenOutcomeIds,
      opensLaterAt: opensLaterAt,
    );
  }
  for (final entry in placeHours.entries) {
    // An Action's own time replaces the Place's hours, so the two maps never
    // judge the same Outcome.
    if (contexts.containsKey(entry.key) || windows.containsKey(entry.key)) {
      continue;
    }
    final hours = entry.value.hours.hours;
    final location = entry.value.hours.location;
    _applyPlannedDay(
      id: entry.key,
      isOpenAt: (at) => hours.isOpenAt(at, location: location),
      nextTransitionAfter: (at) =>
          hours.nextTransitionAfter(at, location: location),
      now: now,
      dayEnd: dayEnd,
      notOpenOutcomeIds: notOpenOutcomeIds,
      opensLaterAt: opensLaterAt,
    );
  }
  return (notOpenOutcomeIds: notOpenOutcomeIds, opensLaterAt: opensLaterAt);
}

/// Puts one Outcome's time into the gate's sets.
///
/// The time is open in the day being judged when it is open now, or when it
/// opens at some instant before the day ends. It is not open in that day when
/// it does not open there at all.
void _applyPlannedDay({
  required String id,
  required bool Function(DateTime) isOpenAt,
  required DateTime? Function(DateTime) nextTransitionAfter,
  required DateTime now,
  required DateTime dayEnd,
  required Set<String> notOpenOutcomeIds,
  required Map<String, DateTime> opensLaterAt,
}) {
  final opens = firstOpenInPlannedDay(
    isOpenAt: isOpenAt,
    nextTransitionAfter: nextTransitionAfter,
    now: now,
    dayEnd: dayEnd,
  );
  if (opens == null) {
    notOpenOutcomeIds.add(id);
  } else if (opens.isAfter(now)) {
    opensLaterAt[id] = opens;
  }
}
