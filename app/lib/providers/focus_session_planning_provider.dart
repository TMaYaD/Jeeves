/// Providers and state management for the focus session planning ritual (Issue #82).
///
/// Architecture:
/// - The Now screen derives "planning done" from persistent session data (an
///   open [FocusSession] exists via [activeSessionProvider]), not an in-memory
///   flag — so it survives process death (issue #460, ADR-0020).
/// - [FocusSessionPlanningNotifier] — manages step navigation and task selection
///   state; delegates database writes to [FocusSessionDao] and [TodoDao].
/// - Task selection during the ritual is accumulated in-memory
///   ([pendingSelectedTaskIds] / [reviewedTaskIds]); [startDay] commits them
///   atomically by calling [FocusSessionDao.openSession].
/// - Inbox clarification and task review both use a [SnapshotNav]: a fixed
///   list loaded once at step start, navigated by an integer index. Routing
///   and action records are tracked separately in [inboxRoutings] /
///   [reviewActions], keyed by snapshot index.
/// - Stream providers expose live lists of tasks for each ritual step.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/focus_session_dao.dart' show SessionSettlement;
import '../database/gtd_database.dart';
import '../models/action_draft.dart';
import '../models/action_place_and_time_window.dart';
import '../models/ceremony_item_cost.dart';
import '../models/ceremony_sitting_clock.dart';
import '../models/ceremony_sitting_pace.dart';
import '../models/clarify_tally.dart';
import '../models/planned_day.dart';
import '../models/routing_kind.dart';
import '../models/time_context.dart';
import '../services/clarification_service.dart';
import '../utils/snapshot_nav.dart';
import '../utils/uuid.dart';
import 'auth_provider.dart';
import 'clarify_retention_provider.dart';
import 'ceremony_item_costs_provider.dart';
import 'clarify_tally_stream.dart';
import 'clock_provider.dart';
import 'database_provider.dart';
import 'nudge_triggers.dart' show lastAnchorBefore;
import 'outcome_filter_provider.dart';
import 'place_hours_provider.dart';
import 'shutdown_settings_provider.dart' show shutdownSettingsProvider;
import 'synced_preferences_provider.dart' show syncedPrefs;
import 'tag_filter_provider.dart';
import 'time_context_provider.dart';
import 'time_window_provider.dart';

export '../database/gtd_database.dart' show Todo, FocusSession, Tag;
export '../database/daos/focus_session_dao.dart' show SessionSettlement;

// ---------------------------------------------------------------------------
// Date helpers
// ---------------------------------------------------------------------------

/// Returns today's date as an ISO-8601 date string (yyyy-MM-dd).
String planningToday() {
  final now = DateTime.now();
  return '${now.year.toString().padLeft(4, '0')}-'
      '${now.month.toString().padLeft(2, '0')}-'
      '${now.day.toString().padLeft(2, '0')}';
}

/// `user_preferences` key holding the available time (minutes) the most
/// recently opened session was planned with. Not a setting: it has no
/// Settings row and exists only to pre-fill the Time step (#825).
const kLastSessionAvailableMinutesKey =
    'focus_session_planning_last_session_available_minutes';

/// Available time shown in the Time step when no previous session recorded one.
const int kFallbackAvailableMinutes = 480;

/// Range the Time step accepts (it clamps typed values to this).
const int _kMinAvailableMinutes = 1;
const int _kMaxAvailableMinutes = 1440;

/// Highest 0-indexed step the planning ritual reaches. Step 0 is the
/// duration-estimate intro (#486), steps 1–5 are the working steps (Clarify
/// Inbox, Review Tasks, Energy, Time, Plan Summary), step 6 is the Today's
/// Schedule completion screen (rendered outside the wizard).
const int _maxStepIndex = 6;

// ---------------------------------------------------------------------------
// Sequenced Shutdown → Daily Planning intent (issue #460, ADR-0020, ruling 4)
// ---------------------------------------------------------------------------

/// Carries the *and-then-plan* intent through the blocked-start sequenced
/// entry. Set true by the Daily Planning blocked-start interstitial before it
/// routes the user to Evening Shutdown; read and cleared by the Close Day
/// step, which — instead of exiting the app — routes into Daily Planning once
/// the session has been reviewed and closed. While set, the Close Day step
/// also skips its closing animation and commits immediately. Also read by the
/// Resolve Unfinished step for the Roll Over copy. It lives for one Evening
/// Shutdown performance: the shutdown screen clears it when left.
///
/// This is a user-initiated action spread across two ceremonies, not a
/// route-level auto-launch (REQUIREMENTS.md § Ceremonies).
final shutdownThenPlanProvider =
    NotifierProvider<ShutdownThenPlanNotifier, bool>(
  ShutdownThenPlanNotifier.new,
);

class ShutdownThenPlanNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;

  /// Drop the intent. Safe to call after the container is torn down (the
  /// shutdown screen calls it from a microtask during unmount).
  void clear() {
    if (!ref.mounted) return;
    state = false;
  }
}

// ---------------------------------------------------------------------------
// Session providers
// ---------------------------------------------------------------------------

/// Stream of the user's currently open [FocusSession], or null.
final activeSessionProvider = StreamProvider<FocusSession?>((ref) {
  final db = ref.watch(databaseProvider);
  return db.focusSessionDao.watchActiveSession();
});

/// True once the user has proceeded past Daily Planning's intro, for the life of
/// the draft. A latch, not a step test: backing out of a started performance
/// passes through the intro, so the step at the moment of leaving says nothing.
/// [FocusSessionPlanningNotifier.startDay] and `reEnterPlanning` clear it with
/// the draft; any FocusSession opening clears it for good.
///
/// Its own provider rather than a field of the planning state, so the Nudge
/// triggers can read it without building the planning notifier (and its
/// database preloads), and without subscribing to the live session stream.
final dailyPlanningStartedProvider =
    NotifierProvider<DailyPlanningStartedNotifier, bool>(
        DailyPlanningStartedNotifier.new);

class DailyPlanningStartedNotifier extends Notifier<bool> {
  int _sessionOpeningsSeen = 0;

  /// Session openings reported so far. A step advance that began before one
  /// must not restore the latch it voided, even if that session has already
  /// closed again by the time the advance resumes.
  int get sessionOpeningsSeen => _sessionOpeningsSeen;

  @override
  bool build() => false;

  void latch() => state = true;

  void clear() => state = false;

  /// A FocusSession opened, which finishes Daily Planning for good.
  void noteSessionOpened() {
    _sessionOpeningsSeen++;
    state = false;
  }
}

/// Tells [dailyPlanningStartedProvider] each time a FocusSession opens on this
/// device. Kept alive by the Nudge triggers, not by the planning notifier
/// (which must not subscribe to the live stream).
final sessionOpeningWatcherProvider = Provider<void>((ref) {
  ref.listen(activeSessionProvider, (_, next) {
    if (next.asData?.value == null) return;
    ref.read(dailyPlanningStartedProvider.notifier).noteSessionOpened();
  });
});

/// Stream of [Todo] rows that are part of the user's active session, ordered
/// by their session position.
final activeSessionTasksProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.focusSessionDao.watchActiveSessionTasks();
});

/// Ids of the open session's Plan entries that the user added during
/// Execution (issue #700), as opposed to the morning commitment. Rides beside
/// [activeSessionTasksProvider] the way Settled state does, so no `List<Todo>`
/// consumer changes.
final activeSessionAddedDuringExecutionTaskIdsProvider =
    StreamProvider<Set<String>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.focusSessionDao.watchActiveSessionAddedDuringExecutionTaskIds();
});

/// Stream of the open session's Review surface: its Plan plus every Outcome
/// engaged during the session, on the Plan or not. The same stream Evening
/// Shutdown reads, so the Now screen's "nothing to dispose" decision ranges
/// over exactly the set the wizard would ask about.
final activeSessionReviewSurfaceProvider =
    StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.focusSessionDao.watchActiveSessionReviewSurface();
});

/// Stream of the open session's **Settled** Outcomes, keyed by Outcome id and
/// valued by how each settled (issue #693). Absent from the map means *not
/// Settled*; the map is empty when no session is open.
///
/// The single definition of the signal — the Now screen and the summary read
/// it, so they can never disagree about what the user has already answered
/// for. Evening Shutdown reads the same DAO stream, scoped to the session its
/// ritual is for (see `performanceSettlementsProvider`).
final activeSessionSettlementsProvider =
    StreamProvider<Map<String, SessionSettlement>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.focusSessionDao.watchActiveSessionSettlements();
});

/// True iff the user is in an open [FocusSession] — with or without tasks on
/// its Plan (an empty Plan is reachable via "Start Day"). It gates both the Now
/// screen's shutdown callout and its shared-title-bar Re-plan page action, so
/// deriving them from one provider keeps the two from drifting (issue #499).
///
/// `.value` (not `.asData?.value`) retains the last-rendered value across a
/// transient loading/error state, so the derived bar action doesn't flicker
/// away during a brief re-subscription — the same idiom the Inbox badge uses.
final hasOpenSessionProvider = Provider<bool>((ref) {
  return ref.watch(activeSessionProvider).value != null;
});

