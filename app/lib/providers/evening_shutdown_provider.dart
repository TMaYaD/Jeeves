/// Providers and state management for the evening shutdown ritual (Issue #83).
///
/// After the FocusSession refactor (#185), "today's plan" is the set of tasks
/// that belong to the user's currently open [FocusSession]. The shutdown
/// ritual reviews completed members, lets the user assign a disposition
/// (rollover / leave / maybe) to each unfinished member, and then atomically
/// closes the session via [FocusSessionDao.reviewAndCloseSession].
///
/// Public surface:
/// - [sessionSettlementGroupsProvider], [unfinishedSelectedTodayProvider] —
///   stream providers driven by the session the ritual is for.
/// - [loggedMinutesByOutcomeProvider] — the derived time-spent total the Review
///   steps render beside those Outcomes.
/// - [eveningShutdownProvider] — step / disposition state for the ritual.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/daos/focus_session_dao.dart' show SessionSettlement;
import '../database/gtd_database.dart';
import '../models/action_place_and_time_window.dart';
import '../models/habit_commitment.dart' show habitDayKey;
import '../models/planned_day.dart';
import '../models/routing_kind.dart';
import '../models/time_choice.dart';
import '../models/time_context.dart';
import '../models/time_opens_on_day.dart';
import '../utils/snapshot_nav.dart';
import 'clock_provider.dart';
import 'current_action_provider.dart';
import 'database_provider.dart';
import 'focus_session_planning_provider.dart'
    show
        planningToday,
        plannedDayTimesFor,
        shutdownThenPlanProvider;
import 'place_hours_provider.dart' show placeHoursProvider;
import 'shutdown_settings_provider.dart' show shutdownSettingsProvider;
import 'synced_preferences_provider.dart';
import 'time_context_provider.dart' show timeContextBoundaryTickProvider;
import 'time_window_provider.dart' show timeWindowBoundaryTickProvider;

// Re-export Todo so UI consumers (e.g. unfinished_tasks_step.dart) can use
// the type without taking a direct dependency on the database layer.
export '../database/gtd_database.dart' show Todo;
// Same reason: the summary step groups by Settlement and must not import the
// database layer to name the buckets.
export '../database/daos/focus_session_dao.dart' show SessionSettlement;

// ---------------------------------------------------------------------------
// SharedPreferences keys
// ---------------------------------------------------------------------------

const _kShutdownCompletedDateKey = 'shutdown_ritual_completed_date';

/// The ritual's step indexes. The habit step is not an index of its own: it is
/// shown in place of Close Day while [EveningShutdownState.habitsStepDone] is
/// false and the closing day has open Habits, so it never moves Close Day.
const int kShutdownReviewStep = 0;
const int kShutdownResolveStep = 1;
const int kShutdownCloseDayStep = 2;

/// Total number of shutdown ritual steps (0-indexed max).
const int _kShutdownMaxStep = kShutdownCloseDayStep;

// ---------------------------------------------------------------------------
// Session date cache
// ---------------------------------------------------------------------------

final shutdownSessionDateProvider =
    NotifierProvider<ShutdownSessionDateNotifier, String>(
  ShutdownSessionDateNotifier.new,
);

class ShutdownSessionDateNotifier extends Notifier<String> {
  @override
  String build() => planningToday();

  void reset() => state = planningToday();
}

/// The local calendar day (`yyyy-MM-dd`) Evening Shutdown is closing: the day
/// the open FocusSession started, or today when no session is open.
///
/// After midnight that is yesterday, which is what "the day being closed"
/// means to the user. A session left open for several days closes, and counts
/// Check-ins for, the day it started (`CONTEXT.md`: a session is the day's plan
/// only if it started on that calendar day).
final shutdownClosingDayProvider = FutureProvider.autoDispose<String>((ref) async {
  final session =
      await ref.watch(databaseProvider).focusSessionDao.getActiveSession();
  return shutdownClosingDayOf(session, ref.read(clockProvider)());
});

/// The closing day for [session] (see [shutdownClosingDayProvider]); [now]
/// stands in when there is no session or its start cannot be read.
String shutdownClosingDayOf(FocusSession? session, DateTime now) {
  final startedAt = session == null ? null : DateTime.tryParse(session.startedAt);
  return habitDayKey((startedAt ?? now).toLocal());
}

// ---------------------------------------------------------------------------
// Stream providers — bound to the session the ritual is for
// ---------------------------------------------------------------------------

/// The FocusSession this Evening Shutdown performance is for.
///
/// The ritual is performed for one session: the one that was open when the
/// performance started, and the one Close Day closes. A newer session can
/// arrive through sync while the ritual is open (ADR-0020) — it was never
/// reviewed here, and closing it would close work nobody saw.
///
/// Null until the performance has named its session, and null when no session
/// is open. Before it has named one, the open session is the only candidate
/// there is, so the reads below fall back to it.
final performanceSessionIdProvider = Provider<String?>((ref) {
  return ref.watch(eveningShutdownProvider.select((s) => s.startedSessionId));
});

/// The Review surface of the session the ritual is for: its Plan members and
/// the Outcomes engaged with during it.
///
/// Pinned to [performanceSessionIdProvider] rather than to "whatever session
/// is open now". Two open sessions is a reachable sync state (see
/// [FocusSessionDao.openSessionWinnerFirstSql]) and the winner can change
/// while the ritual is open, so an unbound read would show one session's
/// Outcomes under another's identity — and the Outcome the user dispositions
/// would not be the one Close Day closes.
final performanceReviewSurfaceProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final sessionId = ref.watch(performanceSessionIdProvider);
  if (sessionId == null) {
    // No session named yet: the open session is the only candidate.
    return db.focusSessionDao.watchActiveSessionReviewSurface();
  }
  return db.focusSessionDao.watchReviewSurface(sessionId);
});

/// The Settlements of the session the ritual is for.
///
/// The ritual's own signal, pinned like [performanceReviewSurfaceProvider]:
/// the Ritual's Review and Resolve steps must read the session Close Day
/// closes, so the Summary cannot describe another session's day.
final performanceSettlementsProvider =
    StreamProvider<Map<String, SessionSettlement>>((ref) {
  final db = ref.watch(databaseProvider);
  final sessionId = ref.watch(performanceSessionIdProvider);
  if (sessionId == null) {
    return db.focusSessionDao.watchActiveSessionSettlements();
  }
  return db.focusSessionDao.watchSettlementsForSession(sessionId);
});

