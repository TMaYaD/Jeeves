/// Wizard state for the Weekly Review ceremony (issue #54).
///
/// State is transient — discarded by [completeReview]. The provider is not
/// auto-disposed so a user can navigate away mid-ceremony and resume; only
/// finishing the wizard wipes the in-session snapshots and cursors.
/// Per-step list iteration is delegated to [SnapshotNav<T>]; per-step
/// snapshots are loaded once on step entry and never re-subscribed during
/// navigation.
///
/// Durable state (last-completed timestamp, banner toggle, notification
/// settings) lives on [periodicReviewSettingsProvider] which is a thin wrapper
/// over [SyncedPreferencesNotifier].
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/focus_session_dao.dart' show BypassedOutcome;
import '../database/daos/tag_dao.dart' show sublistTagType;
import '../database/gtd_database.dart';
import '../models/ceremony_item_cost.dart';
import '../models/ceremony_sitting_clock.dart';
import '../models/ceremony_sitting_pace.dart';
import '../models/clarify_tally.dart';
import '../models/review_step_tally.dart';
import '../models/routing_kind.dart';
import '../utils/snapshot_nav.dart';
import '../utils/uuid.dart';
import 'bypassed_outcomes_provider.dart';
import 'clarify_retention_provider.dart';
import 'clarify_tally_stream.dart';
import 'coming_week_time_provider.dart';
import 'database_provider.dart';
import 'ceremony_item_costs_provider.dart';
import 'clock_provider.dart';
import 'periodic_review_ranker.dart';
import 'sublist_review_provider.dart';
import 'synced_preferences_provider.dart';
import 'periodic_review_settings_provider.dart';
import 'tags_provider.dart' show kSublistOrderPrefKey, orderSublists;
import 'time_context_provider.dart';
import 'vacation_provider.dart';

export '../database/gtd_database.dart' show Todo;
export '../models/routing_kind.dart';

class PeriodicReviewState {
  const PeriodicReviewState({
    this.currentStep = 0,
    this.sessionStarted = false,
    this.isFinalSession = true,
    this.inboxNav = const SnapshotNav<String>(),
    this.bypassedNav = const SnapshotNav<Todo>(),
    this.waitingForNav = const SnapshotNav<Todo>(),
    this.nextNav = const SnapshotNav<Todo>(),
    this.somedayNav = const SnapshotNav<Todo>(),
    this.somedaySublistNames = const {},
    this.somedayHeldSublistIds = const {},
    this.bypassedPassCounts = const {},
    this.bypassedDeferredCount = 0,
    this.bypassedDecidedIds = const {},
    this.bypassedDecisionPending = false,
    this.waitingForPersonTags = const {},
    this.actionTexts = const {},
    this.inboxRoutings = const {},
    this.waitingForRoutings = const {},
    this.nextRoutings = const {},
    this.somedayRoutings = const {},
    this.keptOutcomeIds = const {},
    this.sittingDuration = Duration.zero,
    this.inboxLoadError,
    this.bypassedLoadError,
    this.waitingForLoadError,
    this.nextLoadError,
    this.somedayLoadError,
  });

  final int currentStep;
  final bool sessionStarted;
  final bool isFinalSession;

  /// Snapshot of inbox todo IDs to clarify (oldest-first).
  final SnapshotNav<String> inboxNav;

  /// Bypassed Outcomes this session decides, between Process Inbox and Review
  /// Waiting For. The step is shown only when this holds at least one.
  final SnapshotNav<Todo> bypassedNav;

  /// How many FocusSessions passed each Outcome in [bypassedNav] over, keyed by
  /// Outcome id; the card says "Bypassed N times".
  final Map<String, int> bypassedPassCounts;

  /// Bypassed Outcomes a short session left out; they wait for a longer one.
  /// Never in any step, so the step's completion line says how many there are.
  final int bypassedDeferredCount;

  /// Outcomes in [bypassedNav] that already have a decision. Navigation never
  /// changes it: a decided Outcome is not offered again, however the user
  /// moves Back and forth.
  final Set<String> bypassedDecidedIds;

  /// True while a decision is being written; the step disables both buttons.
  final bool bypassedDecisionPending;

  /// The first Outcome in [bypassedNav] without a decision, or null when
  /// every one is decided (or the snapshot is not loaded).
  Todo? get bypassedNextUndecided {
    for (final todo in bypassedNav.items ?? const <Todo>[]) {
      if (!bypassedDecidedIds.contains(todo.id)) return todo;
    }
    return null;
  }

  bool get bypassedAllDecided =>
      bypassedNav.isLoaded && bypassedNextUndecided == null;
  final SnapshotNav<Todo> waitingForNav;
  final SnapshotNav<Todo> nextNav;
  final SnapshotNav<Todo> somedayNav;

  /// The Sublist each Outcome in [somedayNav] waits in, by name.
  ///
  /// The Weekly Review walks the Someday/Maybe Outcomes list by list: the
  /// default list first, then each Sublist in the order the user put them in.
  /// An Outcome in no Sublist has no entry here — it waits on the default
  /// list. An Outcome in two Sublists while a sync repair is pending is named
  /// with both, in the user's order, joined with `, `.
  final Map<String, String> somedaySublistNames;

  /// The Sublists this sitting holds: the ones that were due when the
  /// Someday/Maybe snapshot loaded.
  ///
  /// Fixed when the snapshot loads, so a Sublist that becomes due later in
  /// the sitting is not stamped as reviewed by a review that never showed it.
  /// A Sublist holding no Outcome is held too: it was due, so its interval
  /// counts from this review.
  final Set<String> somedayHeldSublistIds;

  /// How many items this review holds: the Captures to clarify plus the
  /// Outcomes to review, Bypassed Outcomes included.
  int get itemCount =>
      inboxNav.length +
      bypassedNav.length +
      waitingForNav.length +
      nextNav.length +
      somedayNav.length;

  /// What those items ask of the user at [costs]: a Capture costs more than
  /// an Outcome to review.
  Duration itemsCostAt(CeremonyItemCosts costs) => ceremonyItemsCost(
        costs: costs,
        captureCount: inboxNav.length,
        outcomeCount: bypassedNav.length +
            waitingForNav.length +
            nextNav.length +
            somedayNav.length,
      );

