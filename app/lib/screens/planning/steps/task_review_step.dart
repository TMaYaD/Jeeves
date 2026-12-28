/// Step 2 of the daily planning ritual: Task Review (re-clarification surface).
///
/// Surfaces tasks needing re-clarification one at a time:
/// - Stale tasks: an Action was completed more recently than last clarified.
/// - Actionless tasks: no current Action (excluding delegated tasks).
///
/// Context-aware action menu:
/// - Stale tasks without a delegate show "Still relevant" (stamps
///   last_clarified_at, clears stale).
/// - Stale delegated tasks show "Still waiting" (same write, waiting-for copy).
/// - Actionless tasks also offer "Still relevant": it defers the question for
///   a review interval rather than answering it.
///
/// Choosing either after going back over a Trash, Done or Someday choice also
/// returns the Outcome to Next.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/focus_session_planning_provider.dart';
import '../../../widgets/process_to_handlers.dart';
import '../../../widgets/outcome_review_card.dart';
import '../../../widgets/review_choice_labels.dart';

// ---------------------------------------------------------------------------
// Hint enum — derived from task state
// ---------------------------------------------------------------------------

enum ReclarifyHint { noNextAction, updatedSinceClarified, staleWaitingFor }

/// Mirror of [TodoDao] `_needsReviewWhere`'s actionless predicate: the Outcome
/// has no `actions` row with `role='current'` (ADR-0001 story 3). Absence of a
/// [currentActionText] *is* Actionless — the DAO predicate and this hint read
/// the same evidence, so they cannot disagree.
///
/// [currentActionText], [hasPersonTag] and [isStale] are computed by the caller
/// (the widget reads the Action text from
/// [FocusSessionPlanningState.reviewActionTexts], person tags from
/// `reviewPersonTags`, and stale from
/// `reviewStaleIds`). Keeping the
/// helper pure makes it trivially unit-testable.
ReclarifyHint hintFor(
  Todo t, {
  required bool hasPersonTag,
  required bool isStale,
  String? currentActionText,
}) {
  if (isStale && hasPersonTag) return ReclarifyHint.staleWaitingFor;
  if (currentActionText == null || currentActionText.trim().isEmpty) {
    return ReclarifyHint.noNextAction;
  }
  return ReclarifyHint.updatedSinceClarified;
}

// ---------------------------------------------------------------------------
// Step widget
// ---------------------------------------------------------------------------

class TaskReviewStep extends ConsumerWidget {
  const TaskReviewStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(focusSessionPlanningProvider);
    final nav = state.reviewNav;

    if (!nav.isLoaded || nav.isComplete) {
      return const _AllReviewedCard();
    }

    final task = nav.current!;
    final personTags = state.reviewPersonTags[task.id] ?? const <Tag>[];
    final currentActionText = state.reviewActionTexts[task.id];
    final previousAction = state.reviewActions[nav.index];
    final hint = hintFor(
      task,
      hasPersonTag: personTags.isNotEmpty,
      isStale: state.reviewStaleIds.contains(task.id),
      currentActionText: currentActionText,
    );
    final isActionless = hint == ReclarifyHint.noNextAction;

    final badgeBg = isActionless
        ? const Color(0xFFFEF3C7)
        : const Color(0xFFEFF6FF);
    final badgeBorder = isActionless
        ? const Color(0xFFFDE68A)
        : const Color(0xFFDBEAFE);
    final badgeIconColor = isActionless
        ? const Color(0xFFD97706)
        : const Color(0xFF2563EB);
    final badgeTextColor = isActionless
        ? const Color(0xFF92400E)
        : const Color(0xFF1D4ED8);
    final badgeIcon = switch (hint) {
      ReclarifyHint.noNextAction => Icons.warning_amber_outlined,
      ReclarifyHint.updatedSinceClarified => Icons.update_outlined,
      ReclarifyHint.staleWaitingFor => Icons.person_outline,
    };
    final badgeText = switch (hint) {
      ReclarifyHint.noNextAction => 'No next action defined',
      ReclarifyHint.updatedSinceClarified => 'Updated since last clarified',
      ReclarifyHint.staleWaitingFor =>
        'Waiting for ${personTags.map((t) => t.name).join(', ')} — still waiting?',
    };

