/// Providers behind the day timeline: the in-memory last layout and the three
/// reads the Now screen's timeline needs beyond the Plan's Outcomes.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/action_place_and_time_window.dart'
    show ActionPlaceHours, ActionTimeWindow;
import '../models/current_action.dart' show CurrentActionTimesAndPlaceHours;
import '../models/day_timeline.dart';
import '../models/time_context.dart';
import 'database_provider.dart';
import 'focus_session_planning_provider.dart'
    show kFallbackAvailableMinutes, kLastSessionAvailableMinutesKey;
import 'focus_session_planning_settings_provider.dart';
import 'focus_settings_provider.dart';
import 'place_hours_provider.dart' show placeHoursProvider;
import 'synced_preferences_provider.dart' show syncedPreferencesProvider;
import 'time_window_provider.dart' show currentTimeWindowsProvider;

/// The last layout worked out. Memory only: it is never stored, synced or
/// cached on the device, so it is gone when the app is (the layout is then
/// rebuilt from the flow origin). One instance, shared by both screens that
/// draw the timeline.
final dayTimelineLastLayoutProvider =
    Provider<LastDayLayout>((ref) => LastDayLayout());

/// The Sprints the user carried on with past a Timeboxed limit. Memory only,
/// like [dayTimelineLastLayoutProvider]: the day timeline makes room for each
/// one and says so, and nothing is stored or synced.
class CarriedOnSprintsNotifier extends Notifier<List<CarriedOnSprint>> {
  @override
  List<CarriedOnSprint> build() => const [];

  void add(CarriedOnSprint sprint) => state = [...state, sprint];
}

final carriedOnSprintsProvider =
    NotifierProvider<CarriedOnSprintsNotifier, List<CarriedOnSprint>>(
        CarriedOnSprintsNotifier.new);

/// Start times the user set on the open session's Plan entries.
final activeSessionPinnedStartsProvider =
    StreamProvider<Map<String, DateTime>>((ref) {
  return ref
      .watch(databaseProvider)
      .focusSessionDao
      .watchActiveSessionPinnedStarts();
});

/// Outcomes engaged in the open session (a TimeLog is attributed to it).
final activeSessionEngagedTaskIdsProvider = StreamProvider<Set<String>>((ref) {
  return ref
      .watch(databaseProvider)
      .focusSessionDao
      .watchActiveSessionEngagedTaskIds();
});

/// The context tags of the open session's Plan Outcomes (issue #407).
final activeSessionContextTagsProvider =
    StreamProvider<Map<String, List<({String id, String name})>>>((ref) {
  return ref
      .watch(databaseProvider)
      .tagDao
      .watchContextTagsForActiveSessionPlan();
});

/// The accepted batch and declined suggestion of each Plan entry of the open
/// session (issue #407).
final activeSessionBatchStateProvider =
    StreamProvider<Map<String, ({String? batchId, bool declined})>>((ref) {
  return ref
      .watch(databaseProvider)
      .focusSessionDao
      .watchActiveSessionBatchState();
});

/// The current Action's Time context for every Outcome that has one, live.
final currentTimeContextsProvider =
    StreamProvider<Map<String, TimeContext>>((ref) {
  return ref.watch(databaseProvider).actionDao.watchCurrentTimeContexts();
});

/// The recorded Sprints, live, with the Outcome each ran on.
///
/// The Sprint record is the only source of truth for what was done (issue
/// #910), so a Sprint that arrives by sync — projected into the domain store by
/// the sync host — reaches the tile without a restart.
final dayTimelineSprintsProvider =
    StreamProvider<List<TileSprintMark>>((ref) {
  return ref
      .watch(databaseProvider)
      .sprintDao
      .watchRecordsByOutcome()
      .map(tileSprintMarks);
});

/// The Time contexts, named windows and Place hours of the current Actions,
/// read once, together, when the planning completion screen opens.
///
/// **One read, one snapshot.** The three maps describe the same Actions, so
/// a write that lands while they are read — a sync write, or "Replace current
/// action" — must not give an Outcome a time neither its old nor its new
/// Action allows. One provider over one DAO read is what keeps them
/// together.
final planningCurrentTimesProvider =
    FutureProvider.autoDispose<CurrentActionTimesAndPlaceHours>((ref) {
  return ref.watch(databaseProvider).actionDao.getCurrentTimesAndPlaceHours();
});

/// The recorded Sprints, read once when the planning completion screen opens,
/// for the same reason as [planningCurrentTimesProvider].
final planningSprintMarksProvider =
    FutureProvider.autoDispose<List<TileSprintMark>>((ref) {
  return ref
      .watch(databaseProvider)
      .sprintDao
      .getRecordsByOutcome()
      .then(tileSprintMarks);
});

/// The two settings the timeline reads: what an Outcome with no estimate counts
/// as, and the chunking unit (sprint plus short break).
class DayTimelineSettings {
  const DayTimelineSettings({
    this.defaultEstimateMinutes = 10,
    this.chunkUnitMinutes = 23,
  });

  final int defaultEstimateMinutes;
  final int chunkUnitMinutes;
}

final dayTimelineSettingsProvider = Provider<DayTimelineSettings>((ref) {
  final focus = ref.watch(focusSettingsProvider);
  return DayTimelineSettings(
    defaultEstimateMinutes: ref.watch(
        focusSessionPlanningSettingsProvider.select((s) => s.defaultTimeEstimate)),
    chunkUnitMinutes:
        focus.sprintDurationMinutes + focus.shortBreakDurationMinutes,
  );
});