  /// What the costliest kind of item in this review asks at [costs]; zero when
  /// it holds nothing. A session shorter than this may hold nothing.
  Duration costliestItemCostAt(CeremonyItemCosts costs) {
    final captureCost =
        inboxNav.length > 0 ? costs.captureCost : Duration.zero;
    final outcomeCost = itemCount > inboxNav.length
        ? costs.outcomeCost
        : Duration.zero;
    return captureCost > outcomeCost ? captureCost : outcomeCost;
  }

  /// Person tags attached to each todo in [waitingForNav], keyed by todo id.
  /// Loaded once with the snapshot so the Waiting For card can render the
  /// delegate name(s) inline without a per-item DAO call.
  final Map<String, List<Tag>> waitingForPersonTags;

  /// Current Action text for the Outcomes in every list-driven snapshot,
  /// keyed by Outcome id. An absent key is an Actionless Outcome.
  ///
  /// Loaded alongside each snapshot from `actions` — the Action entity is the
  /// only next-action grain, and what the steps render and the re-clarify
  /// dialog prefills (ADR-0001 story 3). One map across the steps
  /// because Outcome ids are unique; each loader merges its slice in.
  final Map<String, String> actionTexts;

  /// In-session record of the last [RoutingKind] applied at each cursor index
  /// for each list-driven step. Drives the "previously selected" affordance
  /// when the user backs up to revisit an item.
  final Map<int, RoutingKind> inboxRoutings;
  final Map<int, RoutingKind> waitingForRoutings;
  final Map<int, RoutingKind> nextRoutings;
  final Map<int, RoutingKind> somedayRoutings;

  /// Outcome ids the user kept this sitting, across the list-driven steps.
  ///
  /// A Keep writes nothing that says so — it stamps the Outcome exactly as a
  /// Skip does — so the sitting records it here. One set serves all three
  /// steps because an Outcome is in at most one of them.
  final Set<String> keptOutcomeIds;

  /// How long the sitting was on screen, banked up to the moment the summary
  /// was reached.
  ///
  /// Set once, when the sitting crosses into the summary, so rebuilding or
  /// reopening the summary never changes it. The clock runs only while the
  /// review is on screen: a sitting's state outlives the screen, so a plain
  /// start-to-end time would report however long the user was away.
  final Duration sittingDuration;

  /// What the Waiting For step did with its Outcomes.
  ReviewStepTally get waitingForTally =>
      _tally(waitingForNav, waitingForRoutings, RoutingKind.waitingFor);

  /// What the Next step did with its Outcomes.
  ReviewStepTally get nextTally =>
      _tally(nextNav, nextRoutings, RoutingKind.nextAction);

  /// What the Someday/Maybe step did with its Outcomes.
  ReviewStepTally get somedayTally =>
      _tally(somedayNav, somedayRoutings, RoutingKind.maybe);

  /// What the Bypassed step did with its Outcomes.
  ///
  /// Every Bypassed Outcome is either decided — moved to Someday/Maybe or
  /// Trashed — or still waiting for a decision, so nothing is ever kept
  /// there.
  ReviewStepTally get bypassedTally => ReviewStepTally(
        keptCount: 0,
        movedCount: bypassedDecidedIds.length,
        skippedCount: bypassedNav.length - bypassedDecidedIds.length,
      );

  ReviewStepTally _tally(
    SnapshotNav<Todo> nav,
    Map<int, RoutingKind> routings,
    RoutingKind reviewedList,
  ) =>
      ReviewStepTally.fromSnapshot(
        outcomeIds: [
          for (final todo in nav.items ?? const <Todo>[]) todo.id,
        ],
        routings: routings,
        keptOutcomeIds: keptOutcomeIds,
        reviewedList: reviewedList,
      );

  /// Non-null when the matching snapshot load failed; rendered inline by the
  /// step (no toasts in the wizard) with a Retry affordance.
  final String? inboxLoadError;
  final String? bypassedLoadError;
  final String? waitingForLoadError;
  final String? nextLoadError;
  final String? somedayLoadError;

  PeriodicReviewState copyWith({
    int? currentStep,
    bool? sessionStarted,
    bool? isFinalSession,
    SnapshotNav<String>? inboxNav,
    SnapshotNav<Todo>? bypassedNav,
    SnapshotNav<Todo>? waitingForNav,
    SnapshotNav<Todo>? nextNav,
    SnapshotNav<Todo>? somedayNav,
    Map<String, String>? somedaySublistNames,
    Set<String>? somedayHeldSublistIds,
    Map<String, int>? bypassedPassCounts,
    int? bypassedDeferredCount,
    Set<String>? bypassedDecidedIds,
    bool? bypassedDecisionPending,
    Map<String, List<Tag>>? waitingForPersonTags,
    Map<String, String>? actionTexts,
    Map<int, RoutingKind>? inboxRoutings,
    Map<int, RoutingKind>? waitingForRoutings,
    Map<int, RoutingKind>? nextRoutings,
    Map<int, RoutingKind>? somedayRoutings,
    Set<String>? keptOutcomeIds,
    Duration? sittingDuration,
    String? inboxLoadError,
    bool clearInboxLoadError = false,
    String? bypassedLoadError,
    bool clearBypassedLoadError = false,
    String? waitingForLoadError,
    bool clearWaitingForLoadError = false,
    String? nextLoadError,
    bool clearNextLoadError = false,
    String? somedayLoadError,
    bool clearSomedayLoadError = false,
  }) =>
      PeriodicReviewState(
        currentStep: currentStep ?? this.currentStep,
        sessionStarted: sessionStarted ?? this.sessionStarted,
        isFinalSession: isFinalSession ?? this.isFinalSession,
        inboxNav: inboxNav ?? this.inboxNav,
        bypassedNav: bypassedNav ?? this.bypassedNav,
        bypassedPassCounts: bypassedPassCounts ?? this.bypassedPassCounts,
        bypassedDeferredCount:
            bypassedDeferredCount ?? this.bypassedDeferredCount,
        bypassedDecidedIds: bypassedDecidedIds ?? this.bypassedDecidedIds,
        bypassedDecisionPending:
            bypassedDecisionPending ?? this.bypassedDecisionPending,
        waitingForNav: waitingForNav ?? this.waitingForNav,
        nextNav: nextNav ?? this.nextNav,
        somedayNav: somedayNav ?? this.somedayNav,
        somedaySublistNames: somedaySublistNames ?? this.somedaySublistNames,
        somedayHeldSublistIds:
            somedayHeldSublistIds ?? this.somedayHeldSublistIds,
        waitingForPersonTags:
            waitingForPersonTags ?? this.waitingForPersonTags,
        actionTexts: actionTexts ?? this.actionTexts,
        inboxRoutings: inboxRoutings ?? this.inboxRoutings,
        waitingForRoutings: waitingForRoutings ?? this.waitingForRoutings,
        nextRoutings: nextRoutings ?? this.nextRoutings,
        somedayRoutings: somedayRoutings ?? this.somedayRoutings,
        keptOutcomeIds: keptOutcomeIds ?? this.keptOutcomeIds,
        sittingDuration: sittingDuration ?? this.sittingDuration,
        inboxLoadError: clearInboxLoadError
            ? null
            : (inboxLoadError ?? this.inboxLoadError),
        bypassedLoadError: clearBypassedLoadError
            ? null
            : (bypassedLoadError ?? this.bypassedLoadError),
        waitingForLoadError: clearWaitingForLoadError
            ? null
            : (waitingForLoadError ?? this.waitingForLoadError),
        nextLoadError: clearNextLoadError
            ? null
            : (nextLoadError ?? this.nextLoadError),
        somedayLoadError: clearSomedayLoadError
            ? null
            : (somedayLoadError ?? this.somedayLoadError),
      );
}

