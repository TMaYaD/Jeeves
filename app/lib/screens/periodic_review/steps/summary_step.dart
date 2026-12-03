/// Final step of the Weekly Review wizard: confirmation screen with the
/// sitting's totals and a single Done button. Done closes this session;
/// only a final session stamps review completion. Both return the user to
/// /inbox.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../models/clarify_tally.dart';
import '../../../models/review_step_tally.dart';
import '../../../providers/periodic_review_provider.dart';
import '../../../widgets/meta_chip.dart' show formatMinutesLabel;

/// Copy pools for the summary's opening line — Jeeves speak (DESIGN.md
/// § Voice): first person, "sir", dry understatement, no exclamation marks.
///
/// Pooled so the app does not repeat itself, and drawn once per mount so the
/// line does not change under the user as the page rebuilds — the
/// `clarify_step.dart` idiom.
///
/// Every pool has a **singular** variant, because one item is the everyday
/// case and "1 items" is not English.
const _reviewSummarySeveralItemsPool = <String>[
  'I make it {n} in {t}, sir.',
  '{n} in {t}, sir.',
  'That was {n} in {t}, sir.',
];

const _reviewSummaryOneItemPool = <String>[
  'I make it 1 item in {t}, sir.',
  '1 item in {t}, sir.',
  'That was 1 item in {t}, sir.',
];

/// Nothing was waiting. The sitting still took time, and the line says so.
const _reviewSummaryNoItemsPool = <String>[
  'Nothing wanted your attention, sir. It took {t}.',
  '{t}, sir, and nothing that wanted reviewing.',
];

/// The draw for the summary's opening line — a raw random draw, not a pool
/// index. Pass [seed] for a deterministic draw in tests.
int reviewSummarySittingDraw({int? seed}) =>
    (seed == null ? Random() : Random(seed)).nextInt(1 << 31);

/// Every opening line the summary can draw for [itemCount] items in
/// [durationLabel], in pool order.
///
/// The counts are already substituted. The list is public so a test can walk
/// every wording of a given count without asserting on the exact sentence.
List<String> reviewSummarySittingLines({
  required int itemCount,
  required String durationLabel,
}) {
  final pool = switch (itemCount) {
    0 => _reviewSummaryNoItemsPool,
    1 => _reviewSummaryOneItemPool,
    _ => _reviewSummarySeveralItemsPool,
  };
  final noun = itemCount == 1 ? '1 item' : '$itemCount items';
  return pool
      .map((line) =>
          line.replaceAll('{n}', noun).replaceAll('{t}', durationLabel))
      .toList();
}

/// The summary's opening line for [itemCount] items in [durationLabel],
/// taken from the pool at [draw].
String reviewSummarySittingLine({
  required int itemCount,
  required String durationLabel,
  required int draw,
}) {
  final lines = reviewSummarySittingLines(
    itemCount: itemCount,
    durationLabel: durationLabel,
  );
  return lines[draw % lines.length];
}

/// The sitting's time in the app's duration format: hours and minutes, or
/// minutes under an hour.
///
/// Never less than a minute — a sitting that took seconds still took time,
/// and "0m" would read as no sitting at all.
String reviewSummaryDurationLabel(Duration duration) {
  final minutes = (duration.inSeconds / 60).round().clamp(1, 1 << 30);
  return formatMinutesLabel(minutes);
}

class SummaryStep extends ConsumerStatefulWidget {
  const SummaryStep({super.key});

  @override
  ConsumerState<SummaryStep> createState() => _SummaryStepState();
}

class _SummaryStepState extends ConsumerState<SummaryStep> {
  bool _completing = false;
  String? _completeError;
  Future<int>? _remainingItems;

  /// The raw draw for this mount's opening line. Taken once, so the line does
  /// not change under the user as the page rebuilds.
  late final int _draw;

  @override
  void initState() {
    super.initState();
    _draw = reviewSummarySittingDraw();
    if (!ref.read(periodicReviewProvider).isFinalSession) {
      _remainingItems = ref.read(periodicReviewProvider.notifier).remainingItemCount();
    }
  }


