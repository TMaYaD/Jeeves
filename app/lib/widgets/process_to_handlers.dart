/// Single canonical "process to" action bar for a Todo.
///
/// Replaces the four near-parallel button strips that used to live inline in
/// [ClarifyCard], the planning ritual's task-review card, and three
/// periodic-review steps (Waiting For, Projects, Someday/Maybe). Owns its
/// writes, delegated to [ClarificationService]; callsites configure
/// presentation only and never see [RoutingKind].
///
/// API surface lives on [ProcessAction]. Callsites that already hold a
/// [RoutingKind] (e.g. from a session record) translate via the co-located
/// [RoutingKindToProcessAction] extension.
library;

import 'package:flutter/foundation.dart' show setEquals;
// `Action` is the Drift Action entity here (the planned queue), not Flutter's
// shortcuts/actions class — hidden so the two don't collide (as in
// task_detail_screen.dart).
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../database/daos/todo_dao.dart' show OutcomeAlreadyDoneException;
import '../database/gtd_database.dart';
import '../models/action_draft.dart';
import '../models/follow_up_change.dart';
import '../models/outcome_priority.dart';
import '../models/place_choice.dart';
import '../models/time_choice.dart';
import '../models/routing_kind.dart';
import '../models/shown_follow_up.dart';
import '../models/sublist_choice.dart';
import '../models/time_context.dart';
import '../providers/auth_provider.dart';
import '../providers/database_provider.dart';
import '../services/clarification_service.dart';
import 'app_title_bar/app_title_bar.dart';
import 'capture/capture_action.dart';
import 'clarify_card.dart';
import 'defer_chooser_sheet.dart';
import 'next_action_dialog.dart';
import 'replace_current_action_sheet.dart';
import 'routing_destination_style.dart';
import 'sublist_chooser_sheet.dart';
import 'time_context_sheet.dart';
import 'waiting_for_picker.dart';

export '../models/routing_kind.dart';

/// User-visible "process to" actions.
///
/// Five real routes (`next`, `waitingFor`, `someday`, `done`, `trash`) commit a
/// verdict against the [ClarifySubject] — in place for an Outcome, or as
/// create-link-stamp for a Capture. `trash` on a Capture is the one asymmetric
/// case: it is a zero-Outcome discard ([ClarificationService.discardCapture]),
/// not a created-then-trashed Outcome — and it labels itself "Discard Capture"
/// rather than "Trash" to say so. `completeCapture` is the Capture-only
/// terminal verdict of the n-m surface: it stamps `clarified_at` and creates
/// nothing, because the Outcomes were already carved by the New Outcome form,
/// so there is no destination left to pick. It is the green counterpart to
/// `trash`'s red "Discard Capture", and the two are mutually exclusive —
/// exactly one of them ends a Capture's clarify act.
/// `keep` stamps `last_clarified_at` on an
/// Outcome, first returning it to the list under review when the card's
/// earlier choice ([ProcessToHandlers.lastAction]) took it off that list, and
/// leaves a Capture in the Inbox;
/// `nextActionDialog` is a modifier on the `next` button (not a standalone
/// button) — it is on by default, so tapping Next opens [NextActionDialog]
/// before invoking the `next` mapping unless a callsite removes it via
/// [ProcessToHandlers.except]; `reclarify` is a non-routing entry that opens
/// the [ClarifyCard] sub-flow as a full-page route, distinct from
/// `nextActionDialog` because it renders its own button rather than modifying
/// an existing one.
enum ProcessAction {
  keep,
  next,
  waitingFor,
  someday,
  done,
  trash,
  completeCapture,
  nextActionDialog,
  reclarify,

  /// Defer the Outcome until a time, or with no date at all (issue #1234).
  ///
  /// A **modifier**, like [ProcessAction.nextActionDialog]: it never renders a
  /// button of its own. It is switched on by a callsite that puts it in
  /// [ProcessToHandlers.include], and it is what tapping `someday` then does
  /// there — the chooser opens instead of the plain Someday/Maybe route.
  ///
  /// It is the value reported when the **time** path commits. The
  /// Someday/Maybe path still reports [ProcessAction.someday], so a caller
  /// that records the verdict knows which of the two the user chose.
  deferUntilTime,

  /// Choose the Sublist the Outcome waits in (issues #1305 and #1521).
  ///
  /// A **modifier**, like [ProcessAction.nextActionDialog]: it never renders
  /// a button of its own. It is on by default, because every surface that
  /// sends an Outcome to Someday asks which Sublist: tapping `someday` — or
  /// choosing Someday/Maybe from Defer — opens the chooser when a Sublist
  /// exists, instead of the plain Someday/Maybe route.
  ///
  /// It is never reported: the route it commits is the Someday/Maybe route,
  /// so [ProcessAction.someday] is what a caller records. The Sublist the
  /// user picked rides on the routing write itself.
  chooseSublist,
}

/// Whether an action reported through [ProcessToHandlers.onAfterRoute] means a
/// **Capture** reached a verdict — the decision that ends its clarify act and
/// spends anything a surface was holding on its behalf (ADR-0023).
///
/// Read by [ClarifyCard] to decide whether the retained draft may be dropped.
/// `onAfterRoute` fires for every action the bar handles, including ones that
/// deliberately leave the Capture in the Inbox, so "the hook ran" is not the
/// same question as "the Capture is done with".
///
/// Where each answer comes from, in this file:
///
/// - `next`, `waitingFor`, `someday`, `done`, `trash` all reach [_commit]
///   unconditionally, notifying only when it reports the write landed, and its [CaptureSubject]
///   branch either mints an Outcome and stamps `clarified_at` or discards the
///   Capture outright. Verdicts.
/// - `completeCapture` stamps `clarified_at` and creates nothing. A verdict.
/// - `keep` is an explicit no-op on a [CaptureSubject] in [_keep] — "leave it
///   in the Inbox", `clarified_at` stays NULL. **Not** a verdict.
/// - `reclarify` throws on a [CaptureSubject]; it can never report one.
/// - `nextActionDialog` reaches [_commit] whenever it notifies. Its arms that
///   write nothing all return **without** notifying: cancel, a blank phrase
///   over a blank title, a promote whose planned row has vanished, and a
///   declined replace confirm. Every arm that notifies has committed a route.
///   A verdict.
///
/// `nextActionDialog` answered `false` until issue #689, and that was right
/// while it lasted: no Capture surface enabled the modifier, so the answer was
/// unexercised and the conservative one cost nothing. #689 enables it on the
/// clarify card and the n-m carve, which makes the answer load-bearing — and
/// `false` becomes the bug it was guarding against, in reverse.
/// [ClarifyCard._discardRetainedDraft] would not drop the retained draft for a
/// Capture that has just left the Inbox, and the card's `dispose` would stash
/// it straight back, leaking an entry until a ceremony reset.
///
/// `keep` stays conservative for the reason the asymmetry names: a false
/// negative leaks a store entry that a ceremony reset collects, while a false
/// positive throws away what the user typed on an item they have not finished
/// clarifying. Only one of those is a bug ADR-0023 exists to prevent.
///
/// Says nothing about the n-m carve, where the same destinations leave the
/// Capture in the Inbox ([CaptureSubject.completesClarification]): that surface
/// reports through `CaptureOutcomesSection` rather than the clarify card's own
/// bar, and the card is given only its two genuine verdicts.
extension ProcessActionEndsCaptureClarification on ProcessAction {
  bool get endsCaptureClarification => switch (this) {
    ProcessAction.next ||
    ProcessAction.waitingFor ||
    ProcessAction.someday ||
    ProcessAction.done ||
    ProcessAction.trash ||
    ProcessAction.completeCapture ||
    ProcessAction.nextActionDialog => true,
    // `deferUntilTime` is never reported on a Capture: it is only offered on
    // an Outcome, whose current Action it defers. `chooseSublist` is never
    // reported either: the route it commits is the Someday/Maybe route, which
    // is reported as `someday`.
    ProcessAction.keep ||
    ProcessAction.reclarify ||
    ProcessAction.deferUntilTime ||
    ProcessAction.chooseSublist => false,
  };
}

/// Co-located translation: callsites holding a [RoutingKind] from a session
/// record convert at the read site so the widget never sees [RoutingKind].
extension RoutingKindToProcessAction on RoutingKind {
  ProcessAction toProcessAction() => switch (this) {
    RoutingKind.nextAction => ProcessAction.next,
    RoutingKind.waitingFor => ProcessAction.waitingFor,
    RoutingKind.maybe => ProcessAction.someday,
    RoutingKind.done => ProcessAction.done,
    RoutingKind.trash => ProcessAction.trash,
  };
}