final periodicReviewProvider =
    NotifierProvider<PeriodicReviewNotifier, PeriodicReviewState>(
  PeriodicReviewNotifier.new,
);

/// The clarified / skipped count of the Weekly Review's inbox snapshot.
///
/// Reads the very snapshot the Clarify Inbox step walks
/// ([PeriodicReviewState.inboxNav]), so the step's last page reports the same
/// counts Daily Planning's does. The counts come from the database, not from
/// the session's routing bookkeeping.
///
/// Null while the snapshot has not loaded — there is nothing to count yet.
final periodicReviewInboxTallyProvider = StreamProvider<ClarifyTally?>((ref) {
  final items =
      ref.watch(periodicReviewProvider.select((s) => s.inboxNav.items));
  if (items == null) return Stream.value(null);
  final db = ref.watch(databaseProvider);
  return clarifyTallyStream(db.captureDao.watchClarifyTally(items));
});

class PeriodicReviewNotifier extends Notifier<PeriodicReviewState> {
  // Step indices — referenced by the screen and by tests. Capture happens
  // throughout the week (no dedicated brain-dump step in the wizard).
  //
  // Step 0 is the duration-estimate intro (#486): a real first PageView step
  // excluded from the progress count, so the four working steps still read
  // "Step 1 of 4" … "Step 4 of 4". The intro loads no snapshot — the mount's
  // loadAllSnapshots already covers every step.
  //
  // [kStepBypassed] exists only for a session that holds a Bypassed Outcome;
  // otherwise [advanceStep] and [previousStep] step over it and the working
  // steps number from 1 to 4 as before.
  static const int kStepIntro = 0;
  static const int kStepInbox = 1;
  static const int kStepBypassed = 2;
  static const int kStepWaitingFor = 3;
  static const int kStepNext = 4;
  static const int kStepSomeMaybe = 5;
  static const int kStepSummary = 6;

  static const int _kMaxStep = kStepSummary;

  /// Re-entrancy guard for [advanceStep] / [goToStep]. Prevents concurrent
  /// step transitions (rapid Next taps, or an auto-skip firing while a slow
  /// snapshot load is still in flight) from racing on [state.currentStep].
  bool _isTransitioning = false;
  bool _startingSession = false;
  Future<void>? _allSnapshotsLoad;
  final Map<String, DateTime> _captureCreatedAtCache = {};

  /// Idempotency guards for the per-step snapshot loaders. Prevent duplicate
  /// in-flight reads (post-frame callbacks fire on every rebuild while the
  /// nav is unloaded) and let re-entry preserve the user's per-item cursor.
  bool _loadingInboxSnapshot = false;
  bool _loadingBypassedSnapshot = false;
  bool _loadingWaitingForSnapshot = false;
  bool _loadingNextSnapshot = false;
  bool _loadingSomedaySnapshot = false;

  /// The local day this review sitting reads the Follow-up rule against.
  ///
  /// One day per sitting: the Bypassed snapshot and the Waiting For step must
  /// agree on which waits are due, or a wait that falls due between the two
  /// loads lands in neither step — missing from the Bypassed snapshot, which
  /// read the earlier day, and excluded from Waiting For, which read the
  /// later one.
  DateTime? _followUpDay;

  /// The day the sitting reads, captured on first use and kept until the
  /// sitting ends.
  DateTime get _reviewFollowUpDay =>
      _followUpDay ??= localDayOf(ref.read(clockProvider)());

  /// The sitting clock: how long the review was on screen, banked by the
  /// kind of item the step was showing.
  ///
  /// Not part of [state]: the bank is working memory, and the clock only
  /// reaches the user once, as [PeriodicReviewState.sittingDuration], when
  /// the sitting reaches the summary — and once more, as the sitting's
  /// recorded pace, when the same happens.
  final CeremonySittingClock _sittingClock = CeremonySittingClock();

  /// This sitting's own id, minted when the session starts.
  ///
  /// The recorded pace is stored under it, so a sitting that is recorded
  /// twice writes the same key.
  String? _sittingId;

  /// How many Captures this sitting walked, each counted once.
  ///
  /// The cursor alone cannot say: after the last Capture the user can go
  /// Back and then Skip, which leaves the cursor before the end of the
  /// snapshot and would report one Capture fewer than the user walked.
  /// This keeps the highest position the walk reached.
  int _capturesWalked = 0;

  @override
  PeriodicReviewState build() => const PeriodicReviewState();

  GtdDatabase get _db => ref.read(databaseProvider);

  // ---------------------------------------------------------------------------
  // Snapshot loaders — each awaits the first emission of its source provider
  // ---------------------------------------------------------------------------

  Future<void> loadInboxSnapshot() async {
    if (state.inboxNav.isLoaded || _loadingInboxSnapshot) return;
    _loadingInboxSnapshot = true;
    state = state.copyWith(clearInboxLoadError: true);
    try {
      // Captures with `clarified_at IS NULL` (ADR-0006) — the snapshot holds
      // Capture ids, and the zero-inbox step clarifies each into an Outcome.
      final captures = await _db.captureDao.watchInbox().first;
      _captureCreatedAtCache.addAll({for (final capture in captures) capture.id: capture.createdAt});
      final ids = captures.reversed.map((c) => c.id).toList();
      state = state.copyWith(inboxNav: state.inboxNav.withItems(ids));
    } catch (e) {
      state = state.copyWith(inboxLoadError: e.toString());
    } finally {
      _loadingInboxSnapshot = false;
    }
  }

