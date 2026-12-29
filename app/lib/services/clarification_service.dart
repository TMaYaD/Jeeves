/// Single write path for the clarification flow (issue #184).
///
/// Consolidates the clarify-flow DB writes previously spread across
/// [ProcessToHandlers], [InboxClarifyScreen], and
/// [FocusSessionPlanningNotifier] behind one interface, per the issue #184
/// reversibility directive: nothing outside this service may bake "Inbox is
/// just an unclarified Todo" into a load-bearing assumption.
///
/// Vocabulary is CONTEXT.md's: methods speak Capture and Outcome. The
/// interface carries two write families:
///
/// - **Outcome routing** — [clarifyToOutcome], [completeOutcome],
///   [completeCurrentAction], [stampClarified], [updateFields] (+ the
///   [exists] / [getPersonTagIds] guards). These operate on the conflated
///   `todos` row and back today's review + Inbox surfaces.
/// - **Capture clarification** (ADR-0006, the split model) —
///   [clarifyCaptureToOutcome], [discardCapture], [captureExists]. Clarifying a
///   Capture creates a *new* Outcome, links it (`capture_outcomes` provenance),
///   and stamps `captures.clarified_at`; discard is the zero-Outcome verdict.
///   This is the write path the Capture-split Inbox/clarify UI cutover will
///   use — a staged follow-up (see ARCHITECTURE.md); the methods are pinned by
///   tests ahead of their callsites.
library;

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../utils/uuid.dart';

import '../database/gtd_database.dart';
import '../models/action_draft.dart';
import '../models/follow_up_change.dart';
import '../models/outcome_priority.dart';
import '../models/place_choice.dart';
import '../models/time_choice.dart';
import '../models/time_context.dart';
import '../models/routing_kind.dart';
import '../models/shown_follow_up.dart';
import '../models/sublist_choice.dart';
import '../providers/database_provider.dart';

/// Thrown by a Capture write whose Capture is no longer in local storage. The
/// check runs inside the write's transaction, which the throw rolls back.
/// Typed so [ProcessToHandlers] can treat a vanished Capture as "did not land"
/// while every other failure still surfaces; extends [StateError] so callers
/// that catch that keep working.
class CaptureNotFoundError extends StateError {
  CaptureNotFoundError(String captureId) : super('Capture $captureId not found');
}

/// Thrown by a write whose Outcome is no longer in local storage. The check
/// runs inside the write's transaction, which the throw rolls back.
///
/// Typed so a screen can tell a **vanished item** from a transient write
/// failure: a vanished item is terminal and offers no retry, because every
/// retry would fail the same way.
class OutcomeNotFoundError extends StateError {
  OutcomeNotFoundError(String outcomeId) : super('Outcome $outcomeId not found');
}

/// Thrown when the Outcome's notes changed on another Device while a draft
/// was open, so the draft would overwrite that change.
///
/// The write is rolled back and the draft stays open, so the user can decide
/// what to do with their text.
class OutcomeNotesConflictError extends StateError {
  OutcomeNotesConflictError(String outcomeId)
      : super('Outcome $outcomeId changed while the draft was open');
}

/// Interface for every write the clarification UI flows perform, plus the
/// reads those flows need to guard their writes (row-existence pre-checks,
/// person-tag pre-seeding for the Waiting For picker).
abstract class ClarificationService {
  /// Whether the Capture [captureId] still exists right now. Capture clarify
  /// surfaces load a snapshot of Inbox Captures and can lose a row between
  /// render and tap — a pull or another device may hard-delete it. This is a
  /// snapshot read for navigation decisions, **not** a write guard: the row can
  /// vanish after it returns. Capture writes check inside their own
  /// transaction and throw [CaptureNotFoundError].
  Future<bool> captureExists(String captureId);

