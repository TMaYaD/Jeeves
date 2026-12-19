/// Step 1 of the daily planning ritual: Clarify Inbox.
///
/// Delegates the per-item / loading / completion branching to the shared
/// [ClarifyStep] widget, passing:
///
/// - [nav] — the DPR inbox snapshot cursor.
/// - [routings] — in-session routing history keyed by cursor index
///   ([FocusSessionPlanningState.inboxRoutings] carries [RoutingKind] values
///   directly — no projection needed).
/// - [onAfterRoute] — records the routing in DPR state and advances the
///   cursor via [FocusSessionPlanningNotifier.recordInboxRoutingAndAdvance].
/// - [onLoad] — kicks [FocusSessionPlanningNotifier.loadInboxSnapshot] on the
///   first frame the snapshot is not yet loaded.
///
/// Navigation is index-based; the snapshot pins the order, while per-item
/// attributes are read live from Drift via [ClarifyCard]. Nothing typed there
/// is written to the Capture (ADR-0023), so the in-progress draft is held in
/// [ClarifyRetention] — outside the planning state, because it is per-Capture
/// working memory rather than part of the session record — and Skip and Back
/// keep the typing.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/clarify_retention_provider.dart';
import '../../../providers/focus_session_planning_provider.dart';
import '../../../widgets/ceremony/clarify_step.dart';
import '../../../widgets/process_to_handlers.dart';

class InboxClarificationStep extends ConsumerWidget {
  const InboxClarificationStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav =
        ref.watch(focusSessionPlanningProvider.select((s) => s.inboxNav));
    final routings = ref.watch(
        focusSessionPlanningProvider.select((s) => s.inboxRoutings));
    // The step's last page reports what the sitting amounted to. The counts
    // come from the database, so they match what comes back at the next
    // sitting.
    final tally = ref.watch(planningInboxTallyProvider).asData?.value;
    // The day's energy, when the Energy Check has been answered. The
    // two-minute offer is made only when the day has the energy for the step.
    final dayEnergy =
        ref.watch(focusSessionPlanningProvider.select((s) => s.energyLevel));

    return ClarifyStep(
      nav: nav,
      routings: routings,
      tally: tally,
      onAfterRoute: (action) async {
        // `nextActionDialog` *does* arrive here: [ClarifyCard] leaves the
        // modifier on for a Capture, so Next opens the dialog and reports the
        // modifier rather than the plain route (issue #689). The shared
        // extension collapses it onto `nextAction` — the destination the
        // routing actually landed on — so the session record is true. `keep`
        // is the one action that cannot arrive: the card does not include it.
        // It returns null there, recording no routing.
        final kind = action.toRoutingKind();
        if (kind == null) return;
        ref
            .read(focusSessionPlanningProvider.notifier)
            .recordInboxRoutingAndAdvance(kind);
      },
      // The n-m verdict picked no destination, so there is no routing to
      // record — only the cursor advance. It is one Capture forward, not a
      // Skip: the verdict completed a Capture rather than setting the rest of
      // the inbox aside, so the walk continues. The same advance is what
      // Continue does when the Capture on screen has been deleted.
      onAdvance: () async =>
          ref.read(focusSessionPlanningProvider.notifier).nextInboxItem(),
      onLoad: () =>
          ref.read(focusSessionPlanningProvider.notifier).loadInboxSnapshot(),
      retention: ref.read(clarifyRetentionProvider),
      dayEnergy: dayEnergy,
    );
  }
}
