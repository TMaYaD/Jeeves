/// The Statistics page: what the app knows about your work.
///
/// One card so far — the Estimates widget — and the room for the cards that
/// follow it. The card opens the Estimates page, which holds the ledger in
/// full; the card itself carries the one figure worth glancing at.
///
/// The page is a list of widgets, so the next stat is a child rather than a
/// rewrite. Only the Estimates widget ships in this story: the canvas's other
/// tiles are placeholders for later widgets, and a placeholder that answers
/// nothing is worse than none.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/estimate_accuracy.dart';
import '../../providers/clock_provider.dart';
import '../../providers/estimates_provider.dart';
import 'estimates_screen.dart';
import 'estimates_widget.dart';

/// The Statistics shell route.
class StatisticsScreen extends ConsumerWidget {
  const StatisticsScreen({super.key});

  /// The route the drawer's Statistics tile opens.
  static const String routePath = '/statistics';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ledger = ref.watch(countedOutcomesProvider);

    // Nothing until the ledger has answered. The read is local and quick,
    // and a spinner would say more than the page knows.
    if (!ledger.hasValue && !ledger.hasError) return const SizedBox.shrink();

    // A failed read leaves the page with its empty card: the page has an
    // empty state and no error state of its own (#51 § 6).
    final outcomes = ledger.value ?? const <CountedOutcome>[];

    // The summary is dated at the moment the page renders: the periods end
    // at "now", and "now" moves (#51 § 1, Live: recompute on each open).
    final summary = EstimatesSummary.from(
      outcomes,
      ref.watch(clockProvider)().toUtc(),
    );

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        // The column stops growing on a wide surface: a stat reads at the
        // width it was drawn at.
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            EstimatesWidget(
              summary: summary,
              onOpen: () => context.push(EstimatesScreen.routePath),
            ),
            // The next widget joins here, 12 px below this one.
          ],
        ),
      ),
    );
  }
}