/// Stream of the tasks carried over ('rollover' disposition) from the most
/// recently closed session. Drives the Now screen's "Carried over from last
/// session" section, shown only while no session is open (issue #460).
final lastClosedSessionRolloverTasksProvider =
    StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.focusSessionDao.watchLastClosedSessionRolloverTasks(
    followUpDay: ref.watch(followUpDayProvider),
  );
});

// ---------------------------------------------------------------------------
// Stream providers — planning data
// ---------------------------------------------------------------------------

/// Energy-level ordering: 'low' < 'medium' < 'high'. Tasks tagged at or
/// below the day's energy level fit today; tasks above it do not. Unknown
/// strings (incl. null on the task side) are treated as "no constraint" —
/// the task always fits, and a null day-energy means no filtering at all.
const _kEnergyOrder = {'low': 1, 'medium': 2, 'high': 3};

/// True when [taskEnergy] is at or below [dayEnergy]. Null day-energy or
/// null task-energy → true (no constraint). Unknown energy strings also
/// return true (no constraint) — unknown values should never hide tasks.
bool _energyFits(String? taskEnergy, String? dayEnergy) {
  if (dayEnergy == null) return true;
  if (taskEnergy == null) return true;
  final day = _kEnergyOrder[dayEnergy];
  if (day == null) return true;
  final task = _kEnergyOrder[taskEnergy];
  if (task == null) return true;
  return task <= day;
}

/// The day being planned, and when each Outcome's time opens inside it.
///
/// The planned day runs from now to today's Evening Shutdown time, or to the
/// next midnight when the planning runs after that time. An Outcome whose time
/// opens inside that day can be picked, even though it cannot be done yet.
///
/// [notInPlannedDay] holds the Outcome ids whose time does not open in that
/// day: they stay out of Up Next. [opensLaterAt] holds the ids whose time
/// opens later in that day, with the instant it opens.
///
/// A one-time Time context and a named time window are the same rule: each
/// answers for itself, and the two maps never hold the same Outcome, because
/// an Action carries one time at a time. A named Place's hours are that rule
/// once more, read on the Place's own clock; an Action's own time replaces
/// them.
final plannedDayTimeProvider =
    Provider<({Set<String> notInPlannedDay, Map<String, DateTime> opensLaterAt})>(
        (ref) {
  ref.watch(timeContextBoundaryTickProvider);
  ref.watch(timeWindowBoundaryTickProvider);
  final now = ref.watch(clockProvider)();
  final shutdownTime =
      ref.watch(shutdownSettingsProvider.select((s) => s.shutdownTime));
  final contexts =
      ref.watch(currentTimeContextsProvider).value ?? const {};
  final windows = ref.watch(currentTimeWindowsProvider).value ?? const {};
  final placeHours = ref.watch(currentPlaceHoursProvider);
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
/// [notInPlannedDay] holds the Outcome ids whose time does not open in that
/// day: they stay out of Up Next. [opensLaterAt] holds the ids whose time
/// opens later in that day, with the instant it opens.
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
({Set<String> notInPlannedDay, Map<String, DateTime> opensLaterAt})
    plannedDayTimesFor({
  required Map<String, TimeContext> contexts,
  required Map<String, ActionTimeWindow> windows,
  required Map<String, ActionPlaceHours> placeHours,
  required DateTime now,
  required DateTime dayEnd,
}) {
  final notInPlannedDay = <String>{};
  final opensLaterAt = <String, DateTime>{};
  for (final entry in contexts.entries) {
    final timeContext = entry.value;
    _applyPlannedDay(
      id: entry.key,
      isOpenAt: timeContext.isSatisfiedAt,
      nextTransitionAfter: timeContext.nextTransitionAfter,
      now: now,
      dayEnd: dayEnd,
      notInPlannedDay: notInPlannedDay,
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
      notInPlannedDay: notInPlannedDay,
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
      notInPlannedDay: notInPlannedDay,
      opensLaterAt: opensLaterAt,
    );
  }
  return (notInPlannedDay: notInPlannedDay, opensLaterAt: opensLaterAt);
}

/// Puts one Outcome's time into the planned-day sets.
///
/// The time is open in the planned day when it is open now, or when it opens
/// at some instant before the day ends. It is not in the planned day when it
/// does not open there at all.
void _applyPlannedDay({
  required String id,
  required bool Function(DateTime) isOpenAt,
  required DateTime? Function(DateTime) nextTransitionAfter,
  required DateTime now,
  required DateTime dayEnd,
  required Set<String> notInPlannedDay,
  required Map<String, DateTime> opensLaterAt,
}) {
  final opens = firstOpenInPlannedDay(
    isOpenAt: isOpenAt,
    nextTransitionAfter: nextTransitionAfter,
    now: now,
    dayEnd: dayEnd,
  );
  if (opens == null) {
    notInPlannedDay.add(id);
  } else if (opens.isAfter(now)) {
    opensLaterAt[id] = opens;
  }
}

/// Next-action tasks not yet reviewed in today's planning session, filtered
/// down to the ones whose energy requirement fits the user's self-reported
/// day-energy. Reactive: changing [FocusSessionPlanningState.energyLevel]
/// re-evaluates the visible Up Next list with no imperative state
/// mutation in between.
///
/// A null day-energy (Energy step not yet visited) means no filtering at
/// all; tasks with no energy tag are never filtered out.
///
/// The filter sidebar's Labels, energy levels and time-estimate ceiling
/// narrow the list on top of that: they are applied after the day cut, so
/// they can only take rows off it, never put a row back.
///
/// An Outcome whose time opens in the day being planned is in the list, even
/// when it is not open yet: only one whose time does not open in that day is
/// left out (see [plannedDayTimeProvider]).
final nextForFocusSessionPlanningProvider =
    StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final planningState = ref.watch(focusSessionPlanningProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  final narrow = watchOutcomeFilter(ref);
  final reviewed = {
    ...planningState.reviewedTaskIds,
    ...planningState.pendingSelectedTaskIds,
  };
  final dayEnergy = planningState.energyLevel;
  final notInPlannedDay = ref.watch(plannedDayTimeProvider).notInPlannedDay;
  return db.todoDao
      .watchNext(tagIds: tagIds, followUpDay: followUpDay)
      .map((all) {
    final visible = all
        .where((t) =>
            !reviewed.contains(t.id) &&
            !notInPlannedDay.contains(t.id) &&
            _energyFits(t.energyLevel, dayEnergy))
        .toList();
    return narrow(visible);
  });
});

/// Which list an Outcome offered by the plan-building search came from.
enum OffUpNextReason {
  someday('Someday'),
  waitingFor('Waiting For'),
  aboveEnergy('Above today\'s energy'),
  outsideTimeContext('Outside its time context'),
  /// The Outcome's time does not open in the day being planned, so it is not
  /// in Up Next. Daily Planning's search says so in its own words; Add to Plan
  /// keeps [outsideTimeContext], whose rule is the one it applies.
  notOpenBeforeShutdown('Not open before Evening Shutdown');

  const OffUpNextReason(this.label);
  final String label;
}

/// An Outcome the plan-building search offers outside Up Next, with the list
/// it came from.
typedef OffUpNextCandidate = ({Todo todo, OffUpNextReason reason});

final _offUpNextPoolProvider = StreamProvider.autoDispose<List<Todo>>((ref) {
  final tagIds = ref.watch(tagFilterProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  final narrow = watchOutcomeFilter(ref);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchOffUpNextPlanningCandidates(
        tagIds: tagIds,
        followUpDay: followUpDay,
      )
      .map(narrow);
});

final _allNextPoolProvider = StreamProvider.autoDispose<List<Todo>>((ref) {
  final tagIds = ref.watch(tagFilterProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  final narrow = watchOutcomeFilter(ref);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchNext(tagIds: tagIds, followUpDay: followUpDay)
      .map(narrow);
});

/// Outcomes the plan-building search can offer that are not in Up Next:
/// Someday/Maybe, Waiting-For-only, Next Outcomes whose time does not open in
/// the day being planned, and Next Outcomes hidden by today's energy.
/// Already-selected and already-reviewed Outcomes are left out.
///
/// Only watch this while a search is active. It is a plain [Provider] over two
/// auto-disposed streams, with a not-yet-loaded stream counting as empty, so
/// the first keystroke never shows a spinner.
final offUpNextForFocusSessionPlanningProvider =
    Provider.autoDispose<List<OffUpNextCandidate>>((ref) {
  final planningState = ref.watch(focusSessionPlanningProvider);
  final taken = {
    ...planningState.reviewedTaskIds,
    ...planningState.pendingSelectedTaskIds,
  };
  final dayEnergy = planningState.energyLevel;
  final pool = ref.watch(_offUpNextPoolProvider).value ?? const [];
  final nextAll = ref.watch(_allNextPoolProvider).value ?? const [];
  final notInPlannedDay = ref.watch(plannedDayTimeProvider).notInPlannedDay;
  return [
    for (final t in pool)
      if (!taken.contains(t.id))
        (
          todo: t,
          reason: t.intent == 'maybe'
              ? OffUpNextReason.someday
              : OffUpNextReason.waitingFor,
        ),
    // Not-open-before-Evening-Shutdown wins over above-energy, so an Outcome
    // is listed once.
    for (final t in nextAll)
      if (!taken.contains(t.id) &&
          (notInPlannedDay.contains(t.id) ||
              !_energyFits(t.energyLevel, dayEnergy)))
        (
          todo: t,
          reason: notInPlannedDay.contains(t.id)
              ? OffUpNextReason.notOpenBeforeShutdown
              : OffUpNextReason.aboveEnergy,
        ),
  ];
});

/// Tasks selected for today (in-memory pending list, ordered by selection).
final focusSessionPlanningSelectedTasksProvider =
    StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final ids = ref.watch(
    focusSessionPlanningProvider.select((s) => s.pendingSelectedTaskIds),
  );
  return db.todoDao.watchTodosById(ids).map((tasks) {
    final indexById = {for (var i = 0; i < ids.length; i++) ids[i]: i};
    final ordered = [...tasks];
    ordered.sort((a, b) =>
        (indexById[a.id] ?? 1 << 30).compareTo(indexById[b.id] ?? 1 << 30));
    return ordered;
  });
});

/// Selected tasks that are still missing a time estimate (drives Step 3).
final focusSessionPlanningTasksMissingEstimatesProvider =
    StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final ids = ref.watch(
    focusSessionPlanningProvider.select((s) => s.pendingSelectedTaskIds),
  );
  return db.todoDao.watchTodosById(ids).map(
        (tasks) => tasks.where((t) => t.timeEstimate == null).toList(),
      );
});