/// The Plan entries of the session the ritual is for that were added during
/// Execution rather than chosen in Planning.
///
/// Pinned like [performanceReviewSurfaceProvider]: the tag marks work added
/// to *that* session's Plan, so it follows the session the ritual reviews.
final performanceAddedDuringExecutionTaskIdsProvider =
    StreamProvider<Set<String>>((ref) {
  final db = ref.watch(databaseProvider);
  final sessionId = ref.watch(performanceSessionIdProvider);
  if (sessionId == null) {
    return db.focusSessionDao.watchActiveSessionAddedDuringExecutionTaskIds();
  }
  return db.focusSessionDao.watchAddedDuringExecutionTaskIdsForSession(sessionId);
});

/// A stream that never emits and never closes, so a [StreamProvider] returning
/// it stays in its loading state instead of publishing a value it does not
/// have yet. The subscription is discarded when the dependency being waited on
/// arrives and the provider rebuilds.
///
/// Both stream providers below need it for the same reason: an empty
/// Settlement map is indistinguishable from "nothing Settled", so a loading map
/// defaulted to empty is not a neutral placeholder — it is a wrong answer
/// wearing the shape of a right one.
Stream<T> _holdInLoading<T>() => StreamController<T>().stream;

/// The order the summary renders Settlement groups in: achieved, then
/// continuing, then blocked on someone else, then parked.
///
/// It also puts the one group with a downstream consequence directly under
/// Done — `next` is what [EveningShutdownNotifier.closeDay] carries over.
const sessionSettlementRenderOrder = <SessionSettlement>[
  SessionSettlement.done,
  SessionSettlement.next,
  SessionSettlement.waitingFor,
  SessionSettlement.someday,
];

/// The day's **Settled** Outcomes, grouped by how each settled, in
/// [sessionSettlementRenderOrder]. Empty groups are absent from the map
/// (#694 AC6), and Dart's insertion-ordered map is what carries the order.
///
/// Reads the union surface, not Plan members only, so an off-Plan Outcome the
/// user resolved during the session still appears (CONTEXT.md § Engagement).
///
/// The grouping is by **where the Outcome stands now**, not by the verdict
/// keystroke — nothing records the keystroke. Move an item from Someday back to
/// Next later the same day and it changes group; the summary is the day's end
/// state, which is the right reading (ADR-0048).
final sessionSettlementGroupsProvider =
    StreamProvider<Map<SessionSettlement, List<Todo>>>((ref) {
  final surfaceAsync = ref.watch(performanceReviewSurfaceProvider);
  final settlementsAsync = ref.watch(performanceSettlementsProvider);
  if (surfaceAsync.hasError) {
    return Stream.error(surfaceAsync.error!, surfaceAsync.stackTrace);
  }
  if (settlementsAsync.hasError) {
    return Stream.error(settlementsAsync.error!, settlementsAsync.stackTrace);
  }
  // The two streams emit independently, so defaulting a not-yet-emitted map to
  // empty publishes a first AsyncData claiming the day resolved nothing —
  // which the summary step renders as its empty state.
  final surface = surfaceAsync.value;
  final settlements = settlementsAsync.value;
  if (surface == null || settlements == null) return _holdInLoading();
  final groups = <SessionSettlement, List<Todo>>{};
  for (final bucket in sessionSettlementRenderOrder) {
    final members = surface.where((t) => settlements[t.id] == bucket).toList();
    if (members.isNotEmpty) groups[bucket] = members;
  }
  return Stream.value(groups);
});

/// Minutes logged per Outcome, keyed by Outcome id — the derived time-spent
/// total both Review steps render (issue #604).
///
/// Nothing stores a time-spent total; it is summed from `time_logs` on every
/// read, so this is a stream rather than a field on the Outcome rows the two
/// providers above emit. One watcher serves the whole step: the Completed
/// Review needs a per-card figure *and* a fold across the completed set, and a
/// read per card would settle a frame late in the summary bar.
///
/// An Outcome with no stints is **absent from the map**, not zero — read it as
/// `map[id] ?? 0`.
final loggedMinutesByOutcomeProvider = StreamProvider<Map<String, int>>((ref) {
  return ref.watch(databaseProvider).timeLogDao.watchTotalMinutesByTask();
});

/// Outcomes on the active session's Review surface (Plan ∪ off-Plan engaged)
/// with **no resolution yet**: not Settled during the session, and no
/// shutdown disposition recorded in the current ritual.
///
/// The disposition map is the in-memory state on [eveningShutdownProvider]; it
/// only persists to the DB when [EveningShutdownNotifier.closeDay] is called.
/// Filtering here gives the live "remaining tasks" count used by the banner
/// and other consumers outside the ritual step itself. Reading the union
/// surface ensures off-Plan engaged Outcomes are surfaced for disposition too.
///
/// The Settlement exclusion is #694 AC4: an item the user already resolved in
/// the session must not be asked about again. The `doneAt == null` clause is
/// now implied by it (a completed Outcome settles as `done`) and stays only as
/// the cheap guard.
final unfinishedSelectedTodayProvider = StreamProvider<List<Todo>>((ref) {
  final dispositions = ref.watch(
    eveningShutdownProvider.select((s) => s.dispositions),
  );
  final surfaceAsync = ref.watch(performanceReviewSurfaceProvider);
  final settlementsAsync = ref.watch(performanceSettlementsProvider);
  if (surfaceAsync.hasError) {
    return Stream.error(surfaceAsync.error!, surfaceAsync.stackTrace);
  }
  if (settlementsAsync.hasError) {
    return Stream.error(settlementsAsync.error!, settlementsAsync.stackTrace);
  }
  // Same gate as [sessionSettlementGroupsProvider]: a not-yet-emitted map
  // defaulted to empty would count every Settled Outcome as unfinished work on
  // the first emission — the banner's count and the ritual header's
  // "remaining" figure.
  final surface = surfaceAsync.value;
  final settlements = settlementsAsync.value;
  if (surface == null || settlements == null) return _holdInLoading();
  return Stream.value(
    surface
        .where((t) =>
            t.doneAt == null &&
            !settlements.containsKey(t.id) &&
            !dispositions.containsKey(t.id))
        .toList(),
  );
});

// ---------------------------------------------------------------------------
// EveningShutdownNotifier — step navigation + disposition state
// ---------------------------------------------------------------------------