  /// Clarifies the Capture [captureId] into a **new** Outcome (ADR-0006:
  /// promotion is Outcome creation, not an in-place flip). In one transaction:
  ///
  /// 1. Creates a clarified `todos` Outcome from the clarify-card draft
  ///    (title / notes / due), routed to [to], carrying [action]'s effort
  ///    values on its columns so the birth Action seeds from them (D3).
  /// 2. Puts [action]'s Place on the Action the routing mints, when [to] is
  ///    Next or Waiting For and the draft carried one.
  /// 3. Attaches the non-person [tagIds] the card carried into the draft (its
  ///    seeded tag hints plus any context/project edits) and, when [to] is
  ///    Waiting For, the [personTagIds] delegate set.
  /// 4. Links the Capture to the new Outcome (`capture_outcomes` provenance).
  /// 5. Stamps `captures.clarified_at` (1-1 mode: the first link completes the
  ///    clarify act).
  ///
  /// **Overwrite semantics.** A Capture re-routed after Ceremony Back → re-tap
  /// still carries the session Outcome carved by the earlier tap; that Outcome
  /// (and its link) is dropped and a fresh one created, so re-tapping a
  /// different destination never accumulates a second Outcome. Because
  /// Capture↔Outcome is many-to-many, the drop retracts only *this* Capture's
  /// claim: an Outcome another Capture still links to (a merge) is unlinked but
  /// never deleted.
  ///
  /// **[to] must not be [RoutingKind.trash].** Routing a Capture to Trash is a
  /// zero-Outcome discard (ADR-0006): it stamps `clarified_at` and creates
  /// nothing, which is [discardCapture]'s job. Minting an Outcome only to mark
  /// it trashed would put a phantom row on the Trash List (a surface about
  /// Outcomes the user once cared about) and record a provenance link to work
  /// that was never done. Passing `trash` throws [ArgumentError].
  ///
  /// [action] describes the Action the card collected, or is null when it
  /// collected none. Its effort values are written to the Outcome's columns
  /// regardless of destination (draft storage, D3); its phrase reaches an
  /// Action row only on the Next / Waiting For arms, where
  /// [TodoDao.applyRouting] mints one that seeds from those columns. Its
  /// Place rides the same two arms: a named Place or a one-time pin lands on
  /// the minted Action, and every other destination drops it.
  ///
  /// [userId] denormalises onto the Outcome, the provenance link, and any tag
  /// rows. [outcomeId] / [now] are injectable for deterministic testing.
  /// Returns the new Outcome id.
  ///
  /// [sublist] files the new Outcome under a Sublist (issue #1305): the link
  /// is created on the Outcome this call mints, in the same transaction as
  /// the routing. A null [sublist] leaves the new Outcome in the default
  /// Someday/Maybe list — which is what [SublistChoice.defaultList] says
  /// too, and a minted Outcome holds no Sublist to clear.
  Future<String> clarifyCaptureToOutcome(
    String captureId, {
    required RoutingKind to,
    required String userId,
    required String title,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  });

  /// Creates an Outcome out of a title the user typed, through a Capture
  /// (issue #1350).
  ///
  /// The user typed a title that names no Outcome; this turns it into one. The
  /// Capture is the record of what was written — a manual Capture carrying the
  /// title — and clarifying it produces the Outcome, so the new Outcome carries
  /// the same provenance as any other clarified Capture.
  ///
  /// The Outcome lands on Next with the title as its current Action: it is
  /// work the user just did, and the Action it rides is the thing they did.
  ///
  /// The ids are the caller's: the Capture and the Outcome are minted before
  /// the work is stated, so a second attempt after a failure writes the same
  /// rows rather than a second pair. **Idempotent** — an Outcome already
  /// carrying [outcomeId] means an earlier attempt created it, and nothing is
  /// written again.
  Future<void> captureIntoNewOutcome({
    required String captureId,
    required String outcomeId,
    required String title,
    required String userId,
    DateTime? now,
  });

  /// Discards the Capture [captureId]: a zero-Outcome clarification (ADR-0006).
  /// Stamps `captures.clarified_at` and creates nothing. Any session Outcome a
  /// prior route of this Capture carved (Ceremony Back → Discard) is dropped
  /// with its link. The Capture persists as provenance of the discard; it does
  /// **not** surface on the Trash List, which remains about Outcomes.
  Future<void> discardCapture(String captureId, {DateTime? now});

  /// Carves a **new** Outcome out of the Capture [captureId] without
  /// completing the clarify act — the split half of the n-m clarify surface.
  ///
  /// Creates the Outcome, applies the routing [to] the New Outcome form chose,
  /// attaches [tagIds] and [personTagIds], and links it to the Capture as
  /// provenance. Deliberately does **not** stamp `captures.clarified_at` and
  /// does **not** drop Outcomes an earlier carve produced: in n-m mode a
  /// Capture stays in the Inbox while several Outcomes accumulate against it,
  /// and only the user's explicit verdict ([completeCaptureClarification] /
  /// [discardCapture]) ends that (CONTEXT.md § GTD Core). This is exactly what
  /// separates it from [clarifyCaptureToOutcome], which is the 1-1 mode's
  /// create-link-stamp path and overwrites.
  ///
  /// [notes] and [dueDate] are Outcome attributes with no column on a Capture
  /// (ADR-0006), and [action] carries the Action grain. The n-m New Outcome
  /// form collects them exactly as the 1-1 card does, so they are written here
  /// or they are lost.
  ///
  /// Returns the new Outcome id.
  ///
  /// [sublist] files the carved Outcome under a Sublist (issue #1305), in the
  /// same transaction as the routing — the same rule as
  /// [clarifyCaptureToOutcome].
  Future<String> carveOutcome(
    String captureId, {
    required String userId,
    required String title,
    RoutingKind? to,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  });

  /// Links the Capture [captureId] to the **existing** Outcome [outcomeId] —
  /// the merge half of the n-m clarify surface.
  ///
  /// Merge links, it never consumes: the Capture survives as provenance and
  /// the Outcome is untouched apart from gaining a link (CONTEXT.md § GTD
  /// Core). Idempotent, and — like [carveOutcome] — does not stamp
  /// `clarified_at`.
  Future<void> mergeIntoOutcome(
    String captureId,
    String outcomeId, {
    required String userId,
    DateTime? now,
  });