/// Tasks reviewed today but not selected (skipped / deferred).
///
/// The filter sidebar's Labels, energy levels and time-estimate ceiling
/// narrow the list, the same way they narrow Up Next.
final skippedNextForFocusSessionPlanningProvider =
    StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final planningState = ref.watch(focusSessionPlanningProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  final skippedIds = planningState.reviewedTaskIds
      .where((id) => !planningState.pendingSelectedTaskIds.contains(id))
      .toList();
  return db.todoDao.watchTodosById(skippedIds, tagIds: tagIds).map(narrow);
});

/// How many planning periods an Actionless Outcome stays out of the Task
/// Review queue after it was last clarified.
const actionlessReviewIntervalDays = 7;

/// The instant before which an Outcome's `last_clarified_at` is old enough for
/// the Actionless branch of the Task Review queue to ask about it again.
///
/// Measured from the start of the current planning period — the most recent
/// Evening Shutdown anchor (ADR-0020), computed with the same arithmetic as
/// `lastShutdownAnchorProvider` but read at the moment of use, so it arms no
/// wall-clock boundary timer — stepped back
/// `actionlessReviewIntervalDays - 1` calendar days, so an Outcome clarified
/// during Monday's planning surfaces on the next Monday, not the Tuesday
/// after. The step is a local calendar step, which keeps the wall-clock time
/// across a DST change. Anything clarified during today's planning is at or
/// after the period start and so can never resurface within the same period.
///
/// The provider hands out a function, not a value: a value would be computed
/// once when the provider first builds and then go stale across the Evening
/// Shutdown boundary in a long-running app. Call the function each time the
/// cutoff is needed. It reads the clock and the settings live, and the
/// provider watches nothing, so a settings load never rebuilds its dependents
/// (a returned `DateTime` was equal across such rebuilds; a fresh closure
/// would not be).
final actionlessReviewCutoffProvider = Provider<DateTime Function()>((ref) {
  return () {
    final shutdownTime = ref.read(shutdownSettingsProvider).shutdownTime;
    final periodStart = lastAnchorBefore(
        ref.read(clockProvider)(), shutdownTime.hour, shutdownTime.minute);
    return DateTime(
      periodStart.year,
      periodStart.month,
      periodStart.day - (actionlessReviewIntervalDays - 1),
      periodStart.hour,
      periodStart.minute,
    );
  };
});

/// Item counts feeding the Daily Planning duration-estimate intro (#486).
///
/// Count-only reads that touch no snapshot lifecycle — the inbox and review
/// snapshots keep loading lazily on their own step entry. Moving them here
/// would change semantics: items clarified in Clarify Inbox must not surface
/// in the Review Tasks snapshot, which is taken on entry into that step.
/// `autoDispose` gives run-to-run freshness — each fresh performance
/// recomputes from the current lists. The counts may drift slightly from the
/// snapshots taken later (an inbox item clarified in step 1 removes a
/// would-be review item); acceptable — the estimate is an approximation.
final focusSessionPlanningIntroCountsProvider =
    FutureProvider.autoDispose<({int inboxCount, int reviewCount})>(
        (ref) async {
  final db = ref.watch(databaseProvider);
  final inbox = await db.captureDao.watchInbox().first;
  final review = await db.todoDao.getNeedsReview(
    actionlessReviewCutoff: ref.watch(actionlessReviewCutoffProvider)(),
    followUpDay: localDayOf(ref.read(clockProvider)()),
  );
  return (inboxCount: inbox.length, reviewCount: review.length);
});

/// The clarified / skipped count of Daily Planning's inbox snapshot.
///
/// Reads the very snapshot the Clarify Inbox step walks
/// ([FocusSessionPlanningState.inboxNav]), so the step's subtitle and its last
/// page can never disagree about what was clarified and what was set aside.
/// The counts come from the database, not from the session's routing
/// bookkeeping, so they stay true after a Back and a re-route.
///
/// Null while the snapshot has not loaded — there is nothing to count yet.
final planningInboxTallyProvider = StreamProvider<ClarifyTally?>((ref) {
  final items = ref.watch(
      focusSessionPlanningProvider.select((s) => s.inboxNav.items));
  if (items == null) return Stream.value(null);
  final db = ref.watch(databaseProvider);
  return clarifyTallyStream(db.captureDao.watchClarifyTally(items));
});

// ---------------------------------------------------------------------------
// Review action tracking — used to show affordances when going back
// ---------------------------------------------------------------------------

enum ReviewActionKind {
  stillRelevant,
  updateNextAction,
  waitingFor,
  markDone,
  sendToSomeday,
  trash,
}

class ReviewActionRecord {
  const ReviewActionRecord({
    required this.kind,
    this.actionText,
    this.personTagIds = const {},
  });

  final ReviewActionKind kind;

  /// Recorded Action phrase when [kind] is
  /// [ReviewActionKind.updateNextAction].
  final String? actionText;

  /// Person tag IDs assigned when [kind] is [ReviewActionKind.waitingFor].
  final Set<String> personTagIds;
}

// ---------------------------------------------------------------------------
// FocusSessionPlanningNotifier — step navigation + mutations
// ---------------------------------------------------------------------------

/// Immutable state for the focus session planning UI.
class FocusSessionPlanningState {
  const FocusSessionPlanningState({
    this.currentStep = 0,
    this.availableMinutes = kFallbackAvailableMinutes,
    this.availableTimeSet = false,
    this.energyLevel,
    this.inboxNav = const SnapshotNav<String>(),
    this.inboxRoutings = const {},
    this.pendingSelectedTaskIds = const [],
    this.pinnedStartByTaskId = const {},
    this.reviewedTaskIds = const [],
    this.rolloverSelectedTaskIds = const {},
    this.reviewNav = const SnapshotNav<Todo>(),
    this.reviewActions = const {},
    this.reviewPersonTags = const {},
    this.reviewActionTexts = const {},
    this.reviewStaleIds = const {},
    this.startedSessionId,
  });

  final int currentStep;

  final int availableMinutes;

  /// True once the user has explicitly set available time (not the default).
  final bool availableTimeSet;

  /// User's self-reported energy level for today: 'low' | 'medium' | 'high'.
  final String? energyLevel;

  /// Fixed snapshot of inbox item **IDs** loaded at the start of Step 1
  /// plus the current navigation cursor. items == null until loaded;
  /// ordered oldest-first (FIFO).
  ///
  /// Storing only IDs (not full rows) keeps the snapshot's role narrow — it
  /// pins the order the user is walking through, while the authoritative
  /// attributes are read live from Drift by the clarify card's own subject
  /// binding (`captureProvider`).
  ///
  /// The in-progress clarify draft *is* a third state, and deliberately not
  /// this one's business: a Capture's title and notes are never written while
  /// it is being clarified (ADR-0023), so the typing lives only in the
  /// `ClarifyRetention` store until a verdict lands it on an Outcome. That
  /// store is keyed by Capture id and held outside planning state, so the
  /// snapshot still carries order and nothing else.
  final SnapshotNav<String> inboxNav;

  /// Maps [inboxNav.items] index → the [RoutingKind] last applied at that
  /// position. An absent key means the item at that index has not yet been
  /// processed. Mirrors [PeriodicReviewState.inboxRoutings] so both ceremonies
  /// use the same shape — no projection needed at the call site.
  final Map<int, RoutingKind> inboxRoutings;

  /// Task IDs the user has selected for today's plan (in selection order).
  /// Committed to the DB atomically when [FocusSessionPlanningNotifier.startDay]
  /// is called.
  final List<String> pendingSelectedTaskIds;

  /// Start times the user has set on the day's plan entries, keyed by task id.
  /// Only members of [pendingSelectedTaskIds] hold a pin; absent = Jeeves places
  /// it. Written with the Plan rows by [FocusSessionPlanningNotifier.startDay]'s
  /// `openSession` call.
  final Map<String, DateTime> pinnedStartByTaskId;