/// Disposition values written to [focus_session_tasks.disposition]. The DAO
/// expects raw strings; we keep them in one place to avoid typos.
const _kDispRollover = 'rollover';
const _kDispLeave = 'leave';
const _kDispMaybe = 'maybe';

/// Time the user spent on an Outcome that is not on the Plan, held until
/// Close Day writes it (issue #1349).
///
/// The Outcome and the minutes the user stated for it. Held in memory like
/// the Dispositions: nothing is written before Close Day, so a user who goes
/// back and changes their mind has nothing to undo.
typedef HeldOffPlanTime = ({Todo outcome, int minutes});

/// Immutable state for the evening shutdown UI.
class EveningShutdownState {
  const EveningShutdownState({
    this.currentStep = 0,
    this.dispositions = const {},
    this.deferredTimes = const {},
    this.moreWorkVerdictOutcomeIds = const {},
    this.unfinishedNav = const SnapshotNav<Todo>(),
    this.startedSessionId,
    this.habitsStepDone = false,
    this.anythingElseStepDone = false,
    this.heldOffPlanTimes = const {},
    this.heldOffPlanSessionId,
  });

  final int currentStep;

  /// Whether the user has passed the habit step in this performance. Until
  /// then, reaching [kShutdownCloseDayStep] shows the habit step first when
  /// the closing day has open Habits.
  final bool habitsStepDone;

  /// Whether the user has answered "Did you work on anything else today?".
  ///
  /// Until they have, reaching [kShutdownCloseDayStep] shows the question
  /// first — the same way the habit step is shown in place of Close Day.
  final bool anythingElseStepDone;

  /// The time the user stated they spent on Outcomes that are not on the Plan,
  /// keyed by Outcome id.
  ///
  /// Held in memory: [EveningShutdownNotifier.closeDay] writes them, in the
  /// same transaction as the Disposition each one carries. An Outcome picked
  /// twice holds one entry with the minutes added up.
  final Map<String, HeldOffPlanTime> heldOffPlanTimes;

  /// The id of the FocusSession the held off-Plan times were stated in.
  ///
  /// A stint is one session's work. The entries are held against the
  /// session this performance was started on, and Close Day writes them
  /// against that session and no other: a newer session can arrive through
  /// sync while the ritual is open (ADR-0020), and one day's work must
  /// never land on another's session.
  final String? heldOffPlanSessionId;

  /// The id of the FocusSession that was open when the user started this
  /// performance, or null before it is started. Evening Shutdown has no intro,
  /// so showing its first step is the start. The performance is unfinished
  /// only while that same session is still open: once it closes — with or
  /// without the Ceremony — the id never matches an open session again.
  final String? startedSessionId;

  /// Maps task ID → disposition string ('rollover' | 'leave' | 'maybe').
  /// Held in memory until [EveningShutdownNotifier.closeDay] commits via
  /// [FocusSessionDao.reviewAndCloseSession].
  final Map<String, String> dispositions;

  /// The times chosen with a Disposition, keyed by Outcome id.
  ///
  /// Held in memory: [EveningShutdownNotifier.closeDay] writes them, in the
  /// same transaction as the Disposition they belong to. An id is present only
  /// while its Disposition is a Defer to a time — a choice the user replaces
  /// takes the time with it, and there is nothing to undo, because the time
  /// was never written.
  final Map<String, DeferredActionTime> deferredTimes;

  /// The Outcome ids whose Disposition is a held "more work later" verdict.
  ///
  /// A verdict given during the day holds a `rollover`, but whether that
  /// rollover belongs in the next plan depends on the Outcome's time, which
  /// the verdict cannot read at the moment it is given. The ids are kept here
  /// so Close Day can apply the same rule the summary shows — and a Disposition
  /// the user tapped leaves the set, so it is never changed.
  final Set<String> moreWorkVerdictOutcomeIds;

  /// Fixed snapshot of unfinished session tasks plus the navigation cursor.
  /// items == null until loaded.
  final SnapshotNav<Todo> unfinishedNav;

  EveningShutdownState copyWith({
    int? currentStep,
    Map<String, String>? dispositions,
    Map<String, DeferredActionTime>? deferredTimes,
    Set<String>? moreWorkVerdictOutcomeIds,
    SnapshotNav<Todo>? unfinishedNav,
    String? startedSessionId,
    bool? habitsStepDone,
    bool? anythingElseStepDone,
    Map<String, HeldOffPlanTime>? heldOffPlanTimes,
    String? heldOffPlanSessionId,
    bool clearHeldOffPlanSession = false,
  }) =>
      EveningShutdownState(
        startedSessionId: startedSessionId ?? this.startedSessionId,
        heldOffPlanSessionId: clearHeldOffPlanSession
            ? null
            : (heldOffPlanSessionId ?? this.heldOffPlanSessionId),
        habitsStepDone: habitsStepDone ?? this.habitsStepDone,
        anythingElseStepDone: anythingElseStepDone ?? this.anythingElseStepDone,
        currentStep: currentStep ?? this.currentStep,
        dispositions: dispositions ?? this.dispositions,
        deferredTimes: deferredTimes ?? this.deferredTimes,
        moreWorkVerdictOutcomeIds:
            moreWorkVerdictOutcomeIds ?? this.moreWorkVerdictOutcomeIds,
        unfinishedNav: unfinishedNav ?? this.unfinishedNav,
        heldOffPlanTimes: heldOffPlanTimes ?? this.heldOffPlanTimes,
      );
}

final eveningShutdownProvider =
    NotifierProvider<EveningShutdownNotifier, EveningShutdownState>(
  EveningShutdownNotifier.new,
);

class EveningShutdownNotifier extends Notifier<EveningShutdownState> {
  bool _loadingUnfinishedSnapshot = false;

  @override
  EveningShutdownState build() {
    return const EveningShutdownState();
  }

  GtdDatabase get _db => ref.read(databaseProvider);

  /// Records that the performance has started, against the session open now.
  /// Idempotent for the same session, so a reopened draft keeps it. A different
  /// open session is a new performance: the draft's old session closed without
  /// this Ceremony, so rebind rather than keep a stale id that would stop the
  /// new session's unfinished Nudge from ever firing.
  Future<void> markStarted() async {
    final session = await _db.focusSessionDao.getActiveSession();
    if (!ref.mounted || session == null) return;
    if (state.startedSessionId == session.id) return;
    // A different session is a new performance, so its Habits step and its
    // "anything else" question are both owed.
    //
    // The held off-Plan times go with it. They were stated for the session
    // that closed without this device's Close Day, so writing them later
    // would put yesterday's work on today's session.
    state = state.copyWith(
      startedSessionId: session.id,
      habitsStepDone: false,
      anythingElseStepDone: false,
      heldOffPlanTimes: const {},
      clearHeldOffPlanSession: true,
    );
  }

