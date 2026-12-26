/// Generic clarification card. Renders an editable view of a Capture or an
/// Outcome plus the canonical [ProcessToHandlers] action bar.
///
/// Two shapes, matching the ADR-0006 split:
///
/// - [ClarifyCard.forCapture] — an Inbox Capture on its first pass through the
///   flow. **Nothing the user types is written to the Capture** (ADR-0023): a
///   Capture is the raw record of what was captured, and clarification
///   produces structure from it rather than editing it. Title and notes seed
///   from the row and feed the draft that
///   [ClarificationService.clarifyCaptureToOutcome] mints an Outcome from.
///   Energy, time estimate and due date have **no column on a Capture** (they
///   are Outcome attributes) and ride the same draft. Tag edits are the one
///   exception: they persist immediately as *tag hints* (`capture_tags`),
///   which seed that Outcome's tags — a hint is a suggestion recorded
///   alongside the fragment, not a rewrite of it.
/// - [ClarifyCard.forOutcome] — the re-clarify sub-flow on an already
///   clarified Outcome. Editing an Outcome is ordinary editing, so title and
///   notes save on focus loss (as `task_detail_screen` and
///   `active_focus_screen` do) and everything else saves straight to `todos`
///   as it changes. A save of one of those attributes that fails is reported,
///   and the card goes back to the value that is stored.
///
/// Either shape binds to its subject live — [captureProvider] /
/// [taskDetailTodoProvider] — so a row that changes, or disappears, while the
/// card is open re-renders it. Incoming changes are applied only to fields the
/// user has not locally dirtied; an edit in progress always wins. This is
/// local-storage reactivity: the card cannot tell whether a change came from
/// another screen, a background job or a replicated write, and does not try
/// (ARCHITECTURE.md § Sync Engine — the UI's contract is with the local row).
///
/// Routing is delegated to [ProcessToHandlers], which owns the write for
/// whichever subject it is given. Per-flow nav side-effects (recording routing
/// history, advancing the cursor) are wired through [onAfterRoute].
///
/// Used by the daily-planning ritual's inbox-clarify step and by the
/// Weekly Review wizard (zero-inbox step + the `reclarify` sub-flow opened
/// from the Waiting For / Next / Someday-Maybe steps).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/place_dao.dart' show NamedPlaceWithUse;
import '../database/gtd_database.dart';
import '../models/clarify_mode.dart';
import '../models/organising_outcome.dart';
import '../models/outcome_priority.dart';
import '../models/place_choice.dart';
import '../models/time_choice.dart';
import '../models/time_context.dart';
import '../models/time_window_hours.dart';
import '../models/timeboxed.dart';
import '../providers/auth_provider.dart';
import '../providers/clarify_mode_provider.dart';
import '../providers/database_provider.dart';
import '../providers/location_permission_flow.dart';
import '../providers/location_source_provider.dart';
import '../providers/places_provider.dart';
import '../providers/task_detail_provider.dart';
import '../providers/time_window_provider.dart';
import '../utils/failed_save_message.dart';
import 'async_subject.dart';
import 'autosaved_field.dart';
import 'capture/capture_source_link.dart';
import 'capture_note_draft_screen.dart';
import 'capture_outcomes_section.dart';
import 'clarify_retention.dart';
import 'clarify_shared_widgets.dart';
import 'context_tag_picker.dart';
import 'filing_report.dart';
import 'outcome_attribute_editors.dart';
import 'outcome_picker_sheet.dart';
import 'outcome_suggestion_row.dart';
import 'place_chip.dart';
import 'place_picker_sheet.dart';
import 'process_to_handlers.dart';
import 'project_picker.dart';
import 'time_context_sheet.dart';

/// Shown when the pre-verdict save of an Outcome's own text fails. The verdict
/// itself landed, so "try again" would be wrong advice — what is lost is the
/// last edit to the Outcome's title or notes, not the routing.
///
/// Has no Capture counterpart: a Capture's text is never written, so on that
/// shape there is no such failure to report (ADR-0023).
const _kTextSaveFailedMessage =
    'Routed, but your latest edit to the text was not saved.';

/// Shown when [ClarifyCard.onMakeHabit] throws; nothing was written.
const _kMakeHabitFailedMessage =
    "Couldn't make it a Habit. It's still in your Inbox.";

/// Shown when the write landed but the host's own exit did not. The notes and
/// the link are written, so "try again" would be wrong advice — what failed
/// is finishing up, not the clarification.
///
/// Also shown when [ClarifyCard.onHabitMade] throws: the Habit has landed and
/// the Capture has left the Inbox, so "still in your Inbox" would be false.
const _kFinishUpFailedMessage = 'Saved, but finishing up failed.';

/// Shown when the Outcomes the Capture already claims cannot be read, so the
/// picker never opens. Nothing was written.
const _kPickerFailedMessage =
    "Couldn't open your Outcomes. The Capture is still in your Inbox.";

/// What a clarify surface does with the subject's tags — and, inseparably, how
/// it reads them.
///
/// The two halves are fused on purpose. A surface that renders no chips has
/// nothing on screen for a live stream to keep in step, and subscribing to a
/// live drift query from a widget leaves a pending timer that hangs
/// `pumpAndSettle` (docs/TESTING.md). Splitting this into "render pickers?"
/// and "watch or read once?" would make "no pickers, live watch" writable,
/// and it is wrong in both directions.
enum ClarifyTagSection {
  /// Editable project and context pickers, whose edits persist immediately as
  /// tag hints. Requires a live subscription so the chips re-render on change.
  editablePickers,

  /// Render no tag section at all, and read the hints exactly once as draft
  /// input for the Outcome.
  draftInputOnly,
}

class ClarifyCard extends ConsumerStatefulWidget {
  /// Clarify an Inbox Capture into a new Outcome.
  const ClarifyCard.forCapture({
    super.key,
    required this.captureId,
    required this.tagSection,
    this.lastAction,
    this.onAfterRoute,
    this.onCaptureCompleted,
    this.retention,
    this.missingCta,
    this.onProcessingChanged,
    this.onMakeHabit,
    this.onHabitMade,
  }) : todoId = null;

  /// Re-clarify an Outcome that has already been through the flow once.
  const ClarifyCard.forOutcome({
    super.key,
    required this.todoId,
    this.lastAction,
    this.onAfterRoute,
  }) : captureId = null,
       onCaptureCompleted = null,
       // An Outcome's edits persist as they happen, so there is nothing to
       // retain. Fixed rather than offered, so "re-clarify with retention"
       // cannot be written.
       retention = null,
       // An Outcome's tags live in `todo_tags` and there are no *hints* to
       // consume as draft input, so `draftInputOnly` has no meaning on this
       // shape.
       tagSection = ClarifyTagSection.editablePickers,
       // The one host is [ReclarifyRoute], which owns its own chrome.
       missingCta = null,
       onProcessingChanged = null,
       onMakeHabit = null,
       onHabitMade = null;

  /// The Capture being clarified, or null when re-clarifying an Outcome.
  final String? captureId;

  /// The Outcome being re-clarified, or null when clarifying a Capture.
  final String? todoId;

  /// The action most recently applied to this item — drives the
  /// "previously selected" affordance on the matching destination button.
  final ProcessAction? lastAction;

  /// Called once after a successful route. Used for callsite-specific
  /// concerns like advancing the inbox cursor and recording routing history.
  final Future<void> Function(ProcessAction action)? onAfterRoute;

  /// Called once after the n-m verdict lands (Done-with-this-Capture or
  /// Discard). Separate from [onAfterRoute] because the n-m verdict is not a
  /// routing decision: no destination was chosen, so there is no
  /// [ProcessAction] to report and nothing for a host to record as the
  /// item's routing. Hosts that only need to advance a cursor wire both.
  final Future<void> Function()? onCaptureCompleted;

  /// Where the in-progress draft is held while the user navigates away and
  /// back within a Ceremony performance. Null means no retention: leaving
  /// discards the typing.
  ///
  /// Passed in rather than looked up so the card can stash from `dispose()`,
  /// where `ref` is already unusable (#529) — and so a host that should not
  /// retain expresses that by passing nothing. The standalone
  /// `/inbox/:id/clarify` screen and the Re-clarify route both have exactly
  /// two exits, each a deliberate leave, so neither is given one.
  final ClarifyRetention? retention;

  /// Whether the card renders editable tag pickers, and how it reads the tags
  /// either way. Required on a Capture: the two live hosts genuinely differ,
  /// so a third must decide rather than inherit.
  final ClarifyTagSection tagSection;

