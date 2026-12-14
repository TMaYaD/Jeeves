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

import '../../providers/estimates_provider.dart';
import 'estimates_widget.dart';

/// The Statistics shell route.
class StatisticsScreen extends ConsumerWidget {
  const StatisticsScreen({super.key});

  /// The route the drawer's Statistics tile opens.
  static const String routePath = '/statistics';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(estimatesSummaryProvider).value;

    // Nothing until the ledger has answered. The read is local and quick,
    // and a spinner would say more than the page knows.
    if (summary == null) return const SizedBox.shrink();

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
              // The Estimates page itself arrives with the next step; the
              // path is the one it will take.
              onOpen: () => context.push('/statistics/estimates'),
            ),
            // The next widget joins here, 12 px below this one.
          ],
        ),
      ),
    );
  }
}
