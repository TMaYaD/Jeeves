/// The keep and next labels a review ceremony offers for an Outcome, shared by
/// Daily Planning's Review Tasks step and the Weekly Review's list steps
/// (#1522).
///
/// The two ceremonies used to word the same choice differently — "Still
/// waiting" against "Keep waiting", "Still relevant" against "Keep" — so one
/// review decision read as two different ones depending on where it was taken.
/// One map per list is now the single source of those words: a ceremony says
/// which list it is reviewing and what the Outcome's current Action says, and
/// gets the same labels back.
library;

import 'process_to_handlers.dart';

/// The list an Outcome sits on while a ceremony reviews it.
enum ReviewedList { waitingFor, next, somedayMaybe }

/// The labels for the keep and next choices on [list].
///
/// [currentActionText] is the Outcome's current Action text: the next choice
/// reads "Update next action…" when there is an Action to update, and "Set
/// next action…" when the card is defining the first one — the same split the
/// dialog itself makes. Null or blank means there is none.
///
/// Someday/Maybe keeps its own wording ("Keep on Someday", "Next Action…"):
/// its choices name the list they preserve and promote to, which is context
/// the other lists' choices do not need.
Map<ProcessAction, String> reviewChoiceLabels(
  ReviewedList list, {
  String? currentActionText,
}) {
  final nextLabel =
      currentActionText != null && currentActionText.trim().isNotEmpty
          ? 'Update next action…'
          : 'Set next action…';
  return switch (list) {
    ReviewedList.waitingFor => {
        ProcessAction.keep: 'Still waiting',
        ProcessAction.next: nextLabel,
      },
    ReviewedList.next => {
        ProcessAction.keep: 'Still relevant',
        ProcessAction.next: nextLabel,
      },
    ReviewedList.somedayMaybe => {
        ProcessAction.keep: 'Keep on Someday',
        ProcessAction.next: 'Next Action…',
      },
  };
}