  /// The way out offered when the subject is gone from local storage.
  ///
  /// Hosts reached as their own route supply one — a pushed screen has no
  /// other exit once its fields are gone. The shared ceremony step supplies
  /// one too: **Continue**, which moves on to the next Capture, because the
  /// step's footer owns Skip (which would set the rest of the sitting aside)
  /// and a deleted Capture must not strand the walk.
  final Widget? missingCta;

  /// Mirrors [ProcessToHandlers]' in-flight state outward, so a host can shut
  /// the escapes it owns — its own back button, a platform-back guard —
  /// alongside the bar's own buttons.
  ///
  /// The card reports; it never guards. Every exit belongs to a host, so the
  /// decision does too. Fires false from a `finally`, which can arrive after
  /// the host has unmounted — hosts must guard their own `setState`.
  final ValueChanged<bool>? onProcessingChanged;

  /// Offers **Make it a Habit** between Someday and the closing verdict when
  /// set, and is called with the title and notes to make it from: the card's
  /// live draft in 1-1, the Capture's own in n-m.
  ///
  /// The card owns the button and its in-flight state; the host owns the
  /// write and where to go next. A throw is reported in a SnackBar and leaves
  /// the Capture in the Inbox.
  ///
  /// The host returns the new Habit's id, or `null` when the user backed out
  /// of making one. Only an id ends the clarify: on `null` the card does
  /// nothing more, keeps the Capture and its retained draft, and the button
  /// becomes usable again.
  final Future<String?> Function({required String title, String? notes})?
  onMakeHabit;

  /// Where the host goes once [ClarifyCard.onMakeHabit] has made a Habit.
  ///
  /// A separate hook from [ClarifyCard.onMakeHabit] because the card has to
  /// drop this Capture's retained draft *before* the host leaves: a wizard
  /// advances a cursor, and the rebuild that follows disposes the card, which
  /// would otherwise stash the spent draft straight back for a Capture that
  /// has already been clarified.
  ///
  /// A throw here is reported as "Saved, but finishing up failed." — the
  /// Habit has landed, so the write itself did not fail.
  final Future<void> Function(String habitId)? onHabitMade;

  @override
  ConsumerState<ClarifyCard> createState() => _ClarifyCardState();
}

class _ClarifyCardState extends ConsumerState<ClarifyCard> {
  /// The Outcome write seam, captured while the element is still mounted so
  /// [dispose] can issue the Outcome shape's pending-edit flush, and so the
  /// pickers can write after they have awaited. Null on a Capture, which
  /// flushes nothing.
  ///
  /// `dispose()` cannot reach it through `ref`: `StatefulElement.unmount()`
  /// calls `Element.unmount()` — which marks the element defunct, so
  /// `context.mounted` goes false — *before* it calls `state.dispose()`, and
  /// Riverpod's `ref` asserts on exactly that. Reading it there threw on the
  /// flush's first line and the edit was lost (#529). The pickers have the
  /// same hazard in a milder form: a Folder or a Label can be created inside
  /// one, so its callback runs after an await, and the card can be gone by
  /// then. The notifier holds no ref of its own, so it still writes safely.
  late final TaskDetailNotifier? _notifier;

  TextEditingController? _titleCtrl;
  TextEditingController? _notesCtrl;

  /// True while [ClarifyCard.onMakeHabit] runs.
  bool _makingHabit = false;

  /// True while the picker or the note draft this card opened is in front of
  /// the user. A second tap must not open a second one.
  bool _addingToExisting = false;

  /// How many routing writes the bar or the n-m Outcome section has in flight
  /// on this Capture. Kept apart from [_makingHabit] so one write finishing
  /// cannot clear the other's busy state for the host.
  ///
  /// A count, not a flag: the bar that started a write can be replaced while
  /// it is still saving — a synced preference can switch the open card between
  /// n-m and 1-1 — and each bar reports its own start and end. With a flag, the
  /// old save's `false` would clear the lock the replacement bar's save still
  /// holds, and the host would reopen Back mid-write.
  int _routingInFlight = 0;

  /// How many link saves (a merge or a retraction) the n-m Outcome section has
  /// in flight on this Capture.
  ///
  /// A count, not a flag, for the same reason as [_routingInFlight]: the
  /// section that started a write can be replaced while it is still saving —
  /// a synced preference can switch the open card between n-m and 1-1 — and
  /// each section reports its own start and end. With a flag, the old save's
  /// `false` would clear the lock the replacement section's save still holds,
  /// and the host would reopen Back mid-write.
  int _linkSavesInFlight = 0;

  bool get _routingBusy => _routingInFlight > 0;

  bool get _carveBusy => _linkSavesInFlight > 0;

  bool get _anyCaptureWriteBusy =>
      _makingHabit || _addingToExisting || _routingBusy || _carveBusy;

  void _emitBusy() => widget.onProcessingChanged?.call(_anyCaptureWriteBusy);

  void _onRoutingBusy(bool busy) {
    _routingInFlight = busy
        ? _routingInFlight + 1
        : (_routingInFlight > 0 ? _routingInFlight - 1 : 0);
    if (mounted) setState(() {});
    _emitBusy();
  }

  void _onCarveBusy(bool busy) {
    _linkSavesInFlight = busy
        ? _linkSavesInFlight + 1
        : (_linkSavesInFlight > 0 ? _linkSavesInFlight - 1 : 0);
    if (mounted) setState(() {});
    _emitBusy();
  }

  /// Focus nodes for the two text fields. On the Outcome shape their listeners
  /// are the save trigger — the same focus-loss rule `task_detail_screen` and
  /// `active_focus_screen` use, so re-clarify does not behave differently from
  /// every other place an Outcome's text is edited (ADR-0023).
  ///
  /// On the Capture shape they carry no listener at all: there is nothing to
  /// save.
  final _titleFocusNode = FocusNode();
  final _notesFocusNode = FocusNode();

  /// The energy level the card shows. On a Capture it is draft state; on an
  /// Outcome it is autosaved, and [AutosavedField] keeps the shown value apart
  /// from the stored one so a failed write can put the stored value back.
  final _energyLevel = AutosavedField<String>();

  /// The time estimate in minutes — same two shapes as [_energyLevel].
  final _timeEstimateMinutes = AutosavedField<int>();

  /// The due date — same two shapes as [_energyLevel].
  final _dueDate = AutosavedField<DateTime>();

  /// The Priority the user picked: High, Medium, Low, or none.
  ///
  /// Draft-only on a Capture (a Capture has no column for it) and the
  /// Outcome's own column on the re-clarify shape.
  final _priority = AutosavedField<OutcomePriority>();

  /// The Place the user chose for the Action this clarification will create,
  /// or null when they chose none.
  ///
  /// Draft-only, like the effort attributes above: a Capture has no column
  /// for a Place, so it rides the draft into the Action the routing mints.
  /// The chip that collects it is the Capture shape's own — the n-m body
  /// mints no Action to carry one. On the Outcome shape the Place belongs to
  /// the current Action, and the card shows the same chip Task detail and
  /// Peek use rather than this draft.
  ActionPlaceDraft? _place;

  /// The time the user chose for the Action this clarification will create: a
  /// named window or a one-time time. Draft-only like [_place], and the
  /// Outcome shape shows the current Action's own time chip instead.
  ActionTimeDraft? _time;

  bool _initialised = false;
  // Mirrors `_titleCtrl.text.trim().isEmpty` for build-time gating of the
  // routing buttons. Updated synchronously in `_onTextChanged` so the user
  // sees the destination buttons (and the title's error state) react as
  // they type — without a SnackBar or other toast surface.
  bool _titleIsBlank = false;

  /// Tag-hint ids for the draft, on a Capture card.
  ///
  /// Seeded from the live hints on first build, then mutated **synchronously**
  /// by the picker callbacks. The DAO writes those callbacks fire are
  /// `unawaited`, and the hint stream needs a frame to come back, so a user who
  /// taps a destination immediately after touching a tag would otherwise route
  /// with the previous build's hints and lose the edit from the new Outcome.
  Set<String>? _draftTagIds;

  /// Whether [_draftTagIds] has been seeded from a *loaded* hint list. The
  /// provider's first emission is `loading`, which reads as an empty list —
  /// seeding from that would leave the draft permanently tagless.
  bool _draftTagsSeeded = false;

  /// The Folder the draft carries, on a Capture card.
  ///
  /// The draft holds tag ids, not types, so the Folder among them is named
  /// here rather than worked out from the stored hint list: that list says
  /// which tags the Capture was filed under when it was read, and a pick that
  /// has not landed yet is not in it.
  ///
  /// It is seeded with the Folder the hints carry, and moved by every pick,
  /// so the draft holds one Folder whichever pick is the latest.
  String? _draftProjectId;