/// Inverse of [RoutingKindToProcessAction]. Callsites that need to persist a
/// routed [ProcessAction] as a [RoutingKind] (e.g. wizard step records) use
/// this to translate at the write site. [ProcessAction.keep] and
/// [ProcessAction.reclarify] have no [RoutingKind] equivalent and return
/// null (`reclarify` opens a sub-flow rather than committing a routing —
/// the inner card's own [ProcessToHandlers] performs any routing it
/// produces and the sub-flow result bubbles back as the routed action).
/// [ProcessAction.nextActionDialog] collapses onto [RoutingKind.nextAction]
/// (it's a UI modifier, not a distinct route). [ProcessAction.completeCapture]
/// also returns null: the n-m verdict picks no destination at all — the
/// Outcomes it leaves behind carry their own, already applied.
extension ProcessActionToRoutingKind on ProcessAction {
  RoutingKind? toRoutingKind() => switch (this) {
    ProcessAction.next ||
    ProcessAction.nextActionDialog =>
      RoutingKind.nextAction,
    // Deferring until a time leaves the Outcome on Next — only its Action
    // carries a gate — so the route it recorded is the Next route.
    ProcessAction.deferUntilTime => RoutingKind.nextAction,
    // Choosing a Sublist rides on the Someday/Maybe route: the Outcome ends
    // up on Someday/Maybe either way, and the Sublist is a link, not a route.
    ProcessAction.chooseSublist => RoutingKind.maybe,
    ProcessAction.waitingFor => RoutingKind.waitingFor,
    ProcessAction.someday => RoutingKind.maybe,
    ProcessAction.done => RoutingKind.done,
    ProcessAction.trash => RoutingKind.trash,
    ProcessAction.keep ||
    ProcessAction.reclarify ||
    ProcessAction.completeCapture => null,
  };
}

/// What a clarify card has collected for a Capture, across both grains.
///
/// A Capture carries only title and notes; due date and tags are *Outcome*
/// attributes with no column to live in until the Outcome exists (ADR-0006),
/// and the card holds them here so
/// [ClarificationService.clarifyCaptureToOutcome] can write them onto the
/// Outcome it mints, in the same transaction as the provenance link and the
/// stamp.
///
/// [action] is the other grain: the phrase plus the effort attributes that
/// belong to the *action of doing* (ADR-0001, issue #477). Its nullness is the
/// single answer to "is there an Action here at all?" — the card nulls the
/// whole draft on a blank title rather than carrying a blank phrase beside
/// live effort values.
class ClarifyDraft {
  const ClarifyDraft({
    required this.title,
    this.notes,
    this.dueDate,
    this.priority,
    this.tagIds = const <String>{},
    this.personTagHintIds = const <String>{},
    this.action,
  });

  /// The one assembly rule every clarify surface applies to its own field
  /// state, extracted so it is provable without pumping a widget.
  ///
  /// Three policies live here and nowhere else:
  ///
  /// - **Blank title nulls the whole [action].** A blank phrase beside live
  ///   effort values would claim an Action exists when none does.
  /// - **Person tags never travel in [tagIds].** Delegation is the orthogonal
  ///   axis and the Waiting For picker is the only thing that writes it, so a
  ///   person *hint* on the Capture is kept out of [tagIds] and carried apart
  ///   in [personTagHintIds], which only pre-selects that picker.
  /// - **[dueDate] is truncated to a calendar day.** The picker collects a
  ///   day; carrying its time component would make "due today" depend on the
  ///   moment the picker happened to open.
  ///
  /// [hintTags] are the Capture's tag hints — the source of both the person
  /// exclusion set and, when [draftTagIds] is null, the tags themselves.
  /// [draftTagIds] is the synchronously maintained draft a surface with
  /// editable pickers keeps (the DAO writes those pickers fire are
  /// `unawaited`, so the hint stream is a frame behind a user who taps a
  /// destination immediately after touching a tag). A surface that renders no
  /// pickers has no such draft and passes null.
  static ClarifyDraft assemble({
    required String title,
    required String notes,
    required DateTime? dueDate,
    required OutcomePriority? priority,
    required List<Tag> hintTags,
    required Set<String>? draftTagIds,
    required String? energyLevel,
    required int? timeEstimateMinutes,
    required ActionPlaceDraft? place,
    required ActionTimeDraft? time,
  }) {
    final trimmedTitle = title.trim();
    final trimmedNotes = notes.trim();
    final personHintIds = {
      for (final t in hintTags)
        if (t.type == 'person') t.id,
    };
    return ClarifyDraft(
      title: trimmedTitle,
      notes: trimmedNotes.isEmpty ? null : trimmedNotes,
      dueDate: dueDate != null
          ? DateTime(dueDate.year, dueDate.month, dueDate.day)
          : null,
      // The Priority rides the Outcome, not the Action: it says how much the
      // Outcome matters, which no Action replacement inherits.
      priority: priority,
      tagIds: {
        for (final id in draftTagIds ?? {for (final t in hintTags) t.id})
          if (!personHintIds.contains(id)) id,
      },
      personTagHintIds: personHintIds,
      // Title-as-action coupling: a Capture is by definition a first
      // clarification, so there is no deliberate phrase to clobber and the
      // title always mirrors. applyRouting consumes the phrase only for Next
      // and Waiting For, so the other destinations are unaffected — but the
      // effort values travel to the Outcome columns either way (D3).
      //
      // The Place rides the same Action grain: it says where the step
      // happens, so it belongs to the Action rather than to the Outcome. The
      // time (when it can be done) rides it for the same reason.
      // A blank title nulls the whole Action and the Place with it — the
      // destinations that mint an Action are disabled while the title is
      // blank, so no chosen Place is lost.
      action: trimmedTitle.isEmpty
          ? null
          : ActionDraft(
              text: trimmedTitle,
              energyLevel: energyLevel,
              timeEstimateMinutes: timeEstimateMinutes,
              place: place,
              time: time,
            ),
    );
  }

  /// The Action to write, reconciling this draft with a phrase the next-action
  /// dialog (or the guided flow's next-action question) collected.
  ///
  /// The phrase wins over the card's title mirror, but only the *phrase*: the
  /// effort attributes the draft collected ride through, which a bare
  /// `actionText ?? action?.text` would drop. The Place and time ride too —
  /// `copyWith` keeps them, so the Action the clarify writes carries what the
  /// draft collected. A null or empty [actionText] leaves [action] as it is.
  ActionDraft? withActionPhrase(String? actionText) {
    if (actionText == null || actionText.isEmpty) return action;
    return action?.copyWith(text: actionText) ?? ActionDraft(text: actionText);
  }

  final String title;
  final String? notes;
  final DateTime? dueDate;

  /// The Priority the new Outcome carries, or null when the user picked none.
  final OutcomePriority? priority;

  /// Non-person tags (context / project) to attach to the new Outcome. Person
  /// tags travel separately — the Waiting For picker supplies them.
  final Set<String> tagIds;

  /// Person-typed tag hints on the Capture. Never attached as plain tags; they
  /// only seed the Waiting For picker's initial selection, and the delegates
  /// are written by the routing transaction once the user confirms it.
  final Set<String> personTagHintIds;

  /// The Action the card describes, or null when it describes none.
  ///
  /// The clarify card owns the policy that fills it (the title-as-action
  /// mirror, so a freshly clarified row never lands on the Next list
  /// actionless). On a Capture the [ProcessAction.nextActionDialog] modifier
  /// both *seeds* its dialog from this phrase and overrides it with whatever
  /// the user saves — so the mirror is now the proposal and the fallback
  /// rather than the only path (issue #689). Energy and estimate ride along
  /// and, on an Actionless destination, land on the Outcome columns as draft
  /// (D3).
  final ActionDraft? action;
}

/// What a [ProcessToHandlers] bar is clarifying — the two shapes of ADR-0006.
///
/// The distinction is not cosmetic: it selects an entirely different write.
/// Re-clarifying an [OutcomeSubject] edits one `todos` row in place, while
/// clarifying a [CaptureSubject] *creates* an Outcome, links it back to the
/// Capture (`capture_outcomes` provenance) and stamps `captures.clarified_at`.
sealed class ClarifySubject {
  const ClarifySubject();

  /// Row id of the subject — an Outcome id or a Capture id.
  String get id;

  /// Current title, for dialog copy and (on a Capture) the new Outcome.
  String get title;

  /// Text of the subject's current Action, if any. Always null for a Capture:
  /// no Outcome exists yet to carry one.
  String? get currentActionText;
}

/// An existing Outcome being re-clarified — the review surfaces.
///
/// [currentActionText] is supplied by the callsite rather than derived from
/// [todo]: the current Action is an entity in `actions`, not a column on the
/// Outcome (ADR-0001 story 3), and each surface already has it in the snapshot
/// it loaded. Pass null when the Outcome is Actionless (or when the callsite
/// genuinely has nothing to prefill).
///
/// [stopsActionAtLimitId] names the Action to close as **stopped at its
/// Timeboxed limit** when the verdict commits (issue #49). The stop rides the
/// verdict's own write, so dismissing the sheet writes nothing and the Action
/// stays current.
final class OutcomeSubject extends ClarifySubject {
  const OutcomeSubject(
    this.todo, {
    this.currentActionText,
    this.stopsActionAtLimitId,
  });

  final Todo todo;

  @override
  String get id => todo.id;

  @override
  String get title => todo.title;

  @override
  final String? currentActionText;

  /// The Action to close at its limit, or null to leave the Outcome's Action
  /// alone (issue #49).
  final String? stopsActionAtLimitId;
}