  /// Writes the Capture [captureId] into the **notes of the existing Outcome**
  /// [outcomeId] and links the two — the "Add to an existing Outcome" path
  /// (#1191). In one transaction:
  ///
  /// 1. When [completesClarification] (1-1 mode), drops every other Outcome
  ///    this Capture claims — keeping 1-1's "at most one Outcome" after a
  ///    Ceremony Back, and never the Outcome just picked.
  /// 2. Writes [outcomeNotes] — the whole text the user saved, trimmed — onto
  ///    the Outcome, stamping `last_clarified_at` as any notes edit does. It is
  ///    written even when the text is unchanged: saving *is* the clarifying
  ///    act.
  /// 3. Links the Capture to the Outcome (`capture_outcomes` provenance).
  /// 4. When [completesClarification], stamps `captures.clarified_at` so the
  ///    Capture leaves the Inbox.
  ///
  /// In n-m mode ([completesClarification] false) nothing is dropped and the
  /// Capture stays in the Inbox until the user's explicit verdict, exactly as
  /// [carveOutcome] and [mergeIntoOutcome] leave it (CONTEXT.md § GTD Core).
  ///
  /// Creates no Outcome, and never writes the Capture's own text (ADR-0023).
  /// [now] is injectable for deterministic testing.
  ///
  /// [expectedOutcomeNotes] is the Outcome's notes as the caller read them,
  /// and [checkOutcomeNotes] says whether to hold the write against them.
  /// When the check is on and the stored notes differ, the write throws
  /// [OutcomeNotesConflictError] and nothing is written: another Device
  /// changed the notes while the draft was open, and the draft must not
  /// overwrite that change without the user's say-so. The check compares the
  /// **stored** notes with the ones that were read, so the user may still
  /// edit or clear the whole draft.
  Future<void> addCaptureAsNote(
    String captureId,
    String outcomeId, {
    required String outcomeNotes,
    required bool completesClarification,
    required String userId,
    DateTime? now,
    String? expectedOutcomeNotes,
    bool checkOutcomeNotes = false,
  });

  /// Retracts this Capture's claim on [outcomeId].
  ///
  /// The link always goes. Whether the Outcome goes with it depends on where
  /// it came from, which only the clarify surface knows: [deleteCarved] is
  /// true for an Outcome carved during this clarify session (undoing the carve
  /// should leave nothing behind) and false for one that pre-existed it
  /// (merging was a link, so unmerging is a detach — the Outcome is the user's
  /// existing work and must survive).
  ///
  /// Even with [deleteCarved] the delete is gated on no *other* Capture
  /// claiming the Outcome, for the reason [_dropOwnOutcomes] documents.
  ///
  /// This method deletes on the caller's word alone; [_dropOwnOutcomes] asks
  /// the storage instead (see [CaptureDao.outcomeIdsCreatedFrom]).
  Future<void> unlinkOutcome(
    String captureId,
    String outcomeId, {
    required bool deleteCarved,
  });

  /// Completes the clarify act for [captureId], keeping every Outcome it has
  /// carved or merged into — the n-m surface's "Done with this Capture"
  /// verdict.
  ///
  /// Stamps `captures.clarified_at` and nothing else, so the Capture leaves
  /// the Inbox and persists as provenance for its Outcomes. The zero-Outcome
  /// counterpart is [discardCapture], which additionally drops anything the
  /// Capture still claims.
  Future<void> completeCaptureClarification(String captureId, {DateTime? now});

  /// Whether the clarify subject still exists right now. A snapshot read for
  /// navigation decisions (do not open a card for a vanished row) — **not** a
  /// write guard: the row can vanish after this returns. Writes report whether
  /// they landed instead ([clarifyToOutcome], [stampClarified],
  /// [CaptureNotFoundError]).
  Future<bool> exists(String id);

  /// IDs of the person-typed tags currently attached to [id]. Used to
  /// pre-seed the Waiting For person picker inside the clarify flow.
  Future<Set<String>> getPersonTagIds(String id);

  /// The Outcome's `planned` queue (ADR-0004 story 5), in queue order. Loaded
  /// by the clarify surfaces at dialog-open time so they can offer the queue
  /// for one-tap promotion instead of only a blank field (issue #723). An
  /// Actionless queue-less Outcome returns an empty list — the pre-#723 path.
  Future<List<Action>> getPlannedActions(String id);

  /// The Outcome's current Action, or null when it is Actionless. Re-read
  /// *after* a promote by [_nextWithDialog] to gate the routing commit: a
  /// planned row that vanished between the dialog snapshot and the tap promotes
  /// nothing, and routing a still-Actionless Outcome to Next would strand it on
  /// a review card with no freshness gate.
  Future<Action?> getCurrentAction(String id);