  /// Task IDs the user has reviewed but skipped (not selected).
  final List<String> reviewedTaskIds;

  /// Task IDs the rollover pre-selection put in the draft on its own.
  ///
  /// Tracked apart from the user's own picks so a default that no longer
  /// holds can be withdrawn: an Outcome this pre-selection added, which has
  /// since left Next — a **Follow-up** that is no longer due, a route to
  /// Someday — leaves the draft again (CONTEXT.md § Next).
  ///
  /// An Outcome the user picked for themselves is not in here, so it stays in
  /// the draft even when it is not on Next: the plan search offers a wait
  /// whose Follow-up is not yet due, and the user's own pick is theirs.
  final Set<String> rolloverSelectedTaskIds;

  /// Snapshot of tasks needing re-clarification plus the navigation cursor.
  /// Loaded once when Step 2 is entered; the DB is never queried for "next".
  /// items == null until step 2 is entered; an empty list short-circuits the
  /// step entirely.
  final SnapshotNav<Todo> reviewNav;

  /// Recorded action for each review index — used to show selection affordances
  /// when the user navigates back within the review step.
  final Map<int, ReviewActionRecord> reviewActions;

  /// Person-typed tags for each task in [reviewNav.items], keyed by task id.
  /// Loaded alongside the review snapshot so the card can render the delegate
  /// name(s) for the stale waiting-for variant without a per-frame DAO call.
  /// Tasks with no person tag are absent from the map.
  final Map<String, List<Tag>> reviewPersonTags;

  /// Current Action text for each task in [reviewNav.items], keyed by task id.
  /// Absent means the Outcome is Actionless — the state the review step's
  /// "No next action defined" hint names.
  ///
  /// Read from `actions` alongside the snapshot: the Action entity is the only
  /// next-action grain (ADR-0001 story 3).
  final Map<String, String> reviewActionTexts;

  /// Ids in [reviewNav.items] that are Stale: an Action of the Outcome was
  /// completed after it was last clarified. Drives the review card's Stale
  /// hint.
  final Set<String> reviewStaleIds;

  /// The session this performance just opened with Start Day. The open-session
  /// gate lets this one through: it is not a session left open from before.
  final String? startedSessionId;

  FocusSessionPlanningState copyWith({
    int? currentStep,
    int? availableMinutes,
    bool? availableTimeSet,
    String? energyLevel,
    bool clearEnergyLevel = false,
    SnapshotNav<String>? inboxNav,
    Map<int, RoutingKind>? inboxRoutings,
    List<String>? pendingSelectedTaskIds,
    Map<String, DateTime>? pinnedStartByTaskId,
    List<String>? reviewedTaskIds,
    Set<String>? rolloverSelectedTaskIds,
    SnapshotNav<Todo>? reviewNav,
    Map<int, ReviewActionRecord>? reviewActions,
    Map<String, List<Tag>>? reviewPersonTags,
    Map<String, String>? reviewActionTexts,
    Set<String>? reviewStaleIds,
    String? startedSessionId,
    bool clearStartedSessionId = false,
  }) =>
      FocusSessionPlanningState(
        currentStep: currentStep ?? this.currentStep,
        availableMinutes: availableMinutes ?? this.availableMinutes,
        availableTimeSet: availableTimeSet ?? this.availableTimeSet,
        energyLevel: clearEnergyLevel ? null : (energyLevel ?? this.energyLevel),
        inboxNav: inboxNav ?? this.inboxNav,
        inboxRoutings: inboxRoutings ?? this.inboxRoutings,
        pendingSelectedTaskIds:
            pendingSelectedTaskIds ?? this.pendingSelectedTaskIds,
        pinnedStartByTaskId: pinnedStartByTaskId ?? this.pinnedStartByTaskId,
        reviewedTaskIds: reviewedTaskIds ?? this.reviewedTaskIds,
        rolloverSelectedTaskIds:
            rolloverSelectedTaskIds ?? this.rolloverSelectedTaskIds,
        reviewNav: reviewNav ?? this.reviewNav,
        reviewActions: reviewActions ?? this.reviewActions,
        reviewPersonTags: reviewPersonTags ?? this.reviewPersonTags,
        reviewActionTexts: reviewActionTexts ?? this.reviewActionTexts,
        reviewStaleIds: reviewStaleIds ?? this.reviewStaleIds,
        startedSessionId: clearStartedSessionId
            ? null
            : (startedSessionId ?? this.startedSessionId),
      );
}

final focusSessionPlanningProvider =
    NotifierProvider<FocusSessionPlanningNotifier, FocusSessionPlanningState>(
  FocusSessionPlanningNotifier.new,
);

class FocusSessionPlanningNotifier extends Notifier<FocusSessionPlanningState> {
  bool _loadingInboxSnapshot = false;

  /// Re-entrancy guard for [advanceStep]. Held until the end of the current
  /// event-loop turn (mirroring PeriodicReviewNotifier's `_isTransitioning`
  /// discipline) so a rapid double-tap advances exactly one step, whether
  /// the branch awaits a snapshot load or is otherwise synchronous.
  bool _advancing = false;

  /// The sitting clock: how long the planning screen was on screen, banked
  /// by the kind of item the step was showing.
  ///
  /// Not part of the state: the bank is working memory, and it reaches the
  /// user once, as the recorded pace of a completed performance.
  final CeremonySittingClock _sittingClock = CeremonySittingClock();

  /// This performance's own id, minted when it first leaves the intro.
  ///
  /// The recorded pace is stored under it, so a performance that is
  /// recorded twice writes the same key.
  String? _sittingId;

  /// How many Captures and how many Outcomes this performance has walked.
  ///
  /// Counted as the cursor advances, not read from a snapshot's cursor: the
  /// review snapshot is loaded again on every entry to the review step, so
  /// its cursor starts over while the walk the user made cannot be
  /// un-made. Counting the walks keeps the recorded count and the recorded
  /// time describing the same effort, so the cost per item is the user's
  /// own pace and not a number inflated by a detour.
  int _capturesWalked = 0;
  int _outcomesWalked = 0;

  /// Whether the planning screen is on screen, and whether the app is in the
  /// foreground.
  ///
  /// The performance is on screen when both hold. Leaving its screen is
  /// leaving the performance, and so is the app going to the background.
  bool _screenMounted = false;
  bool _appInForeground = true;

  bool get _planningOnScreen => _screenMounted && _appInForeground;

  /// Bumped whenever a performance ends and the draft is reset. A
  /// [ensureAvailableTimePreload] that began before the reset must not apply
  /// its (possibly stale) read to the next draft (#825).
  int _planningGeneration = 0;

  /// The id Start Day published before its session row committed, while that
  /// write is still in flight.
  ///
  /// Not part of the state: the state carries the id so the screen's gate can
  /// match the session the stream shows, but only the notifier knows whether
  /// that id names a session that opened or one still on its way (#1302).
  ///
  /// It names the newest start that is still in flight, so a start may only
  /// take it back when it still owns it: a failed start that clears a newer
  /// start's marker would let the screen's cleanup read that start as
  /// finished and drop the draft (#1302).
  String? _provisionalSessionId;

  @override
  FocusSessionPlanningState build() {
    Future.microtask(ensureRolloverPreload);
    Future.microtask(ensureAvailableTimePreload);
    // Deliberately no subscription to [activeSessionProvider] here: it is a
    // live Drift watch, and every widget test that builds this notifier would
    // hang in pumpAndSettle (docs/TESTING.md). The void-on-session-open rule
    // lives in [sessionOpeningWatcherProvider], which only the Nudge triggers
    // keep alive, and tells [dailyPlanningStartedProvider].
    return const FocusSessionPlanningState();
  }

  DailyPlanningStartedNotifier get _started =>
      ref.read(dailyPlanningStartedProvider.notifier);

  GtdDatabase get _db => ref.read(databaseProvider);
  ClarificationService get _clarification =>
      ref.read(clarificationServiceProvider);
  String get _userId => ref.read(currentUserIdProvider);

