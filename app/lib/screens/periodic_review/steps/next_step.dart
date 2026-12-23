/// Step 3 of the Weekly Review wizard: review each active next action one at
/// a time. Person-tagged items are excluded at the DAO level
/// ([TodoDao.getNextExcludingPersonTagged]) because they are surfaced
/// by the prior Waiting For step — the wizard's disjointness invariant
/// guarantees each task shows up in at most one step.
///
/// The shared per-item-cursor body lives in [ListReviewStep] — this file is
/// a thin composition: provider slice + filters + empty-state copy.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/coming_week_time_provider.dart';
import '../../../providers/current_action_provider.dart';
import '../../../providers/periodic_review_provider.dart';
import '../../../widgets/process_to_handlers.dart';
import '../../../widgets/review_choice_labels.dart';
import 'list_review_step.dart';

class NextStep extends ConsumerWidget {
  const NextStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav =
        ref.watch(periodicReviewProvider.select((s) => s.nextNav));
    final loadError = ref.watch(
        periodicReviewProvider.select((s) => s.nextLoadError));
    final routings = ref.watch(
        periodicReviewProvider.select((s) => s.nextRoutings));
    final currentActions = ref.watch(currentActionsProvider).value ?? const {};
    final comingWeekLines = ref.watch(comingWeekTimeLinesProvider);
    final notifier = ref.read(periodicReviewProvider.notifier);
    // Null before the snapshot loads and past the end of the list.
    final current = nav.current;

    return ListReviewStep<Todo>(
      nav: nav,
      loadError: loadError,
      routings: routings,
      headline: 'Is this still your next move?',
      // Defaults minus Next: the item is already on the Next list, so
      // re-confirming as Next is what Keep is for. With no Next button the
      // default-on `nextActionDialog` modifier is inert; except it too so
      // the resolved action set reads cleanly.
      processInclude: const {ProcessAction.keep, ProcessAction.reclarify},
      processExcept: const {
        ProcessAction.next,
        ProcessAction.nextActionDialog,
      },
      // Shared with Daily Planning (#1522): the same list reads the same in
      // both ceremonies. Its next label never renders — the Next button is
      // excepted above.
      processLabels: reviewChoiceLabels(
        ReviewedList.next,
        currentActionText:
            current == null ? null : currentActions[current.id]?.actionText,
      ),
      emptyState: const ListReviewEmpty(
        icon: Icons.task_alt_outlined,
        title: 'Nothing on Next to review',
        subtitle: 'Tap Next to continue.',
      ),
      loadErrorTitle: "Couldn't load Next",
      // Surface the current Action's text so the reviewer sees the concrete
      // commitment they made, not just the Outcome title. It comes from the
      // same read as the time line below, so the card never pairs one
      // Action's words with another's time.
      subtextFor: (todo) => currentActions[todo.id]?.actionText,
      currentActionTextFor: (todo) => currentActions[todo.id]?.actionText,
      // Say when the Outcome's time opens in the coming week, under the
      // notes. Plain text: it names the day, it does not book it.
      metaFor: (todo) => _comingWeekTime(comingWeekLines[todo.id]),
      onRetry: () => notifier.loadNextSnapshot(),
      onRecordRouting: notifier.recordNextRouting,
      onKept: (todo) => notifier.recordKept(todo.id),
      onAdvance: notifier.advanceNext,
    );
  }

  /// The line that says when the Outcome's time opens in the coming week, or
  /// null when it does not open this week.
  Widget? _comingWeekTime(String? line) {
    if (line == null) return null;
    return Row(
      key: const Key('coming-week-time'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 2, right: 6),
          child: Icon(Icons.schedule, size: 14, color: Color(0xFF6B7280)),
        ),
        Expanded(
          child: Text(
            line,
            style: const TextStyle(
              fontSize: 14,
              color: Color(0xFF6B7280),
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}