  // ---- Step navigation -------------------------------------------------------

  void advanceStep() {
    state = state.copyWith(
        currentStep: (state.currentStep + 1).clamp(0, _kShutdownMaxStep));
  }

  void goToStep(int step) {
    state = state.copyWith(currentStep: step.clamp(0, _kShutdownMaxStep));
  }

  /// The session this performance is for.
  ///
  /// The ritual is performed for the session that was open when the
  /// performance started, and the ritual's Close Day closes that session. A
  /// newer session can arrive through sync while the ritual is open
  /// (ADR-0020): it was never reviewed here, and closing it would close work
  /// nobody saw. The performance therefore stays with its own session, and
  /// falls back to the open one when it has none.
  Future<FocusSession?> _performanceSession() async {
    final boundId = state.startedSessionId;
    if (boundId != null) {
      final bound = await _db.focusSessionDao.getSessionById(boundId);
      if (bound != null) return bound;
    }
    return _db.focusSessionDao.getActiveSession();
  }

  /// Closes the session after the all-done ritual, when every Outcome is
  /// done. Returns whether it closed: false when something on the Review
  /// surface is unfinished after all, in which case nothing was written and the
  /// full ritual is the way on (the same refusal the all-done shortcut has).
  ///
  /// [displayedClosingDay] is the day the ritual showed. When the open session
  /// now closes a different day, the session changed under the screen: nothing
  /// is closed and false is returned, so the user is not shown one day's Habits
  /// and closed out of another's.
  ///
  /// With no held off-Plan time the session closes as it always has, with
  /// nothing to dispose. With held entries there are stints to write, so the
  /// close is Close Day's — and it needs the Review surface to hold nothing
  /// unfinished, because an unfinished Outcome needs a Disposition, which only
  /// the full ritual gives it.
  ///
  /// The session closed is the one this performance is for — the session the
  /// surface was read from — and not whichever session is open when the close
  /// runs. A session can arrive through sync in between (ADR-0020); closing
  /// that one would close work this ritual never reviewed.
  Future<bool> closeAfterAllDone(String displayedClosingDay) async {
    final session = await _performanceSession();
    if (session == null) return true;
    final activeClosingDay =
        shutdownClosingDayOf(session, ref.read(clockProvider)());
    if (activeClosingDay != displayedClosingDay) return false;
    if (state.heldOffPlanTimes.isEmpty) {
      return _db.focusSessionDao
          .closeSessionIfNothingToDispose(sessionId: session.id);
    }
    final surface = await _db.focusSessionDao.getReviewSurface(session.id);
    if (surface.any((todo) => todo.doneAt == null)) return false;
    await closeDay(sessionId: session.id);
    return true;
  }

  /// The Outcome ids on the Review surface of the session this performance is
  /// for — the Plan members and the Outcomes already engaged off-Plan.
  ///
  /// One-shot reads, never a live Drift `watch().first`: awaiting one from a
  /// widget-driven path never returns (docs/TESTING.md § Frontend). The picker
  /// leaves these Outcomes out — they were already reviewed in this ritual.
  ///
  /// The session is the one the performance is for, not whichever session is
  /// open when the query runs: a newer session can arrive through sync while
  /// the ritual is open (ADR-0020), and excluding *its* Outcomes would leave
  /// this ritual's own Plan on offer, to be logged against a session the
  /// ritual never reviewed.
  Future<Set<String>> reviewSurfaceOutcomeIds() async {
    final session = await _performanceSession();
    if (session == null) return const {};
    final surface = await _db.focusSessionDao.getReviewSurface(session.id);
    return {for (final outcome in surface) outcome.id};
  }

  /// Holds the time the user spent on an Outcome that is not on the Plan.
  ///
  /// Nothing is written: the entry is held until Close Day, like the
  /// Dispositions. Picking the same Outcome again adds the minutes to the
  /// entry it already holds.
  ///
  /// The entry is bound to the session this performance is for: the minutes
  /// are that session's work, and Close Day writes them against that session
  /// only. A performance that has no session of its own falls back to the
  /// open one, which is the session the work belongs to.
  Future<void> holdOffPlanTime(Todo outcome, int minutes) async {
    if (minutes <= 0) return;
    final session = await _performanceSession();
    final sessionId = session?.id;
    if (!ref.mounted) return;
    final held = {...state.heldOffPlanTimes};
    final existing = held[outcome.id];
    held[outcome.id] = (
      outcome: outcome,
      minutes: (existing?.minutes ?? 0) + minutes,
    );
    state = state.copyWith(
      heldOffPlanTimes: held,
      heldOffPlanSessionId: sessionId,
    );
  }

  /// Drops the held entry for [outcomeId], if there is one.
  void removeOffPlanTime(String outcomeId) {
    if (!state.heldOffPlanTimes.containsKey(outcomeId)) return;
    final held = {...state.heldOffPlanTimes}..remove(outcomeId);
    state = state.copyWith(
      heldOffPlanTimes: held,
      clearHeldOffPlanSession: held.isEmpty,
    );
  }

  /// Leaves the "anything else" question for the rest of the ritual.
  void finishAnythingElseStep() {
    state = state.copyWith(anythingElseStepDone: true);
  }

  /// Puts the "anything else" question back in front of the user.
  void reopenAnythingElseStep() {
    state = state.copyWith(anythingElseStepDone: false);
  }

  /// Leaves the habit step for Close Day.
  void finishHabitsStep() {
    state = state.copyWith(habitsStepDone: true);
  }

  // ---- Unfinished snapshot navigation ----------------------------------------