  /// Commits a routing verdict: the clarify subject leaves the flow in the
  /// state [to] expresses (see [TodoDao.applyRouting] for the exact
  /// clarified / intent / done_at column matrix). Stamps
  /// `last_clarified_at`.
  ///
  /// Serves both kinds of clarify surface — clarifying a Capture into an
  /// Outcome (inbox surfaces) and re-clarifying an existing Outcome
  /// (review surfaces). Under the conflated `todos` model both are the
  /// same write; the Phase 2/3 schema split gives Capture surfaces their
  /// own create-link-stamp path and leaves this routing write to Outcome
  /// surfaces.
  ///
  /// [personTagIds], when provided, replaces the person-tag set (requires
  /// [userId]); person tags are otherwise never touched — Intent is
  /// orthogonal to delegation.
  ///
  /// [actionTextIfActionless] is the **title-as-action fallback** (CONTEXT.md
  /// § Action): for Next / Waiting For, the text becomes the current Action
  /// only while the Outcome is Actionless, in the same transaction as the
  /// route, so a failed Action write leaves the route unapplied (#709).
  /// Mutually exclusive with [actionText]; must be non-blank.
  ///
  /// [followUp], Waiting For only: sets or removes the follow-up date (the
  /// `from` of the current Action's TimeContext) in the same transaction; see
  /// [TodoDao.applyRouting]. Null leaves it untouched.
  ///
  /// [promotePlannedActionId] promotes that `planned` Action to `current` (the
  /// Next Action dialog's queue tap, ADR-0004 story 5) in the same transaction
  /// as the route, so a failed route leaves the queue untouched (#788). With
  /// [replacingCurrentActionId] — the current Action the user confirmed
  /// replacing — the incumbent is superseded first; the write throws if sync
  /// changed the current meanwhile. Next only; see [TodoDao.applyRouting].
  ///
  /// [stopAtLimitActionId] closes the current Action as **stopped at its
  /// Timeboxed limit** in the same transaction as the route (issue #49). The
  /// route then lands on an Actionless Outcome, exactly as it does after the
  /// Done sheet's `completeCurrentAction`. A route that fails to land leaves
  /// the Action current, so the user can choose again.
  ///
  /// [time] puts a time on the Action the route lands on (#1234) — a named
  /// time window or a one-time Time context — in the same transaction as the
  /// route. It needs an Action to ride on: a non-blank [actionText] or a
  /// [promotePlannedActionId]. See [TodoDao.applyRouting].
  ///
  /// Returns whether the routing landed. The Outcome's presence is checked
  /// inside the write's own transaction; a vanished Outcome writes nothing and
  /// returns `false`.
  ///
  /// [sublist] files the Outcome under a Sublist (issue #1305): the link is
  /// written in the routing's own capturing scope, so the Outcome is never
  /// routed without the Sublist it was filed under. A null [sublist] is not a
  /// choice — it leaves the Outcome's membership alone, so an Outcome in the
  /// Books Sublist stays in the Books Sublist. [SublistChoice.defaultList] is
  /// the choice: it clears the link and leaves the Outcome in the default
  /// Someday/Maybe list.
  ///
  /// [refuseIfDone] throws [OutcomeAlreadyDoneException], writing nothing,
  /// where the route would reopen a done Outcome. See [TodoDao.applyRouting].
  Future<bool> clarifyToOutcome(
    String id, {
    required RoutingKind to,
    String? actionText,
    String? actionTextIfActionless,
    String? promotePlannedActionId,
    String? replacingCurrentActionId,
    String? stopAtLimitActionId,
    ActionTimeDraft? time,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    ShownFollowUp? shownFollowUp,
    SublistChoice? sublist,
    String? userId,
    bool refuseIfDone = false,
  });

  /// Marks the Outcome achieved — stamps Completion (`done_at`) and
  /// `last_clarified_at`. Returns the number of affected rows.
  Future<int> completeOutcome(String id);

  /// Records the Outcome's **current Action** as done, leaving the Outcome
  /// itself active and Actionless (ADR-0004: nothing is auto-promoted).
  ///
  /// Vocabulary tension worth naming: this is an *engagement* write, so unlike
  /// every other method on this seam it does **not** stamp
  /// `last_clarified_at` (CONTEXT.md § Clarification). It lives here anyway
  /// because it is the trigger of the re-clarification it feeds — the Focus
  /// "Done" flow completes the Action and then takes a verdict through
  /// [completeOutcome] / [clarifyToOutcome] / [stampClarified] on this same
  /// interface.
  ///
  /// [loggedMinutes] is time the user stated by hand (issue #1347): it is
  /// written as one closed stint on the Action this call completes, in the
  /// same transaction, so the two cannot disagree. Nothing is written when it
  /// is absent or not positive.
  ///
  /// A positive [loggedMinutes] that cannot be written throws
  /// [ManualTimeLogRefused]: the Outcome may be gone from the store, or it
  /// may already carry a stint for this session. The caller keeps the minutes
  /// the user typed and says why they were not written.
  Future<void> completeCurrentAction(String id, {int? loggedMinutes});