  /// Every Bypassed Outcome at the current threshold, most-passed-over first.
  Future<List<BypassedOutcome>> _bypassedOutcomes() => _db.focusSessionDao
      .getBypassedOutcomes(
        ref.read(bypassThresholdProvider),
        followUpDay: _reviewFollowUpDay,
        excludedSpans: ref.read(vacationDaySpansProvider) ?? const [],
      );

  /// Outcome ids the Bypassed step owns, whether or not a short session keeps
  /// them: they never also appear in Review Waiting For or Review Next.
  Future<Set<String>> _bypassedIds() async =>
      {for (final bypassed in await _bypassedOutcomes()) bypassed.outcome.id};

  Future<void> loadBypassedSnapshot() async {
    if (state.bypassedNav.isLoaded || _loadingBypassedSnapshot) return;
    _loadingBypassedSnapshot = true;
    state = state.copyWith(clearBypassedLoadError: true);
    try {
      await ref.read(syncedPreferencesProvider.future);
      final bypassed = await _bypassedOutcomes();
      final todos = _uncovered([for (final b in bypassed) b.outcome]);
      final actionTexts = await _db.actionDao
          .getCurrentActionTexts({for (final t in todos) t.id});
      state = state.copyWith(
        bypassedNav: state.bypassedNav.withItems(todos),
        bypassedPassCounts: {
          for (final b in bypassed) b.outcome.id: b.passedOverSessionCount,
        },
        actionTexts: {...state.actionTexts, ...actionTexts},
      );
    } catch (e) {
      state = state.copyWith(bypassedLoadError: e.toString());
    } finally {
      _loadingBypassedSnapshot = false;
    }
  }

  Future<void> loadWaitingForSnapshot() async {
    if (state.waitingForNav.isLoaded || _loadingWaitingForSnapshot) return;
    _loadingWaitingForSnapshot = true;
    state = state.copyWith(clearWaitingForLoadError: true);
    try {
      await ref.read(syncedPreferencesProvider.future);
      final bypassedIds = await _bypassedIds();
      final todos = _uncovered(await _db.todoDao.watchPersonTagged().first)
          .where((todo) => !bypassedIds.contains(todo.id))
          .toList();
      // Batch the person-tag lookup so the card can render delegate names
      // without spawning one DAO call per item.
      final tags = await _db.todoDao
          .getPersonTagsForTodos({for (final t in todos) t.id});
      final actionTexts = await _db.actionDao
          .getCurrentActionTexts({for (final t in todos) t.id});
      state = state.copyWith(
        waitingForNav: state.waitingForNav.withItems(todos),
        waitingForPersonTags: tags,
        actionTexts: {...state.actionTexts, ...actionTexts},
      );
    } catch (e) {
      state = state.copyWith(waitingForLoadError: e.toString());
    } finally {
      _loadingWaitingForSnapshot = false;
    }
  }

  Future<void> loadNextSnapshot() async {
    // The Next step's cards say when each Outcome's time opens in the coming
    // week, and those lines read the clock when they are computed. Nothing
    // else invalidates them, so a review built again — a second ceremony in
    // the same session, or a step the user re-enters after midnight — would
    // keep the week of the last build. Building the step recomputes them
    // against the current clock (issue #1073).
    ref.invalidate(comingWeekTimeLinesProvider);
    if (state.nextNav.isLoaded || _loadingNextSnapshot) return;
    _loadingNextSnapshot = true;
    state = state.copyWith(clearNextLoadError: true);
    try {
      await ref.read(syncedPreferencesProvider.future);
      final bypassedIds = await _bypassedIds();
      final todos = _uncovered(await _db.todoDao.getNextExcludingPersonTagged())
          .where((todo) => !bypassedIds.contains(todo.id))
          .toList();
      // No current-Action lookup here: the step's card reads the current
      // Actions live, so the Action's text and the time beside it always
      // come from one Action (issue #1073).
      state = state.copyWith(
        nextNav: state.nextNav.withItems(todos),
      );
    } catch (e) {
      state = state.copyWith(nextLoadError: e.toString());
    } finally {
      _loadingNextSnapshot = false;
    }
  }

  Future<void> loadSomedaySnapshot() async {
    if (state.somedayNav.isLoaded || _loadingSomedaySnapshot) return;
    _loadingSomedaySnapshot = true;
    state = state.copyWith(clearSomedayLoadError: true);
    try {
      final (grouped, sublistNames, heldSublistIds) =
          await _somedayItemsForReview();
      final actionTexts = await _db.actionDao.getCurrentActionTexts({
        for (final t in grouped) t.id,
      });
      state = state.copyWith(
        somedayNav: state.somedayNav.withItems(grouped),
        somedaySublistNames: sublistNames,
        somedayHeldSublistIds: heldSublistIds,
        actionTexts: {...state.actionTexts, ...actionTexts},
      );
    } catch (e) {
      state = state.copyWith(somedayLoadError: e.toString());
    } finally {
      _loadingSomedaySnapshot = false;
    }
  }

  /// The Someday/Maybe Outcomes this sitting holds, the Sublist each of them
  /// waits in, and the Sublists the sitting holds.
  ///
  /// Every `maybe` Outcome, minus those in a Sublist that is not due on the
  /// sitting's day. A Sublist that is not due is left out of the review
  /// altogether: it is in no step, in no estimate, and in no count.
  ///
  /// The default list is always in: it has no frequency of its own, so it is
  /// reviewed in every Weekly Review.
  ///
  /// The Sublists the sitting holds are the due ones, empty ones included: a
  /// Sublist that was due was held, so its interval counts from this review.
  Future<(List<Todo>, Map<String, String>, Set<String>)>
      _somedayItemsForReview() async {
    final preferences = await ref.read(syncedPreferencesProvider.future);
    final todos = _uncovered(await _db.todoDao.watchSomedayMaybe().first);
    final links = await _db.tagDao.sublistsOfOutcomes({
      for (final todo in todos) todo.id,
    });
    final sublists = await _db.tagDao.tagsByType(sublistTagType);
    final heldSublistIds = dueSublistIds(
      sublistIds: sublists.map((sublist) => sublist.id),
      prefs: preferences,
      reviewDayLocal: _reviewFollowUpDay,
    );
    // An Outcome a pending repair left in two Sublists is in the sitting when
    // any of them is due.
    final due = todos.where((todo) {
      final sublistIds = links[todo.id];
      return sublistIds == null || sublistIds.any(heldSublistIds.contains);
    }).toList();
    final (grouped, sublistNames) =
        _groupedBySublist(due, links: links, sublists: sublists);
    return (grouped, sublistNames, heldSublistIds);
  }