  /// Loads the unfinished-tasks snapshot once. Idempotent: subsequent calls
  /// are no-ops. Only includes Outcomes with **no resolution yet** — not
  /// completed, and not Settled during the session.
  ///
  /// The step iterates this frozen snapshot, not the stream, so this is the
  /// exclusion that decides what the user is actually asked about (#694 AC4).
  /// The snapshot is read for the session this performance is for, the same
  /// session Close Day closes: one-shot reads, never a live Drift
  /// `watch().first` — awaiting one from a widget-driven path never returns
  /// (docs/TESTING.md § Frontend).
  Future<void> loadUnfinishedSnapshot() async {
    if (state.unfinishedNav.isLoaded || _loadingUnfinishedSnapshot) return;
    _loadingUnfinishedSnapshot = true;
    try {
      final session = await _performanceSession();
      final allTasks = session == null
          ? const <Todo>[]
          : await _db.focusSessionDao.getReviewSurface(session.id);
      final settlements = session == null
          ? const <String, SessionSettlement>{}
          : await _db.focusSessionDao.getSettlementsForSession(session.id);
      final unfinished = allTasks
          .where((t) => t.doneAt == null && !settlements.containsKey(t.id))
          .toList();
      state = state.copyWith(
        unfinishedNav: state.unfinishedNav.withItems(unfinished),
      );
    } finally {
      _loadingUnfinishedSnapshot = false;
    }
  }

  /// Advances the cursor by one. When all items have been resolved (new index
  /// reaches or exceeds snapshot length), calls [advanceStep] instead so the
  /// ritual proceeds automatically.
  void nextUnfinishedTask() {
    if (!state.unfinishedNav.isLoaded) return;
    final advanced = state.unfinishedNav.next();
    if (advanced.index >= state.unfinishedNav.length) {
      advanceStep();
    } else {
      state = state.copyWith(unfinishedNav: advanced);
    }
  }

  /// Pure navigation: decrements the cursor (clamped to 0). The in-memory
  /// disposition is preserved so the previously-tapped action can render its
  /// visual affordance on revisit. Re-tapping a disposition replaces the
  /// prior one; that is what removes the previous selection.
  void previousUnfinishedTask() {
    if (state.unfinishedNav.index == 0 || !state.unfinishedNav.isLoaded) return;
    state = state.copyWith(unfinishedNav: state.unfinishedNav.previous());
  }

  // ---- Task disposition (in-memory) ------------------------------------------

  /// Marks [id] for rollover into tomorrow's session and advances the index.
  void rolloverTask(String id) {
    _setDisposition(id, _kDispRollover);
    nextUnfinishedTask();
  }

  /// Marks [id] to remain in Next and advances the index.
  void returnToNext(String id) {
    _setDisposition(id, _kDispLeave);
    nextUnfinishedTask();
  }

  /// Marks [id] to defer to Someday/Maybe and advances the index.
  void deferTask(String id) {
    _setDisposition(id, _kDispMaybe);
    nextUnfinishedTask();
  }

  /// Defers [id] until a time: the Outcome stays on Next, hidden until that
  /// time opens, and the time is written at Close Day.
  ///
  /// The time is held with the Disposition, not written now — so a user who
  /// goes back and chooses differently has nothing to undo.
  void deferUntilTime(
    String id, {
    required String actionId,
    required ActionTimeDraft time,
  }) {
    _setDisposition(
      id,
      _kDispLeave,
      deferredTime: (actionId: actionId, time: time),
    );
    nextUnfinishedTask();
  }

  /// Records that the user gave [id] a verdict from the re-clarify sheet
  /// (Outcome achieved / More to do / Waiting / Someday). The sheet has already
  /// written the verdict, so this only updates ritual state: it drops the task
  /// from the frozen list (the verdict is final, like one given in-session) and
  /// holds the Disposition the verdict implies — `nextAction → rollover`,
  /// `waitingFor` / `maybe → leave` — or none for `done`, so Close Day is never
  /// handed a Disposition for a completed Outcome.
  ///
  /// A "more work later" verdict holds its `rollover` until Close Day, where
  /// the same rule decides: an Outcome whose time does not open on the day the
  /// next plan is for is left out of that plan instead of preselected in it.
  /// The verdict cannot decide that here — the streams have not caught up with
  /// the write yet — so it records the id and lets Close Day answer.
  void recordVerdict(String id, RoutingKind verdict) {
    final disposition = switch (verdict) {
      RoutingKind.nextAction => _kDispRollover,
      RoutingKind.waitingFor || RoutingKind.maybe => _kDispLeave,
      RoutingKind.done => null,
      _ => throw ArgumentError.value(verdict, 'verdict', 'not offered here'),
    };
    final dispositions = {...state.dispositions}..remove(id);
    if (disposition != null) dispositions[id] = disposition;
    // The verdict answers for the Outcome, so a time held for it goes with it.
    final deferredTimes = {...state.deferredTimes}..remove(id);

    final moreWork = {...state.moreWorkVerdictOutcomeIds};
    if (verdict == RoutingKind.nextAction) {
      moreWork.add(id);
    } else {
      moreWork.remove(id);
    }

    final nav = state.unfinishedNav;
    final removedIndex = (nav.items ?? const <Todo>[]).indexWhere((t) => t.id == id);
    final items = [...?nav.items]..removeWhere((t) => t.id == id);
    // Removing an earlier item shifts the cursor's target back by one.
    var index = nav.index;
    if (removedIndex >= 0 && removedIndex < index) index -= 1;
    index = index.clamp(0, items.length);
    state = state.copyWith(
      dispositions: dispositions,
      deferredTimes: deferredTimes,
      moreWorkVerdictOutcomeIds: moreWork,
      unfinishedNav: nav.copyWith(items: items, index: index),
    );
    if (state.unfinishedNav.isComplete) advanceStep();
  }

  void _setDisposition(
    String id,
    String disposition, {
    DeferredActionTime? deferredTime,
  }) {
    // A Disposition the user tapped is theirs: it leaves the set of held
    // "more work later" verdicts, so Close Day never changes it.
    final moreWork = {...state.moreWorkVerdictOutcomeIds}..remove(id);
    // Any time held for this Outcome goes with the choice that replaced it:
    // a Roll Over, a Return to Next and a Someday/Maybe each abandon it.
    // Nothing has to be undone — the time was never written.
    final deferred = {...state.deferredTimes}..remove(id);
    if (deferredTime != null) deferred[id] = deferredTime;
    state = state.copyWith(
      dispositions: {...state.dispositions, id: disposition},
      deferredTimes: deferred,
      moreWorkVerdictOutcomeIds: moreWork,
    );
  }