  /// The "Keep" / "still relevant" verdict on an Outcome still on the list
  /// under review: stamps `last_clarified_at` only, leaving every other column
  /// untouched. Returns whether the stamp landed (`false` when the Outcome is
  /// no longer in local storage). After a choice that took the Outcome off
  /// that list, the verdict is [restoreToReviewedList] instead.
  Future<bool> stampClarified(String id);

  /// Returns an Outcome to the list a review card is reviewing ([to], Next or
  /// Someday/Maybe) after an earlier choice took it off: out of Trash, not
  /// done, with the Action that Done closed current again. Returns `false`
  /// when the Outcome is no longer in local storage.
  Future<bool> restoreToReviewedList(String id, {required RoutingKind to});

  /// Persists attribute edits made on a clarify card (title / notes /
  /// energy / time estimate / due date). Passing `null` for a typed
  /// parameter means "no change"; use the matching `clear*` flag to null
  /// a column. Any non-no-op call stamps `last_clarified_at` (each edit
  /// is a clarifying micro-act per CONTEXT.md).
  Future<void> updateFields(
    String id, {
    String? title,
    String? notes,
    String? energyLevel,
    int? timeEstimate,
    DateTime? dueDate,
    bool clearNotes = false,
    bool clearEnergyLevel = false,
    bool clearTimeEstimate = false,
    bool clearDueDate = false,
  });
}

/// Concrete [ClarificationService] over the conflated `todos` schema:
/// every method delegates 1:1 to the existing [CaptureDao] / [TodoDao]
/// writes, so behavior is byte-identical to the pre-service callsites.
class DaoClarificationService implements ClarificationService {
  DaoClarificationService(this._db);

  final GtdDatabase _db;

  @override
  Future<bool> captureExists(String captureId) async =>
      await _db.captureDao.getCapture(captureId) != null;

  @override
  Future<String> clarifyCaptureToOutcome(
    String captureId, {
    required RoutingKind to,
    required String userId,
    required String title,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  }) async {
    // Trash is not a destination an Outcome can be created into: it is the
    // zero-Outcome verdict (ADR-0006), handled by [discardCapture]. Reject
    // before anything is allocated so a miswired callsite fails loudly instead
    // of leaving a phantom trashed Outcome behind a real provenance link.
    if (to == RoutingKind.trash) {
      throw ArgumentError.value(
        to,
        'to',
        'Discarding a Capture creates no Outcome — call discardCapture instead',
      );
    }
    final id = outcomeId ?? uuid.v4();
    final ts = (now ?? DateTime.now()).toUtc();
    var actionChanged = false;
    var placesChanged = false;
    await _db.capturing(() async {
      // Require the Capture at commit time, inside the transaction: the
      // [captureExists] pre-check callers run can go stale (sync/another device
      // hard-deletes the row between snapshot and tap). Guarding here — not just
      // at the callsite — stops a vanished Capture from minting an orphan
      // Outcome and a dangling `capture_outcomes` link (a fatal FK violation on
      // Postgres). The throw rolls the whole transaction back.
      if (await _db.captureDao.getCapture(captureId) == null) {
        throw CaptureNotFoundError(captureId);
      }
      // Overwrite: drop any Outcome a prior route of this Capture carved
      // (Ceremony Back → re-tap).
      await _dropOwnOutcomes(captureId);

      // Order is load-bearing: the effort values land on the Outcome columns
      // first, so the Action `applyRouting` may mint seeds itself from them
      // (D3). Reversed, the birth Action would seed from empty columns.
      await _db.todoDao.insertOutcome(
        id: id,
        title: title,
        userId: userId,
        notes: notes,
        energyLevel: action?.energyLevel,
        timeEstimate: action?.timeEstimateMinutes,
        dueDate: dueDate,
        priority: priority,
        now: ts,
      );
      for (final tagId in tagIds) {
        await _db.tagDao.assignTag(id, tagId, userId);
      }
      await _db.todoDao.applyRouting(
        id,
        to: to,
        actionText: action?.text,
        personTagIds: personTagIds,
        followUp: followUp,
        userId: personTagIds != null ? userId : null,
        now: now,
      );
      // The Sublist the user picked is linked on the Outcome this call
      // minted, in this same transaction: the Outcome is never routed without
      // the Sublist it was filed under. The default list clears the link the
      // Outcome held, which for a fresh Outcome is nothing.
      if (sublist != null) {
        await _db.tagDao.setSublistOfOutcome(id, userId, sublist.sublistTagId);
      }
      // The Place the card carried lands on the Action the routing minted, in
      // this same transaction. Only the Next and Waiting For arms mint an
      // Action, so everywhere else the Place is dropped with the routing.
      final place = action?.place;
      if (place != null &&
          (to == RoutingKind.nextAction || to == RoutingKind.waitingFor)) {
        final current = await _db.actionDao.getCurrentAction(id);
        if (current != null) {
          var changed = false;
          var placesMoved = false;
          switch (place) {
            case NamedPlaceDraft(:final placeId):
              // A named Place that has since been deleted is refused by the
              // write, and the Outcome lands without one.
              final named = await _db.actionDao.applySetNamedPlace(
                current.id,
                placeId,
                ts: ts,
              );
              changed = named.changed;
              placesMoved = named.placesChanged;
            case PinDraft(:final area, :final name):
              final pin = await _db.actionDao.applySetPin(
                current.id,
                area,
                name: name,
                ts: ts,
              );
              changed = pin.changed;
              placesMoved = pin.placesChanged;
          }
          actionChanged = actionChanged || changed;
          placesChanged = placesMoved;
        }
      }
      // The time lands the same way. The Waiting For follow-up date is stored
      // as the Action's one-time time, so it wins its field: a one-time draft
      // keeps its days and hours and takes the date as its From, and a named
      // window (which would clear the date) is not written.
      final time = action?.time;
      if (time != null &&
          (to == RoutingKind.nextAction || to == RoutingKind.waitingFor)) {
        final current = await _db.actionDao.getCurrentAction(id);
        if (current != null) {
          final followUpDate = followUp?.date;
          var changed = false;
          switch (time) {
            case OneTimeDraft(:final value):
              final merged = followUpDate == null
                  ? value
                  : TimeContext.create(
                      fromDate: followUpDate,
                      days: value.days,
                      startMinute: value.startMinute,
                      endMinute: value.endMinute,
                    );
              changed = await _db.actionDao
                  .applySetTimeContext(current.id, merged, ts: ts);
            case TimeWindowDraft(:final windowId):
              // A window that has since been deleted is refused by the write,
              // and the Outcome lands without a time.
              if (followUpDate == null) {
                changed = await _db.actionDao
                    .applySetTimeWindow(current.id, windowId, ts: ts);
              }
          }
          actionChanged = actionChanged || changed;
        }
      }
      // One instant for the Outcome and its link: that equality is what marks
      // the Outcome as this Capture's own carve, so a later retraction may
      // delete it (see [CaptureDao.outcomeIdsCreatedFrom]).
      await _db.captureDao.linkOutcome(captureId, id, userId, at: ts);
      await _db.captureDao.stampClarified(captureId, at: now);
    });
    // The Place and time writes touched the Action row (and, for a pin, a `places` row),
    // so the watchers that read across those tables refresh after the commit.
    if (actionChanged) {
      _db.notifyActionsViewWrite();
      _db.notifyTodosViewWrite();
    }
    if (placesChanged) _db.notifyPlacesViewWrite();
    return id;
  }