  /// The Someday/Maybe Outcomes, grouped by the list they wait on: the
  /// default list first, then each Sublist in the order the user put them in.
  ///
  /// Returns the Outcomes in that order, and the Sublist name for each of
  /// them. An Outcome in no Sublist has no name: it waits on the default
  /// list. An Outcome a pending sync repair left in two Sublists is listed
  /// once, under the first of them in the user's order, and named with all of
  /// them in that order, joined with `, `.
  ///
  /// The order within a list is the order the list had, so the grouping
  /// rearranges the lists without rearranging anything inside one.
  (List<Todo>, Map<String, String>) _groupedBySublist(
    List<Todo> todos, {
    required Map<String, List<String>> links,
    required List<Tag> sublists,
  }) {
    if (todos.isEmpty) return (const <Todo>[], const <String, String>{});
    final storedOrder = ref
        .read(syncedPreferencesProvider)
        .value
        ?.get<List<Object?>>(kSublistOrderPrefKey);
    final ordered = orderSublists(sublists, storedOrder);
    final namesById = {for (final sublist in ordered) sublist.id: sublist.name};
    final groupIndex = <String, int>{
      for (var i = 0; i < ordered.length; i++) ordered[i].id: i + 1,
    };
    final sublistNames = <String, String>{};
    final groupOf = <String, int>{};
    for (final todo in todos) {
      final inOrder = [
        for (final sublist in ordered)
          if ((links[todo.id] ?? const <String>[]).contains(sublist.id))
            sublist.id,
      ];
      if (inOrder.isEmpty) continue;
      sublistNames[todo.id] = inOrder.map((id) => namesById[id]!).join(', ');
      groupOf[todo.id] = groupIndex[inOrder.first]!;
    }
    final grouped = [...todos.indexed]
      ..sort((a, b) {
        final groupA = groupOf[a.$2.id] ?? 0;
        final groupB = groupOf[b.$2.id] ?? 0;
        if (groupA != groupB) return groupA.compareTo(groupB);
        return a.$1.compareTo(b.$1);
      });
    return ([for (final entry in grouped) entry.$2], sublistNames);
  }

  /// Loads every list-driven step's snapshot up front. Called from the
  /// wizard screen when it first mounts so an item routed in one step (e.g.
  /// inbox → maybe) does not surface in a later step (Someday/Maybe) where
  /// the user already decided what to do with it. Each loader is idempotent
  /// so repeat calls are no-ops.
  Future<void> loadAllSnapshots() =>
      _allSnapshotsLoad ??= _loadAllSnapshots().whenComplete(() => _allSnapshotsLoad = null);

  Future<void> _loadAllSnapshots() async {
    await ref.read(syncedPreferencesProvider.future);
    await Future.wait<void>([
      loadInboxSnapshot(),
      loadBypassedSnapshot(),
      loadWaitingForSnapshot(),
      loadNextSnapshot(),
      loadSomedaySnapshot(),
    ]);
  }

  List<Todo> _uncovered(List<Todo> todos) {
    final opened = ref.read(periodicReviewOpenSinceProvider);
    if (opened == null) return todos;
    return todos.where((todo) => todo.lastClarifiedAt == null ||
        todo.lastClarifiedAt!.isBefore(opened)).toList();
  }

  List<PeriodicReviewCandidate> _candidates() {
    PeriodicReviewCandidate outcome(Todo todo, PeriodicReviewStepKind step) =>
        PeriodicReviewCandidate(
          step: step,
          id: todo.id,
          lastClarifiedAt: todo.lastClarifiedAt,
          createdAt: todo.createdAt,
        );
    return [
      for (final id in state.inboxNav.items!)
        PeriodicReviewCandidate(
          step: PeriodicReviewStepKind.inbox, id: id,
          lastClarifiedAt: null, createdAt: _captureCreatedAtCache[id]!,
        ),
      for (final todo in state.bypassedNav.items!)
        outcome(todo, PeriodicReviewStepKind.bypassed),
      for (final todo in state.waitingForNav.items!)
        outcome(todo, PeriodicReviewStepKind.waitingFor),
      for (final todo in state.nextNav.items!)
        outcome(todo, PeriodicReviewStepKind.next),
      for (final todo in state.somedayNav.items!)
        outcome(todo, PeriodicReviewStepKind.someday),
    ];
  }

