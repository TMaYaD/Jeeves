/// The question graph of the guided clarify flow, as pure data.
///
/// No widgets and no database: every transition, Back and the destination are
/// functions of [GuidedClarifyState], so each route is provable without
/// pumping a screen. The screens (S1–S14) only render a state and call
/// [GuidedClarifyState.answer].
library;

import '../../models/outcome_priority.dart';
import '../../models/place_choice.dart';
import '../../models/sublist_choice.dart';
import '../../models/time_choice.dart';
import '../process_to_handlers.dart' show ProcessAction;

/// The questions that have a screen of their own. S10–S12 (the two-minute
/// timer) and S15 (the filed message) are not questions.
enum GuidedQuestion {
  /// S1 — is there something to do about this?
  somethingToDo,

  /// S2 — the Outcome and the next action.
  outcome,

  /// S3 — add to an existing Outcome.
  existingOutcome,

  /// S4 — who does it?
  who,

  /// S5 — can it be done right now?
  rightNow,

  /// S6 — until when?
  deferUntil,

  /// S7 — when can it be done?
  time,

  /// S8 — where does it have to happen?
  place,

  /// S9 — how long, and how much energy.
  estimates,

  /// S13, first half — who does it, when it is someone else?
  people,

  /// S13, second half — when to follow up.
  followUp,

  /// S14 — anything to add?
  anythingToAdd,
}

/// The answer to S4.
enum GuidedWho { me, someoneElse }

/// The answer to S5.
enum GuidedWhen { now, later, certainTime, elsewhere }

/// Every answer given so far. Immutable: [GuidedClarifyAnswers.copyWith]
/// returns a new value, so a retained state is never mutated behind a host.
class GuidedClarifyAnswers {
  const GuidedClarifyAnswers({
    this.outcome = '',
    this.nextAction = '',
    this.notes,
    this.who,
    this.when,
    this.deferDate,
    this.someday = false,
    this.time,
    this.place,
    this.alsoNeedsPlace = false,
    this.alsoNeedsTime = false,
    this.estimateMinutes,
    this.energyLevel,
    this.personTagIds = const <String>[],
    this.peopleSeeded = false,
    this.followUpDate,
    this.followUpAnswered = false,
    this.priority,
    this.dueDate,
    this.folderAndLabelIds,
    this.sublist,
  });

  /// The expected outcome (S2). Blank until typed.
  final String outcome;

  /// The optional next physical action (S2).
  final String nextAction;

  /// Notes edited on S2, or null when untouched (the Capture's own notes
  /// then apply).
  final String? notes;

  final GuidedWho? who;
  final GuidedWhen? when;

  /// S6's one-off "not before" date.
  final DateTime? deferDate;

  /// S6's "Someday".
  final bool someday;

  /// S7's answer, a named window or a one-time time.
  final ActionTimeDraft? time;

  /// S8's answer, a named Place or a pin.
  final ActionPlaceDraft? place;

  /// S7's link "It also needs a place" was used.
  final bool alsoNeedsPlace;

  /// S8's link "It also needs a time" was used.
  final bool alsoNeedsTime;

  /// S9 — neither is required.
  final int? estimateMinutes;
  final String? energyLevel;

  /// S13 — the People it is delegated to, in the order picked.
  final List<String> personTagIds;

  /// The Capture's person hints were offered once; not offered again after
  /// the user cleared them.
  final bool peopleSeeded;

  /// S13's follow-up date, or null with [followUpAnswered] for "Don't remind
  /// me".
  final DateTime? followUpDate;
  final bool followUpAnswered;

  /// S14 — all optional.
  final OutcomePriority? priority;
  final DateTime? dueDate;

  /// Folder and Labels, kept in memory until filing; null means "as seeded
  /// from the Capture's hints".
  final Set<String>? folderAndLabelIds;
  final SublistChoice? sublist;

  /// Whether S7 has been answered.
  bool get timeAnswered => time != null;

  /// Whether S8 has been answered.
  bool get placeAnswered => place != null;

  static const Object _keep = Object();