  /// The Dispositions implied by [settlements] — for the Outcomes the user
  /// therefore never saw in the disposition step.
  ///
  /// * `next` → `rollover`: "more work later" is precisely the item the user
  ///   expects to find waiting tomorrow. Unless its time does not open on the
  ///   day the next plan is for ([notOpenOutcomeIds]), in which case it is
  ///   `leave`: the Outcome stays on Next and is simply not preselected.
  /// * `waitingFor` / `someday` → `leave`: neither rolls over, and `leave` is
  ///   "return to its normal List membership; no special handling", which is
  ///   exactly what those verdicts already accomplished. Writing *nothing*
  ///   would drop a record that exists today — every non-completed Review-surface
  ///   Outcome takes a Disposition (CONTEXT.md § Disposition). Not `maybe` for
  ///   `someday`: the verdict already set `intent='maybe'`, and a `maybe`
  ///   Disposition would make `reviewAndCloseSession` re-stamp
  ///   `last_clarified_at` at close time, dragging it off the moment the user
  ///   actually decided.
  /// * `done` → **none**, and this exclusion is load-bearing rather than tidy:
  ///   `reviewAndCloseSession` does not filter completed Outcomes itself — its
  ///   doc comment puts that on the caller — so including them here would write
  ///   Disposition rows for achieved work and contradict CONTEXT.md's
  ///   "Completed Outcomes need no Disposition".
  static Map<String, String> _impliedDispositions(
    Map<String, SessionSettlement> settlements, {
    required Set<String> notOpenOutcomeIds,
  }) =>
      {
        for (final entry in settlements.entries)
          if (entry.value != SessionSettlement.done)
            entry.key: entry.value == SessionSettlement.next
                ? (notOpenOutcomeIds.contains(entry.key)
                    ? _kDispLeave
                    : _kDispRollover)
                : _kDispLeave,
      };

  // ---- Shutdown lifecycle ----------------------------------------------------

  /// Atomically commits accumulated dispositions and closes the active focus
  /// session. The Nudge module's ES Cadence Trigger predicate is gated on
  /// "active session exists" — closing the session makes the ES Nudge stand
  /// down without any explicit completion flag.
  ///
  /// Tasks not present in [state.dispositions] are left as-is on
  /// [focus_session_tasks] (their disposition column stays at its default).
  ///
  /// [sessionId] names the session to close. Without it the session is the one
  /// this performance is for: the session that was open when the performance
  /// started, which is the session the ritual reviewed. A newer session can
  /// arrive through sync while the ritual is open (ADR-0020), and closing that
  /// one would close work this ritual never saw.
  ///
  /// **Settled Outcomes take an implicit Disposition here.** They never reach
  /// the disposition step (they were resolved in-session), so without this they
  /// would leave Review with no Disposition at all — and a `next`-Settled item,
  /// the one the user said "more work later" about, would silently vanish from
  /// the Now screen's carried-over section and from tomorrow's pre-selection.
  /// The mapping: `next → rollover`, `waitingFor | someday → leave`,
  /// `done → none`. See [_impliedDispositions].
  ///
  /// This is the commit point because [FocusSessionDao.reviewAndCloseSession] is
  /// the only writer that routes a Disposition to its correct home
  /// — a Settled Outcome may be off-Plan, and `setTaskDisposition` throws for
  /// exactly that case. Seeding earlier would not work either: the step's own
  /// loader never runs on a day where *everything* settled, because the wizard
  /// auto-advances past an empty step 1.
  ///
  /// A session that is no longer open refuses the close with
  /// `SessionAlreadyClosed`: it can be closed on another device, or by a sync
  /// that brought its close in, while the ritual is open here. The refusal
  /// leaves the ritual's state alone — the Dispositions and the stated minutes
  /// stay held — and the caller says so, rather than the close reporting a
  /// success that never happened.
  Future<void> closeDay({DateTime? now, String? sessionId}) async {
    // Read before the first await: the shutdown's own shape — who launched it,
    // and when the day ends — has to be known before the reads that depend on
    // it, and the live provider this rule also drives is auto-disposed and
    // falls back to empty maps while its streams load, which would wrongly
    // give every Outcome a `rollover`.
    final launchedByPlanning = ref.read(shutdownThenPlanProvider);
    final shutdownTime = ref.read(shutdownSettingsProvider).shutdownTime;
    final instant = now ?? ref.read(clockProvider)();

    final session = sessionId != null
        ? await _db.focusSessionDao.getSessionById(sessionId)
        : await _performanceSession();
    if (session != null) {
      // Derived fresh from the live store at commit time and never stored, so
      // re-entering an abandoned ritual accumulates nothing and an item that
      // settled while ES was backgrounded is still caught.
      //
      // Scoped to the session this call already selected, not to "whatever is
      // active now": two open sessions is a reachable sync state (ADR-0020) and
      // the winner can change between these two awaits. Re-resolving here would
      // let the map be derived from one session and committed against another —
      // dropping a `next`-Settled Outcome's `rollover` and offering the closing
      // session Dispositions belonging to its rival.
      final settlements =
          await _db.focusSessionDao.getSettlementsForSession(session.id);
      // One read of the current Actions, never a live Drift `watch().first`:
      // awaiting one from a widget-driven path never returns (docs/TESTING.md
      // § Frontend). One read, too, so the named windows, the Time contexts
      // and the Places' hours describe the same Actions: the current Action of
      // an Outcome can change between two reads — a sync write, or "Replace
      // current action" — and the rule would then judge an Outcome by a time
      // its current Action no longer carries. One transaction, so the two
      // reads cannot straddle such a write. Both reads author nothing, so the
      // transaction is the op-free one.
      final (times, placeHours) = await _db.uncapturedTransaction(() async {
        final times = await _db.actionDao.getCurrentTimes();
        final placeHours = await _db.actionDao.getCurrentPlaceHours();
        return (times, placeHours);
      });
      final notOpen = launchedByPlanning
          ? plannedDayTimesFor(
              contexts: times.contexts,
              windows: times.windows,
              placeHours: placeHours,
              now: instant,
              dayEnd: plannedDayEnd(now: instant, shutdownTime: shutdownTime),
            ).notInPlannedDay
          : outcomeIdsNotOpenOnAnyOf(
              windows: times.windows,
              contexts: times.contexts,
              placeHours: placeHours,
              days: ordinaryNextPlanDays(
                closingDay: shutdownClosingDayOf(session, instant),
                now: instant,
              ),
            );
      final implied = _impliedDispositions(
        settlements,
        notOpenOutcomeIds: notOpen,
      );
      // A Disposition the user actually tapped always wins over a derived
      // one, and a held "more work later" verdict is not an explicit choice:
      // the rule decides for it. The summary applies the same precedence, so
      // the two cannot disagree.
      final dispositions = {
        for (final id in {...implied.keys, ...state.dispositions.keys})
          id: effectiveDisposition(
            id,
            dispositions: state.dispositions,
            moreWorkVerdictOutcomeIds: state.moreWorkVerdictOutcomeIds,
            notOpenOutcomeIds: notOpen,
            implied: implied[id] ?? _kDispLeave,
          ),
      };
      await _db.focusSessionDao.reviewAndCloseSession(
        sessionId: session.id,
        // Explicit last: a Disposition the user actually tapped always wins
        // over a derived one, never the reverse.
        dispositions: dispositions,
        // The times chosen with those Dispositions, written in the same
        // transaction as the Dispositions themselves.
        deferredTimes: state.deferredTimes,
        // The time the user stated they spent on Outcomes that are not on the
        // Plan: one closed stint each, written in the same transaction as the
        // Disposition it carries — and only the stints held against this
        // session, so one day's work never lands on another's session.
        offPlanLoggedMinutes: _offPlanMinutesFor(session.id),
        now: now,
      );
    }

    final today = planningToday();
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.setString(_kShutdownCompletedDateKey, today);
      await syncedPrefs(ref).set(_kShutdownCompletedDateKey, today);
      state = const EveningShutdownState();
    } catch (e) {
      await prefs.remove(_kShutdownCompletedDateKey);
      rethrow;
    }
  }

  /// The held off-Plan minutes that belong to [sessionId].
  ///
  /// A stint is the work of the session it was stated in. Close Day writes
  /// only the minutes held against the session it closes, so a session that
  /// arrived through sync while the ritual was open (ADR-0020) never carries
  /// another's work.
  Map<String, int> _offPlanMinutesFor(String sessionId) {
    if (state.heldOffPlanSessionId != sessionId) return const {};
    return {
      for (final entry in state.heldOffPlanTimes.entries)
        entry.key: entry.value.minutes,
    };
  }
}