  /// Chooses membership once; Back to the intro preserves this session's cursors.
  Future<void> startSession({int? budgetMinutes}) async {
    if (_startingSession) return;
    _startingSession = true;
    try {
      if (state.sessionStarted) {
        await advanceStep();
        return;
      }
      await loadAllSnapshots();
      if (!state.inboxNav.isLoaded || !state.bypassedNav.isLoaded ||
          !state.waitingForNav.isLoaded ||
          !state.nextNav.isLoaded || !state.somedayNav.isLoaded) {
        throw StateError('Could not load the review. Please try again.');
      }
      if (budgetMinutes != null &&
          Duration(minutes: budgetMinutes) < kCaptureClarifyCost) {
        throw ArgumentError.value(budgetMinutes, 'budgetMinutes');
      }
      final costs = ref.read(ceremonyItemCostsProvider);
      final isPartial = budgetMinutes != null &&
          Duration(minutes: budgetMinutes) < state.itemsCostAt(costs);
      if (isPartial) {
        final candidates = _candidates();
        final ranked = await ref.read(periodicReviewRankerProvider)
            .rank(List.unmodifiable(candidates));
        // The strategy supplies only an ordering. Canonical candidates supply
        // membership: ignore foreign keys, dedupe, and append any omissions.
        final validKeys = {for (final candidate in candidates) (candidate.step, candidate.id)};
        final canonicalByKey = {
          for (final candidate in candidates)
            (candidate.step, candidate.id): candidate,
        };
        final ordered = <PeriodicReviewCandidate>[];
        final seen = <(PeriodicReviewStepKind, String)>{};
        for (final candidate in [...ranked, ...candidates]) {
          final key = (candidate.step, candidate.id);
          if (!validKeys.contains(key) || !seen.add(key)) continue;
          ordered.add(canonicalByKey[key]!);
        }
        // The session is filled from the top of that order, by what each item
        // asks, and stops at the first item that does not fit.
        final filled = fillWeeklyReviewBudget(
            ordered, Duration(minutes: budgetMinutes), costs);
        final selected = {
          for (final candidate in filled) (candidate.step, candidate.id),
        };
        if (ref.read(periodicReviewOpenSinceProvider) == null) {
          await syncedPrefs(ref).set(kPeriodicReviewOpenSinceKey,
              ref.read(clockProvider)().toUtc().toIso8601String());
        }
        List<Todo> selectedTodos(List<Todo> todos, PeriodicReviewStepKind step) =>
            todos.where((todo) => selected.contains((step, todo.id))).toList();
        state = state.copyWith(
          inboxNav: state.inboxNav.withItems(state.inboxNav.items!
              .where((id) => selected.contains((PeriodicReviewStepKind.inbox, id))).toList()),
          bypassedNav: state.bypassedNav.withItems(selectedTodos(
              state.bypassedNav.items!, PeriodicReviewStepKind.bypassed)),
          bypassedDeferredCount: state.bypassedNav.length -
              selectedTodos(state.bypassedNav.items!,
                  PeriodicReviewStepKind.bypassed).length,
          waitingForNav: state.waitingForNav.withItems(selectedTodos(
              state.waitingForNav.items!, PeriodicReviewStepKind.waitingFor)),
          nextNav: state.nextNav.withItems(selectedTodos(
              state.nextNav.items!, PeriodicReviewStepKind.next)),
          somedayNav: state.somedayNav.withItems(selectedTodos(
              state.somedayNav.items!, PeriodicReviewStepKind.someday)),
          isFinalSession: false,
          sessionStarted: true,
        );
      } else {
        state = state.copyWith(isFinalSession: true, sessionStarted: true);
      }
      // The clock starts with the sitting, not with the screen: a session
      // begun from the intro is on screen from here on.
      _capturesWalked = 0;
      _sittingId ??= uuid.v4();
      _resumeSittingClock();
      await advanceStep();
    } finally {
      _startingSession = false;
    }
  }

  /// What the open review still holds, read from storage: the Inbox's
  /// unclarified Captures plus the Outcomes not covered since the period
  /// opened.
  ///
  /// The Someday/Maybe count leaves out the Sublists that are not due, the
  /// same ones the review itself leaves out: a count that promised items the
  /// review will never show would be a lie.
  Future<int> remainingItemCount() async {
    await ref.read(syncedPreferencesProvider.future);
    final captures = await _db.captureDao.watchInbox().first;
    final waiting = _uncovered(await _db.todoDao.watchPersonTagged().first);
    final next = _uncovered(await _db.todoDao.getNextExcludingPersonTagged());
    final (someday, _, _) = await _somedayItemsForReview();
    return captures.length + waiting.length + next.length + someday.length;
  }

  // ---------------------------------------------------------------------------
  // Per-item navigation
  // ---------------------------------------------------------------------------

  void advanceInbox() {
    // A walk that is already over has no Capture left to walk: the cursor
    // must not run past the end of the snapshot, and the count must not
    // rise above the Captures the snapshot holds.
    if (state.inboxNav.isComplete) return;
    final nav = state.inboxNav.next();
    final walked = nav.index > nav.length ? nav.length : nav.index;
    if (walked > _capturesWalked) _capturesWalked = walked;
    state = state.copyWith(inboxNav: nav);
  }

  /// Sets the rest of the inbox snapshot aside: the cursor jumps to the end
  /// of the snapshot and the walk is over.
  ///
  /// Writes nothing and records no routing — the Captures that were not
  /// reached keep their place in the Inbox and come back at the next sitting.
  /// Back from the step's last page returns to the Capture the user skipped
  /// from.
  ///
  /// This is the Process Inbox footer's Skip. Routing and the n-m "Done with
  /// this Capture" verdict still advance one Capture at a time
  /// ([advanceInbox]).
  void skipInbox() {
    // The Captures the Skip sets aside were not walked; the ones before
    // them were, and they keep their count.
    // A walk that is already over has nothing left to set aside: a second
    // Skip must not count the Captures the first Skip set aside.
    if (state.inboxNav.isComplete) return;
    final nav = state.inboxNav;
    final walked = nav.index > nav.length ? nav.length : nav.index;
    if (walked > _capturesWalked) _capturesWalked = walked;
    state = state.copyWith(inboxNav: nav.skipRest());
  }

  void previousInbox() {
    if (!state.inboxNav.canGoBack) return;
    state = state.copyWith(inboxNav: state.inboxNav.previous());
  }

  /// Records one decision for [outcomeId]. Writes are serialized (a second tap
  /// while one is pending is ignored) and an Outcome that already has a
  /// decision is never decided again. Only a successful write marks it
  /// decided, keyed by id, so navigation during the write cannot misattribute
  /// it.
  ///
  /// [decision] reports whether the write landed. When it did not (the Outcome
  /// was deleted after the snapshot) the Outcome is removed from the step
  /// without being credited as decided.
  Future<void> decideBypassed(
    String outcomeId,
    Future<bool> Function(String outcomeId) decision,
  ) async {
    if (state.bypassedDecisionPending ||
        state.bypassedDecidedIds.contains(outcomeId)) {
      return;
    }
    state = state.copyWith(bypassedDecisionPending: true);
    var stepVanished = false;
    try {
      final landed = await decision(outcomeId);
      if (landed) {
        state = state.copyWith(
          bypassedDecidedIds: {...state.bypassedDecidedIds, outcomeId},
        );
      } else {
        state = state.copyWith(
          bypassedNav: state.bypassedNav.withItems(
            state.bypassedNav.items!.where((t) => t.id != outcomeId).toList(),
          ),
        );
        // The step is shown only while the session holds a Bypassed Outcome.
        // If this was the last one, the visible step list just lost it, so
        // move on and keep the step index in line with what is on screen.
        stepVanished =
            !_hasBypassedStep && state.currentStep == kStepBypassed;
      }
    } finally {
      state = state.copyWith(bypassedDecisionPending: false);
    }
    if (stepVanished) await goToStep(kStepWaitingFor);
  }