  /// (Re)computes rollover pre-selection from the most recently closed session
  /// and merges it into [pendingSelectedTaskIds] so carried-over tasks arrive
  /// pre-selected in the Plan Summary.
  ///
  /// Idempotent and safe to call on every planning entry: the notifier
  /// [build] microtask (cold start), [reEnterPlanning] (the sequenced
  /// Shutdown → Planning replan), and the planning screen mount (warm-process
  /// replan). A once-per-build preload missed every in-process replan path
  /// (#461); recomputing at each entry closes that gap.
  ///
  /// Skipped entirely while a session is open ([FocusSessionDao.getActiveSession]
  /// non-null): a mid-day cold start would otherwise read the *previous*
  /// period's rollover ids — already consumed by the open plan — into a fresh
  /// draft. The blocked-start interstitial owns that state (ADR-0020).
  ///
  /// Merge respects **both** lists: an id is added only when it is neither
  /// already pending nor in [reviewedTaskIds], so a task the user deliberately
  /// skipped or deselected is never resurrected by a repeated call. (An
  /// [undoTaskReview] clears a task from both lists by design, so a later call
  /// legitimately restores it as the rollover default — CONTEXT.md § Engagement.)
  ///
  /// A default that no longer holds is withdrawn: an Outcome this
  /// pre-selection added, which has since left Next — a **Follow-up** that is
  /// no longer due, a route to Someday — leaves the draft again, so
  /// [startDay] does not commit it. Only ids this pre-selection added are
  /// withdrawn ([FocusSessionPlanningState.rolloverSelectedTaskIds]); an
  /// Outcome the user picked for themselves stays, even when it is not on
  /// Next.
  ///
  /// Read-only over dispositions: no Disposition is minted here — carrying a
  /// task over stays a user decision (CONTEXT.md § Engagement, Disposition).
  ///
  /// A wait is carried over only once its **Follow-up** is due, so a wait
  /// whose follow-up is still ahead is not pre-selected (CONTEXT.md § Next).
  Future<void> ensureRolloverPreload() async {
    if (await _db.focusSessionDao.getActiveSession() != null) return;
    if (!ref.mounted) return;
    final ids = await _db.focusSessionDao.getLastClosedSessionRolloverTaskIds(
      followUpDay: localDayOf(ref.read(clockProvider)()),
    );
    if (!ref.mounted) return;
    final qualifying = ids.toSet();
    final pending = Set.of(state.pendingSelectedTaskIds);
    final reviewed = Set.of(state.reviewedTaskIds);
    // The defaults that no longer hold: the Outcome left Next since this
    // pre-selection added it.
    final withdrawn = state.rolloverSelectedTaskIds.difference(qualifying);
    final newIds = ids
        .where((id) => !pending.contains(id) && !reviewed.contains(id))
        .toList();
    if (withdrawn.isEmpty && newIds.isEmpty) return;
    final kept = _withoutStaleDefaults(state, qualifying);
    state = kept.copyWith(
      pendingSelectedTaskIds: [...newIds, ...kept.pendingSelectedTaskIds],
      rolloverSelectedTaskIds: {...kept.rolloverSelectedTaskIds, ...newIds},
    );
  }

  /// The draft without the automatic defaults that no longer hold.
  ///
  /// [qualifying] is the set of Outcomes that still hold the default: the
  /// rollover ids that are still on Next. An Outcome this pre-selection added
  /// that is not in it has left Next, so it leaves the draft — and gives up
  /// its start-time pin with it. Only ids this pre-selection added are
  /// withdrawn; an Outcome the user picked for themselves stays.
  FocusSessionPlanningState _withoutStaleDefaults(
    FocusSessionPlanningState current,
    Set<String> qualifying,
  ) {
    final withdrawn = current.rolloverSelectedTaskIds.difference(qualifying);
    if (withdrawn.isEmpty) return current;
    return current.copyWith(
      pendingSelectedTaskIds: current.pendingSelectedTaskIds
          .where((id) => !withdrawn.contains(id))
          .toList(),
      // A withdrawn Outcome is no longer in the plan, so it holds no pin.
      pinnedStartByTaskId: Map.of(current.pinnedStartByTaskId)
        ..removeWhere((id, _) => withdrawn.contains(id)),
      rolloverSelectedTaskIds:
          current.rolloverSelectedTaskIds.difference(withdrawn),
    );
  }

  /// Reconciles the rollover pre-selection's defaults against Next.
  ///
  /// A default that no longer holds is withdrawn: an Outcome this
  /// pre-selection added, which has since left Next — a **Follow-up** that is
  /// no longer due, a route to Someday, a completed Outcome — leaves the
  /// draft again, so [startDay] does not commit it. Only ids this
  /// pre-selection added are withdrawn
  /// ([FocusSessionPlanningState.rolloverSelectedTaskIds]); an Outcome the
  /// user picked for themselves stays, even when it is not on Next.
  ///
  /// [ensureRolloverPreload] reconciles when the draft is built and at every
  /// planning entry. Eligibility can change while the draft is open — the
  /// peek editor moves a **Follow-up** date in place, with no preload and no
  /// remount behind it — and the session rows are written from the pending
  /// ids, so the reconciliation runs again where it matters: after the peek
  /// editor closes, and before Start Day commits the draft.
  ///
  /// Reads only, and never blocks the day: a read that fails leaves the draft
  /// as it is, so the user still starts the day they planned.
  Future<void> reconcileRolloverSelections() async {
    if (state.rolloverSelectedTaskIds.isEmpty) return;
    Set<String> qualifying;
    try {
      qualifying =
          (await _db.focusSessionDao.getLastClosedSessionRolloverTaskIds(
        followUpDay: localDayOf(ref.read(clockProvider)()),
      )).toSet();
    } catch (e) {
      debugPrint('Could not reconcile the rollover defaults: $e');
      return;
    }
    if (!ref.mounted) return;
    final kept = _withoutStaleDefaults(state, qualifying);
    if (identical(kept, state)) return;
    state = kept;
  }

  /// Pre-fills [FocusSessionPlanningState.availableMinutes] from the available
  /// time the previous session was planned with (#825).
  ///
  /// Idempotent; called at the same planning entry points as
  /// [ensureRolloverPreload]. Applies only while the user has not edited the
  /// time in the current draft ([FocusSessionPlanningState.availableTimeSet]
  /// false), and never sets that flag. A missing or invalid stored value
  /// (non-integer, outside 1–1440) yields [kFallbackAvailableMinutes].
  Future<void> ensureAvailableTimePreload() async {
    final generation = _planningGeneration;
    final raw = await _db.userPreferencesDao
        .get(_userId, kLastSessionAvailableMinutesKey);
    if (!ref.mounted ||
        generation != _planningGeneration ||
        state.availableTimeSet) {
      return;
    }
    final stored = raw == null ? null : int.tryParse(raw);
    final minutes = stored != null &&
            stored >= _kMinAvailableMinutes &&
            stored <= _kMaxAvailableMinutes
        ? stored
        : kFallbackAvailableMinutes;
    if (minutes == state.availableMinutes) return;
    state = state.copyWith(availableMinutes: minutes);
  }

  // ---- Step navigation -------------------------------------------------------

  Future<void> advanceStep() async {
    if (_advancing) return;
    _advancing = true;
    final sessionOpeningsAtStart = _started.sessionOpeningsSeen;
    try {
      final next = state.currentStep + 1;
      if (next == 2) {
        // Crossing into Review Tasks (step 2 — step 1 is Clarify Inbox, step 0
        // the intro). Load the review snapshot on entry, never earlier: items
        // clarified during Clarify Inbox get a current Action and must not
        // surface here. The step always renders — an empty snapshot shows the
        // empty-state view and the user clicks Next to advance (CONTEXT.md
        // § Wizard: steps do not auto-skip).
        final items = await _db.todoDao.getNeedsReview(
          actionlessReviewCutoff: ref.read(actionlessReviewCutoffProvider)(),
          followUpDay: localDayOf(ref.read(clockProvider)()),
        );
        if (!ref.mounted) return;
        // Batched person-tag lookup so the stale waiting-for card variant
        // can render delegate names without a per-frame DAO call.
        final personTags = await _db.todoDao.getPersonTagsForTodos(
          items.map((t) => t.id).toSet(),
        );
        if (!ref.mounted) return;
        // Batched current-Action lookup, same discipline: one query for the
        // whole snapshot rather than a DAO call per rendered card.
        final actionTexts = await _db.actionDao.getCurrentActionTexts(
          items.map((t) => t.id).toSet(),
        );
        if (!ref.mounted) return;
        // Which of them are Stale (an Action finished after the last
        // clarification) — the same SQL as the queue predicate's Stale branch.
        final staleIds = await _db.todoDao.getActionTerminationStaleIds(
          items.map((t) => t.id).toSet(),
        );
        if (!ref.mounted) return;
        state = state.copyWith(
          reviewStaleIds: staleIds,
          reviewNav: SnapshotNav<Todo>(items: items),
          reviewActions: {},
          reviewPersonTags: personTags,
          reviewActionTexts: actionTexts,
        );
      }
      // The awaits above can span a session opening through sync, which voids
      // the latch; do not restore it from the pre-await decision — not even
      // when that session has closed again before this point.
      final needsLatch = !ref.read(dailyPlanningStartedProvider) && next > 0;
      var sessionOpenNow = needsLatch &&
          _started.sessionOpeningsSeen != sessionOpeningsAtStart;
      if (needsLatch && !sessionOpenNow) {
        sessionOpenNow = await _db.focusSessionDao.getActiveSession() != null;
        // This read is itself an await: an opening observed while it was
        // pending is still an opening, even if the session has closed again.
        if (_started.sessionOpeningsSeen != sessionOpeningsAtStart) {
          sessionOpenNow = true;
        }
      }
      if (!ref.mounted) return;
      if (needsLatch && !sessionOpenNow) _started.latch();
      _applyStep(next.clamp(0, _maxStepIndex));
      // Hold the guard through the rest of the current event-loop turn so a
      // second call from the same tap burst is dropped even on the branch
      // with no snapshot load to await.
      await Future<void>.microtask(() {});
    } finally {
      _advancing = false;
    }
  }

  /// Steps back within the review step to the previous item.
  void reviewBack() {
    if (state.reviewNav.canGoBack) {
      state = state.copyWith(reviewNav: state.reviewNav.previous());
    }
  }