/// The Disposition [id] ends up with: the one Close Day writes, and the one
/// the summary describes.
///
/// An explicit choice always wins over an implied one (ADR-0048): a
/// Disposition the user tapped is theirs, and Close Day never changes it. A
/// held "more work later" verdict is not an explicit choice — it holds a
/// `rollover`, and the rule decides whether it keeps it.
///
/// [implied] is the Disposition the rule implies for [id]: `leave` when the
/// Outcome's time does not open on the day the next plan is for, `rollover`
/// otherwise.
String effectiveDisposition(
  String id, {
  required Map<String, String> dispositions,
  required Set<String> moreWorkVerdictOutcomeIds,
  required Set<String> notOpenOutcomeIds,
  required String implied,
}) {
  final explicit = dispositions[id];
  if (explicit != null && !moreWorkVerdictOutcomeIds.contains(id)) {
    return explicit;
  }
  if (moreWorkVerdictOutcomeIds.contains(id)) {
    return notOpenOutcomeIds.contains(id) ? _kDispLeave : _kDispRollover;
  }
  return implied;
}

/// Splits the "more work later" Outcomes into the ones that carry over to the
/// next session, the ones that are left out of the next plan until their time
/// opens, and the ones that are not carried over for another reason.
///
/// The rule decides for the work the user only answered for: an Outcome whose
/// time does not open on the day the next plan is for stays on Next and is
/// left out of that plan. A Disposition the user tapped decides for itself —
/// an explicit choice always wins over an implied one (ADR-0048) — and Close
/// Day applies the same precedence, so the summary and the Disposition that
/// follows cannot disagree.
///
/// The time half describes work the time holds back: it stays on Next and is
/// left out of the next plan until its time opens. That is true of an Outcome
/// whose Disposition is `leave` and whose time does not open on that day,
/// whether the `leave` was implied or tapped. A Disposition the time has
/// nothing to do with is not that — an Outcome sent to Someday/Maybe does not
/// stay on Next at all — so it is kept out of the half, and the half's note
/// stays true of everything under it.
({List<Todo> later, List<Todo> whenItOpens, List<Todo> notCarriedOver})
    splitMoreWorkOutcomes(
  List<Todo> items, {
  required Set<String> notOpenOutcomeIds,
  required Map<String, String> dispositions,
  required Set<String> moreWorkVerdictOutcomeIds,
}) {
  final later = <Todo>[];
  final whenItOpens = <Todo>[];
  final notCarriedOver = <Todo>[];
  for (final todo in items) {
    final disposition = effectiveDisposition(
      todo.id,
      dispositions: dispositions,
      moreWorkVerdictOutcomeIds: moreWorkVerdictOutcomeIds,
      notOpenOutcomeIds: notOpenOutcomeIds,
      implied:
          notOpenOutcomeIds.contains(todo.id) ? _kDispLeave : _kDispRollover,
    );
    if (disposition == _kDispRollover) {
      later.add(todo);
      continue;
    }
    // `leave` means the Outcome stays on Next and is not preselected in the
    // next plan. That is what the time half describes, so an Outcome whose
    // time does not open belongs there whether the `leave` was implied or
    // tapped. Anything else — a Disposition the user chose that the time has
    // nothing to do with — is not carried over for another reason.
    if (disposition == _kDispLeave && notOpenOutcomeIds.contains(todo.id)) {
      whenItOpens.add(todo);
      continue;
    }
    notCarriedOver.add(todo);
  }
  return (
    later: later,
    whenItOpens: whenItOpens,
    notCarriedOver: notCarriedOver,
  );
}

