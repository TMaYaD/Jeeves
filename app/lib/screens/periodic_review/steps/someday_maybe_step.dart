/// Step 4 of the Weekly Review wizard: review each Someday/Maybe item one
/// at a time. The shared per-item-cursor body lives in [ListReviewStep] —
/// this file is a thin composition: provider slice + filters + empty-state
/// copy.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/periodic_review_provider.dart';
import '../../../widgets/process_to_handlers.dart';
import 'list_review_step.dart';

class SomedayMaybeStep extends ConsumerWidget {
  const SomedayMaybeStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav =
        ref.watch(periodicReviewProvider.select((s) => s.somedayNav));
    final loadError = ref.watch(
        periodicReviewProvider.select((s) => s.somedayLoadError));
    final routings = ref.watch(
        periodicReviewProvider.select((s) => s.somedayRoutings));
    final actionTexts = ref.watch(
        periodicReviewProvider.select((s) => s.actionTexts));
    final sublistNames = ref.watch(
        periodicReviewProvider.select((s) => s.somedaySublistNames));
    final notifier = ref.read(periodicReviewProvider.notifier);

    return ListReviewStep<Todo>(
      nav: nav,
      loadError: loadError,
      routings: routings,
      // Prefills the "Update next action" dialog from the Outcome's current
      // Action (ADR-0001 story 3).
      currentActionTextFor: (todo) => actionTexts[todo.id],
      headline: 'Worth pursuing now?',
      // The user can Keep on Someday, Re-clarify…, promote to Next,
      // mark Done, or Trash. Waiting For / Someday stay excluded because they
      // change little for an item already on Someday. Done stays offered
      // because a deferred Outcome that turns out to be achieved belongs on
      // the Done List: routing to Done stamps the Outcome's Completion and
      // moves it off Someday/Maybe (Completion ⊥ Intent, so intent stays
      // `maybe`). Promoting to Next uses the default-on `nextActionDialog`
      // modifier (left active by omitting it from `processExcept`) so the
      // item lands on the Next list with a defined action — the ellipsis
      // label signals it.
      processInclude: const {ProcessAction.keep, ProcessAction.reclarify},
      processExcept: const {
        ProcessAction.waitingFor,
        ProcessAction.someday,
      },
      processLabels: const {
        ProcessAction.keep: 'Keep on Someday',
        ProcessAction.next: 'Next Action…',
      },
      emptyState: const ListReviewEmpty(
        icon: Icons.star_border,
        title: 'Someday/Maybe is empty',
        subtitle: 'Tap Next to continue.',
      ),
      loadErrorTitle: "Couldn't load Someday/Maybe",
      // Say which list the Outcome waits on: its Sublist, or the default
      // Someday/Maybe list.
      metaFor: (todo) => _listName(todo.id, sublistNames[todo.id]),
      onRetry: () => notifier.loadSomedaySnapshot(),
      onRecordRouting: notifier.recordSomedayRouting,
      onKept: (todo) => notifier.recordKept(todo.id),
      onAdvance: notifier.advanceSomeday,
    );
  }

  /// The list the Outcome waits on, named under the notes.
  ///
  /// A Sublist names itself; an Outcome in no Sublist waits on the default
  /// Someday/Maybe list.
  Widget _listName(String todoId, String? sublistName) {
    return Row(
      key: Key('someday-list-name_$todoId'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2, right: 6),
          child: Icon(
            sublistName == null ? Icons.star_outline : Icons.bookmark_outline,
            size: 14,
            color: const Color(0xFF6B7280),
          ),
        ),
        Expanded(
          child: Text(
            sublistName ?? 'Someday/Maybe',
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