/// Everything the Now screen's timeline reads beyond the Plan's Outcomes,
/// gathered behind one provider so a screen test overrides one thing.
class NowTimelineExtras {
  const NowTimelineExtras({
    this.pinnedStarts = const {},
    this.engagedTaskIds = const {},
    this.timeContexts = const {},
    this.timeContextsLoaded = true,
    this.timeContextsReadFailed = false,
    this.timeWindows = const {},
    this.timeWindowsLoaded = true,
    this.timeWindowsReadFailed = false,
    this.placeHours = const {},
    this.placeHoursLoaded = true,
    this.placeHoursReadFailed = false,
    this.contextTags = const {},
    this.batchState = const {},
    this.sprintMarks = const [],
    this.availableMinutes = kFallbackAvailableMinutes,
    this.settings = const DayTimelineSettings(),
  });

  final Map<String, DateTime> pinnedStarts;
  final Set<String> engagedTaskIds;
  final Map<String, TimeContext> timeContexts;

  /// False until the first read of [timeContexts] lands. The Now timeline waits
  /// for it as it waits for the windows and the Place's hours.
  final bool timeContextsLoaded;

  /// The first read of [timeContexts] failed and no value has arrived since.
  /// The same as [timeWindowsReadFailed], for the Time contexts: an empty map
  /// here would lay a Time-context Outcome out at the flow origin, and the
  /// day keeps that placement. So the Now timeline shows an error with "Try
  /// again" instead of the day (issue #1311).
  final bool timeContextsReadFailed;

  /// Each Outcome's named time window, so a picked Outcome keeps the time
  /// the planning timeline gave it.
  final Map<String, ActionTimeWindow> timeWindows;

  /// False until the first read of [timeWindows] lands. The Now timeline waits
  /// for it: laid out without windows, a windowed Outcome would start before
  /// its window opens, and a started piece does not move when they arrive.
  final bool timeWindowsLoaded;

  /// The first read of [timeWindows] failed and no value has arrived since.
  /// A failed read says nothing about the windows: an empty map here would
  /// lay a windowed Outcome out before its window opens, and the day keeps
  /// that placement. So the Now timeline shows an error with "Try again"
  /// instead of the day (issue #1271).
  final bool timeWindowsReadFailed;

  /// Each Outcome's named Place's hours, so a picked Outcome keeps the time
  /// the planning timeline gave it.
  final Map<String, ActionPlaceHours> placeHours;

  /// False until the first read of [placeHours] lands. The Now timeline waits
  /// for it as it waits for the windows.
  final bool placeHoursLoaded;

  /// The first read of [placeHours] failed and no value has arrived since.
  /// The same as [timeWindowsReadFailed], for the Place's hours.
  final bool placeHoursReadFailed;

  /// Each Plan Outcome's context tags, for the small-task suggestion.
  final Map<String, List<({String id, String name})>> contextTags;

  /// Each Plan entry's accepted batch and declined suggestion.
  final Map<String, ({String? batchId, bool declined})> batchState;

  /// The Sprints done, as the timeline draws them: a bar in the lane at the
  /// time it ran, and a count on the tile it ran on.
  final List<TileSprintMark> sprintMarks;

  /// The available time the open session was planned with; the preference that
  /// remembers it, or the fallback when none was recorded.
  final int availableMinutes;
  final DayTimelineSettings settings;
}

final nowTimelineExtrasProvider = Provider<NowTimelineExtras>((ref) {
  final remembered = ref
      .watch(syncedPreferencesProvider)
      .asData
      ?.value
      .get<int>(kLastSessionAvailableMinutesKey);
  final timeWindows = ref.watch(currentTimeWindowsProvider);
  final placeHours = ref.watch(placeHoursProvider);
  final timeContexts = ref.watch(currentTimeContextsProvider);
  return NowTimelineExtras(
    pinnedStarts:
        ref.watch(activeSessionPinnedStartsProvider).asData?.value ?? const {},
    engagedTaskIds:
        ref.watch(activeSessionEngagedTaskIdsProvider).asData?.value ??
            const {},
    timeContexts: timeContexts.value ?? const {},
    timeContextsLoaded: timeContexts.hasValue,
    timeContextsReadFailed: timeContexts.hasError && !timeContexts.hasValue,
    timeWindows: timeWindows.value ?? const {},
    timeWindowsLoaded: timeWindows.hasValue,
    timeWindowsReadFailed: timeWindows.hasError && !timeWindows.hasValue,
    // The raw stream, not currentPlaceHoursProvider: that one drops an
    // Outcome's hours for a moment whenever its current Action is replaced,
    // because it compares two streams. For a list that moment is harmless; on
    // the timeline it would lay the Outcome out at "now", and a started piece
    // does not move. The raw stream keeps the previous answer until the new
    // one lands.
    placeHours: placeHours.value ?? const {},
    placeHoursLoaded: placeHours.hasValue,
    placeHoursReadFailed: placeHours.hasError && !placeHours.hasValue,
    contextTags:
        ref.watch(activeSessionContextTagsProvider).asData?.value ?? const {},
    batchState:
        ref.watch(activeSessionBatchStateProvider).asData?.value ?? const {},
    sprintMarks:
        ref.watch(dayTimelineSprintsProvider).asData?.value ?? const [],
    availableMinutes: remembered != null && remembered > 0
        ? remembered
        : kFallbackAvailableMinutes,
    settings: ref.watch(dayTimelineSettingsProvider),
  );
});