/// The Outcome ids whose time does not open on the day a rolled-over Outcome
/// lands (GitHub #1099): Roll Over says so on the Resolve unfinished card.
///
/// An ordinary shutdown rolls over to tomorrow, the phone's next calendar day.
/// When Daily Planning launched the shutdown the next plan is minutes away, so
/// Daily Planning's own rule for the day being planned answers instead
/// ([plannedDayTimesFor]). A named window and a one-time Time context are the
/// same rule; so are the hours of the named Place an Outcome is at, read on
/// the Place's own clock, unless the Action carries a time of its own. An
/// Outcome with no time, or whose time cannot be read, is never in the set.
///
/// The clock is re-read whenever it can change the answer: at the local
/// midnight, because the days the next plan is for are the phone's calendar
/// days; at the boundary of a Time context or a named window, because the
/// time may open or close inside the day being planned; and at the end of
/// that day, because that day is the one Daily Planning's rule reads.
///
/// An [AsyncValue], because the answer depends on live sources — the current
/// Actions' times, the Places' hours and the closing day — and none of them is
/// available at first paint. A default of "no Outcome is left out" would be a
/// wrong answer wearing the shape of a right one, so the provider says it does
/// not know yet and the surfaces that read it wait.
final rolloverTimeNotOpenOutcomeIdsProvider =
    Provider.autoDispose<AsyncValue<Set<String>>>((ref) {
  final timesAsync = ref.watch(currentTimesProvider);
  if (timesAsync.hasError) {
    return AsyncError(
        timesAsync.error!, timesAsync.stackTrace ?? StackTrace.current);
  }
  // The Places' hours, watched beside the times and before the first early
  // return, so the two load together. [placeHoursProvider] is the raw store
  // read, not [currentPlaceHoursProvider]: the latter reads as empty while it
  // loads, which would answer "nothing is left out" before the hours arrive.
  final placeHoursAsync = ref.watch(placeHoursProvider);
  if (placeHoursAsync.hasError) {
    return AsyncError(placeHoursAsync.error!,
        placeHoursAsync.stackTrace ?? StackTrace.current);
  }
  // One snapshot of the current Actions, so the named windows, the Time
  // contexts and the Places' hours describe the same Actions: the current
  // Action of an Outcome can change between two reads — a sync write, or
  // "Replace current action" — and the rule would then judge an Outcome by a
  // time its current Action no longer carries.
  final times = timesAsync.value;
  final placeHours = placeHoursAsync.value;
  if (times == null || placeHours == null) {
    return const AsyncLoading();
  }
  final now = ref.watch(clockProvider)();
  if (ref.watch(shutdownThenPlanProvider)) {
    // Daily Planning launched the shutdown: the next plan is minutes away, not
    // tomorrow's, so the day being planned is the only answer. The same
    // function Close Day runs, on the same facts.
    final dayEnd = plannedDayEnd(
      now: now,
      shutdownTime: ref.watch(shutdownSettingsProvider).shutdownTime,
    );
    // This rule reads the clock, and the clock moves on its own: a window
    // closes inside the day being planned, and the day ends at the Evening
    // Shutdown time. The boundary ticks re-read the times when a window or a
    // Time context opens or closes; the timer re-reads the rule when the day
    // being planned ends. Without them the summary would keep the answer it
    // gave when the shutdown was launched, while Close Day, which reads the
    // clock fresh, writes another.
    ref.watch(timeContextBoundaryTickProvider);
    ref.watch(timeWindowBoundaryTickProvider);
    final dayEndTimer = Timer(dayEnd.difference(now), ref.invalidateSelf);
    ref.onDispose(dayEndTimer.cancel);
    return AsyncData(
      plannedDayTimesFor(
        contexts: times.contexts,
        windows: times.windows,
        placeHours: placeHours,
        now: now,
        dayEnd: dayEnd,
      ).notInPlannedDay,
    );
  }
  final closingDayAsync = ref.watch(shutdownClosingDayProvider);
  if (closingDayAsync.hasError) {
    return AsyncError(closingDayAsync.error!,
        closingDayAsync.stackTrace ?? StackTrace.current);
  }
  final closingDay = closingDayAsync.value;
  if (closingDay == null) return const AsyncLoading();
  // The days the next plan is for are the phone's calendar days, so the answer
  // changes when the day changes. A shutdown left open across midnight would
  // otherwise keep showing the previous day's split.
  _armLocalMidnightRefresh(ref, now);
  return AsyncData(
    outcomeIdsNotOpenOnAnyOf(
      windows: times.windows,
      contexts: times.contexts,
      placeHours: placeHours,
      days: ordinaryNextPlanDays(
        closingDay: closingDay,
        now: now,
      ),
    ),
  );
});

/// Re-reads the rule at the next local midnight.
///
/// The days the next plan is for change with the calendar day, and nothing
/// else moves them. A Dart Timer does not count time the process was
/// suspended, so a late timer only delays the refresh: the rule is read from
/// the clock on every rebuild, so it never shows wrong data.
void _armLocalMidnightRefresh(Ref ref, DateTime now) {
  final local = now.toLocal();
  final midnight = DateTime(local.year, local.month, local.day + 1);
  final timer = Timer(midnight.difference(local), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
}

/// The Outcome ids whose time does not open on **any** of [days] — that is,
/// whose time opens on neither of them.
///
/// A named window, a one-time Time context and the hours of the named Place an
/// Outcome is at are the same rule; an Outcome with no time, or whose time
/// cannot be read, is never in the set. A Place's hours are read on the
/// Place's own clock, and only when the Action carries no time of its own: an
/// Action's own time replaces them.
Set<String> outcomeIdsNotOpenOnAnyOf({
  required Map<String, ActionTimeWindow> windows,
  required Map<String, TimeContext> contexts,
  required Map<String, ActionPlaceHours> placeHours,
  required List<DateTime> days,
}) =>
    {
      for (final entry in windows.entries)
        if (days.every(
            (day) => !timeOpensOnDay(windowHours: entry.value.hours, day: day)))
          entry.key,
      for (final entry in contexts.entries)
        if (days.every(
            (day) => !timeOpensOnDay(timeContext: entry.value, day: day)))
          entry.key,
      for (final entry in placeHours.entries)
        // An Action's own time replaces the Place's hours, so the two maps
        // never judge the same Outcome.
        if (!windows.containsKey(entry.key) &&
            !contexts.containsKey(entry.key) &&
            days.every((day) => !timeOpensOnDay(
                  placeHours: entry.value.hours,
                  day: day,
                )))
          entry.key,
    };

/// The days the next plan is for, in an ordinary shutdown.
///
/// An ordinary shutdown rolls over to tomorrow, the phone's next calendar day.
/// A session closed after midnight — the closing day is before today's — is
/// followed by a plan for the day that has just begun, and the store cannot
/// tell that apart from an old session closed in the evening. So such a
/// session counts today as well, and an Outcome is left out of the next plan
/// only when its time opens on neither day.
///
/// The cost is that, in that case, work deferred until the day after the next
/// plan can still be ticked. The user can untick it; a silently missing
/// Outcome is worse.
List<DateTime> ordinaryNextPlanDays({
  required String closingDay,
  required DateTime now,
}) {
  // Local time, as everywhere a day is compared: the phone's calendar day is
  // the one the user means.
  final local = now.toLocal();
  final today = DateTime(local.year, local.month, local.day);
  final tomorrow = DateTime(local.year, local.month, local.day + 1);
  if (closingDay.compareTo(habitDayKey(local)) < 0) return [today, tomorrow];
  return [tomorrow];
}
