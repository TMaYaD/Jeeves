/// Turns the answers of the guided clarify flow into the one write the
/// clarify card would have made.
///
/// Nothing here invents a new write: a [FileOutcome] is exactly the
/// `clarifyCaptureToOutcome` call `ProcessToHandlers._commit` makes, and a
/// [DiscardCapture] the same `discardCapture`. The Capture's own text is never
/// written (ADR-0023) — the Outcome's title and notes are the answers.
library;

import '../../database/gtd_database.dart';
import '../../models/action_draft.dart';
import '../../models/follow_up_change.dart';
import '../../models/place_choice.dart';
import '../../models/routing_kind.dart';
import '../../models/sublist_choice.dart';
import '../../models/time_choice.dart';
import '../../models/time_context.dart';
import '../../services/clarification_service.dart';
import '../process_to_handlers.dart' show ClarifyDraft, ProcessAction;
import 'guided_clarify_flow.dart';

/// What the guided flow decided for one Capture.
sealed class GuidedVerdict {
  const GuidedVerdict();
}

/// A verdict that is one [ClarificationService] write.
sealed class GuidedWriteVerdict extends GuidedVerdict {
  const GuidedWriteVerdict();
}

/// File the Capture as a new Outcome at [to], with [draft]. [action] is the
/// draft's Action with the next-action phrase already merged.
final class FileOutcome extends GuidedWriteVerdict {
  const FileOutcome({
    required this.to,
    required this.draft,
    required this.action,
    this.personTagIds,
    this.followUp,
    this.sublist,
  });

  final RoutingKind to;
  final ClarifyDraft draft;
  final ActionDraft? action;
  final Set<String>? personTagIds;
  final FollowUpChange? followUp;
  final SublistChoice? sublist;
}

/// Discard the Capture: a zero-Outcome clarification.
final class DiscardCapture extends GuidedWriteVerdict {
  const DiscardCapture();
}

/// Make a Habit of the Capture. The host's hooks create it.
final class MakeHabit extends GuidedVerdict {
  const MakeHabit({required this.title, this.notes});

  final String title;
  final String? notes;
}

/// Add the Capture to an existing Outcome, through the notes review.
final class AddToExisting extends GuidedVerdict {
  const AddToExisting(this.outcomeId);

  final String outcomeId;
}

/// The verdict for "It's already done": the Capture's own title and notes,
/// routed to Done, with no phrase.
FileOutcome alreadyDoneVerdict(Capture capture, List<Tag> hintTags) {
  final draft = ClarifyDraft.assemble(
    title: capture.title,
    notes: capture.notes ?? '',
    dueDate: null,
    priority: null,
    hintTags: hintTags,
    draftTagIds: null,
    energyLevel: null,
    timeEstimateMinutes: null,
    place: null,
    time: null,
  );
  return FileOutcome(to: RoutingKind.done, draft: draft, action: draft.action);
}

/// The verdict for a finished question path ending at S14.
///
/// Only answers on the path actually taken count: a time chosen and then
/// abandoned by going Back and picking another branch is ignored.
FileOutcome fileOutcomeVerdict(
  GuidedClarifyState state,
  Capture capture,
  List<Tag> hintTags,
) {
  final a = state.answers;
  final isMe = a.who != GuidedWho.someoneElse;
  final isSomeday = a.someday;
  final when = isMe ? a.when : null;

  ActionTimeDraft? time;
  ActionPlaceDraft? place;
  if (isMe && !isSomeday) {
    switch (when) {
      case GuidedWhen.later:
        final date = a.deferDate;
        final context = date == null
            ? null
            : TimeContext.create(fromDate: date);
        if (context != null) time = OneTimeDraft(context);
      case GuidedWhen.certainTime:
        time = a.time;
        if (a.alsoNeedsPlace) place = a.place;
      case GuidedWhen.elsewhere:
        place = a.place;
        if (a.alsoNeedsTime) time = a.time;
      case GuidedWhen.now || null:
        break;
    }
  }
  // S9 is asked on every Me branch except Someday, never for someone else.
  final asksEstimates = isMe && !isSomeday;

  final draft = ClarifyDraft.assemble(
    title: a.outcome,
    notes: a.notes ?? capture.notes ?? '',
    dueDate: a.dueDate,
    priority: a.priority,
    hintTags: hintTags,
    draftTagIds: a.folderAndLabelIds,
    energyLevel: asksEstimates ? a.energyLevel : null,
    timeEstimateMinutes: asksEstimates ? a.estimateMinutes : null,
    place: place,
    time: time,
  );

  final to = switch (state.destination) {
    ProcessAction.someday => RoutingKind.maybe,
    ProcessAction.waitingFor => RoutingKind.waitingFor,
    _ => RoutingKind.nextAction,
  };
  final delegated = to == RoutingKind.waitingFor;
  return FileOutcome(
    to: to,
    draft: draft,
    action: draft.withActionPhrase(a.nextAction.trim()),
    personTagIds: delegated ? a.personTagIds.toSet() : null,
    followUp: delegated && a.followUpAnswered
        ? (a.followUpDate == null
              ? const FollowUpChange.remove()
              : FollowUpChange.set(a.followUpDate!))
        : null,
    sublist: to == RoutingKind.maybe ? a.sublist : null,
  );
}

/// The verdict for the two-minute timer's Done: the Outcome the user named
/// on S2, with the two minutes and the energy it takes, filed to Done.
///
/// The Priority and the Due date are the ones the user picked at S14, when
/// they went there first and came back to the offer. They stay unset when
/// they were never picked. The Folder and the Labels are seeded from the
/// Capture's own tag hints, as S14 would seed them.
FileOutcome twoMinuteDoneVerdict(
  GuidedClarifyState state,
  Capture capture,
  List<Tag> hintTags,
) {
  final a = state.answers;
  final draft = ClarifyDraft.assemble(
    title: a.outcome,
    notes: a.notes ?? capture.notes ?? '',
    dueDate: a.dueDate,
    priority: a.priority,
    hintTags: hintTags,
    draftTagIds: a.folderAndLabelIds,
    energyLevel: a.energyLevel,
    timeEstimateMinutes: a.estimateMinutes,
    place: null,
    time: null,
  );
  return FileOutcome(to: RoutingKind.done, draft: draft, action: draft.action);
}

/// Makes the one [ClarificationService] call for [verdict]. Returns whether
/// the write landed: `false` means the Capture vanished and nothing was
/// written. Any other failure propagates.
Future<bool> commitGuidedVerdict(
  ClarificationService service, {
  required String userId,
  required String captureId,
  required GuidedWriteVerdict verdict,
}) async {
  try {
    switch (verdict) {
      case DiscardCapture():
        await service.discardCapture(captureId);
      case FileOutcome(:final to, :final draft):
        await service.clarifyCaptureToOutcome(
          captureId,
          to: to,
          userId: userId,
          title: draft.title,
          notes: draft.notes,
          dueDate: draft.dueDate,
          priority: draft.priority,
          action: verdict.action,
          personTagIds: verdict.personTagIds,
          followUp: verdict.followUp,
          tagIds: draft.tagIds,
          sublist: verdict.sublist,
        );
    }
    return true;
  } on CaptureNotFoundError {
    return false;
  }
}