  @override
  Future<void> captureIntoNewOutcome({
    required String captureId,
    required String outcomeId,
    required String title,
    required String userId,
    DateTime? now,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc();
    await _db.capturing(() async {
      // The Outcome is already there: an earlier attempt created it, and
      // creating it again would be a second Outcome for one piece of work.
      if (await _db.todoDao.getTodo(outcomeId) != null) return;
      // The Capture is the record of what the user wrote. It is written only
      // when it is not there yet, so a retry after a failure reuses the row
      // the first attempt wrote.
      if (await _db.captureDao.getCapture(captureId) == null) {
        await _db.captureDao.insertCapture(CapturesCompanion(
          id: Value(captureId),
          title: Value(title),
          captureSource: const Value('manual'),
          userId: Value(userId),
          createdAt: Value(ts),
          updatedAt: Value(ts),
        ));
      }
      // The clarification itself: the Capture becomes the Outcome, on Next,
      // with the title as its current Action.
      await clarifyCaptureToOutcome(
        captureId,
        to: RoutingKind.nextAction,
        userId: userId,
        title: title,
        action: ActionDraft(text: title),
        outcomeId: outcomeId,
        now: ts,
      );
    });
  }

  @override
  Future<void> discardCapture(String captureId, {DateTime? now}) async {
    await _db.capturing(() async {
      // Require the Capture at commit time (see clarifyCaptureToOutcome): a
      // discard must not silently "succeed" against a row that already vanished.
      if (await _db.captureDao.getCapture(captureId) == null) {
        throw CaptureNotFoundError(captureId);
      }
      await _dropOwnOutcomes(captureId);
      await _db.captureDao.stampClarified(captureId, at: now);
    });
  }

  /// Unlinks every Outcome [captureId] currently claims except
  /// [keepOutcomeId], and deletes the ones **this Capture created** and no
  /// other Capture claims.
  ///
  /// Capture↔Outcome is many-to-many: a merge (issue #184 Phase 3) links
  /// several Captures to one shared Outcome. Re-routing or discarding one of
  /// those Captures must retract only *its own* claim — hard-deleting a shared
  /// Outcome would destroy another Capture's clarified work (and cascade its
  /// provenance links away). So the delete is gated on the post-unlink link
  /// count: an Outcome nobody else claims and that this Capture carved is safe
  /// to drop; a still-claimed one survives, merely unlinked.
  ///
  /// **An Outcome that existed before the link is only unlinked** (#1191). The
  /// orphan gate alone cannot tell a carve from an existing Outcome the
  /// Capture was added to, and with "Add to an existing Outcome" the second
  /// kind is one Back-and-reroute away from being deleted. Provenance answers
  /// it: a carve writes the Outcome and its link at one instant, so only an
  /// Outcome whose `created_at` is the link's own moment is this Capture's to
  /// delete ([CaptureDao.outcomeIdsCreatedFrom]). A link an older build wrote
  /// counts as "not created", which keeps the Outcome — the safe direction.
  ///
  /// Callers must already be inside the write transaction.
  Future<void> _dropOwnOutcomes(String captureId, {String? keepOutcomeId}) async {
    final created = (await _db.captureDao.outcomeIdsCreatedFrom(captureId))
        .toSet();
    for (final oid in await _db.captureDao.outcomeIdsForCapture(captureId)) {
      if (oid == keepOutcomeId) continue;
      await _retractClaim(
        captureId,
        oid,
        deleteIfOrphaned: created.contains(oid),
      );
    }
  }

  /// Drops [captureId]'s claim on [outcomeId], and the Outcome with it when
  /// [deleteIfOrphaned] and no other Capture is left claiming it.
  ///
  /// The single implementation of the unlink → check-orphan → delete sequence
  /// that both [_dropOwnOutcomes] and [unlinkOutcome] need. Keeping it in one
  /// place is what stops the orphan gate — the thing preventing one Capture's
  /// retraction from destroying another's merged work — from being weakened on
  /// one path and not the other.
  ///
  /// Callers must already be inside the write transaction.
  Future<void> _retractClaim(
    String captureId,
    String outcomeId, {
    required bool deleteIfOrphaned,
  }) async {
    await _db.captureDao.unlinkOutcome(captureId, outcomeId);
    if (!deleteIfOrphaned) return;
    final stillClaimed = await _db.captureDao.captureIdsForOutcome(outcomeId);
    if (stillClaimed.isEmpty) {
      await _db.todoDao.deleteOutcome(outcomeId);
    }
  }

  @override
  Future<String> carveOutcome(
    String captureId, {
    required String userId,
    required String title,
    RoutingKind? to,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  }) async {
    final id = outcomeId ?? uuid.v4();
    final ts = (now ?? DateTime.now()).toUtc();
    return _db.capturing(() async {
      // Same commit-time guard as clarifyCaptureToOutcome: a Capture that
      // vanished between render and tap must not mint an orphan Outcome behind
      // a dangling link.
      if (await _db.captureDao.getCapture(captureId) == null) {
        throw CaptureNotFoundError(captureId);
      }
      // Same load-bearing order as clarifyCaptureToOutcome: columns first so
      // the birth Action can seed from them (D3).
      await _db.todoDao.insertOutcome(
        id: id,
        title: title,
        userId: userId,
        notes: notes,
        energyLevel: action?.energyLevel,
        timeEstimate: action?.timeEstimateMinutes,
        dueDate: dueDate,
        priority: priority,
        now: ts,
      );
      for (final tagId in tagIds) {
        await _db.tagDao.assignTag(id, tagId, userId);
      }
      if (to != null) {
        await _db.todoDao.applyRouting(
          id,
          to: to,
          actionText: action?.text,
          personTagIds: personTagIds,
          followUp: followUp,
          userId: personTagIds != null ? userId : null,
          now: now,
        );
      }
      // The Sublist the user picked is linked on the carved Outcome, in this
      // same transaction — the same rule as [clarifyCaptureToOutcome].
      if (sublist != null) {
        await _db.tagDao.setSublistOfOutcome(id, userId, sublist.sublistTagId);
      }
      // One instant for the Outcome and its link — see
      // [CaptureDao.outcomeIdsCreatedFrom].
      await _db.captureDao.linkOutcome(captureId, id, userId, at: ts);
      return id;
    });
  }

  @override
  Future<void> mergeIntoOutcome(
    String captureId,
    String outcomeId, {
    required String userId,
    DateTime? now,
  }) async {
    await _db.capturing(() async {
      if (await _db.captureDao.getCapture(captureId) == null) {
        throw CaptureNotFoundError(captureId);
      }
      // The Outcome is the *other* side of a snapshot-driven pick, so it can
      // vanish the same way. Guard it too rather than writing a link whose FK
      // has no target.
      if (await _db.todoDao.getTodo(outcomeId) == null) {
        throw OutcomeNotFoundError(outcomeId);
      }
      await _db.captureDao.linkOutcome(captureId, outcomeId, userId, at: now);
    });
  }

  @override
  Future<void> addCaptureAsNote(
    String captureId,
    String outcomeId, {
    required String outcomeNotes,
    required bool completesClarification,
    required String userId,
    DateTime? now,
    String? expectedOutcomeNotes,
    bool checkOutcomeNotes = false,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc();
    await _db.capturing(() async {
      // Both sides are snapshot-driven picks, so either can vanish between
      // render and tap — guard them inside the transaction, as
      // [mergeIntoOutcome] does, rather than writing against a row that is
      // gone.
      if (await _db.captureDao.getCapture(captureId) == null) {
        throw CaptureNotFoundError(captureId);
      }
      final outcome = await _db.todoDao.getTodo(outcomeId);
      if (outcome == null) {
        throw OutcomeNotFoundError(outcomeId);
      }
      // Another Device may have changed these notes while the draft was open.
      // The write below would replace that change without a word, so it is
      // held back and the caller is told the draft conflicts.
      if (checkOutcomeNotes && outcome.notes != expectedOutcomeNotes) {
        throw OutcomeNotesConflictError(outcomeId);
      }
      if (completesClarification) {
        await _dropOwnOutcomes(captureId, keepOutcomeId: outcomeId);
      }
      final notes = outcomeNotes.trim();
      // Always written, even when the text is unchanged: saving is the
      // clarifying act, and the stamp it carries is part of the feature.
      await _db.todoDao.updateFields(
        outcomeId,
        notes: notes.isEmpty ? null : notes,
        clearNotes: notes.isEmpty,
        now: ts,
      );
      await _db.captureDao.linkOutcome(captureId, outcomeId, userId, at: ts);
      if (completesClarification) {
        await _db.captureDao.stampClarified(captureId, at: ts);
      }
    });
  }

  @override
  Future<void> unlinkOutcome(
    String captureId,
    String outcomeId, {
    required bool deleteCarved,
  }) async {
    await _db.capturing(
      () => _retractClaim(captureId, outcomeId, deleteIfOrphaned: deleteCarved),
    );
  }

  @override
  Future<void> completeCaptureClarification(
    String captureId, {
    DateTime? now,
  }) async {
    await _db.capturing(() async {
      if (await _db.captureDao.getCapture(captureId) == null) {
        throw CaptureNotFoundError(captureId);
      }
      await _db.captureDao.stampClarified(captureId, at: now);
    });
  }

  @override
  Future<bool> exists(String id) async => await _db.todoDao.getTodo(id) != null;

  @override
  Future<Set<String>> getPersonTagIds(String id) =>
      _db.todoDao.getPersonTagIdsForTodo(id);

  @override
  Future<List<Action>> getPlannedActions(String id) =>
      _db.actionDao.getPlannedActions(id);

  @override
  Future<Action?> getCurrentAction(String id) =>
      _db.actionDao.getCurrentAction(id);

  @override
  Future<bool> clarifyToOutcome(
    String id, {
    required RoutingKind to,
    String? actionText,
    String? actionTextIfActionless,
    String? promotePlannedActionId,
    String? replacingCurrentActionId,
    String? stopAtLimitActionId,
    ActionTimeDraft? time,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    ShownFollowUp? shownFollowUp,
    SublistChoice? sublist,
    String? userId,
    bool refuseIfDone = false,
  }) =>
      _db.todoDao.applyRouting(
        id,
        to: to,
        actionText: actionText,
        actionTextIfActionless: actionTextIfActionless,
        promotePlannedActionId: promotePlannedActionId,
        replacingCurrentActionId: replacingCurrentActionId,
        stopAtLimitActionId: stopAtLimitActionId,
        time: time,
        personTagIds: personTagIds,
        followUp: followUp,
        shownFollowUp: shownFollowUp,
        sublist: sublist,
        userId: userId,
        refuseIfDone: refuseIfDone,
      );

  @override
  Future<int> completeOutcome(String id) => _db.todoDao.markDone(id);

  @override
  Future<void> completeCurrentAction(String id, {int? loggedMinutes}) =>
      _db.actionDao.completeCurrentAction(id, loggedMinutes: loggedMinutes);

  @override
  Future<bool> stampClarified(String id) =>
      _db.todoDao.stampLastClarifiedAt(id);

  @override
  Future<bool> restoreToReviewedList(String id, {required RoutingKind to}) =>
      _db.todoDao.applyRouting(id, to: to, reopenActionClosedByDone: true);

  @override
  Future<void> updateFields(
    String id, {
    String? title,
    String? notes,
    String? energyLevel,
    int? timeEstimate,
    DateTime? dueDate,
    bool clearNotes = false,
    bool clearEnergyLevel = false,
    bool clearTimeEstimate = false,
    bool clearDueDate = false,
  }) =>
      _db.todoDao.updateFields(
        id,
        title: title,
        notes: notes,
        energyLevel: energyLevel,
        timeEstimate: timeEstimate,
        dueDate: dueDate,
        clearNotes: clearNotes,
        clearEnergyLevel: clearEnergyLevel,
        clearTimeEstimate: clearTimeEstimate,
        clearDueDate: clearDueDate,
      );
}

final clarificationServiceProvider = Provider<ClarificationService>(
  (ref) => DaoClarificationService(ref.watch(databaseProvider)),
);