  /// True once this Capture has reached a verdict. Suppresses the retention
  /// stash in [dispose], which would otherwise reinstate the draft the verdict
  /// just discarded.
  bool _verdictReached = false;

  /// The Capture's tag hints under [ClarifyTagSection.draftInputOnly], read
  /// once in [initState].
  ///
  /// They seed the new Outcome's tags through the draft — minus the person
  /// hints, which [ClarifyDraft.assemble] drops. Failing to read them costs
  /// the user their hints, not their clarification, so a failure leaves the
  /// card usable with an empty list rather than tearing it down: the subject
  /// the card renders comes from elsewhere.
  List<Tag> _oneShotHints = const <Tag>[];

  /// The subject values the card's *text* fields were last reconciled against —
  /// seeded from the row, or written back to it.
  ///
  /// They are the clean/dirty markers the live binding reconciles against: a
  /// field still matching its baseline is clean, so an incoming change may be
  /// applied to it; anything else is an edit in progress and is left alone.
  /// On the Outcome shape they also suppress redundant writes. The four picked
  /// attributes keep their own markers inside [AutosavedField].
  String? _baselineTitle;
  String? _baselineNotes;

  /// True when this card is clarifying a Capture rather than re-clarifying an
  /// Outcome. Selects every save path below.
  bool get _isCapture => widget.captureId != null;

  /// The row id being edited — a Capture id or an Outcome id.
  String get _subjectId => widget.captureId ?? widget.todoId!;

  void _initialiseFrom({
    required String title,
    String? notes,
    String? energyLevel,
    int? timeEstimate,
    DateTime? dueDate,
    int? priority,
  }) {
    if (_initialised) return;
    _initialised = true;
    // On a Capture with a retention store, the seed is the reconciliation of
    // the retained draft against this row — see [RetainedClarifyDraft.seedFrom]
    // for the per-field rule. With no store, or on an Outcome, `seedFrom(null)`
    // is exactly "take the row", which is what every surface did before
    // retention existed.
    final seed = RetainedClarifyDraft.seedFrom(
      _isCapture ? widget.retention?.read(_subjectId) : null,
      incomingTitle: title,
      incomingNotes: notes,
    );
    _titleCtrl = TextEditingController(text: seed.title);
    _notesCtrl = TextEditingController(text: seed.notes);
    _baselineTitle = seed.baselineTitle;
    _baselineNotes = seed.baselineNotes;
    _titleIsBlank = seed.title.trim().isEmpty;
    // A Capture carries none of these columns — they start empty (or from the
    // retained draft) and live as draft state until the Outcome is created.
    _energyLevel.seed(seed.energyLevel ?? energyLevel);
    _timeEstimateMinutes.seed(seed.timeEstimateMinutes ?? timeEstimate);
    _dueDate.seed(seed.dueDate ?? dueDate?.toLocal());
    _priority.seed(seed.priority ?? OutcomePriority.fromStoredRank(priority));
    // The Place is draft-only: it comes from the retained draft or from
    // nowhere. A Capture has no column to reconcile it against.
    _place = seed.place;
    _time = seed.time;
  }

  /// The card's current text and draft attributes, with the baselines they
  /// were typed against, ready to hand to the retention store.
  RetainedClarifyDraft _retainable() => RetainedClarifyDraft(
    title: _titleCtrl?.text ?? '',
    notes: _notesCtrl?.text ?? '',
    baselineTitle: _baselineTitle,
    baselineNotes: _baselineNotes,
    energyLevel: _energyLevel.shown,
    timeEstimateMinutes: _timeEstimateMinutes.shown,
    dueDate: _dueDate.shown,
    priority: _priority.shown,
    place: _place,
    time: _time,
  );

  /// Drops this Capture's retained draft when [action] was a verdict: the
  /// interpretation now lives on an Outcome (or the fragment was discarded)
  /// and there is nothing left to carry.
  ///
  /// Also latches [_verdictReached] so the stash in [dispose] — which runs
  /// moments later, as the host advances its cursor — cannot put the spent
  /// draft straight back.
  ///
  /// **Not every action reaching `onAfterRoute` is a verdict**, which is why
  /// this is gated on [ProcessActionEndsCaptureClarification] rather than run
  /// unconditionally. `keep` on a Capture deliberately leaves it in the Inbox
  /// with `clarified_at` still NULL, so discarding there would throw away the
  /// typing *and* — via the latch — suppress the re-stash that would have
  /// saved it, on an item the user has not finished clarifying. That is the
  /// loss ADR-0023 exists to prevent, and it would be a fourth discard trigger
  /// on top of the three that ADR names.
  void _discardRetainedDraft(ProcessAction action) {
    if (!_isCapture) return;
    if (!action.endsCaptureClarification) return;
    _verdictReached = true;
    widget.retention?.discard(_subjectId);
  }

  /// Reconciles the card with the subject as local storage now holds it,
  /// applying each incoming value only to a field that is still clean (see
  /// [_baselineTitle]).
  ///
  /// Energy, estimate and due date have no column on a Capture, so on that
  /// shape they are draft state with nothing to reconcile against and the
  /// incoming values are ignored.
  void _adoptFromSubject({
    required String title,
    String? notes,
    String? energyLevel,
    int? timeEstimate,
    DateTime? dueDate,
    int? priority,
  }) {
    if (!mounted || !_initialised) return;
    var changed = false;
    final trimmedTitle = title.trim();
    if ((_titleCtrl?.text ?? '').trim() == _baselineTitle &&
        trimmedTitle != _baselineTitle) {
      _titleCtrl?.text = title;
      _baselineTitle = trimmedTitle;
      _titleIsBlank = trimmedTitle.isEmpty;
      changed = true;
    }
    final trimmedNotes = (notes ?? '').trim();
    if ((_notesCtrl?.text ?? '').trim() == _baselineNotes &&
        trimmedNotes != _baselineNotes) {
      _notesCtrl?.text = notes ?? '';
      _baselineNotes = trimmedNotes;
      changed = true;
    }
    if (_isCapture) {
      if (changed) setState(() {});
      return;
    }
    // All four are adopted before any of them is tested: a short-circuit
    // would leave a later field holding a value the row no longer has.
    final energyAdopted = _energyLevel.adopt(energyLevel);
    final estimateAdopted = _timeEstimateMinutes.adopt(timeEstimate);
    final dueAdopted = _dueDate.adopt(dueDate?.toLocal());
    final priorityAdopted = _priority.adopt(
      OutcomePriority.fromStoredRank(priority),
    );
    if (energyAdopted || estimateAdopted || dueAdopted || priorityAdopted) {
      changed = true;
    }
    if (changed) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _notifier = _isCapture
        ? null
        : ref.read(taskDetailNotifierProvider(_subjectId));
    if (_isCapture && widget.tagSection == ClarifyTagSection.draftInputOnly) {
      unawaited(_loadOneShotHints());
    }
    if (!_isCapture) {
      // Focus loss is the Outcome shape's save trigger. A Capture's text is
      // never written, so it gets no listener — the absence is the rule
      // (ADR-0023), not a branch inside a shared handler.
      _titleFocusNode.addListener(_onFocusChanged);
      _notesFocusNode.addListener(_onFocusChanged);
    }
  }

  /// Reads the tag hints that seed the new Outcome's tags — see
  /// [_oneShotHints] for why a failure is swallowed.
  Future<void> _loadOneShotHints() async {
    final List<Tag> hints;
    try {
      hints = await ref
          .read(databaseProvider)
          .captureDao
          .tagHintsForCapture(_subjectId);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() => _oneShotHints = hints);
  }

  void _onFocusChanged() {
    if (_titleFocusNode.hasFocus || _notesFocusNode.hasFocus) return;
    if (!mounted) return;
    unawaited(_saveOutcomeText());
  }