  /// Skips the current review item without writing anything to the DB.
  /// Called by the Next button while the review step still has pending items.
  void skipReviewItem() {
    if (!state.reviewNav.isComplete) {
      // An Outcome the cursor leaves behind was walked: the walk counts it.
      _outcomesWalked++;
      state = state.copyWith(reviewNav: state.reviewNav.next());
    }
  }

  void goToStep(int step) {
    if (step > 0) _started.latch();
    _applyStep(step.clamp(0, _maxStepIndex));
  }

  /// Moves the performance to [step] and keeps the sitting clock in step
  /// with it.
  ///
  /// Every step change goes through here, so the clock always counts the
  /// kind of item the step shows.
  void _applyStep(int step) {
    state = state.copyWith(currentStep: step);
    if (step >= 1) _sittingId ??= uuid.v4();
    _syncSittingClock();
  }

  /// What kind of item the step shows, and so what the clock counts.
  ///
  /// The inbox step shows Captures; the review step shows Outcomes; the
  /// intro and the Energy, Time and Plan steps show neither.
  static CeremonyItemKind? _kindForStep(int step) {
    switch (step) {
      case 1:
        return CeremonyItemKind.capture;
      case 2:
        return CeremonyItemKind.outcome;
      default:
        return null;
    }
  }

  /// Starts, stops or re-aims the sitting clock to match the current step
  /// and whether the performance is on screen.
  void _syncSittingClock() {
    if (!ref.mounted) return;
    final kind = _kindForStep(state.currentStep);
    final shouldRun = _planningOnScreen &&
        state.currentStep >= 1 &&
        state.currentStep <= _maxStepIndex - 1;
    if (!shouldRun) {
      _sittingClock.stop(ref.read(clockProvider)());
      return;
    }
    if (_sittingClock.isRunning) {
      _sittingClock.switchKind(ref.read(clockProvider)(), kind);
    } else {
      _sittingClock.start(ref.read(clockProvider)(), kind);
    }
  }

  /// The planning screen is on screen. The sitting clock may run.
  void onPlanningScreenMounted() {
    _screenMounted = true;
    _syncSittingClock();
  }

  /// The planning screen has gone. The sitting clock stops.
  void onPlanningScreenUnmounted() {
    _screenMounted = false;
    _syncSittingClock();
  }

  /// The app went to the background: the performance left the screen.
  void onAppHidden() {
    _appInForeground = false;
    _syncSittingClock();
  }

  /// The app came back to the foreground.
  void onAppShown() {
    _appInForeground = true;
    _syncSittingClock();
  }

  /// Records that the user is editing the available time without changing the
  /// value — an intermediate empty/zero entry (e.g. hours cleared mid-typing).
  /// Stops a late [ensureAvailableTimePreload] from overwriting the field.
  void markAvailableTimeEdited() {
    if (state.availableTimeSet) return;
    state = state.copyWith(availableTimeSet: true);
  }

  void setAvailableTime(int minutes) {
    state = state.copyWith(availableMinutes: minutes, availableTimeSet: true);
  }

  void setEnergyLevel(String level) {
    state = state.copyWith(energyLevel: level);
  }

  // ---- Inbox clarification (Step 1) — snapshot navigation -------------------

  /// Loads the inbox snapshot once. Idempotent: subsequent calls are no-ops.
  ///
  /// Matches Weekly Review's loader — the full inbox, unfiltered by the
  /// user's active context-tag filter. Daily Planning's purpose is the same
  /// as Weekly Review's at this step: clear every inbox item by giving it a
  /// disposition.
  Future<void> loadInboxSnapshot() async {
    if (state.inboxNav.isLoaded || _loadingInboxSnapshot) return;
    _loadingInboxSnapshot = true;
    try {
      // Captures with `clarified_at IS NULL` (ADR-0006) — the snapshot holds
      // Capture ids, and each one is clarified *into* a new Outcome.
      final items = await _db.captureDao.watchInbox().first;
      state = state.copyWith(
        inboxNav: state.inboxNav
            .withItems(items.reversed.map((c) => c.id).toList()),
      );
    } finally {
      _loadingInboxSnapshot = false;
    }
  }

  /// Advances the inbox cursor by one (no bounds check — callers must not call
  /// when already past the end).
  void nextInboxItem() {
    // A Capture the cursor leaves behind was handled: the walk counts it.
    if (state.inboxNav.index < state.inboxNav.length) _capturesWalked++;
    state = state.copyWith(inboxNav: state.inboxNav.next());
  }

  /// Pure navigation: decrements the inbox cursor (clamped to 0). The DB is
  /// not touched on Back — any prior routing remains applied so the
  /// "previously selected" affordance can render on revisit. Re-tapping a
  /// destination is what reverts the prior routing (handled inside each
  /// destination handler).
  void previousInboxItem() {
    if (state.inboxNav.index <= 0) return;
    state = state.copyWith(inboxNav: state.inboxNav.previous());
  }

  /// Sets the rest of the inbox snapshot aside: the cursor jumps to the end
  /// of the snapshot and the walk is over.
  ///
  /// Writes nothing and records no routing — the Captures that were not
  /// reached keep their place in the Inbox and come back at the next sitting.
  /// Back from the step's last page returns to the Capture the user skipped
  /// from, with its draft intact.
  void skipInboxItem() =>
      state = state.copyWith(inboxNav: state.inboxNav.skipRest());

  /// State-only sibling to [_routeInboxItem]. Used by callsites where the
  /// DAO write has already happened inside the action widget
  /// ([ProcessToHandlers]) and only the in-session bookkeeping remains.
  void recordInboxRoutingAndAdvance(RoutingKind kind) {
    final idx = state.inboxNav.index;
    state = state.copyWith(
      inboxRoutings: {
        ...state.inboxRoutings,
        idx: kind,
      },
    );
    nextInboxItem();
  }

  /// Clarifies the snapshot Capture at [idx] with the verdict [to]. Records
  /// [kind] in [inboxRoutings] and advances the cursor.
  ///
  /// Every destination except Trash creates a **new** Outcome, links it back
  /// to the Capture as provenance and stamps `clarified_at` (ADR-0006). Trash
  /// is the zero-Outcome discard: it stamps and creates nothing, so a
  /// discarded Capture never appears on the Trash List. [title] defaults to the
  /// Capture's own title; its tag hints seed the new Outcome's tags.
  ///
  /// Bails out without mutating state if the snapshot row no longer exists
  /// in the DB (deleted before or during the write). Idempotent under
  /// rapid re-taps: the cursor advance check at the end discards a second
  /// call's state mutation when the first call has already advanced.
  ///
  /// Note: the routing write is a multi-statement transaction that checks for
  /// the Capture itself and throws [CaptureNotFoundError] when it is gone. That
  /// error is the gate: it is caught (and only it) and the step is skipped
  /// silently, with no record and no cursor move. The Capture read below is a
  /// data read (default title and notes), not an existence guard.
  Future<void> _routeInboxItem(
    String captureId, {
    required RoutingKind to,
    String? title,
    String? actionText,
    Set<String>? personTagIds,
  }) async {
    final idx = state.inboxNav.index;
    try {
      if (to == RoutingKind.trash) {
        await _clarification.discardCapture(captureId);
      } else {
        final capture = await _db.captureDao.getCapture(captureId);
        if (capture == null) return;
        await _clarification.clarifyCaptureToOutcome(
          captureId,
          to: to,
          userId: _userId,
          title: title ?? capture.title,
          notes: capture.notes,
          action: actionText == null ? null : ActionDraft(text: actionText),
          personTagIds: personTagIds,
          tagIds: await _db.captureDao.tagHintIdsForCapture(captureId),
        );
      }
    } on CaptureNotFoundError {
      return;
    }
    if (state.inboxNav.index != idx) return;
    state = state.copyWith(
      inboxRoutings: {
        ...state.inboxRoutings,
        idx: to,
      },
    );
    nextInboxItem();
  }

  /// Clarifies the current Capture into a Next Action, recording [title] as
  /// the new Outcome's next-action text.
  ///
  /// Giving the new Outcome a current Action prevents it from immediately
  /// surfacing as Actionless in the re-clarification surface after
  /// inbox-clarify.
  Future<void> processInboxItem(String id, {required String title}) =>
      _routeInboxItem(
        id,
        to: RoutingKind.nextAction,
        title: title,
        actionText: title,
      );

  /// Clarifies the current Capture into a delegated Outcome.
  ///
  /// [personTagIds] must carry the delegates the picker collected: the Outcome
  /// does not exist until this call, so there is no row for the picker to have
  /// assigned them to beforehand. Routing to Waiting For without them would
  /// create an Outcome that lands on Next and never surfaces on Waiting For.
  Future<void> processInboxItemToWaitingFor(
    String id, {
    required String title,
    required Set<String> personTagIds,
  }) =>
      _routeInboxItem(
        id,
        to: RoutingKind.waitingFor,
        title: title,
        actionText: title,
        personTagIds: personTagIds,
      );

  /// Clarifies the current Capture into a Someday/Maybe Outcome.
  Future<void> processInboxItemToMaybe(String id) =>
      _routeInboxItem(id, to: RoutingKind.maybe);

  /// Discards the current Capture — a zero-Outcome clarification (ADR-0006).
  /// Stamps `clarified_at` and creates nothing; the Capture itself is never
  /// deleted, so Back can still revisit it.
  Future<void> processInboxItemToTrash(String id) =>
      _routeInboxItem(id, to: RoutingKind.trash);