  void advanceWaitingFor() =>
      state = state.copyWith(waitingForNav: state.waitingForNav.next());

  void previousWaitingFor() {
    if (!state.waitingForNav.canGoBack) return;
    state = state.copyWith(waitingForNav: state.waitingForNav.previous());
  }

  void advanceNext() =>
      state = state.copyWith(nextNav: state.nextNav.next());

  void previousNext() {
    if (!state.nextNav.canGoBack) return;
    state =
        state.copyWith(nextNav: state.nextNav.previous());
  }

  void advanceSomeday() =>
      state = state.copyWith(somedayNav: state.somedayNav.next());

  void previousSomeday() {
    if (!state.somedayNav.canGoBack) return;
    state = state.copyWith(somedayNav: state.somedayNav.previous());
  }

  // ---------------------------------------------------------------------------
  // Routing history — drives the "previously selected" affordance when the
  // user backs up to an item they've already routed in this session.
  // ---------------------------------------------------------------------------

  void recordInboxRouting(int index, RoutingKind kind) {
    state = state.copyWith(
      inboxRoutings: {...state.inboxRoutings, index: kind},
    );
  }

  void recordWaitingForRouting(int index, RoutingKind kind) {
    state = state.copyWith(
      waitingForRoutings: {...state.waitingForRoutings, index: kind},
    );
  }

  void recordNextRouting(int index, RoutingKind kind) {
    state = state.copyWith(
      nextRoutings: {...state.nextRoutings, index: kind},
    );
  }

  void recordSomedayRouting(int index, RoutingKind kind) {
    state = state.copyWith(
      somedayRoutings: {...state.somedayRoutings, index: kind},
    );
  }

  /// Records that the user kept [outcomeId] this sitting.
  ///
  /// A Keep stamps the Outcome exactly as a Skip does, so nothing the
  /// database holds says which it was; the sitting records it here, in
  /// memory, like the rest of its bookkeeping.
  ///
  /// A Keep also undoes an earlier move, so the Outcome's routing is dropped.
  /// The exception is Waiting For chosen on the Next step: it added a Person,
  /// which a Keep does not take off, so that move stands.
  void recordKept(String outcomeId) {
    state = state.copyWith(
      keptOutcomeIds: {...state.keptOutcomeIds, outcomeId},
      waitingForRoutings: _routingsWithout(
          outcomeId, state.waitingForNav, state.waitingForRoutings),
      nextRoutings: _routingsWithout(
          outcomeId, state.nextNav, state.nextRoutings,
          standing: RoutingKind.waitingFor),
      somedayRoutings: _routingsWithout(
          outcomeId, state.somedayNav, state.somedayRoutings),
    );
  }

  /// [routings], keyed by index into [nav]'s snapshot, without the entry for
  /// [outcomeId] — unless that entry is [standing].
  static Map<int, RoutingKind> _routingsWithout(
    String outcomeId,
    SnapshotNav<Todo> nav,
    Map<int, RoutingKind> routings, {
    RoutingKind? standing,
  }) =>
      {
        for (final MapEntry(key: index, value: kind) in routings.entries)
          if (nav.items?[index].id != outcomeId || kind == standing)
            index: kind,
      };

  // ---------------------------------------------------------------------------
  // Sitting clock — how long the review was on screen
  // ---------------------------------------------------------------------------

  /// Whether the review's screen is mounted, and whether the app is in the
  /// foreground.
  ///
  /// The review is on screen when both hold. Leaving its screen is leaving
  /// the review, and so is the app going to the background.
  bool _screenMounted = false;
  bool _appInForeground = true;

  bool get _reviewOnScreen => _screenMounted && _appInForeground;

  /// The review's screen is on screen. The sitting clock may run.
  ///
  /// A sitting's state outlives the screen — the user can leave and come
  /// back to the same step — so coming back to a sitting starts its clock
  /// again.
  void onReviewScreenMounted() {
    _screenMounted = true;
    _resumeSittingClock();
  }

  /// The review's screen has gone. The sitting clock stops.
  void onReviewScreenUnmounted() {
    _screenMounted = false;
    _pauseSittingClock();
  }

  /// The app went to the background: the review left the screen.
  void onAppHidden() {
    _appInForeground = false;
    _pauseSittingClock();
  }

  /// The app came back to the foreground.
  void onAppShown() {
    _appInForeground = true;
    _resumeSittingClock();
  }

  /// Starts the sitting clock, if the review is on screen and a sitting is
  /// under way.
  ///
  /// The clock runs only while the review is on screen. A sitting's state
  /// outlives the screen — the user can leave and come back to the same step
  /// — so a plain start-to-end time would report however long they were
  /// away. It is paused when the screen goes away or the app is hidden, and
  /// a sitting that begins while either has happened waits for the review to
  /// come back before it starts counting.
  ///
  /// Does nothing when the review is not on screen, when no sitting has
  /// started, when the sitting has already reached the summary, or when the
  /// clock is already running.
  void _resumeSittingClock() {
    if (!ref.mounted) return;
    if (!_reviewOnScreen) return;
    if (!state.sessionStarted) return;
    if (state.currentStep >= kStepSummary) return;
    if (_sittingClock.isRunning) return;
    _sittingClock.start(ref.read(clockProvider)(), _kindForStep(state.currentStep));
  }

  /// What kind of item the step shows, and so what the clock counts.
  ///
  /// The inbox step shows Captures; the Outcome steps show Outcomes; the
  /// intro and the summary show neither.
  static CeremonyItemKind? _kindForStep(int step) {
    switch (step) {
      case kStepInbox:
        return CeremonyItemKind.capture;
      case kStepBypassed:
      case kStepWaitingFor:
      case kStepNext:
      case kStepSomeMaybe:
        return CeremonyItemKind.outcome;
      default:
        return null;
    }
  }

  /// Stops the sitting clock, banking the time since it last started.
  ///
  /// Publishes nothing, so it is safe to call from a widget's `dispose`. A
  /// clock that is already paused is left alone, and a device clock set back
  /// mid-sitting banks no time at all.
  void _pauseSittingClock() {
    if (!ref.mounted) return;
    _sittingClock.stop(ref.read(clockProvider)());
  }