/// An Inbox Capture being clarified for the first time.
///
/// [draft] is a callback, not a value: the clarify card's title and notes live
/// in [TextEditingController]s that do not rebuild the widget on every
/// keystroke, so a draft snapshotted at build time would be stale by the time
/// the user taps a destination. It is read at tap time instead.
final class CaptureSubject extends ClarifySubject {
  const CaptureSubject({
    required this.capture,
    required this.draft,
    this.completesClarification = true,
    this.onOutcomeCarved,
  });

  final Capture capture;
  final ClarifyDraft Function() draft;

  /// Told the id of the Outcome an n-m route carved, as soon as it is written.
  /// The id comes from the write, so an Outcome linked to the Capture by
  /// anything else meanwhile is never taken for this one.
  final ValueChanged<String>? onOutcomeCarved;

  /// Whether routing this Capture *ends* its clarify act.
  ///
  /// The one parameter separating the two clarify modes (CONTEXT.md § GTD
  /// Core). In 1-1 mode it is true: the first destination creates the Outcome,
  /// links it and stamps `clarified_at` in one shot, so routing is the
  /// clarification. In n-m mode it is false: routing carves *one* Outcome out
  /// of a Capture that may yield several, leaving the Capture in the Inbox
  /// until the user's own verdict ([ProcessAction.completeCapture] or
  /// [ProcessAction.trash]) ends it.
  ///
  /// A flag rather than a second subject type on purpose: both modes route the
  /// same draft to the same destinations through this one widget, and only the
  /// stamp differs.
  final bool completesClarification;

  @override
  String get id => capture.id;

  @override
  String get title => draft().title;

  @override
  String? get currentActionText => null;
}

/// Default actions (and modifiers) active when neither
/// [ProcessToHandlers.include] nor [ProcessToHandlers.except] override the
/// set. `nextActionDialog` and `chooseSublist` are in here as default-on
/// modifiers: unless a callsite opts out via `except`, promoting to Next
/// captures a phrase, and going to Someday asks which Sublist.
const _kDefaultActions = <ProcessAction>{
  ProcessAction.next,
  ProcessAction.waitingFor,
  ProcessAction.someday,
  ProcessAction.done,
  ProcessAction.trash,
  ProcessAction.nextActionDialog,
  ProcessAction.chooseSublist,
};

/// Button-rendering order for the action bar. Modifier-only actions
/// (`nextActionDialog`) don't render their own button. `reclarify` sits
/// next to `keep` because both are "soft" non-routing entries — `keep`
/// stays put, `reclarify` opens the sub-flow.
const _kRenderOrder = <ProcessAction>[
  ProcessAction.keep,
  ProcessAction.reclarify,
  ProcessAction.next,
  ProcessAction.waitingFor,
  ProcessAction.someday,
  ProcessAction.done,
  ProcessAction.completeCapture,
  ProcessAction.trash,
];

/// Default user-visible labels for each renderable action, on an
/// [OutcomeSubject].
///
/// The five destinations are deliberately absent: they read from the one
/// routing-destination table ([RoutingKindDestinationStyle.destinationStyle]),
/// so this bar cannot drift from the other pickers. [_kCaptureLabels]
/// overrides the ones that read differently on a Capture.
const _kDefaultLabels = <ProcessAction, String>{
  ProcessAction.keep: 'Keep',
  ProcessAction.reclarify: 'Re-clarify…',
  ProcessAction.completeCapture: 'Done with this Capture',
};

/// Capture-side label overrides, applied over [_kDefaultLabels] when the
/// subject is a [CaptureSubject].
///
/// Two actions have a canonical name that depends on the subject.
///
/// `trash` is the zero-Outcome **Discard** verdict
/// ([ClarificationService.discardCapture]): nothing is created, so nothing ever
/// reaches the **Trash** List (CONTEXT.md) and "Trash" would name a
/// destination the item never arrives at. On an Outcome it does set
/// `Intent = trash`, and the List is real.
///
/// `done` is the **Already done** destination (#1068): a Capture that is
/// already finished becomes a completed Outcome. On an Outcome it completes a
/// row that already exists, so plain "Done" names it. On a Capture the name
/// has to say that the *Capture* was already done — it must not read like the
/// n-m verdict "Done with this Capture", which ends the Capture and creates
/// nothing.
const _kCaptureLabels = <ProcessAction, String>{
  ProcessAction.done: 'Already done',
  ProcessAction.trash: 'Discard Capture',
};

/// Shown when a routing write throws. One message for every surface: the bar
/// owns the tap handler, so this is the only place a callsite could learn the
/// write failed.
const _kWriteFailedMessage = 'Operation failed. Please try again.';

/// Shown when the routing write landed but the callsite's [onAfterRoute] hook
/// threw. Deliberately distinct from [_kWriteFailedMessage]: "please try
/// again" would be wrong advice — the route is already committed.
const _kAfterRouteFailedMessage =
    'Saved, but finishing up failed. Some details may not have been updated.';

const _kDefaultIcons = <ProcessAction, IconData>{
  // `keep` is intentionally distinct from `next` so it doesn't collide
  // visually with the filled `Icons.check_circle` overlay drawn on the
  // `isPreviouslySelected` button — and so a future callsite surfacing
  // both (Keep + Next) reads unambiguously.
  ProcessAction.keep: Icons.bookmark_outline,
  ProcessAction.reclarify: Symbols.sweep,
  ProcessAction.completeCapture: Icons.task_alt_outlined,
};

const _kDefaultColors = <ProcessAction, Color>{
  ProcessAction.keep: Color(0xFF2563EB),
  ProcessAction.reclarify: Color(0xFF6B7280),
  // Deliberately the same green as `done`: both mean the same thing at
  // Capture scope — this is finished.
  ProcessAction.completeCapture: Color(0xFF16A34A),
};

class ProcessToHandlers extends ConsumerStatefulWidget {
  const ProcessToHandlers({
    super.key,
    required this.subject,
    this.include = const <ProcessAction>{},
    this.except = const <ProcessAction>{},
    this.disabled = const <ProcessAction>{},
    this.labels = const <ProcessAction, String>{},
    this.lastAction,
    this.onAfterRoute,
    this.onProcessingChanged,
    this.isHostLocked,
    this.liveTitle,
    this.titleAsActionOnWaitingFor = false,
    this.afterSomeday,
  });

  /// The Capture or Outcome this bar clarifies — selects the write path.
  final ClarifySubject subject;

  /// Surfaces non-default actions (e.g. `keep`). The `nextActionDialog`
  /// modifier is on by default — remove it via [except], don't add it here.
  final Set<ProcessAction> include;

  /// Hides default actions, including the default-on `nextActionDialog`
  /// modifier — add `nextActionDialog` here to make Next route immediately
  /// without opening [NextActionDialog].
  final Set<ProcessAction> except;

  /// Renders these actions but disables their tap. Parent-owned validation
  /// (e.g. inbox card disables routes while title is empty).
  final Set<ProcessAction> disabled;

  /// Per-callsite label overrides keyed by [ProcessAction].
  ///
  /// **Use sparingly.** The default labels are the canonical vocabulary; the
  /// whole point of this widget is to collapse the pre-extraction drift
  /// ("Done (discard)"/"Trash", "Maybe"/"Send to Someday"/"Move to Maybe",
  /// "Promote to Next Action(s)"/"Next") into one set of names. Note that
  /// "Discard" is *not* drift: it is the canonical Capture-side name for
  /// `trash`, resolved automatically from the subject (see
  /// [_kCaptureLabels]). An override
  /// is only justified when the surface needs context the canonical label
  /// can't carry — e.g. `keep` becoming "Still waiting" / "Still relevant" /
  /// "Keep on Someday" because plain "Keep" is ambiguous, or `next` becoming
  /// "Update next action…" to signal that [ProcessAction.nextActionDialog]
  /// is included and the button opens a dialog. The review ceremonies do not
  /// spell those out per callsite: they take them from the shared
  /// `reviewChoiceLabels` map (widgets/review_choice_labels.dart), so the same
  /// choice cannot read differently in two ceremonies.
  ///
  /// Verb-prefixed synonyms of a canonical destination ("Promote to Next",
  /// "Send to Someday", "Mark done") are drift, not context — drop them.
  final Map<ProcessAction, String> labels;

  /// The action most recently applied to this item — drives the
  /// "previously selected" affordance on the matching button.
  final ProcessAction? lastAction;

  /// Called once after a successful write (or after `keep` stamps
  /// `last_clarified_at`). Not called when the user cancels a sub-dialog.
  ///
  /// Callsites that want to couple a route to an Action write (e.g.
  /// inbox-clarify treating the title as the next action) own that write
  /// here — the routing call itself is intent-only for plain
  /// `next` / `waitingFor`, and only the [ProcessAction.nextActionDialog]
  /// modifier writes an Action from inside the widget.
  final Future<void> Function(ProcessAction)? onAfterRoute;

  /// Notified with `true` when a tap begins its write and `false` once it
  /// settles — the same in-flight state that disables this bar's own buttons.
  ///
  /// For callsites that render their own affordances *beside* the bar and must
  /// disable them in step. The standalone clarify screen's app-bar back arrow
  /// and its platform-back guard are the motivating case: they shut during a
  /// write, because leaving mid-write gives a failure nowhere to report.
  ///
  /// The closing `false` fires even when this bar has since unmounted — a
  /// parent that outlives it (conditional rendering, or an [onAfterRoute] that
  /// navigates) would otherwise stay latched on. **Callsites must therefore
  /// guard their own `setState` with a `mounted` check.**
  final ValueChanged<bool>? onProcessingChanged;