    return OutcomeReviewCard(
      key: ValueKey(task.id),
      todo: task,
      // The Person the Outcome waits on, as chips — the same way the Weekly
      // Review's Waiting For step shows them. The banner keeps naming them
      // too; the chip is what makes the two ceremonies agree.
      personTags: personTags,
      banner: OutcomeReviewBanner(
        icon: badgeIcon,
        text: badgeText,
        backgroundColor: badgeBg,
        borderColor: badgeBorder,
        iconColor: badgeIconColor,
        textColor: badgeTextColor,
      ),
      currentActionText: isActionless ? null : currentActionText,
      actions: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _FieldLabel('WHAT DO YOU WANT TO DO?'),
          const SizedBox(height: 12),

          ProcessToHandlers(
            subject: OutcomeSubject(task, currentActionText: currentActionText),
            include: {ProcessAction.keep},
            // The same words the Weekly Review uses for the same list (#1522):
            // a Person-blocked Outcome is on Waiting For, and everything else
            // this queue can hold is on Next. The queue only admits a
            // person-tagged Outcome through the Stale branch with a due
            // Follow-up, so this is the same set the stale hint names.
            labels: reviewChoiceLabels(
              personTags.isNotEmpty
                  ? ReviewedList.waitingFor
                  : ReviewedList.next,
              currentActionText: currentActionText,
            ),
            lastAction: _toProcessAction(previousAction?.kind),
            onAfterRoute: (action) async {
              final notifier = ref.read(focusSessionPlanningProvider.notifier);
              if (action == ProcessAction.nextActionDialog) {
                // The route has landed by the time this fires — a blank save
                // falls back to the Outcome's title rather than skipping the
                // write — so the only job left is to read the phrase back for
                // the in-session record and advance.
                await notifier.recordNextActionReviewAndAdvance(task.id);
                return;
              }
              final record = _toReviewActionRecord(action);
              if (record == null) return;
              notifier.recordReviewActionAndAdvance(record);
            },
          ),
        ],
      ),
    );
  }
}

ProcessAction? _toProcessAction(ReviewActionKind? kind) => switch (kind) {
      null => null,
      ReviewActionKind.stillRelevant => ProcessAction.keep,
      ReviewActionKind.updateNextAction => ProcessAction.nextActionDialog,
      ReviewActionKind.waitingFor => ProcessAction.waitingFor,
      ReviewActionKind.markDone => ProcessAction.done,
      ReviewActionKind.sendToSomeday => ProcessAction.someday,
      ReviewActionKind.trash => ProcessAction.trash,
    };

/// Translates a routed [ProcessAction] to the matching [ReviewActionRecord].
/// `nextActionDialog` is handled separately because it carries the dialog
/// text. `keep` records `stillRelevant`. Returns null for actions the
/// task-review surface does not produce.
ReviewActionRecord? _toReviewActionRecord(ProcessAction action) =>
    switch (action) {
      ProcessAction.keep => const ReviewActionRecord(
          kind: ReviewActionKind.stillRelevant,
        ),
      ProcessAction.next => const ReviewActionRecord(
          kind: ReviewActionKind.updateNextAction,
        ),
      ProcessAction.waitingFor =>
        const ReviewActionRecord(kind: ReviewActionKind.waitingFor),
      ProcessAction.someday =>
        const ReviewActionRecord(kind: ReviewActionKind.sendToSomeday),
      ProcessAction.done =>
        const ReviewActionRecord(kind: ReviewActionKind.markDone),
      ProcessAction.trash =>
        const ReviewActionRecord(kind: ReviewActionKind.trash),
      // `completeCapture` is a Capture verdict; this surface reviews Outcomes
      // and never offers it. `deferUntilTime` is the re-clarify prompt's
      // modifier; this surface does not offer it either. `chooseSublist` is
      // never reported: the route it commits reports as `someday`.
      ProcessAction.nextActionDialog ||
      ProcessAction.reclarify ||
      ProcessAction.completeCapture ||
      ProcessAction.deferUntilTime ||
      ProcessAction.chooseSublist => null,
    };

// ---------------------------------------------------------------------------
// All-reviewed empty state
// ---------------------------------------------------------------------------

class _AllReviewedCard extends StatelessWidget {
  const _AllReviewedCard();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.done_all_outlined, size: 56, color: Colors.grey[300]),
          const SizedBox(height: 16),
          Text(
            'All tasks reviewed!',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: Colors.grey[600],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Tap Next to continue planning.',
            style: TextStyle(fontSize: 14, color: Colors.grey[400]),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Small widgets
// ---------------------------------------------------------------------------

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.2,
        color: Color(0xFF9CA3AF),
      ),
    );
  }
}