  @override
  void dispose() {
    // Stash the in-progress draft so Back within a Ceremony performance finds
    // it again. Synchronous, and through the injected store rather than `ref`,
    // which is already unusable here (#529).
    //
    // A landed verdict is the only thing that skips it: the draft is spent, and
    // re-stashing would put back what the verdict just discarded. In
    // particular the clarify *mode* is not a condition. The n-m body renders no
    // text fields, so it looked like one — but [_initialiseFrom] seeds a
    // Capture card from the retained draft in either mode, and runs before the
    // mode is read at all, so the stash writes the same draft straight back.
    // Skipping it in n-m only decided the case where the synced preference
    // flips part-way through an edit, and there it silently dropped the typing
    // — a fourth discard trigger on top of the three ADR-0023 names.
    if (_isCapture && _initialised && !_verdictReached) {
      widget.retention?.stash(_subjectId, _retainable());
    }
    // The Outcome shape's last line of defence, for a field that still holds
    // focus when the card goes. A route pop does notify this listener today —
    // the newly-current route hands focus over while the popped subtree is
    // still mounted — but that is framework behaviour we do not own, and its
    // failure mode is a silent lost edit. `TaskDetailScreen` and
    // `ActiveFocusScreen` keep the same backstop (#533).
    //
    // With the row gone from local storage the flush is dropped by the
    // notifier's write guard (#447), not by a latch on this card.
    //
    // A Capture takes no such path — nothing it holds is ever written — so
    // this whole block is Outcome-only, and with it goes the `ref`-in-dispose
    // hazard on the Capture side (#529).
    if (!_isCapture) {
      // Snapshot pending edits up-front so the fire-and-forget write below
      // doesn't touch disposed controllers or assign back into a disposed
      // State. The write seam comes from [_notifier]
      // rather than `ref`, which is already unusable by the time this runs —
      // see that field.
      final trimmedTitle = (_titleCtrl?.text ?? '').trim();
      final trimmedNotes = (_notesCtrl?.text ?? '').trim();
      final hasPendingWrite =
          trimmedTitle.isNotEmpty &&
          (trimmedTitle != _baselineTitle || trimmedNotes != _baselineNotes);
      if (hasPendingWrite) {
        unawaited(
          _notifier!
              .updateTitleAndNotes(trimmedTitle, trimmedNotes)
              // The card is gone, so there is no surface left to tell the user
              // on — a SnackBar needs a context this State no longer has. The
              // console is the only sink, and it is the one
              // `task_detail_screen` already uses for the same fire-and-forget
              // text save. Without it a throwing DAO escapes as an unhandled
              // async error from teardown, which reads as a framework fault
              // rather than a lost edit.
              .catchError((Object e) {
                debugPrint('ClarifyCard: dispose flush failed: $e');
                return false;
              }),
        );
      }
    }
    _titleFocusNode.dispose();
    _notesFocusNode.dispose();
    _titleCtrl?.dispose();
    _notesCtrl?.dispose();
    super.dispose();
  }

  /// Keeps the blank-title gate in step as the user types.
  ///
  /// Nothing else happens here on either shape: a Capture is never written,
  /// and an Outcome saves on focus loss rather than on a timer.
  void _onTextChanged() {
    final blank = (_titleCtrl?.text ?? '').trim().isEmpty;
    if (blank != _titleIsBlank) {
      setState(() => _titleIsBlank = blank);
    }
  }

  /// Puts a suggested Outcome title into the title field (#1433).
  ///
  /// Returns whether the host took the text: that is what tells the row its
  /// suggestion has been used, so a host that cannot write leaves the
  /// suggestion on screen. The Capture is never written — the title travels
  /// with the draft into the routing call, exactly as typed text does.
  bool _useSuggestedTitle(String text) {
    final ctrl = _titleCtrl;
    if (ctrl == null || _anyCaptureWriteBusy) return false;
    ctrl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    // Setting a controller does not fire `onChanged`, so the blank-title gate
    // and the routing buttons it opens are told here.
    _onTextChanged();
    return true;
  }

  /// Writes the *Outcome's* title and notes. Never called on a Capture, which
  /// has no text write at all (ADR-0023).
  Future<void> _saveOutcomeText() async {
    if (_isCapture) return;
    final trimmedTitle = (_titleCtrl?.text ?? '').trim();
    final trimmedNotes = (_notesCtrl?.text ?? '').trim();
    // An Outcome must stay nameable, so a blank title is not a save — the
    // routing buttons are disabled in that state and the field carries its own
    // error text.
    if (trimmedTitle.isEmpty) return;
    if (trimmedTitle == _baselineTitle && trimmedNotes == _baselineNotes) {
      return;
    }
    // An emptied notes field must null the column, not store `''`: every
    // `notes == null` read treats an empty string as "has notes". `null` is
    // "no change" to the DAO, so clearing has to travel as the clear flag.
    // The baselines move only if the write landed: a deleted Outcome keeps
    // them, so nothing mistakes the unsaved text for saved.
    final landed = await _tagNotifier.updateTitleAndNotes(
      trimmedTitle,
      trimmedNotes,
    );
    if (!landed) return;
    _baselineTitle = trimmedTitle;
    _baselineNotes = trimmedNotes;
  }

  // Energy / time estimate / due date / Priority are Outcome attributes with
  // no column on a Capture. On a Capture card the pick below *is* the save:
  // the value rides the draft into clarifyCaptureToOutcome (and, between
  // mounts, the retention store). On an Outcome card they save immediately —
  // they are the Outcome's own attributes, not the provenance record ADR-0023
  // protects.

  /// Runs one immediate save of the Outcome. A throw is a save that did not
  /// land; a write dropped because the Outcome is gone does not throw.
  Future<void> _reportIfSaveFails(
    String field,
    Future<void> Function() save,
  ) async {
    try {
      await save();
    } catch (e) {
      debugPrint('ClarifyCard: saving the $field failed: $e');
      if (!mounted) return;
      setState(() {}); // the field has put its stored value back
      _report(failedSaveMessage(field));
    }
  }

  /// Applies a pick of one autosaved attribute: it shows at once, and on an
  /// Outcome it is written straight away. A write that fails is reported and
  /// the card returns to the stored value — see [AutosavedField].
  void _pick<T extends Object>(
    AutosavedField<T> field,
    String name,
    T? value,
    Future<bool> Function() write,
  ) {
    if (_isCapture) {
      setState(() => field.shown = value);
      return;
    }
    unawaited(_reportIfSaveFails(name, () => field.save(value, write)));
    // `save` has already changed the shown value by now.
    setState(() {});
  }

  // Tag edits on an Outcome route through [TaskDetailNotifier], which owns the
  // single-project invariant and user-scoped writes. None of these methods
  // touches `todos.intent` or person-tag join rows, so the intent ⊥ delegate
  // orthogonality invariant (ARCHITECTURE.md) is preserved structurally.
  // Unlike the person-tag methods, context/project edits deliberately do NOT
  // stamp `last_clarified_at` — the categorisation axes are not the clarified
  // moment (matches task_detail_screen behaviour).
  //
  // On a Capture the same edits persist as tag *hints* (`capture_tags`), which
  // seed the Outcome's tags at clarification. CaptureDao.assignProjectHint
  // enforces the same single-project invariant so a hint can't seed an Outcome
  // that violates it.
  TaskDetailNotifier get _tagNotifier => _notifier!;

  /// Files the subject under the Folder [t].
  ///
  /// An Outcome writes the link itself, through the notifier that owns the
  /// single-project invariant. A Capture writes a *hint*, which seeds the
  /// Outcome it is clarified into.
  ///
  /// [messenger], [db] and [userId] are read by the caller, before the
  /// picker opens: the card can unmount while the picker is up, and a report
  /// or a ref read then has nowhere to go.
  Future<void> _saveAssignProject(
    Tag t,
    ScaffoldMessengerState? messenger,
    GtdDatabase db,
    String userId,
  ) async {
    if (!_isCapture) {
      await fileAndReport(
        messenger: messenger,
        destinationNoun: 'Folder',
        write: () => _tagNotifier.assignProject(t.id),
      );
      return;
    }
    // The draft follows the *tap*, not the write. The hint stream comes back
    // a frame later, so a Capture routed in between would mint its Outcome
    // in the Folder the Capture had rather than the one just picked.
    final previousProjectId = _draftProjectId;
    _draftReplaceProject(t);
    final outcome = await fileAndReport(
      messenger: messenger,
      destinationNoun: 'Folder',
      write: () => db.captureDao.assignProjectHint(_subjectId, t.id, userId),
    );
    // A Folder that has gone writes nothing, and the Capture keeps the
    // Folder it had — in the draft as well as in the store. A pick the draft
    // has moved on from stands on its own: a refused pick speaks for its own
    // pick only.
    if (outcome != OrganisingOutcome.destinationGone || !mounted) return;
    _draftRestoreProject(previousProjectId, t);
  }

  /// Takes the subject out of its Folder.
  ///
  /// [messenger] and [db] are read by the caller, before the picker opens —
  /// see [_saveAssignProject].
  Future<void> _saveClearProject(
    ScaffoldMessengerState? messenger,
    GtdDatabase db,
  ) async {
    if (!_isCapture) {
      await fileAndReport(
        messenger: messenger,
        destinationNoun: 'Folder',
        write: _tagNotifier.clearProject,
      );
      return;
    }
    await db.captureDao.writeIfCapturePresent(
      _subjectId,
      () => db.captureDao.clearProjectHint(_subjectId),
    );
  }