  /// A copy with the given fields replaced. Pass `null` explicitly to clear a
  /// nullable field; omit it to keep it.
  GuidedClarifyAnswers copyWith({
    String? outcome,
    String? nextAction,
    Object? notes = _keep,
    Object? who = _keep,
    Object? when = _keep,
    Object? deferDate = _keep,
    bool? someday,
    Object? time = _keep,
    Object? place = _keep,
    bool? alsoNeedsPlace,
    bool? alsoNeedsTime,
    Object? estimateMinutes = _keep,
    Object? energyLevel = _keep,
    List<String>? personTagIds,
    bool? peopleSeeded,
    Object? followUpDate = _keep,
    bool? followUpAnswered,
    Object? priority = _keep,
    Object? dueDate = _keep,
    Object? folderAndLabelIds = _keep,
    Object? sublist = _keep,
  }) => GuidedClarifyAnswers(
    outcome: outcome ?? this.outcome,
    nextAction: nextAction ?? this.nextAction,
    notes: identical(notes, _keep) ? this.notes : notes as String?,
    who: identical(who, _keep) ? this.who : who as GuidedWho?,
    when: identical(when, _keep) ? this.when : when as GuidedWhen?,
    deferDate: identical(deferDate, _keep)
        ? this.deferDate
        : deferDate as DateTime?,
    someday: someday ?? this.someday,
    time: identical(time, _keep) ? this.time : time as ActionTimeDraft?,
    place: identical(place, _keep) ? this.place : place as ActionPlaceDraft?,
    alsoNeedsPlace: alsoNeedsPlace ?? this.alsoNeedsPlace,
    alsoNeedsTime: alsoNeedsTime ?? this.alsoNeedsTime,
    estimateMinutes: identical(estimateMinutes, _keep)
        ? this.estimateMinutes
        : estimateMinutes as int?,
    energyLevel: identical(energyLevel, _keep)
        ? this.energyLevel
        : energyLevel as String?,
    personTagIds: personTagIds ?? this.personTagIds,
    peopleSeeded: peopleSeeded ?? this.peopleSeeded,
    followUpDate: identical(followUpDate, _keep)
        ? this.followUpDate
        : followUpDate as DateTime?,
    followUpAnswered: followUpAnswered ?? this.followUpAnswered,
    priority: identical(priority, _keep)
        ? this.priority
        : priority as OutcomePriority?,
    dueDate: identical(dueDate, _keep) ? this.dueDate : dueDate as DateTime?,
    folderAndLabelIds: identical(folderAndLabelIds, _keep)
        ? this.folderAndLabelIds
        : folderAndLabelIds as Set<String>?,
    sublist: identical(sublist, _keep)
        ? this.sublist
        : sublist as SublistChoice?,
  );
}

/// The answers so far plus the questions actually visited, current last.
///
/// Immutable. [answer] and [back] return the next state.
class GuidedClarifyState {
  const GuidedClarifyState({
    this.answers = const GuidedClarifyAnswers(),
    this.visited = const [GuidedQuestion.somethingToDo],
  });

  final GuidedClarifyAnswers answers;

  /// Questions visited, oldest first; the last is the one on screen.
  final List<GuidedQuestion> visited;

  GuidedQuestion get current => visited.last;

  /// Whether Back would return to an earlier question rather than leave.
  bool get canGoBack => visited.length > 1;

  /// Moves to [next] with [updated] answers.
  GuidedClarifyState answer(
    GuidedClarifyAnswers updated, {
    required GuidedQuestion next,
  }) => GuidedClarifyState(answers: updated, visited: [...visited, next]);

  /// Returns to the previous question with every answer kept; stays put on
  /// the first question.
  GuidedClarifyState back() => canGoBack
      ? GuidedClarifyState(
          answers: answers,
          visited: visited.sublist(0, visited.length - 1),
        )
      : this;

  /// The question after S2: always "Who does it?".
  GuidedQuestion get afterOutcome => GuidedQuestion.who;

  /// The question after a Me → S5 choice.
  static GuidedQuestion afterRightNow(GuidedWhen when) => switch (when) {
    GuidedWhen.now => GuidedQuestion.estimates,
    GuidedWhen.later => GuidedQuestion.deferUntil,
    GuidedWhen.certainTime => GuidedQuestion.time,
    GuidedWhen.elsewhere => GuidedQuestion.place,
  };

  /// The question after S6: a date goes to S9, "Someday" skips it to S14.
  GuidedQuestion get afterDefer =>
      answers.someday ? GuidedQuestion.anythingToAdd : GuidedQuestion.estimates;

  /// The question after S7 or S8 was answered. When that screen's "also
  /// needs" link was used and the other question is still open, the other
  /// question comes first.
  GuidedQuestion get afterTimeOrPlace {
    if (current == GuidedQuestion.time &&
        answers.alsoNeedsPlace &&
        !answers.placeAnswered) {
      return GuidedQuestion.place;
    }
    if (current == GuidedQuestion.place &&
        answers.alsoNeedsTime &&
        !answers.timeAnswered) {
      return GuidedQuestion.time;
    }
    return GuidedQuestion.estimates;
  }

  /// Where the Outcome lands: Someday if chosen, else Waiting For when it is
  /// someone else's, else Next.
  ProcessAction get destination {
    if (answers.someday) return ProcessAction.someday;
    if (answers.who == GuidedWho.someoneElse) return ProcessAction.waitingFor;
    return ProcessAction.next;
  }
}