  Future<void> _onDone() async {
    if (_completing) return;
    setState(() {
      _completing = true;
      _completeError = null;
    });
    try {
      final notifier = ref.read(periodicReviewProvider.notifier);
      if (ref.read(periodicReviewProvider).isFinalSession) {
        await notifier.completeReview();
      } else {
        await notifier.completeSession();
      }
      if (!mounted) return;
      context.go('/inbox');
    } catch (e) {
      if (!mounted) return;
      setState(() => _completeError = e.toString());
    } finally {
      if (mounted) setState(() => _completing = false);
    }
  }

  /// The Inbox row's value.
  ///
  /// The counts come from the database, not from the session's routing
  /// bookkeeping — the same line the Clarify Inbox step's last page showed,
  /// so the two cannot disagree. An empty Inbox has nothing to count, and a
  /// count that has not arrived yet says so rather than reporting a zero.
  String _inboxValue(PeriodicReviewState state, ClarifyTally? tally) {
    if (state.inboxNav.length == 0) return 'Nothing to review';
    if (tally == null) return 'Loading…';
    return clarifyTallySubtitle(
      tally,
      snapshotLength: state.inboxNav.length,
      onLastPage: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(periodicReviewProvider);
    final inboxTally =
        ref.watch(periodicReviewInboxTallyProvider).asData?.value;

    final sittingLine = reviewSummarySittingLine(
      itemCount: state.itemCount,
      durationLabel: reviewSummaryDurationLabel(state.sittingDuration),
      draw: _draw,
    );

    return ListView(
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
      children: [
        const Center(
          child: Icon(Icons.check_circle, size: 88, color: Color(0xFF059669)),
        ),
        const SizedBox(height: 24),
        Center(
          child: Text(
            state.isFinalSession ? 'Weekly Review Complete' : 'Session Complete',
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
              color: Color(0xFF1A1A2E),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: Text(
            sittingLine,
            key: const Key('review_summary_sitting_line'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1A1A2E),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE5E7EB)),
          ),
          child: Column(
            // Stretch so each row's Wrap spans the card's width: a long
            // value drops whole to its own line instead of overflowing.
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SummaryRow(
                key: const Key('review_summary_inbox'),
                label: 'Inbox',
                value: _inboxValue(state, inboxTally),
              ),
              // The Bypassed step is shown only when the session holds a
              // Bypassed Outcome, so its row is shown only then.
              if (state.bypassedNav.length > 0)
                _SummaryRow(
                  key: const Key('review_summary_bypassed'),
                  label: 'Bypassed Outcomes',
                  value: reviewStepTallyText(state.bypassedTally),
                ),
              _SummaryRow(
                key: const Key('review_summary_waiting_for'),
                label: 'Waiting For',
                value: reviewStepTallyText(state.waitingForTally),
              ),
              _SummaryRow(
                key: const Key('review_summary_next'),
                label: 'Next',
                value: reviewStepTallyText(state.nextTally),
              ),
              _SummaryRow(
                key: const Key('review_summary_someday'),
                label: 'Someday/Maybe',
                value: reviewStepTallyText(state.somedayTally),
              ),
            ],
          ),
        ),
        if (!state.isFinalSession)
          FutureBuilder<int>(
            future: _remainingItems,
            builder: (context, snapshot) => Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                snapshot.hasData
                    ? '${snapshot.data} items still to review'
                    : snapshot.hasError
                        ? 'The remaining items will be ready next session.'
                        : 'Counting remaining items…',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        const SizedBox(height: 32),
        if (_completeError != null) ...[
          Container(
            key: const Key('periodic_review_complete_error'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFFCA5A5)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.error_outline,
                    size: 18, color: Color(0xFFB91C1C)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    "Couldn't complete the review: $_completeError",
                    style: const TextStyle(
                      fontSize: 13,
                      color: Color(0xFF991B1B),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        FilledButton(
          key: const Key('periodic_review_done'),
          onPressed: _completing ? null : _onDone,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF059669),
            disabledBackgroundColor: const Color(0xFFD1D5DB),
            padding: const EdgeInsets.symmetric(vertical: 16),
          ),
          child: Text(
            _completeError != null ? 'Retry' : 'Done',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    super.key,
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      // A full-width Wrap: the label and the value share a line while they
      // fit, and a long value drops whole to its own line rather than
      // overflowing beside the label.
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        children: [
          Text(
            label,
            style: const TextStyle(
                fontSize: 14, color: Color(0xFF6B7280)),
          ),
          Text(
            value,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1A1A2E),
            ),
          ),
        ],
      ),
    );
  }
}