  Future<void> _saveAssignContext(
    String tagId,
    GtdDatabase db,
    String userId,
  ) async {
    if (!_isCapture) {
      await _reportIfSaveFails(
        'labels',
        () => _tagNotifier.assignContextTag(tagId),
      );
      return;
    }
    await db.captureDao.writeIfCapturePresent(
      _subjectId,
      () => db.captureDao.assignTagHint(_subjectId, tagId, userId),
    );
  }

  Future<void> _saveRemoveContext(String tagId, GtdDatabase db) async {
    if (!_isCapture) {
      await _reportIfSaveFails(
        'labels',
        () => _tagNotifier.removeContextTag(tagId),
      );
      return;
    }
    await db.captureDao.writeIfCapturePresent(
      _subjectId,
      () => db.captureDao.removeTagHint(_subjectId, tagId),
    );
  }

  // Draft tag bookkeeping — no-ops on an Outcome card, where tag edits are
  // written straight to `todo_tags` and there is no draft to keep in step.

  void _draftAdd(Tag t) {
    if (!_isCapture) return;
    setState(() => _draftTagIds = {...?_draftTagIds, t.id});
  }

  void _draftRemove(String tagId) {
    if (!_isCapture) return;
    setState(() => _draftTagIds = {...?_draftTagIds}..remove(tagId));
  }

  /// Swaps [t] in for the Folder the draft carries.
  ///
  /// The draft holds one Folder, whichever pick is the latest: the pick
  /// replaces the Folder the draft named, not the Folders the stored hints
  /// listed.
  void _draftReplaceProject(Tag t) {
    if (!_isCapture) return;
    setState(() {
      _draftTagIds = {...?_draftTagIds}
        ..remove(_draftProjectId)
        ..add(t.id);
      _draftProjectId = t.id;
    });
  }

  /// Takes the Folder out of the draft.
  void _draftClearProject() {
    if (!_isCapture) return;
    setState(() {
      _draftTagIds = {...?_draftTagIds}..remove(_draftProjectId);
      _draftProjectId = null;
    });
  }

  /// Puts the draft's Folder back to [previousProjectId].
  ///
  /// A Folder that has gone is not filed, and the Capture keeps the Folder it
  /// had — in the draft as well as in the store. The refused Folder leaves
  /// the draft either way: a Folder picked while the write was in flight
  /// stands on its own, and the draft must not carry a Folder that is not
  /// there.
  ///
  /// A refused pick speaks for its own pick only: when the draft has moved on
  /// to another Folder since, that Folder stands.
  void _draftRestoreProject(String? previousProjectId, Tag t) {
    if (_draftProjectId != t.id) return;
    setState(() {
      _draftTagIds = {...?_draftTagIds}
        ..remove(t.id)
        ..addAll(
          previousProjectId == null ? const <String>{} : {previousProjectId},
        );
      _draftProjectId = previousProjectId;
    });
  }

  @override
  Widget build(BuildContext context) {
    final captureId = widget.captureId;
    if (captureId != null) return _buildForCapture(context, captureId);
    final todoId = widget.todoId!;
    // A Place and a time belong to an Action, so the Outcome shape shows
    // them only while the Outcome has a current Action to carry them — the
    // same empty state Task detail shows. The watch is the one the chips
    // behind those fields make anyway.
    final action = ref.watch(currentActionProvider(todoId)).asData?.value;
    return _buildForOutcome(
      context,
      todoId,
      showPlaceAndTime: action != null,
      // The limit is the Action's own estimate — that is what the limit is
      // derived from — so the mark follows the Action, not the Outcome's
      // mirror. The same rule Task detail and Peek read by.
      timeboxed: isTimeboxedAction(
        timeboxed: action?.timeboxed,
        timeEstimate: action?.timeEstimate,
      ),
    );
  }

  Widget _buildForCapture(BuildContext context, String captureId) {
    // Reconcile from the listener rather than from the build itself: applying
    // a change writes into the controllers, and a controller that notifies its
    // TextField mid-build would rebuild a widget that is already building.
    ref.listen<AsyncValue<Capture?>>(captureProvider(captureId), (_, next) {
      final incoming = next.value;
      if (incoming == null) return;
      _adoptFromSubject(title: incoming.title, notes: incoming.notes);
    });
    return AsyncSubject<Capture>(
      asyncValue: ref.watch(captureProvider(captureId)),
      missingTitle: 'This item is no longer here',
      missingBuilder: (_) => ClarifySubjectMissing(cta: widget.missingCta),
      dataBuilder: (context, capture) {
        // A Capture stores only title and notes; the rest of the card starts
        // empty and rides the draft into the Outcome.
        _initialiseFrom(title: capture.title, notes: capture.notes);

        final List<Tag> hints;
        if (widget.tagSection == ClarifyTagSection.editablePickers) {
          final hintsAsync = ref.watch(captureTagHintsProvider(captureId));
          hints = hintsAsync.asData?.value ?? const <Tag>[];
          if (hintsAsync.hasValue && !_draftTagsSeeded) {
            _draftTagsSeeded = true;
            _draftTagIds = {for (final t in hints) t.id};
            // The Folder the hints carry, named here: the draft holds tag
            // ids, not types, and a pick that has not landed yet is not in
            // the hint list.
            _draftProjectId =
                hints.where((t) => t.type == 'project').firstOrNull?.id;
          }
        } else {
          // draftInputOnly: the one-shot read from [initState]. Deliberately
          // no `ref.watch` of the hint provider — see [ClarifyTagSection].
          hints = _oneShotHints;
        }
        if (ref.watch(clarifyModeProvider) == ClarifyMode.nToM) {
          return _buildNToM(capture, hints);
        }
        return _buildBody(
          context,
          tags: hints,
          subject: CaptureSubject(capture: capture, draft: () => _draft(hints)),
          showPlaceAndTime: true,
          // A Capture has no current Action, so there is no limit to show.
          timeboxed: false,
        );
      },
    );
  }

  Widget _buildForOutcome(
    BuildContext context,
    String todoId, {
    required bool showPlaceAndTime,
    required bool timeboxed,
  }) {
    // See [_buildForCapture] for why reconciliation happens in the listener.
    ref.listen<AsyncValue<Todo?>>(taskDetailTodoProvider(todoId), (_, next) {
      final incoming = next.value;
      if (incoming == null) return;
      _adoptFromSubject(
        title: incoming.title,
        notes: incoming.notes,
        energyLevel: incoming.energyLevel,
        timeEstimate: incoming.timeEstimate,
        dueDate: incoming.dueDate,
        priority: incoming.priority,
      );
    });
    return AsyncSubject<Todo>(
      asyncValue: ref.watch(taskDetailTodoProvider(todoId)),
      missingTitle: 'This item is no longer here',
      // `missingCta` is fixed null on this shape — [ReclarifyRoute] is the one
      // host and its app bar is the way back.
      missingBuilder: (_) => const ClarifySubjectMissing(),
      dataBuilder: (context, todo) {
        _initialiseFrom(
          title: todo.title,
          notes: todo.notes,
          energyLevel: todo.energyLevel,
          timeEstimate: todo.timeEstimate,
          dueDate: todo.dueDate,
          priority: todo.priority,
        );
        final tags =
            ref.watch(taskTagsProvider(todoId)).asData?.value ?? const <Tag>[];
        // No current-Action text: the Outcome arm still excepts the
        // `nextActionDialog` modifier (the title-as-action coupling in
        // [_onAfterRoute] supplies the phrase instead), so nothing on this
        // shape reads it. The Capture arm, which does open the dialog, seeds
        // it from the draft rather than from here — a Capture has no Outcome
        // to carry a current Action.
        return _buildBody(
          context,
          tags: tags,
          subject: OutcomeSubject(todo),
          showPlaceAndTime: showPlaceAndTime,
          timeboxed: timeboxed,
        );
      },
    );
  }

  /// Snapshot of the card's current state, read at tap time by
  /// [CaptureSubject.draft]. The assembly rules themselves live in
  /// [ClarifyDraft.assemble]; this method only supplies the field state.
  ClarifyDraft _draft(List<Tag> hints) => ClarifyDraft.assemble(
    title: _titleCtrl?.text ?? '',
    notes: _notesCtrl?.text ?? '',
    dueDate: _dueDate.shown,
    priority: _priority.shown,
    hintTags: hints,
    // The synchronous draft once seeded, else null so the loaded hints
    // stand in for it.
    draftTagIds: _draftTagsSeeded ? _draftTagIds ?? const <String>{} : null,
    energyLevel: _energyLevel.shown,
    timeEstimateMinutes: _timeEstimateMinutes.shown,
    place: _place,
    time: _time,
  );