  /// Clarifies the current Capture into an already-achieved Outcome.
  Future<void> processInboxItemToDone(String id) =>
      _routeInboxItem(id, to: RoutingKind.done);

  /// Returns the IDs of person-typed tags currently assigned to [todoId].
  /// Used to pre-seed the Waiting For person picker on revisit.
  Future<Set<String>> getPersonTagIds(String todoId) =>
      _clarification.getPersonTagIds(todoId);

  // ---- Task mutations (Step 2 — Next review) -------------------------

  /// Adds [ids] to the pending day's plan in a single state publish
  /// (in-memory; committed by [startDay]).
  ///
  /// Ids already selected — and any duplicates within [ids] — are skipped, so
  /// the pending list never gains a repeat. Each newly added id is removed from
  /// the reviewed/skipped list (picking up a task un-skips it). If nothing new
  /// is added the state is left untouched (no rebuild), preserving the
  /// early-return semantics [selectTask] relied on.
  ///
  /// A task the user picks is theirs: it stops being the rollover
  /// pre-selection's default, so the pre-selection does not withdraw it when
  /// the Outcome later leaves Next. The plan search offers a wait whose
  /// **Follow-up** is not yet due, and that pick stands.
  void selectTasks(List<String> ids) {
    final existing = state.pendingSelectedTaskIds.toSet();
    final toAdd = <String>[];
    for (final id in ids) {
      // Set.add returns false when the id is already present, covering both
      // already-selected ids and repeats within [ids].
      if (existing.add(id)) toAdd.add(id);
    }
    final automatic =
        state.rolloverSelectedTaskIds.difference(ids.toSet()).toSet();
    if (toAdd.isEmpty &&
        automatic.length == state.rolloverSelectedTaskIds.length) {
      return;
    }
    final addedSet = toAdd.toSet();
    state = state.copyWith(
      pendingSelectedTaskIds: [...state.pendingSelectedTaskIds, ...toAdd],
      // Remove any newly selected task from the skipped list.
      reviewedTaskIds:
          state.reviewedTaskIds.where((t) => !addedSet.contains(t)).toList(),
      rolloverSelectedTaskIds: automatic,
    );
  }

  /// Adds [id] to the pending day's plan (in-memory; committed by [startDay]).
  void selectTask(String id) => selectTasks([id]);

  /// Records [id] as skipped (reviewed but not selected).
  void skipTask(String id) {
    if (state.reviewedTaskIds.contains(id)) return;
    state = state.copyWith(
      reviewedTaskIds: [...state.reviewedTaskIds, id],
      // Remove from selected list if the user previously selected this task.
      pendingSelectedTaskIds:
          state.pendingSelectedTaskIds.where((t) => t != id).toList(),
      pinnedStartByTaskId: _withoutPin(id),
      // A skipped task is not in the draft, so it is not the rollover
      // pre-selection's default either.
      rolloverSelectedTaskIds:
          state.rolloverSelectedTaskIds.where((t) => t != id).toSet(),
    );
  }

  /// Returns [id] to the unreviewed pool by removing it from both lists.
  void undoTaskReview(String id) {
    state = state.copyWith(
      pendingSelectedTaskIds:
          state.pendingSelectedTaskIds.where((t) => t != id).toList(),
      pinnedStartByTaskId: _withoutPin(id),
      reviewedTaskIds: state.reviewedTaskIds.where((t) => t != id).toList(),
      // Back in the unreviewed pool: not in the draft, so not the rollover
      // pre-selection's default either. A later preload may restore it.
      rolloverSelectedTaskIds:
          state.rolloverSelectedTaskIds.where((t) => t != id).toSet(),
    );
  }

  Map<String, DateTime> _withoutPin(String id) =>
      Map.of(state.pinnedStartByTaskId)..remove(id);

  /// Sets, or with a null [startAt] clears, the start time the user gives [id]
  /// in today's plan. In-memory; committed with the Plan by [startDay]. A task
  /// that is not selected cannot hold a pin, so this is then a no-op.
  void setPinnedStart(String id, DateTime? startAt) {
    if (!state.pendingSelectedTaskIds.contains(id)) return;
    state = state.copyWith(
      pinnedStartByTaskId: startAt == null
          ? _withoutPin(id)
          : {...state.pinnedStartByTaskId, id: startAt.toUtc()},
    );
  }

  Future<void> deferTask(String id) => _db.todoDao.deferTaskToMaybe(id);

  // ---- Task mutations (Step 3 — Scheduled review) ----------------------------

  /// Adds [id] to the pending day's plan (same as [selectTask]).
  void confirmScheduledTask(String id) => selectTask(id);

  Future<void> rescheduleTask(String id, DateTime newDate) =>
      _db.todoDao.rescheduleTask(id, newDate);

  // ---- Task mutations (Step 4 — Time Estimates) ------------------------------

  Future<void> setTimeEstimate(String id, int minutes) =>
      _db.todoDao.updateFields(id, timeEstimate: minutes);

  // ---- Task Review (Step 2) --------------------------------------------------

  /// "Still relevant" — only available for Stale tasks. Routes through
  /// [ClarificationService.clarifyToOutcome] so a prior in-session
  /// resolution (markDone / sendToSomeday / trash) is undone in the same
  /// write that stamps `last_clarified_at`.
  Future<void> confirmReviewItemRelevant(String id) async {
    final idx = state.reviewNav.index;
    final landed = await _clarification.clarifyToOutcome(
      id,
      to: RoutingKind.nextAction,
      userId: _userId,
    );
    if (!landed) return;
    if (state.reviewNav.index != idx) return;
    _recordAndAdvance(
      const ReviewActionRecord(kind: ReviewActionKind.stillRelevant),
    );
  }

  /// "Waiting for…" — a legacy bundled helper: it commits the route itself
  /// via [ClarificationService.clarifyToOutcome], then reads back whatever
  /// delegates are assigned to the Outcome and advances the cursor. Retained
  /// because the test suite drives it directly; widget-owned routing commits
  /// through `ProcessToHandlers` and reports via
  /// [recordReviewActionAndAdvance] instead.
  ///
  /// Routing is intent-only; the Outcome's current Action is on an orthogonal
  /// axis and is not touched here. The (now-removed) "Waiting for…"
  /// placeholder for actionless tasks belonged to the user-action axis,
  /// not the routing axis — the next-action dialog is the user-facing
  /// path for setting the phrase.
  Future<void> markReviewItemWaitingFor(String id) async {
    final idx = state.reviewNav.index;
    final landed = await _clarification.clarifyToOutcome(
      id,
      to: RoutingKind.waitingFor,
      userId: _userId,
    );
    if (!landed) return;
    if (state.reviewNav.index != idx) return;
    final tagIds = await _db.tagDao.getPersonTagIdsForTodo(id);
    if (state.reviewNav.index != idx) return;
    _recordAndAdvance(ReviewActionRecord(
      kind: ReviewActionKind.waitingFor,
      personTagIds: tagIds,
    ));
  }

  /// "Mark done" — sets done_at and stamps last_clarified_at.
  Future<void> markReviewItemDone(String id) async {
    final idx = state.reviewNav.index;
    final landed = await _clarification.clarifyToOutcome(
      id,
      to: RoutingKind.done,
      userId: _userId,
    );
    if (!landed) return;
    if (state.reviewNav.index != idx) return;
    _recordAndAdvance(const ReviewActionRecord(kind: ReviewActionKind.markDone));
  }

  /// "Send to Someday" — sets intent='maybe' and stamps last_clarified_at.
  Future<void> deferReviewItemToSomeday(String id) async {
    final idx = state.reviewNav.index;
    final landed = await _clarification.clarifyToOutcome(
      id,
      to: RoutingKind.maybe,
      userId: _userId,
    );
    if (!landed) return;
    if (state.reviewNav.index != idx) return;
    _recordAndAdvance(
      const ReviewActionRecord(kind: ReviewActionKind.sendToSomeday),
    );
  }

  /// "Trash" — sets intent='trash' and stamps last_clarified_at.
  Future<void> trashReviewItem(String id) async {
    final idx = state.reviewNav.index;
    final landed = await _clarification.clarifyToOutcome(
      id,
      to: RoutingKind.trash,
      userId: _userId,
    );
    if (!landed) return;
    if (state.reviewNav.index != idx) return;
    _recordAndAdvance(const ReviewActionRecord(kind: ReviewActionKind.trash));
  }

  void _recordAndAdvance(ReviewActionRecord record) {
    final index = state.reviewNav.index;
    // An Outcome the cursor leaves behind was walked: the walk counts it.
    if (index < state.reviewNav.length) _outcomesWalked++;
    state = state.copyWith(
      reviewNav: state.reviewNav.next(),
      reviewActions: {...state.reviewActions, index: record},
    );
  }

  /// State-only sibling to the [confirmReviewItemRelevant] /
  /// [markReviewItem*] family. Used by callsites where the DAO write has
  /// already happened inside the action widget ([ProcessToHandlers]) and
  /// only the in-session bookkeeping remains.
  void recordReviewActionAndAdvance(ReviewActionRecord record) =>
      _recordAndAdvance(record);