  /// A lock the host holds over this bar's whole area, read at the moment an
  /// action runs rather than at build. Null when the host holds none.
  ///
  /// A host that blocks the pointer (`IgnorePointer`) stops only *new* hit
  /// tests: a tap whose finger went down before the lock was taken still
  /// delivers its release to the button it landed on. Reading the lock here is
  /// what makes such a tap a no-op, so nothing starts beside whatever the host
  /// is saving. The host gives it back by returning false.
  final bool Function()? isHostLocked;

  /// Live title source for a host that edits an [OutcomeSubject]'s title in an
  /// **unsaved** controller (the re-clarify [ClarifyCard]).
  ///
  /// [subject.title] is the DB row, and a `TextEditingController` edit does not
  /// rebuild the subject — so an edited-but-unsaved title would otherwise show
  /// stale in [NextActionDialog] and, worse, be the value a blank-save mirrors
  /// as the current Action. Awaited at the top of [_nextWithDialog]; the result
  /// feeds both the dialog display and the blank-save title fallback. Every
  /// other host leaves this null and falls back to [subject.title], which is
  /// never stale there.
  final Future<String?> Function()? liveTitle;

  /// Whether routing an Outcome to Waiting For lets its title stand in as the
  /// current Action while it is Actionless (the title-as-action fallback), in
  /// the same transaction as the route (#709). Only the ClarifyCard sets this;
  /// the review-step Waiting For button stays intent-only.
  final bool titleAsActionOnWaitingFor;

  /// A button the host owns, drawn just after Someday's place in the order —
  /// whether or not Someday itself is shown. Null draws nothing.
  ///
  /// The bar owns the order, so a host that wants its own button *among* the
  /// destinations has to hand it over rather than draw it beside the bar:
  /// "Make it a Habit" belongs between Someday and the closing verdict
  /// (#1066), and only the bar can put it there.
  ///
  /// The host keeps the button and everything about it — its label, its
  /// enabled rule, what it does. The bar only decides where it sits, and
  /// shuts it while the bar is writing — by pointer and by keyboard alike —
  /// so a host-owned button cannot be pressed into a write the bar has
  /// already made.
  final Widget? afterSomeday;

  @override
  ConsumerState<ProcessToHandlers> createState() => _ProcessToHandlersState();
}

/// What replacing the Outcome's current Action amounts to.
///
/// Three answers, not two: "there was nothing to replace" and "the user said
/// no" both leave the write with no id to supersede, but only the second one
/// means nothing is written. Keeping them apart is what stops a declined
/// confirm from being read as permission to proceed.
sealed class _ReplaceOutcome {
  const _ReplaceOutcome();
}

/// There is no current Action to replace, so the write may simply proceed.
final class _NoCurrentAction extends _ReplaceOutcome {
  const _NoCurrentAction();
}

/// The user confirmed replacing the current Action [currentActionId].
final class _ReplaceConfirmed extends _ReplaceOutcome {
  const _ReplaceConfirmed(this.currentActionId);

  final String currentActionId;
}

/// The user declined: nothing is written and the item stays unresolved.
final class _ReplaceDeclined extends _ReplaceOutcome {
  const _ReplaceDeclined();
}

class _ProcessToHandlersState extends ConsumerState<ProcessToHandlers> {
  bool _processing = false;

  /// Cached result of [_computeResolvedActions]: the default actions plus
  /// [ProcessToHandlers.include], minus [ProcessToHandlers.except]. Recomputed
  /// only when `include` / `except` change (see [didUpdateWidget]) so build
  /// doesn't reallocate the set on every frame.
  late Set<ProcessAction> _resolvedActions;

  /// Per Outcome id, whether the user knows it is done. A move that would
  /// reopen an Outcome the user does not know is done is refused (#1568). Kept
  /// by id so the answer follows the Outcome being written, not the one the bar
  /// shows by then.
  final Map<String, bool> _knownDoneByOutcomeId = {};

  @override
  void initState() {
    super.initState();
    _resolvedActions = _computeResolvedActions();
    _rememberFirstSight();
  }

  /// Records what the user knows about the subject, the first time the bar is
  /// given it: shown done, or marked done from this card (a review's copy of
  /// the Outcome still reads not done after Done then Back).
  ///
  /// `putIfAbsent`, so that a later live update does not change the answer: a
  /// completion arriving from elsewhere is not one the user has seen.
  void _rememberFirstSight() {
    final subject = widget.subject;
    if (subject is! OutcomeSubject) return;
    _knownDoneByOutcomeId.putIfAbsent(
      subject.id,
      () =>
          subject.todo.doneAt != null ||
          widget.lastAction == ProcessAction.done,
    );
  }

  /// Whether a move of this Outcome must be refused if it turns out to be done.
  bool _refuseIfDone(String outcomeId) =>
      !(_knownDoneByOutcomeId[outcomeId] ?? false);

  /// Keeps the record in step with a route the user chose here. Trash leaves
  /// the completion as it was, so it changes nothing.
  void _rememberLandedRoute(String outcomeId, RoutingKind to) {
    if (to == RoutingKind.trash) return;
    _knownDoneByOutcomeId[outcomeId] = to == RoutingKind.done;
  }

  @override
  void didUpdateWidget(ProcessToHandlers oldWidget) {
    super.didUpdateWidget(oldWidget);
    _rememberFirstSight();
    if (!setEquals(oldWidget.include, widget.include) ||
        !setEquals(oldWidget.except, widget.except)) {
      _resolvedActions = _computeResolvedActions();
    }
  }

  /// The default actions plus [ProcessToHandlers.include], minus
  /// [ProcessToHandlers.except]. Includes `nextActionDialog` when active.
  Set<ProcessAction> _computeResolvedActions() =>
      <ProcessAction>{..._kDefaultActions, ...widget.include}
        ..removeAll(widget.except);

  /// Renderable buttons: the resolved set minus modifier-only actions.
  /// `nextActionDialog`, `deferUntilTime` and `chooseSublist` never render
  /// their own button.
  /// Returns a fresh copy so the cached [_resolvedActions] set is never
  /// mutated.
  Set<ProcessAction> _renderableActions() =>
      Set<ProcessAction>.of(_resolvedActions)
        ..remove(ProcessAction.nextActionDialog)
        ..remove(ProcessAction.deferUntilTime)
        ..remove(ProcessAction.chooseSublist);

  /// Whether the `nextActionDialog` modifier is active for this callsite —
  /// on by default, removed via [ProcessToHandlers.except]. When active,
  /// tapping Next opens [NextActionDialog] before routing.
  bool _dialogModifierActive() =>
      _resolvedActions.contains(ProcessAction.nextActionDialog);

  Future<void> _runOnce(Future<void> Function() action) async {
    if (_processing) return;
    // Read live, before any state changes: the tap that reaches here may have
    // begun before the host took its lock.
    if (widget.isHostLocked?.call() ?? false) return;
    setState(() => _processing = true);
    widget.onProcessingChanged?.call(true);
    try {
      await action();
    } on OutcomeAlreadyDoneException {
      _report(kOutcomeAlreadyDoneMessage);
    } catch (e) {
      // This widget owns the tap handler, so no callsite can wrap the write in
      // its own try/catch — an uncaught failure here escapes as an unhandled
      // async error and the tap silently does nothing. Report it instead.
      // [onAfterRoute] is deliberately not reached: the write did not land, so
      // advancing a cursor or recording a routing would be a lie.
      //
      // Only *write* failures reach here: [_notifyAfterRoute] handles the
      // callback separately, so this message never claims a landed write
      // failed.
      _report(
          isStaleFollowUp(e) ? kOutcomeChangedMessage : _kWriteFailedMessage);
    } finally {
      if (mounted) setState(() => _processing = false);
      widget.onProcessingChanged?.call(false);
    }
  }

  /// Invokes the callsite's [ProcessToHandlers.onAfterRoute] hook behind its
  /// own error boundary.
  ///
  /// The routing write has already landed by the time this runs, so a failing
  /// hook must not surface as [_kWriteFailedMessage]: that would invite the
  /// user to retry a write that actually succeeded. The hook's own failure is
  /// still reported — swallowing it silently is what left callsite bookkeeping
  /// (cursor advance, text flush) failing invisibly.
  Future<void> _notifyAfterRoute(ProcessAction action) async {
    try {
      await widget.onAfterRoute?.call(action);
    } catch (_) {
      _report(_kAfterRouteFailedMessage);
    }
  }

  /// Reports [action] for [tapped], unless the host has since given the bar
  /// another item: its [ProcessToHandlers.onAfterRoute] would advance that one.
  Future<void> _notifyIfStillShown(
    ClarifySubject tapped,
    ProcessAction action,
  ) async {
    if (widget.subject.id != tapped.id) return;
    await _notifyAfterRoute(action);
  }