  Widget _buildBody(
    BuildContext context, {
    required List<Tag> tags,
    required ClarifySubject subject,
    required bool showPlaceAndTime,
    required bool timeboxed,
  }) {
    // Tags are watched live so the pickers re-render on DB change; keeping a
    // local mirror would go stale across the async write. Person tags are
    // intentionally excluded here — they are edited via the Waiting For
    // routing button (which opens PersonTagPickerSheet), never on this card.
    final allTags = tags;
    final projectTags = allTags.where((t) => t.type == 'project').toList();
    final projectTag = projectTags.isEmpty ? null : projectTags.first;
    final contextTags = allTags.where((t) => t.type == 'context').toList();

    // Read now: the pickers await before they call back — a Folder or a
    // Label can be created in one — and the card can be gone by then. A
    // context read then is a defunct one, and a ref read then is a disposed
    // one, so the messenger and the database are taken while the card is
    // mounted. The notifier was captured in [initState], for the same
    // reason: it holds no ref of its own, so it still writes safely.
    final messenger = ScaffoldMessenger.maybeOf(context);
    final db = ref.read(databaseProvider);
    final userId = ref.read(currentUserIdProvider);

    // Title is required to route to anything except Trash. Disable the
    // committed routes; Trash stays enabled so the user can throw away an
    // unnamed item.
    final disabled = _titleIsBlank
        ? <ProcessAction>{
            ProcessAction.next,
            ProcessAction.waitingFor,
            ProcessAction.someday,
            ProcessAction.done,
          }
        : const <ProcessAction>{};

    return ListView(
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFEFF6FF),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: const Color(0xFFDBEAFE)),
          ),
          child: const Row(
            children: [
              Icon(Icons.help_outline, size: 18, color: Color(0xFF2563EB)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  "What's the expected outcome?",
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1D4ED8),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        TextField(
          key: const Key('clarify_title'),
          controller: _titleCtrl,
          focusNode: _titleFocusNode,
          onChanged: (_) => _onTextChanged(),
          decoration: InputDecoration(
            labelText: 'Title',
            errorText: _titleIsBlank ? 'Title is required to process' : null,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(4)),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
          ),
          textCapitalization: TextCapitalization.sentences,
          maxLines: 2,
          minLines: 1,
        ),

        // The phone's built-in model can name the Outcome this Capture is
        // asking for (#1433). Only on a Capture: an Outcome being re-clarified
        // already has a title, so the model is never asked for one.
        //
        // The row sits directly under the title field and owns the 8 px above
        // it, so a row that draws nothing adds none and the card looks exactly
        // as it did. The 12 px below it is the card's own space between the
        // two fields, which a visible row leaves for the notes field.
        if (subject is CaptureSubject)
          OutcomeSuggestionRow(
            capture: subject.capture,
            // The model is asked whatever the field holds, and **Use**
            // replaces what the user typed. This says the field is back at
            // the title the card started with, which is the only case where
            // an accepted suggestion is offered again.
            draftUntouched: (_titleCtrl?.text ?? '').trim() == _baselineTitle,
            enabled: !_anyCaptureWriteBusy,
            onUse: _useSuggestedTitle,
          ),
        const SizedBox(height: 12),

        TextField(
          key: const Key('clarify_notes'),
          controller: _notesCtrl,
          focusNode: _notesFocusNode,
          onChanged: (_) => _onTextChanged(),
          decoration: InputDecoration(
            labelText: 'Notes (optional)',
            hintText: 'Context, desired outcome, dependencies…',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(4)),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
          ),
          textCapitalization: TextCapitalization.sentences,
          maxLines: 4,
          minLines: 2,
        ),
        // Where the Capture came from, when another app pushed it with a link
        // back to the original. Never on an Outcome subject: an Outcome has
        // provenance, not a source link of its own.
        if (subject is CaptureSubject)
          CaptureSourceLink(capture: subject.capture),
        const SizedBox(height: 20),

        if (widget.tagSection == ClarifyTagSection.editablePickers) ...[
          const ClarifyFieldLabel('FOLDER'),
          const SizedBox(height: 8),
          // Project row — single-select; reuse ProjectPickerWidget so styling
          // matches task_detail_screen.dart. Its "No project" state doubles as
          // the optional-tag hint.
          ProjectPickerWidget(
            currentTag: projectTag,
            // Creating a Project is a change to the Outcome's project, so a
            // creation that fails is reported here as one. A Capture's tags
            // are hints, and the picker's other hosts keep today's behaviour.
            onCreateFailed: _isCapture
                ? null
                : () => _report(failedSaveMessage('folder')),
            onAssign: (t) {
              unawaited(_saveAssignProject(t, messenger, db, userId));
            },
            onClear: () {
              _draftClearProject();
              unawaited(_saveClearProject(messenger, db));
            },
          ),
          const SizedBox(height: 20),
          const ClarifyFieldLabel('LABELS'),
          const SizedBox(height: 8),
          // Context row — applied tags plus a dotted "+" that opens the tag
          // cloud; reuses ContextTagPickerWidget.
          ContextTagPickerWidget(
            assignedTags: contextTags,
            onAssign: (t) {
              _draftAdd(t);
              unawaited(_saveAssignContext(t.id, db, userId));
            },
            onRemove: (t) {
              _draftRemove(t.id);
              unawaited(_saveRemoveContext(t.id, db));
            },
          ),
          const SizedBox(height: 20),
        ],

        const ClarifyFieldLabel('PRIORITY'),
        const SizedBox(height: 8),
        ClarifyPriorityPicker(
          selected: _priority.shown,
          onSelect: (level) => _pick(
            _priority,
            'Priority',
            level,
            () => _tagNotifier.updatePriority(level),
          ),
        ),
        const SizedBox(height: 20),

        const ClarifyFieldLabel('ENERGY LEVEL'),
        const SizedBox(height: 8),
        ClarifyEnergyPicker(
          selected: _energyLevel.shown,
          onSelect: (level) => _pick(
            _energyLevel,
            'energy level',
            level,
            // `null` means "no change" to the DAO, so deselecting travels as
            // the clear flag inside `updateEnergyLevel`.
            () => _tagNotifier.updateEnergyLevel(level),
          ),
        ),
        const SizedBox(height: 20),

        const ClarifyFieldLabel('TIME ESTIMATE'),
        const SizedBox(height: 8),
        ClarifyEstimatePicker(
          selectedMinutes: _timeEstimateMinutes.shown,
          // The estimate is a limit when the Outcome's current Action says so
          // — the mark is the same one Task detail and Peek put after the
          // estimate, so the same Outcome reads the same on every surface.
          timeboxed: timeboxed,
          onSelect: (newValue) => _pick(
            _timeEstimateMinutes,
            'time estimate',
            newValue,
            () => _tagNotifier.updateTimeEstimate(newValue),
          ),
        ),
        const SizedBox(height: 20),

        const ClarifyFieldLabel('DUE DATE'),
        const SizedBox(height: 8),
        ClarifyDueDateField(
          dueDate: _dueDate.shown,
          onPick: () async {
            final picked = await pickOutcomeDueDate(
              context,
              _dueDate.shown,
              clarifyBounds: true,
            );
            if (picked != null && context.mounted) {
              _pick(
                _dueDate,
                'due date',
                picked,
                () => _tagNotifier.updateDueDate(picked, clear: false),
              );
            }
          },
          onClear: () => _pick(
            _dueDate,
            'due date',
            null,
            () => _tagNotifier.updateDueDate(null, clear: true),
          ),
        ),
        if (showPlaceAndTime) ...[
          const SizedBox(height: 20),
          const ClarifyFieldLabel('PLACE'),
          const SizedBox(height: 8),
          _placeChipFor(subject),
          const SizedBox(height: 20),
          const ClarifyFieldLabel('TIME'),
          const SizedBox(height: 8),
          _timeChipFor(subject),
        ],
        const SizedBox(height: 28),

        const ClarifyFieldLabel('PROCESS TO'),
        const SizedBox(height: 12),
        // A Habit ends the clarify, so nothing else on this Capture may start
        // beside it: no destination, no verdict.
        //
        // `IgnorePointer` stops only *new* hit tests. A finger that went down
        // on a destination before the save started still delivers its release
        // to the button it landed on, so the live lock below is what makes
        // that release a no-op.
        IgnorePointer(
          // The field rows above this one come and go with the Outcome's
          // current Action, and an unkeyed list child that shifts position is
          // rebuilt. The routing bar owns the open Next Action dialog, so a
          // rebuild would drop the verdict the user is about to give: the
          // dialog's result would come back to a handler that is no longer
          // mounted, and the save would be lost (#1289). The key keeps this
          // slot — and the dialog with it — alive when the fields change.
          key: const ValueKey('clarify-routing-bar'),
          ignoring: _makingHabit,
          child: ProcessToHandlers(
            subject: subject,
            titleAsActionOnWaitingFor: true,
            // The Sublist chooser rides on the Someday button (issue #1305):
            // it opens only when there is a Sublist to choose from, so a user
            // with none keeps the one-tap Someday. The defer modifier is
            // never on this card, so the two never compete for that button.
            //
            // The modifier is on whether or not a Sublist exists: the chooser
            // is offered at the tap, where the Sublists are read, so the card
            // does not hold a Sublist stream open for the whole of its life.
            include: const {ProcessAction.chooseSublist},
            // A saved draft has already clarified the Capture. Until the
            // host's exit finishes, every destination must stay closed so a
            // second act cannot land on the same Capture.
            disabled: _addingToExisting
                ? ProcessAction.values.toSet()
                : disabled,
            // The `nextActionDialog` modifier is now on for **both** arms (issue
            // #723). On a **Capture** it opens seeded from the title mirror. On an
            // **Outcome** it offers the planned queue for one-tap promotion and,
            // for a new phrase, applies the title-as-action fallback — the
            // coupling that used to live in [_onAfterRoute] for Next moved into
            // the dialog handler ([ProcessToHandlers._nextWithDialog]), so Next
            // here reports `nextActionDialog` and its title-mirror branch below no
            // longer fires. Waiting For mirrors inside its routing write
            // ([ProcessToHandlers.titleAsActionOnWaitingFor]).
            lastAction: widget.lastAction,
            onAfterRoute: _onAfterRoute,
            onProcessingChanged: _onRoutingBusy,
            // The live lock is read when the action runs, not when the bar is
            // built: a tap that began before the Habit save must find the lock
            // held (#1267).
            isHostLocked: () => _makingHabit,
            // The Outcome's title is edited in an unsaved controller, so the
            // dialog must read it live rather than from the (stale) subject row —
            // both for display and for the blank-save fallback mirror (§6). On a
            // Capture the subject title is already the live draft, so this only
            // agrees with it.
            liveTitle: () async => _titleCtrl?.text.trim(),
            // The Habit button is drawn by the bar, so it sits among the
            // destinations — after Someday, before the closing verdict
            // (#1066). The card still owns the button and its rule. On a
            // Capture the slot also carries **Add to an existing Outcome**
            // (#1191), directly after Someday and above the Habit button.
            afterSomeday: _isCapture
                ? _captureAfterSomeday()
                : widget.onMakeHabit == null
                    ? null
                    : _makeHabitButton(
                        enabled: !_titleIsBlank,
                        title: () => _titleCtrl?.text ?? '',
                        notes: () => _notesCtrl?.text,
                      ),
          ),
        ),
      ],
    );
  }

  /// The Place chip for the subject.
  ///
  /// A Capture collects the Place in its draft, because the Action it will
  /// create does not exist yet. An Outcome's Place belongs to its current
  /// Action, so the card shows the very chip Task detail and Peek use: the
  /// same read, the same write, one way to set a Place.
  Widget _placeChipFor(ClarifySubject subject) => subject is CaptureSubject
      ? _placeChip()
      : PlaceChip(outcomeId: subject.id);

  /// The time chip for the subject: the Capture's draft chip, or the current
  /// Action's own time chip — the same one Task detail and Peek use.
  Widget _timeChipFor(ClarifySubject subject) => subject is CaptureSubject
      ? _timeChip()
      : TimeContextChip(outcomeId: subject.id);

  /// The Place chip on the Capture shape: the Place the Action this
  /// clarification will create happens at.
  ///
  /// Drawn through [PlaceChipView], the same view the Outcome's Place chip
  /// uses: a quiet "Place" while none is chosen, the Place's own name once
  /// one is, and "Pin" for a one-time pin that carries no name of its own.
  ///
  /// A named Place is named as the Place list names it now, not as the
  /// draft remembers it: a Place renamed while the card is open reads by its
  /// new name, as the Outcome it becomes does.
  Widget _placeChip() {
    final place = _place;
    return PlaceChipView(
      key: const Key('clarify_place_chip'),
      isSet: place != null,
      placeName: place == null
          ? null
          : (_namedPlaceRow()?.name ?? placeDraftName(place)),
      onTap: _choosePlace,
    );
  }

  /// The Capture shape's Time chip: the same chip as Outcome detail's Time
  /// context chip, holding the draft's time until the Action exists.
  ///
  /// Quiet "Time context" when nothing is chosen; the window's name for a
  /// named window ("Time window" while the list has not loaded it); the
  /// one-time value's description otherwise.
  ///
  /// A draft at a named Place with hours has no time of its own, so the
  /// Place's hours stand in for it — the same hours the Outcome's chip shows
  /// for the Action it draws.
  ///
  /// The Outcome shape shows [TimeContextChip] instead — the current
  /// Action's own time, read and written the way Task detail and Peek do it.
  Widget _timeChip() {
    final time = _time;
    final String? windowName;
    final TimeContext? timeContext;
    final ({String placeName, TimeWindowHours hours})? placeHours;
    switch (time) {
      case null:
        windowName = null;
        timeContext = null;
        placeHours = _draftPlaceHours();
      case TimeWindowDraft(:final windowId):
        // Only a named window needs the list; a card with no time or a
        // one-time time must not open the live query.
        final windows = ref.watch(timeWindowsProvider).asData?.value ??
            const <TimeWindow>[];
        windowName = [
          for (final w in windows)
            if (w.id == windowId) w.name,
        ].firstOrNull ?? 'Time window';
        timeContext = null;
        placeHours = null;
      case OneTimeDraft(:final value):
        windowName = null;
        timeContext = value;
        placeHours = null;
    }
    return TimeContextChipView(
      key: const Key('clarify_time_chip'),
      windowName: windowName,
      timeContext: timeContext,
      placeHours: placeHours,
      onTap: _chooseTime,
    );
  }

  /// The hours the draft's Place gives, when the draft is at a named Place
  /// that carries hours.
  ///
  /// Read from the named-Places list the picker itself shows, so the hours
  /// are the ones the Place resolves to and no query is opened for them
  /// alone.
  ({String placeName, TimeWindowHours hours})? _draftPlaceHours() {
    final named = _namedPlaceRow();
    if (named == null) return null;
    final resolved = named.resolvedHours;
    if (resolved == null) return null;
    // The Place's own name, as the Place list holds it now: the name the
    // Place chip beside it shows, and the name the Outcome shows.
    return (placeName: named.name, hours: resolved.hours);
  }

  /// The named Place the draft is at, as the Place list holds it now.
  ///
  /// Null when the draft is not at a named Place — a pin is a Place of its
  /// own and keeps no hours — and when the list does not hold it, which is
  /// a Place that was deleted or a list that has not loaded yet.
  NamedPlaceWithUse? _namedPlaceRow() {
    final place = _place;
    if (place is! NamedPlaceDraft) return null;
    final namedPlaces = ref.watch(namedPlacesWithUseCountProvider).asData?.value ??
        const <NamedPlaceWithUse>[];
    for (final named in namedPlaces) {
      if (named.id == place.placeId) return named;
    }
    return null;
  }

  /// Opens the time sheet and applies the choice to the draft. The sheet
  /// writes nothing; the Action does not exist yet.
  Future<void> _chooseTime() async {
    final time = _time;
    final choice = await showTimeContextSheet(
      context,
      current: time is OneTimeDraft ? time.value : null,
      selectedWindowId: time is TimeWindowDraft ? time.windowId : null,
      canClear: time != null,
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case ActionTimeDraft draft:
        setState(() => _time = draft);
      case ClearTimeChoice():
        setState(() => _time = null);
    }
  }

  /// Opens the place picker and applies the choice to the draft.
  ///
  /// The picker writes nothing — it answers with the choice — so the chip is
  /// what holds it until the Capture is routed and the Action is minted.
  /// "Clear place" is on offer only when there is a Place to clear.
  ///
  /// A pin is a Place, so choosing one may ask for the location. The ask
  /// happens here, while the card is mounted, rather than after the
  /// clarification lands: the pin itself is only written when the Capture is
  /// routed, and a user who has said no should not be asked again by a
  /// surface that is no longer there.
  Future<void> _choosePlace() async {
    final choice = await showPlacePickerSheet(context, canClear: _place != null);
    if (choice == null || !mounted) return;
    switch (choice) {
      case NamedPlaceDraft place:
        setState(() => _place = place);
      case PinDraft pin:
        setState(() => _place = pin);
        await askForLocationAfterFirstSave(
          context,
          ref.read(locationSourceProvider),
        );
      case ClearPlaceChoice():
        setState(() => _place = null);
    }
  }

  /// The n-m Capture body: the Capture read-only, the Outcomes it has yielded,
  /// the inline New Outcome form and the verdict — all of it owned by
  /// [CaptureOutcomesSection]. The card contributes no fields of its own in
  /// that mode, because in n-m the Capture is provenance and the *Outcome* is
  /// what the fields describe.
  Widget _buildNToM(Capture capture, List<Tag> hints) {
    final draft = _draft(hints);
    return ListView(
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        // A Habit ends the clarify, so nothing else on this Capture may start
        // beside it: no destination, no verdict, no Outcome edit.
        //
        // `ExcludeFocus` is here because `IgnorePointer` stops taps only — a
        // field or button that already holds focus would stay open to the
        // keyboard. The wrapper is always in the tree and only its flag moves:
        // adding and removing it would rebuild the section and lose what the
        // user typed.
        //
        // Neither wrapper reaches a tap whose finger went down before the save
        // started: its release still arrives at the control it landed on. The
        // live lock is what makes that release a no-op.
        ExcludeFocus(
          excluding: _makingHabit,
          child: IgnorePointer(
            ignoring: _makingHabit,
            child: CaptureOutcomesSection(
              capture: capture,
              tagIds: draft.tagIds,
              personTagHintIds: draft.personTagHintIds,
              onCompleted: _onCaptureCompleted,
              onBusyChanged: _onCarveBusy,
              // The bar's own writes — a destination or the closing verdict —
              // are a different in-flight state from the section's merges and
              // retractions, so they reach the host through their own signal.
              onRoutingBusyChanged: _onRoutingBusy,
              isHostLocked: () => _makingHabit,
              // The Habit button is drawn by the bar, so it sits among the
              // destinations — after Someday, before the closing verdict
              // (#1066). The card still owns the button and its rule.
              afterSomeday: widget.onMakeHabit == null
                  ? null
                  : _makeHabitButton(
                      enabled: capture.title.trim().isNotEmpty,
                      title: () => capture.title,
                      notes: () => capture.notes,
                    ),
            ),
          ),
        ),
      ],
    );
  }

  /// The Capture shape's slot after Someday: **Add to an existing Outcome**,
  /// and the Habit button under it when the host offers one.
  Widget _captureAfterSomeday() {
    final add = AddToExistingOutcomeButton(
      enabled: !_titleIsBlank && !_anyCaptureWriteBusy,
      onTap: () => unawaited(_addToExistingOutcome()),
    );
    if (widget.onMakeHabit == null) return add;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        add,
        const SizedBox(height: 8),
        _makeHabitButton(
          enabled: !_titleIsBlank,
          title: () => _titleCtrl?.text ?? '',
          notes: () => _notesCtrl?.text,
        ),
      ],
    );
  }

  /// Puts this Capture's text into the notes of an Outcome that already
  /// exists (#1191).
  ///
  /// The picker and the draft page write nothing until the user saves, so
  /// every exit short of Save leaves the Capture in the Inbox and the Outcome
  /// as it was. Only a saved draft completes the clarification, and then the
  /// host's own exit runs — the same one the n-m verdict uses, which records
  /// no routing because none was chosen.
  Future<void> _addToExistingOutcome() async {
    // Another write of this Capture (a routing verdict, a carve, the Habit
    // button) owns the Capture while it runs. The button's enabled state
    // already reflects that, but a tap that was already on its way is not
    // rejected by it, so the guard is repeated here.
    if (_addingToExisting || _anyCaptureWriteBusy) return;
    setState(() => _addingToExisting = true);
    _emitBusy();
    try {
      // An Outcome this Capture already claims would append the same text a
      // second time, so it is not offered. A ceremony Back can return to this
      // card after the link has landed.
      final Set<String> linkedOutcomeIds;
      try {
        linkedOutcomeIds = (await ref
                .read(databaseProvider)
                .captureDao
                .outcomeIdsForCapture(_subjectId))
            .toSet();
      } catch (_) {
        // The read failed, so the picker would offer an Outcome the Capture
        // already claims. Report it instead: the Capture and its Outcomes are
        // exactly as they were.
        if (mounted) _report(_kPickerFailedMessage);
        return;
      }
      if (!mounted) return;
      final outcome = await showOutcomePickerSheet(
        context,
        excludedOutcomeIds: linkedOutcomeIds,
      );
      if (outcome == null || !mounted) return;
      // The card's live text, not the row's: a rewording made here must reach
      // the Outcome's notes.
      final saved = await openCaptureNoteDraft(
        context,
        captureId: _subjectId,
        outcomeId: outcome.id,
        captureTitle: _titleCtrl?.text ?? '',
        captureNotes: _notesCtrl?.text,
        completesClarification: true,
      );
      if (!saved || !mounted) return;
      try {
        await _onCaptureCompleted();
      } catch (_) {
        _report(_kFinishUpFailedMessage);
      }
    } finally {
      // The flag is cleared whether or not the card is still mounted: the
      // host's exit may have removed it, and the busy signal has to be
      // released either way or the host stays locked.
      _addingToExisting = false;
      if (mounted) setState(() {});
      _emitBusy();
    }
  }

  Widget _makeHabitButton({
    required bool enabled,
    required String Function() title,
    required String? Function() notes,
  }) {
    return ClarifyDestinationButton(
      label: 'Make it a Habit',
      icon: Icons.repeat,
      color: const Color(0xFF7C3AED),
      enabled: enabled && !_anyCaptureWriteBusy,
      onTap: () => unawaited(_makeHabit(title(), notes())),
    );
  }

  Future<void> _makeHabit(String title, String? notes) async {
    if (_anyCaptureWriteBusy) return;
    setState(() => _makingHabit = true);
    _emitBusy();
    try {
      final habitId = await widget.onMakeHabit!(title: title, notes: notes);
      // The user backed out: nothing was written, so the Capture keeps its
      // draft and its place on the card.
      if (habitId == null) return;
      // Making a Habit ends the clarify, exactly as the n-m completing verdict
      // does. Latch and discard before the host leaves, or the dispose that
      // follows the host's exit would stash the spent draft back.
      _discardRetainedDraft(ProcessAction.completeCapture);
      try {
        await widget.onHabitMade?.call(habitId);
      } catch (_) {
        _report(_kFinishUpFailedMessage);
      }
    } catch (_) {
      _report(_kMakeHabitFailedMessage);
    } finally {
      _makingHabit = false;
      if (mounted) setState(() {});
      _emitBusy();
    }
  }

  /// Post-routing bookkeeping.
  ///
  /// The routing verdict has already landed by the time this runs. Saving the
  /// Outcome's own text is a *different* event from the host failing to
  /// advance its cursor, so it gets its own boundary: without one, a failed
  /// save would be reported as the host's failure *and* would abort the host
  /// hook, leaving the cursor where it was.
  ///
  /// The host hook itself needs no boundary here. This whole method is the
  /// `onAfterRoute` [ProcessToHandlers] invokes, and that widget already runs
  /// it inside its own try/catch reporting the same message — a second one
  /// would only be a copy of it.
  ///
  /// On a Capture the text half does not exist: nothing it holds is written.
  Future<void> _onAfterRoute(ProcessAction action) async {
    // If a verdict landed, the interpretation now lives on the Outcome the
    // routing minted (or the fragment was discarded), so the retained draft is
    // spent. Actions that leave the Capture in the Inbox keep theirs.
    _discardRetainedDraft(action);
    if (!_isCapture) {
      try {
        // Tapping a destination does not move focus, so the focus-loss trigger
        // has not fired for an edit made right up to the tap. Save it before
        // yielding.
        await _saveOutcomeText();
        // The title-as-action fallback for Waiting For no longer lives here:
        // it is part of the routing transaction itself
        // ([ProcessToHandlers.titleAsActionOnWaitingFor]), so it cannot land
        // separately from the route (#709). Next's lives in
        // [ProcessToHandlers._nextWithDialog].
      } catch (_) {
        _report(_kTextSaveFailedMessage);
      }
    }
    await widget.onAfterRoute?.call(action);
  }

  /// Post-verdict bookkeeping for the n-m surface — only the host half to run:
  /// the n-m surface is Capture-only and a Capture's text is never written.
  ///
  /// Reached from [CaptureOutcomesSection]'s own [ProcessToHandlers], so a
  /// throwing hook lands in that widget's boundary, exactly as in
  /// [_onAfterRoute].
  Future<void> _onCaptureCompleted() async {
    _discardRetainedDraft(ProcessAction.completeCapture);
    await widget.onCaptureCompleted?.call();
  }

  void _report(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}