  /// Records the next-action review and advances, reading the Outcome's
  /// current Action for the phrase.
  ///
  /// The route has landed by the time this runs - a blank save falls back to
  /// the Outcome's title rather than skipping the write - so the phrase the
  /// user saved is on the Outcome and can be read back for the in-session
  /// record.
  Future<void> recordNextActionReviewAndAdvance(String outcomeId) async {
    final current = await _db.actionDao.getCurrentAction(outcomeId);
    recordReviewActionAndAdvance(ReviewActionRecord(
      kind: ReviewActionKind.updateNextAction,
      actionText: current?.actionText.trim(),
    ));
  }

  // ---- Ritual lifecycle ------------------------------------------------------

  /// Opens a new [FocusSession] with the pending task list.
  ///
  /// Guards the single-open-session invariant (ADR-0020): if a session is
  /// already open, the [FocusSessionDao.openSession] throw is the backstop —
  /// the UI gates on this by routing the user through Evening Shutdown first.
  /// On success, today's Daily Planning notification is now moot (a qualifying
  /// session exists), so its pending one-off fire is cancelled.
  ///
  /// The session's id goes into the planning state **before** the row commits,
  /// so the open-session stream never shows this session as a blocker
  /// (#1302): the screen's gate matches the stream's session against this id.
  Future<void> startDay() async {
    // The draft's automatic defaults are reconciled against Next before the
    // session rows are written: eligibility can change while the draft is
    // open (the peek editor moves a **Follow-up** date in place), and the
    // session is written from the pending ids. Only a draft that carries
    // automatic defaults has anything to reconcile, and a draft without them
    // opens its session in the same tick as it always did.
    if (state.rolloverSelectedTaskIds.isNotEmpty) {
      await reconcileRolloverSelections();
    }
    final startedSessionId = uuid.v4();
    // Provisional until the row commits: the open-session stream can carry
    // the session before this write returns.
    _provisionalSessionId = startedSessionId;
    state = state.copyWith(startedSessionId: startedSessionId);
    try {
      await _db.focusSessionDao.openSession(
        id: startedSessionId,
        userId: _userId,
        taskIds: state.pendingSelectedTaskIds,
        pinnedStartByTaskId: state.pinnedStartByTaskId,
        // The Outcomes the user tapped Skip on (the set the skipped list shows):
        // each counts as a pass-over toward Bypassed.
        skippedTaskIds: state.reviewedTaskIds
            .where((id) => !state.pendingSelectedTaskIds.contains(id))
            .toSet(),
      );
    } catch (_) {
      // The day did not start: take the id back out, so a session that was
      // never opened is not mistaken for one, and keep the draft so the user
      // can retry.
      //
      // Only this attempt's own marker is taken back. A newer Start Day that
      // is still opening owns the marker now, and clearing it here would
      // leave that start looking finished: the screen's cleanup would then
      // read it as a session that opened and drop the draft with it (#1302).
      if (_provisionalSessionId == startedSessionId) {
        _provisionalSessionId = null;
      }
      if (ref.mounted && state.startedSessionId == startedSessionId) {
        state = state.copyWith(clearStartedSessionId: true);
      }
      rethrow;
    }
    // The session is open: its id is no longer provisional — unless a newer
    // Start Day is still opening, which owns the marker until it finishes.
    if (_provisionalSessionId == startedSessionId) {
      _provisionalSessionId = null;
    }
    final plannedMinutes = state.availableMinutes;
    // The performance is over: record what it cost the user before the
    // draft is reset. A failed write never stops the day from starting.
    _sittingClock.stop(ref.read(clockProvider)());
    final pace = _buildSittingPace();
    unawaited(_recordSittingPace(pace));
    _planningGeneration++;
    _started.clear();
    state = FocusSessionPlanningState(
      energyLevel: state.energyLevel,
      availableMinutes: state.availableMinutes,
      startedSessionId: startedSessionId,
    );
    _sittingClock.reset();
    _sittingId = null;
    _capturesWalked = 0;
    _outcomesWalked = 0;
    // Retained clarify drafts belong to the performance that produced them,
    // the same as the inbox snapshot and its cursor above.
    ref.read(clarifyRetentionProvider).clearAll();
    // Remember this session's planned time as the next planning's default.
    // Not awaited: the session is open and the draft reset, so the caller must
    // be free to navigate to Now while the preference store is slow or failing
    // (the planning screen renders nothing in between). Skipped when unchanged
    // so an ordinary day authors no redundant sync op.
    _preferenceWrite = _rememberPlannedMinutes(plannedMinutes);
  }

  /// Records what this performance cost the user: how long it spent on
  /// Captures and on Outcomes, and how many of each it handled.
  ///
  /// Only a performance that reached Start Day is recorded — one abandoned
  /// on the way records nothing. The record is stored under this
  /// performance's own id, so writing it twice writes the same key.
  ///
  /// A failed write never stops the day from starting: the record is worth
  /// less than the user's day.
  CeremonySittingPace? _buildSittingPace() {
    final id = _sittingId;
    if (id == null) return null;
    return CeremonySittingPace(
      id: id,
      ceremony: CeremonyKind.dailyPlanning,
      completedAt: ref.read(clockProvider)().toUtc(),
      captureCount: _capturesHandled,
      captureForegroundMs:
          _sittingClock.foregroundFor(CeremonyItemKind.capture).inMilliseconds,
      outcomeCount: _outcomesHandled,
      outcomeForegroundMs:
          _sittingClock.foregroundFor(CeremonyItemKind.outcome).inMilliseconds,
    );
  }

  Future<void> _recordSittingPace(CeremonySittingPace? pace) async {
    if (pace == null) return;
    try {
      await recordCeremonySitting(ref, pace);
    } catch (e) {
      debugPrint('Could not record the performance\'s pace: $e');
    }
  }

  /// How many Captures this performance handled: the ones the inbox walk
  /// reached. Captures the Skip set aside were not handled.
  int get _capturesHandled => _capturesWalked;

  /// How many Outcomes this performance handled: the ones the review walk
  /// reached.
  int get _outcomesHandled => _outcomesWalked;

  Future<void> _preferenceWrite = Future<void>.value();

  /// Completes when the last Start Day's available-time preference write has
  /// finished (successfully or not). Tests await it; production does not.
  @visibleForTesting
  Future<void> get preferenceWriteSettled => _preferenceWrite;

  /// Never throws: the session is already open, so a failure here is logged
  /// and dropped.
  Future<void> _rememberPlannedMinutes(int plannedMinutes) async {
    try {
      final storedMinutes = await _db.userPreferencesDao
          .get(_userId, kLastSessionAvailableMinutesKey);
      if (storedMinutes != plannedMinutes.toString() && ref.mounted) {
        await syncedPrefs(ref)
            .set(kLastSessionAvailableMinutesKey, plannedMinutes);
      }
    } catch (e) {
      debugPrint('Could not remember the planned available time: $e');
    }
  }

  /// Forgets the session this performance opened. Called when the planning
  /// screen leaves the tree, so the blocked-start gate's allowance for "the
  /// session Start Day just opened" ends with that performance and a later
  /// visit (Re-plan while the session is open) meets the Shutdown-first gate.
  ///
  /// While Start Day is still opening its session the id is provisional: the
  /// session may not open at all, so the draft is still the user's and is
  /// kept — a start that fails leaves the day as the user planned it (#1302).
  /// A successful Start Day resets the draft itself.
  void clearStartedSession() {
    if (!ref.mounted || state.startedSessionId == null) return;
    if (state.startedSessionId == _provisionalSessionId) {
      state = state.copyWith(clearStartedSessionId: true);
      return;
    }
    state = FocusSessionPlanningState(
      currentStep: state.currentStep,
      energyLevel: state.energyLevel,
      availableMinutes: state.availableMinutes,
    );
  }

  /// Resets the planning ritual to a fresh performance.
  ///
  /// Task selections are **cleared** so the user can re-plan from scratch.
  /// Energy level and available time are preserved. Inbox snapshot resets so
  /// it is re-loaded fresh on the next visit to Step 1. Called on the sequenced
  /// Shutdown → Planning path (a completed performance), not on a direct
  /// "Plan the Day" with no session (which resumes the in-memory draft as
  /// today — issue #180 behaviour preserved).
  Future<void> reEnterPlanning() async {
    final preservedEnergy = state.energyLevel;
    final preservedMinutes = state.availableMinutes;
    _planningGeneration++;
    _started.clear();
    // A fresh performance starts its own clock and its own record.
    _sittingClock.reset();
    _sittingId = null;
    _capturesWalked = 0;
    _outcomesWalked = 0;
    state = FocusSessionPlanningState(
      currentStep: 0,
      availableMinutes: preservedMinutes,
      energyLevel: preservedEnergy,
    );
    // A fresh performance re-loads the inbox snapshot, so a draft left against
    // an item from the last one has nothing to come back to.
    ref.read(clarifyRetentionProvider).clearAll();
    // Re-populate the rollover pre-selection: build()'s microtask ran once per
    // process and never fires again on this in-process replan path (#461). The
    // just-closed session's rollover ids are now committed and queryable — the
    // caller (close_day_step) awaits this before routing to the planning
    // screen, so the carried-over tasks are pre-selected the moment it mounts.
    await ensureRolloverPreload();
    await ensureAvailableTimePreload();
  }
}