  void _report(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// The canonical label for [a] against the current subject — the
  /// [_kCaptureLabels] override on a Capture, else this bar's own entry, else
  /// the routing-destination table.
  String _labelFor(ProcessAction a) {
    final captureLabel =
        widget.subject is CaptureSubject ? _kCaptureLabels[a] : null;
    if (captureLabel != null) return captureLabel;
    final ownLabel = _kDefaultLabels[a];
    if (ownLabel != null) return ownLabel;
    return _destinationStyleFor(a)!.label;
  }

  /// The routing-destination table's entry for [a] — null for an action that
  /// is not a destination (Keep, Re-clarify…, the Capture verdict).
  RoutingDestinationStyle? _destinationStyleFor(ProcessAction a) =>
      a.toRoutingKind()?.destinationStyle;

  Future<void> _onTap(ProcessAction action) async {
    switch (action) {
      case ProcessAction.keep:
        await _runOnce(() => _keep(widget.subject));
      case ProcessAction.reclarify:
        await _runOnce(_reclarify);
      case ProcessAction.next:
        if (_dialogModifierActive()) {
          await _runOnce(_nextWithDialog);
        } else {
          await _runOnce(_next);
        }
      case ProcessAction.waitingFor:
        await _runOnce(_waitingFor);
      case ProcessAction.someday:
        // A callsite that opts into `deferUntilTime` means "Defer" by this
        // button, and Defer is a choice: until a time, or with no date at all.
        await _runOnce(
          _resolvedActions.contains(ProcessAction.deferUntilTime)
              ? _defer
              : () => _someday(widget.subject),
        );
      case ProcessAction.done:
        await _runOnce(() => _route(ProcessAction.done));
      case ProcessAction.trash:
        await _runOnce(() => _route(ProcessAction.trash));
      case ProcessAction.completeCapture:
        await _runOnce(_completeCapture);
      case ProcessAction.nextActionDialog:
        // Modifier — never rendered as a standalone button. Defensive no-op.
        return;
      case ProcessAction.deferUntilTime:
        // Modifier — never rendered as a standalone button either: the Defer
        // path is reached through `someday`, above. Defensive no-op.
        return;
      case ProcessAction.chooseSublist:
        // Modifier — never rendered as a standalone button either: the
        // Sublist chooser is reached through `someday`, above. Defensive
        // no-op.
        return;
    }
  }

  ClarificationService get _clarification =>
      ref.read(clarificationServiceProvider);

  /// Snapshot read of whether the subject still exists. Used only
  /// where no write is involved: the navigation guard in [_reclarify]. It is **not** a write guard — the
  /// row can vanish right after it returns. Routing writes check inside their
  /// own transaction and report whether they landed ([_commit]), and
  /// [onAfterRoute] (which advances the snapshot cursor and records a routing
  /// record) fires only for a write that landed.
  Future<bool> _subjectExists() => switch (widget.subject) {
    OutcomeSubject(:final todo) => _clarification.exists(todo.id),
    CaptureSubject(:final capture) => _clarification.captureExists(capture.id),
  };

  /// Commits the routing verdict [to] against the subject.
  ///
  /// [clarification] and [userId] are for a caller that resolved them at its
  /// tap, because the bar may have unmounted since and `ref` with it.
  ///
  /// For an [OutcomeSubject] this edits the existing `todos` row in place.
  /// For a [CaptureSubject] it creates the Outcome the draft describes, links
  /// it back to the Capture as provenance and stamps `clarified_at` — except
  /// for Trash, which is the zero-Outcome discard: it stamps and creates
  /// nothing (ADR-0006).
  ///
  /// [subject] is for a verdict that was tapped before a sheet: the host may
  /// have given the bar another subject since. It defaults to the current one.
  ///
  /// Returns whether the write landed. `false` means the subject vanished from
  /// local storage and nothing was written; callers return without notifying.
  /// Any other failure still throws to [_runOnce].
  Future<bool> _commit(
    RoutingKind to, {
    String? actionText,
    String? actionTextIfActionless,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    ShownFollowUp? shownFollowUp,
    SublistChoice? sublist,
    ClarificationService? clarification,
    String? userId,
    ClarifySubject? subject,
  }) async {
    final service = clarification ?? _clarification;
    String author() => userId ?? ref.read(currentUserIdProvider);
    final target = subject ?? widget.subject;
    switch (target) {
      case OutcomeSubject(:final todo, :final stopsActionAtLimitId):
        final landed = await service.clarifyToOutcome(
          todo.id,
          to: to,
          actionText: actionText,
          actionTextIfActionless: actionTextIfActionless,
          stopAtLimitActionId: stopsActionAtLimitId,
          personTagIds: personTagIds,
          followUp: followUp,
          shownFollowUp: shownFollowUp,
          sublist: sublist,
          // The Sublist link is authored like the Person tags are, so the
          // user id has to be there when one of them is written.
          userId: (personTagIds != null || sublist != null) ? author() : null,
          refuseIfDone: _refuseIfDone(todo.id),
        );
        if (landed) _rememberLandedRoute(todo.id, to);
        return landed;
      case CaptureSubject(:final capture, :final draft):
        if (to == RoutingKind.trash) {
          return _captureLanded(() => service.discardCapture(capture.id));
        }
        final d = draft();
        if (!target.completesClarification) {
          // n-m: carve one Outcome out of the Capture and leave the Capture in
          // the Inbox. Same draft, same destination — only the stamp differs
          // (see [CaptureSubject.completesClarification]).
          return _captureLanded(() async {
            final outcomeId = await service.carveOutcome(
              capture.id,
              userId: author(),
              title: d.title,
              to: to,
              notes: d.notes,
              dueDate: d.dueDate,
              priority: d.priority,
              action: d.withActionPhrase(actionText),
              personTagIds: personTagIds,
              followUp: followUp,
              tagIds: d.tagIds,
              sublist: sublist,
            );
            target.onOutcomeCarved?.call(outcomeId);
          });
        }
        return _captureLanded(
          () => service.clarifyCaptureToOutcome(
            capture.id,
            to: to,
            userId: author(),
            title: d.title,
            notes: d.notes,
            dueDate: d.dueDate,
            priority: d.priority,
            action: d.withActionPhrase(actionText),
            personTagIds: personTagIds,
            followUp: followUp,
            tagIds: d.tagIds,
            sublist: sublist,
          ),
        );
    }
  }

  /// Runs a Capture write and reports whether it landed. Capture writes check
  /// for the Capture inside their transaction and throw
  /// [CaptureNotFoundError] (rolling back) when it is gone, because the focus
  /// session's inbox flow relies on that throw; here that one error means "did
  /// not land". Every other exception propagates.
  Future<bool> _captureLanded(Future<void> Function() write) async {
    try {
      await write();
      return true;
    } on CaptureNotFoundError {
      return false;
    }
  }

  /// Keeps [subject], the item the user was looking at when they chose to.
  Future<void> _keep(ClarifySubject subject) async {
    switch (subject) {
      case OutcomeSubject(:final todo):
        // The subject is the card's snapshot, taken before any choice, so its
        // intent names the list under review.
        final reviewed = todo.intent == 'maybe'
            ? RoutingKind.maybe
            : RoutingKind.nextAction;
        final landed = _movedOff(reviewed)
            ? await _clarification.restoreToReviewedList(todo.id, to: reviewed)
            : await _clarification.stampClarified(todo.id);
        if (!landed) return;
      case CaptureSubject(:final capture):
        // "Keep" on a Capture means leave it in the Inbox: the clarify act is
        // not complete, so `clarified_at` must stay NULL. Stamping here would
        // clear the item from the Inbox without producing either an Outcome or
        // a discard verdict — the one outcome the split exists to prevent.
        // Nothing is written, so no write can report the Capture gone; this
        // is the one snapshot read that stands in for it.
        if (!await _clarification.captureExists(capture.id)) return;
    }
    await _notifyIfStillShown(subject, ProcessAction.keep);
  }

  /// Whether the card's earlier choice took the Outcome off the [reviewed]
  /// list (Next or Someday/Maybe).
  bool _movedOff(RoutingKind reviewed) =>
      switch (widget.lastAction?.toRoutingKind()) {
        null => false,
        RoutingKind.done || RoutingKind.trash => true,
        RoutingKind.maybe => reviewed != RoutingKind.maybe,
        RoutingKind.nextAction ||
        RoutingKind.waitingFor => reviewed == RoutingKind.maybe,
      };

  /// Opens the [ClarifyCard] sub-flow as a full-page route. The pushed
  /// card owns its own [ProcessToHandlers], so any routing performed
  /// inside is committed by that inner widget — this outer call only
  /// bubbles the chosen action through [onAfterRoute] for callsite
  /// bookkeeping (record routing, advance cursor). Backing out without
  /// routing maps to [ProcessAction.keep] so the review step advances
  /// without recording a routing.
  Future<void> _reclarify() async {
    final subject = widget.subject;
    if (subject is! OutcomeSubject) {
      // Re-clarify is a review-surface entry: it re-opens a card on an Outcome
      // that was already clarified once. A Capture has never been clarified,
      // so there is nothing to re-open — its first pass through the card *is*
      // the clarification. No inbox callsite includes this action; reaching
      // here means a callsite was miswired, so fail loudly.
      throw UnsupportedError(
        'ProcessAction.reclarify applies to an Outcome, not a Capture',
      );
    }
    // Navigation guard, not a write guard: do not open a card on a vanished
    // Outcome. The inner bar's own routing write decides whether anything
    // lands, and only a landed write fires its `onAfterRoute`.
    if (!await _subjectExists()) return;
    if (!mounted) return;
    final routed = await Navigator.of(context).push<ProcessAction>(
      MaterialPageRoute<ProcessAction>(
        builder: (_) => ReclarifyRoute(todoId: subject.todo.id),
      ),
    );
    if (!mounted) return;
    if (routed == null) {
      await _keep(subject);
      return;
    }
    await _notifyIfStillShown(subject, routed);
  }

  /// The n-m surface's completing verdict: stamp `clarified_at`, create
  /// nothing.
  ///
  /// Every Outcome this Capture yields was already carved and routed by the
  /// New Outcome form, so there is no draft left to mint and no destination to
  /// apply — which is why this is not a [RoutingKind] and reports no routing a
  /// ceremony could record.
  Future<void> _completeCapture() async {
    final subject = widget.subject;
    if (subject is! CaptureSubject) {
      // Only a Capture has a clarify act to complete; an Outcome's equivalent
      // is `done`, which is a routing. A callsite offering this on an Outcome
      // is miswired, so fail loudly rather than silently doing nothing.
      throw UnsupportedError(
        'ProcessAction.completeCapture applies to a Capture, not an Outcome',
      );
    }
    final landed = await _captureLanded(
      () => _clarification.completeCaptureClarification(subject.capture.id),
    );
    if (!landed) return;
    await _notifyAfterRoute(ProcessAction.completeCapture);
  }

  Future<void> _next() async {
    if (!await _commit(RoutingKind.nextAction)) return;
    await _notifyAfterRoute(ProcessAction.next);
  }

  /// Next + the [ProcessAction.nextActionDialog] modifier: the site that offers
  /// the Outcome's planned queue (issue #723), promotes a chosen one, and — for
  /// a new phrase — applies the **title-as-action fallback** (issue #691).
  ///
  /// The dialog's *type* keeps three outcomes apart. Cancel resolves to `null`
  /// (button, barrier tap, system back) and exits before any write or
  /// [_notifyAfterRoute] — the whole of "cancel leaves the item unresolved".
  /// [NextActionPhrase] carries a typed phrase (an empty one is the blank-save
  /// fallback). [NextActionPromote] carries the id of an already-queued planned
  /// Action to promote. Every arm that notifies has committed a route; the arms
  /// that write nothing (cancel, blank phrase over a blank title, a promote
  /// whose row vanished, a declined replace confirm) return without notifying.
  Future<void> _nextWithDialog() async {
    // Held from the tap: the host may give the bar another item while a sheet
    // is open.
    final subject = _frozen(widget.subject);

    // The live title for a host whose title is edited in an unsaved controller
    // (ClarifyCard), else the subject's DB title. Read up front so both the
    // dialog display and the blank-save fallback use the edited value — the
    // mirror is Actionless-guarded, so it cannot be corrected after the fact
    // (issue #723 §6).
    final title = (await widget.liveTitle?.call()) ?? subject.title;
    if (!mounted) return;

    // The planned queue is offered for one-tap promotion. Loaded only for an
    // Outcome: a Capture has no Outcome yet, so no queue (ADR-0006).
    final planned = switch (subject) {
      OutcomeSubject(:final todo) => await _clarification.getPlannedActions(
        todo.id,
      ),
      CaptureSubject() => const <Action>[],
    };
    if (!mounted) return;

    // The seed is per-subject, because the two shapes hold their phrase in
    // different places (issue #689). On an Outcome it is the current Action's
    // text (edit-existing). On a Capture there is no Outcome yet, so the
    // proposal lives in the draft's title mirror, read here at open time.
    final seed = switch (subject) {
      OutcomeSubject() => subject.currentActionText ?? '',
      CaptureSubject(:final draft) => draft().action?.text ?? '',
    };
    final result = await showNextActionDialog(
      context,
      initial: seed,
      // Asked of the subject, not inferred from the seed being non-empty: a
      // Capture's seed is a proposal for an Action that does not exist yet, so
      // a prefilled field there must still read "Set", not "Update".
      editingExistingAction: (subject.currentActionText ?? '').isNotEmpty,
      taskTitle: title,
      plannedActions: [for (final a in planned) (id: a.id, text: a.actionText)],
    );
    if (result == null) return; // user cancelled
    if (!mounted) return;

    switch (result) {
      case NextActionPromote(:final actionId):
        await _promoteFromQueue(subject, actionId, planned);
      case NextActionPhrase(text: final phrase) when phrase.isEmpty:
        await _blankSaveFallback(subject, title.trim());
      case NextActionPhrase(text: final phrase):
        if (!await _commit(
          RoutingKind.nextAction,
          actionText: phrase,
          subject: subject,
        )) {
          return;
        }
        await _notifyIfStillShown(subject, ProcessAction.nextActionDialog);
    }
  }

  /// The blank-save title-as-action fallback: route to Next and let the
  /// Outcome's [title] stand in as its current Action (issue #691).
  Future<void> _blankSaveFallback(ClarifySubject subject, String title) async {
    if (title.isEmpty) {
      // Nothing to stand in as the Action, so stalling is the honest outcome:
      // routing here would leave the row on Next while Actionless, and it
      // would re-surface on the identical review card each time the Actionless
      // review interval lapses.
      // Near-unreachable through the UI (the clarify surfaces disable the
      // routing buttons while the title is blank), but a synced-in row can
      // carry one.
      return;
    }
    // `actionText: null`, not `''`: a non-null blank *supersedes* the current
    // Action (#476), which would destroy a deliberate phrase. The fallback is
    // Actionless-guarded, so a phrase the user already wrote survives, and so
    // does a queue the user saw and declined (the planned rows are untouched
    // — issue #723 keeps this fallback rather than auto-promoting the head,
    // which ADR-0004 forbids). Route and Action share one transaction, so a
    // failed Action write leaves the row unrouted (#709) and a `current`
    // Action landed by sync cannot be clobbered (#501). On a Capture the
    // argument is ignored; the draft already carries the mirror.
    if (!await _commit(
      RoutingKind.nextAction,
      actionTextIfActionless: title,
      subject: subject,
    )) {
      return;
    }
    // The Capture arm needs nothing here: `d.withActionPhrase(null)` returns the
    // draft's own Action, which already carries the title mirror, written as
    // the Outcome is minted.
    await _notifyIfStillShown(subject, ProcessAction.nextActionDialog);
  }

  /// Promote the chosen planned [actionId] to `current` and route the Outcome
  /// to Next (issue #723) as **one write** (#788).
  ///
  /// The promote (or supersede-and-promote) and the route share a single
  /// transaction inside `applyRouting`, so a failure leaves the queue, the
  /// incumbent Action and the Outcome's intent exactly as they were; the throw
  /// lands in `_runOnce` (write-failed snackbar) before any notify. Without the
  /// route a Someday/Maybe promote would flip a planned row up while the
  /// Outcome stayed on Someday.
  ///
  /// `clarifyToOutcome` returns `false` — nothing written — when the chosen
  /// row vanished (removed on another device between the snapshot and the
  /// tap) or the Outcome did: the item is left unresolved and recoverable
  /// rather than stranded on Next without the Action the user picked.
  Future<void> _promoteFromQueue(
    ClarifySubject subject,
    String actionId,
    List<Action> planned,
  ) async {
    // Only an Outcome can have a queue; the dialog never returns a promote for
    // a Capture (its queue is always empty), so this is defensively no-op there.
    if (subject is! OutcomeSubject) return;
    final outcomeId = subject.id;
    final stopsAtLimitId = subject.stopsActionAtLimitId;

    final chosen = planned.where((a) => a.id == actionId);
    final decision = await _confirmReplacingCurrentAction(
      chosen.isEmpty ? '' : chosen.first.actionText,
      outcomeId: outcomeId,
      stopsAtLimitId: stopsAtLimitId,
    );
    if (decision is _ReplaceDeclined) return; // unresolved, no notify
    // `replacingCurrentActionId` closes the confirm-time window: if sync swapped
    // the current Action while the sheet was open the write throws rather than
    // retire an Action the user never saw. With no current shown, the write
    // refuses if one has since appeared.
    //
    // With a stop at the limit there is no current to replace: the stop closes
    // it first, and the promotion then lands on an Actionless Outcome.
    final landed = await _clarification.clarifyToOutcome(
      outcomeId,
      to: RoutingKind.nextAction,
      promotePlannedActionId: actionId,
      replacingCurrentActionId:
          decision is _ReplaceConfirmed ? decision.currentActionId : null,
      stopAtLimitActionId: stopsAtLimitId,
      refuseIfDone: _refuseIfDone(outcomeId),
    );
    if (!landed) return;
    _rememberLandedRoute(outcomeId, RoutingKind.nextAction);
    await _notifyIfStillShown(subject, ProcessAction.nextActionDialog);
  }

  /// Asks the shared "Replace current action" confirm, when there is a current
  /// Action to replace.
  ///
  /// Replacing a current Action is an explicit act: the confirm, never a
  /// silent supersede. A stop at the limit is not a replacement — the Action
  /// is being closed, not swapped — so there is nothing to confirm and the
  /// write supersedes it on its own.
  ///
  /// The current Action is loaded fresh, not taken from the queue snapshot:
  /// the snapshot is from dialog-open time, and a `current` may have synced in
  /// since. It only decides whether to confirm; the write re-checks it inside
  /// the transaction.
  Future<_ReplaceOutcome> _confirmReplacingCurrentAction(
    String newText, {
    required String outcomeId,
    required String? stopsAtLimitId,
  }) async {
    final current = await _clarification.getCurrentAction(outcomeId);
    if (current == null || stopsAtLimitId != null) {
      return const _NoCurrentAction();
    }
    if (!mounted) return const _ReplaceDeclined();
    final confirmed = await showReplaceCurrentActionSheet(
      context,
      currentText: current.actionText,
      newText: newText,
    );
    if (!confirmed || !mounted) return const _ReplaceDeclined();
    return _ReplaceConfirmed(current.id);
  }

  /// Defer: put the Outcome down until a time, or with no date at all
  /// (issue #1234).
  ///
  /// Every step before the last is a dialog, so backing out writes nothing:
  /// the chooser, then the next Action, then the time, and only then the one
  /// routing write — which carries the route, the Action and the time in a
  /// single transaction.
  ///
  /// The Someday/Maybe half is the Someday verdict ([_someday]): the Outcome's
  /// Intent becomes `maybe`, in the Sublist the user chooses.
  Future<void> _defer() async {
    final subject = widget.subject;
    if (subject is! OutcomeSubject) {
      // Defer moves the Outcome's current Action, and a Capture has no
      // Outcome yet to carry one. Only the review surfaces offer it, so
      // reaching here means a callsite was miswired — fail loudly.
      throw UnsupportedError(
        'ProcessAction.deferUntilTime applies to an Outcome, not a Capture',
      );
    }

    final choice = await showDeferChooser(context);
    if (!mounted) return;
    if (choice == null) return; // dismissed — nothing written
    if (choice == DeferChoice.someday) {
      await _someday(subject);
      return;
    }

    // The planned queue is offered for one-tap promotion, as on "More to
    // do…", so its head is the first thing the user can take. The seed is
    // empty: a time needs an Action the user chose, not the one that just
    // ended.
    final planned = await _clarification.getPlannedActions(subject.id);
    if (!mounted) return;
    final result = await showNextActionDialog(
      context,
      initial: '',
      editingExistingAction: false,
      taskTitle: subject.title,
      plannedActions: [for (final a in planned) (id: a.id, text: a.actionText)],
      requireAction: true,
    );
    if (result == null || !mounted) return; // cancelled — nothing written

    // What the user picked: a queued Action, or a phrase they typed.
    Action? picked;
    String? actionText;
    switch (result) {
      case NextActionPromote(:final actionId):
        for (final a in planned) {
          if (a.id == actionId) {
            picked = a;
            break;
          }
        }
      case NextActionPhrase(text: final phrase):
        actionText = phrase;
    }
    if (picked == null && actionText == null) return;

    // Replacing the current Action is confirmed, as everywhere else.
    String? replacingCurrentActionId;
    if (picked != null) {
      final decision = await _confirmReplacingCurrentAction(
        picked.actionText,
        outcomeId: subject.id,
        stopsAtLimitId: subject.stopsActionAtLimitId,
      );
      if (decision is _ReplaceDeclined) return;
      if (decision is _ReplaceConfirmed) {
        replacingCurrentActionId = decision.currentActionId;
      }
    }

    if (!mounted) return;
    // The time sheet opens on the picked Action's own time, so a time is
    // edited rather than retyped. "Clear" is not offered: there is nothing
    // here to clear — the user is setting a time, not removing one.
    final chosen = await showTimeContextSheet(
      context,
      current: TimeContext.tryParse(picked?.timeContext),
      selectedWindowId: picked?.timeWindowId,
      offerClear: false,
    );
    if (chosen == null || !mounted) return; // dismissed — nothing written
    if (chosen is! ActionTimeDraft) return;

    final landed = await _clarification.clarifyToOutcome(
      subject.id,
      to: RoutingKind.nextAction,
      actionText: actionText,
      promotePlannedActionId: picked?.id,
      replacingCurrentActionId: replacingCurrentActionId,
      stopAtLimitActionId: subject.stopsActionAtLimitId,
      time: chosen,
      refuseIfDone: _refuseIfDone(subject.id),
    );
    if (!landed) return;
    _rememberLandedRoute(subject.id, RoutingKind.nextAction);
    await _notifyIfStillShown(subject, ProcessAction.deferUntilTime);
  }

  /// The Someday/Maybe verdict, asking for the Sublist unless the callsite
  /// excepted [ProcessAction.chooseSublist].
  ///
  /// [tapped] is the subject the user tapped on, which a sheet may since have
  /// outlived. Runs inside the caller's [_runOnce].
  Future<void> _someday(ClarifySubject tapped) =>
      _resolvedActions.contains(ProcessAction.chooseSublist)
          ? _somedayWithSublist(tapped)
          : _route(ProcessAction.someday, subject: tapped);

  /// [subject] as it reads now. A Capture's draft is read from the host's
  /// fields, which follow whatever item the host shows.
  ClarifySubject _frozen(ClarifySubject subject) {
    if (subject is! CaptureSubject) return subject;
    final draft = subject.draft();
    return CaptureSubject(
      capture: subject.capture,
      draft: () => draft,
      completesClarification: subject.completesClarification,
      onOutcomeCarved: subject.onOutcomeCarved,
    );
  }

  /// Someday/Maybe, with the Sublist the Outcome waits in (issue #1305).
  ///
  /// [askSublistForSomeday] owns the question. Dismissing the chooser writes
  /// nothing — the Outcome is left exactly where it was.
  ///
  /// The Sublist rides on the routing write, so the Outcome is never routed
  /// without the Sublist it was filed under, and the default list is a choice
  /// like any other: picking it clears the Sublist the Outcome held.
  ///
  /// The verdict is for [tapped], with a Capture's draft as it read at the tap.
  /// A host that has since given the bar another item is not told of the route:
  /// its [ProcessToHandlers.onAfterRoute] would advance the replacement.
  Future<void> _somedayWithSublist(ClarifySubject tapped) async {
    // Read the messenger now, at the tap: the chooser is a route, and the bar
    // can unmount while it is open — a report then has nowhere to go.
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Resolved at the tap too: the bar can unmount while the Sublists are
    // read — a sheet dismissed straight after the verdict — and `ref` with it.
    final clarification = _clarification;
    final userId = ref.read(currentUserIdProvider);
    final subject = _frozen(tapped);
    // A Capture has no Outcome yet, so it has no Sublist to preselect.
    final answer = await askSublistForSomedayWithRef(
      context,
      ref,
      messenger: messenger,
      outcomeId: subject is OutcomeSubject ? subject.todo.id : null,
    );
    // An answer is a whole verdict: it is written even when the bar has gone.
    if (answer == null) return; // nothing written
    final landed = await _commit(
      RoutingKind.maybe,
      sublist: answer.sublist,
      clarification: clarification,
      userId: userId,
      subject: subject,
    );
    if (!landed) return;
    await _notifyIfStillShown(subject, ProcessAction.someday);
  }

  Future<void> _waitingFor() async {
    final database = ref.read(databaseProvider);
    // Held from the tap: the host may give the bar another item while the
    // picker is open.
    final subject = _frozen(widget.subject);

    // Only the ClarifyCard asks for the title to stand in as the Action; it
    // travels in the routing transaction so the two cannot diverge (#709). A
    // Capture carries its mirror in the draft instead.
    //
    // Read before anything is awaited: [ProcessToHandlers.liveTitle] answers
    // for whatever item the bar shows when it is called.
    String? fallbackTitle;
    if (widget.titleAsActionOnWaitingFor && subject is OutcomeSubject) {
      final title = ((await widget.liveTitle?.call()) ?? subject.title).trim();
      if (title.isNotEmpty) fallbackTitle = title;
      if (!mounted) return;
    }

    // A Capture's People come from its *current* hints, read from storage
    // rather than from the draft: removing a Person drops their hint, so a
    // draft that still names them would pre-select a Person the app has
    // already forgotten, and confirming would make them wait again (#1184).
    final captureHints = switch (subject) {
      CaptureSubject(:final capture) =>
        await database.captureDao.tagHintsForCapture(capture.id),
      _ => const <Tag>[],
    };

    // Pre-seed from the existing Outcome's delegates; a Capture has none —
    // its Outcome does not exist yet (ADR-0006) — so it offers the person
    // hints the user tagged it with instead.
    final assigned = switch (subject) {
      OutcomeSubject(:final todo) => await _clarification.getPersonTagIds(
        todo.id,
      ),
      CaptureSubject() => {
        for (final tag in captureHints)
          if (tag.type == 'person') tag.id,
      },
    };
    if (!mounted) return;

    // The People already on this Outcome stay listed in the picker, even when
    // they were removed: the record says the Outcome waits on them (#1184).
    final assignedTags = switch (subject) {
      OutcomeSubject() => await database.tagDao.getTagsByIds(assigned),
      CaptureSubject() => [
        for (final tag in captureHints)
          if (tag.type == 'person') tag,
      ],
    };
    if (!mounted) return;

    // Selection-only on both branches: `_commit`'s routing write replaces the
    // person-tag set atomically (clarifyToOutcome) or attaches it to the
    // Outcome it mints (clarifyCaptureToOutcome), so the picker has nothing
    // left to write.
    // The follow-up row starts from the date the Outcome's current Action
    // already carries (re-clarifying a Waiting For item).
    //
    // A stop at the limit reads no follow-up from the Action it closes: the
    // Action is going away, so its date is not the one the follow-up should
    // start from (issue #49).
    final currentAction = switch (subject) {
      OutcomeSubject(:final todo, :final stopsActionAtLimitId) =>
        stopsActionAtLimitId != null
            ? null
            : await _clarification.getCurrentAction(todo.id),
      CaptureSubject() => null,
    };
    final existingFollowUp = followUpDateOf(currentAction);
    final timeWindows = await _timeWindowsADateReplaces(database);
    if (!mounted) return;

    final picked = await showWaitingForPicker(
      context,
      currentPeople: assignedTags,
      currentFollowUpDate: existingFollowUp,
      currentTimeWindows: timeWindows,
    );
    if (picked == null || !mounted) return; // user cancelled
    final selected = picked.people;

    // No pre-check: the routing write checks the subject inside its own
    // transaction, so confirming into a row that vanished while the picker was
    // open writes nothing and does not notify.
    // Routing to waitingFor is intent-only unless the host opts into the
    // title-as-action fallback above; the Action is otherwise on the
    // orthogonal "what's the action?" axis (the `nextActionDialog` modifier
    // edits an existing phrase).
    if (!await _commit(
      RoutingKind.waitingFor,
      personTagIds: selected,
      actionTextIfActionless: fallbackTitle,
      followUp: picked.followUp,
      // A removal is bound to the Action and date the sheet showed.
      shownFollowUp: currentAction == null || existingFollowUp == null
          ? null
          : ShownFollowUp(actionId: currentAction.id, date: existingFollowUp),
      subject: subject,
    )) {
      return;
    }
    await _notifyIfStillShown(subject, ProcessAction.waitingFor);
  }

  /// The named time window a follow-up date on this subject would replace,
  /// keyed by the subject's id; empty when there is none.
  Future<Map<String, TimeWindow>> _timeWindowsADateReplaces(
      GtdDatabase database) async {
    switch (widget.subject) {
      case OutcomeSubject(:final todo, :final stopsActionAtLimitId):
        // A stop at the limit closes the Action, window and all.
        if (stopsActionAtLimitId != null) return const {};
        return database.actionDao.currentTimeWindowsOf({todo.id});
      case CaptureSubject(:final capture, :final draft):
        // The Capture has no Action yet: its draft holds the window, which
        // clarifying with a date would not write.
        final time = draft().action?.time;
        if (time is! TimeWindowDraft) return const {};
        final window = await (database.select(database.timeWindows)
              ..where((w) => w.id.equals(time.windowId)))
            .getSingleOrNull();
        return {capture.id: ?window};
    }
  }

  Future<void> _route(ProcessAction action, {ClarifySubject? subject}) async {
    final target = subject ?? widget.subject;
    final to = switch (action) {
      ProcessAction.someday => RoutingKind.maybe,
      ProcessAction.done => RoutingKind.done,
      ProcessAction.trash => RoutingKind.trash,
      _ => throw StateError('Unexpected route action: $action'),
    };
    // Person tags are orthogonal to intent: a delegated task can become
    // `someday` / `done` / `trash` without losing its delegate. The picker
    // is the only path that mutates person tags.
    if (!await _commit(to, subject: target)) return;
    await _notifyIfStillShown(target, action);
  }

  @override
  Widget build(BuildContext context) {
    final renderable = _renderableActions();

    // The bar owns the order, so it lays every button out — the host's slot
    // included. Walking [_kRenderOrder] once keeps the slot attached to
    // Someday's *place* in the order, whether or not Someday itself is
    // rendered: with the destinations hidden, the slot still sits above the
    // verdict that replaces them.
    final buttons = <Widget>[];
    for (final action in _kRenderOrder) {
      if (renderable.contains(action)) {
        buttons.add(
          _ActionButton(
            label: widget.labels[action] ?? _labelFor(action),
            icon: _kDefaultIcons[action] ?? _destinationStyleFor(action)!.icon,
            color:
                _kDefaultColors[action] ?? _destinationStyleFor(action)!.color,
            enabled: !_processing && !widget.disabled.contains(action),
            isPreviouslySelected:
                widget.lastAction == action ||
                // Tapping Next with the dialog modifier records
                // `nextActionDialog` in callsite state; highlight Next.
                (action == ProcessAction.next &&
                    widget.lastAction == ProcessAction.nextActionDialog),
            onTap: () => _onTap(action),
          ),
        );
      }
      if (action == ProcessAction.someday && widget.afterSomeday != null) {
        buttons.add(
          // The bar dims its own buttons while it writes, but it cannot dim
          // the host's button — the host owns it. This guard is what makes
          // the slot honest: without it, the button would look off and still
          // work.
          //
          // Blocking the pointer is not enough on its own. IgnorePointer
          // stops hit testing but leaves the button focusable, so a keyboard
          // or switch-access user could still activate it mid-write.
          // ExcludeFocus drops the focus for the same window and refuses new
          // focus requests, so no input path reaches the host's callback
          // while the bar writes. Both guards are given back when the write
          // ends.
          ExcludeFocus(
            excluding: _processing,
            child: IgnorePointer(
              ignoring: _processing,
              child: widget.afterSomeday!,
            ),
          ),
        );
      }
    }

    return AnimatedOpacity(
      opacity: _processing ? 0.4 : 1.0,
      duration: const Duration(milliseconds: 150),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < buttons.length; i++) ...[
            buttons[i],
            if (i < buttons.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

/// Outlined button used for each action. Mirrors the styling of the existing
/// `_ActionButton` in `_review_card.dart` so visual parity is preserved
/// across the migrated callsites.
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.enabled,
    required this.isPreviouslySelected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final bool enabled;
  final bool isPreviouslySelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final iconColor = enabled ? color : color.withValues(alpha: 0.38);
    return OutlinedButton.icon(
      onPressed: enabled ? onTap : null,
      icon: Icon(icon, size: 18, color: iconColor),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The label takes the width it needs and wraps onto a second line
          // when it needs more than the button has. A plain `Text` here was
          // laid out without a width limit, so a long label — "Done with this
          // Capture" on a 320dp screen — ran past the button instead of
          // wrapping (#1292).
          Flexible(child: Text(label)),
          if (isPreviouslySelected) ...[
            const SizedBox(width: 8),
            Icon(Icons.check_circle, size: 16, color: iconColor),
          ],
        ],
      ),
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        backgroundColor: isPreviouslySelected
            ? color.withValues(alpha: 0.08)
            : null,
        side: BorderSide(
          color: color.withValues(
            alpha: !enabled
                ? 0.2
                : isPreviouslySelected
                ? 0.85
                : 0.4,
          ),
          width: isPreviouslySelected ? 1.5 : 1.0,
        ),
        alignment: Alignment.centerLeft,
        minimumSize: const Size.fromHeight(44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
      ),
    );
  }
}

/// The third clarify host: a full-page route wrapping [ClarifyCard.forOutcome].
///
/// Named rather than inlined into `_ProcessToHandlersState._reclarify` so all
/// three clarify hosts read alike — a ceremony step, [InboxClarifyScreen] and
/// this — and so the chrome one of them owns is visible as chrome rather than
/// as a builder nested inside a navigation call.
///
/// It pops with the [ProcessAction] the inner card routed, or with null when
/// the user backs out without routing; the caller maps that to
/// [ProcessAction.keep] so a review step advances without recording a routing.
///
/// Deliberately thinner than [InboxClarifyScreen]: no `PopScope`, no
/// missing-state CTA. Backing out mid-write is not the same hazard here — the
/// subject already exists and the write edits it in place, so there is no
/// create-link-stamp sequence to interrupt — and the app bar's back arrow is a
/// way out the missing state can rely on. Neither guard was present in the
/// inline version this replaces, so neither absence is a regression; adding
/// them would be a change rather than a move.
class ReclarifyRoute extends StatelessWidget {
  const ReclarifyRoute({super.key, required this.todoId});

  /// The Outcome being re-clarified.
  final String todoId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppTitleBar(
        title: 'Re-clarify',
        pinnedAction: captureAction(context),
      ),
      body: ClarifyCard.forOutcome(
        todoId: todoId,
        onAfterRoute: (action) async {
          // The card awaits its own post-route bookkeeping before calling
          // this, so the route can be gone by the time it runs — pop the
          // screen from underneath (platform back, a deep link) and
          // `Navigator.of` on a defunct element throws.
          if (!context.mounted) return;
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop(action);
          }
        },
      ),
    );
  }
}