  /// Records what this sitting cost the user: how long it spent on Captures
  /// and on Outcomes, and how many of each it handled.
  ///
  /// Only a sitting that reached the summary is recorded — an abandoned one
  /// leaves the costs unchanged. The record is stored under this sitting's
  /// own id, so writing it twice writes the same key.
  ///
  /// A failed write never stops the summary: the sitting's own record is
  /// worth less than the user's view of it.
  Future<void> _recordSittingPace() async {
    final id = _sittingId;
    if (id == null) return;
    final pace = CeremonySittingPace(
      id: id,
      ceremony: CeremonyKind.weeklyReview,
      completedAt: ref.read(clockProvider)().toUtc(),
      captureCount: _capturesHandled,
      captureForegroundMs:
          _sittingClock.foregroundFor(CeremonyItemKind.capture).inMilliseconds,
      outcomeCount: _outcomesHandled,
      outcomeForegroundMs:
          _sittingClock.foregroundFor(CeremonyItemKind.outcome).inMilliseconds,
    );
    try {
      await recordCeremonySitting(ref, pace);
    } catch (e) {
      debugPrint('Could not record the sitting\'s pace: $e');
    }
  }

  /// How many Captures this sitting handled: the ones the inbox walk
  /// reached, each counted once. Captures the Skip set aside were not
  /// handled.
  int get _capturesHandled => _capturesWalked;

  /// How many Outcomes this sitting handled: the Bypassed ones it decided,
  /// plus every Outcome in the steps it walked.
  int get _outcomesHandled =>
      state.bypassedDecidedIds.length +
      state.waitingForNav.length +
      state.nextNav.length +
      state.somedayNav.length;

  // ---------------------------------------------------------------------------
  // Step navigation
  // ---------------------------------------------------------------------------

  Future<void> advanceStep() async {
    if (_isTransitioning) return;
    var next = (state.currentStep + 1).clamp(0, _kMaxStep);
    if (next == kStepBypassed) {
      await loadBypassedSnapshot();
      if (!_hasBypassedStep) next++;
    }
    await _transitionTo(next);
  }

  /// Whether this session shows the Bypassed step: only when it holds at
  /// least one Bypassed Outcome.
  bool get _hasBypassedStep => state.bypassedNav.items?.isNotEmpty ?? false;

  /// Crosses to the previous step, over the Bypassed step when it is hidden.
  Future<void> previousStep() async {
    if (_isTransitioning) return;
    var previous = (state.currentStep - 1).clamp(0, _kMaxStep);
    if (previous == kStepBypassed && !_hasBypassedStep) previous--;
    await _transitionTo(previous);
  }

  Future<void> goToStep(int step) async {
    if (_isTransitioning) return;
    await _transitionTo(step.clamp(0, _kMaxStep));
  }

  /// Performs the step transition while holding [_isTransitioning].
  Future<void> _transitionTo(int step) async {
    _isTransitioning = true;
    try {
      if (step == kStepSummary) {
        // The sitting is over: bank the time and publish it with the step.
        _pauseSittingClock();
        state = state.copyWith(
          currentStep: step,
          sittingDuration: _sittingClock.total,
        );
        unawaited(_recordSittingPace());
      } else {
        // The step changes what the clock counts: the time this step takes
        // belongs to the kind of item it shows.
        _sittingClock.switchKind(
          ref.read(clockProvider)(),
          _kindForStep(step),
        );
        state = state.copyWith(currentStep: step);
      }
      await _onStepEnter(step);
    } finally {
      _isTransitioning = false;
    }
  }

  /// Loads the snapshot for the step that was just entered. Empty snapshots
  /// are shown to the user as an empty-state view inside the step body; the
  /// step does not auto-skip. The user clicks Next to advance.
  Future<void> _onStepEnter(int step) async {
    switch (step) {
      case kStepInbox:
        await loadInboxSnapshot();
      case kStepBypassed:
        await loadBypassedSnapshot();
      case kStepWaitingFor:
        await loadWaitingForSnapshot();
      case kStepNext:
        await loadNextSnapshot();
      case kStepSomeMaybe:
        await loadSomedaySnapshot();
    }
  }

  // ---------------------------------------------------------------------------
  // Completion
  // ---------------------------------------------------------------------------

  /// Persists the completion timestamp via the settings notifier and discards
  /// the in-session snapshots, cursors, and routing history so the next entry
  /// starts on a clean Step 0. The provider is not [AutoDisposeNotifier];
  /// without this, re-entering the screen would resume a finished ceremony
  /// with stale snapshots. Caller is responsible for navigating away.
  Future<void> completeReview() async {
    final settings = ref.read(periodicReviewSettingsProvider.notifier);
    // The Sublists this sitting held are reviewed now: the next one is due
    // an interval from today. The set is the one the snapshot loaded, so a
    // Sublist that fell due later in the sitting is not stamped without
    // having been shown.
    //
    // The stamps go in with the review's own completion, in one write: a
    // Sublist stamped as reviewed without the review being recorded as
    // complete would stay out of the next reviews, with no completed review
    // to explain it. One instant for the whole write, so the stamps and the
    // completion cannot disagree about when the review happened.
    final now = ref.read(clockProvider)().toUtc();
    await settings.completeReview(
      at: now,
      alsoStamps: sublistReviewStamps(state.somedayHeldSublistIds, now),
    );
    await finishSession();
  }

  /// Done on a partial session: stamps the session as the last review and
  /// ends the sitting. The durable review period stays open.
  Future<void> completeSession() async {
    await ref.read(periodicReviewSettingsProvider.notifier).markSessionFinished();
    await finishSession();
  }

  /// Ends only this sitting; the durable review remains open.
  Future<void> finishSession() async {
    _captureCreatedAtCache.clear();
    _followUpDay = null;
    _sittingClock.reset();
    _sittingId = null;
    _capturesWalked = 0;
    _loadingInboxSnapshot = false;
    _loadingBypassedSnapshot = false;
    _loadingWaitingForSnapshot = false;
    _loadingNextSnapshot = false;
    _loadingSomedaySnapshot = false;
    state = const PeriodicReviewState();
    // Retained clarify drafts are in-session working memory too — a draft that
    // outlived the review would seed a card in the next one.
    ref.read(clarifyRetentionProvider).clearAll();
  }
}
