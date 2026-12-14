/// The Estimate note on Daily Planning's Plan Summary step (issue #1361).
///
/// A quiet row under the capacity summary: when the last seven days of
/// finished work ran well over — or well under — their estimates, the user
/// reads why today's figures may not fit, and can swipe the note away for the
/// rest of the local day on this device.
///
/// The note carries no status colour and is not tappable: the capacity bar
/// keeps the only colour on the step, and the note is a word, not a door.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/estimate_accuracy.dart';
import '../../../models/estimate_note.dart';
import '../../../providers/clock_provider.dart';
import '../../../providers/estimate_note_provider.dart';

/// The note's opening line when the estimates ran short — Jeeves speak
/// (DESIGN.md § Voice): "sir", dry, no exclamation marks.
const List<String> estimateNoteShortLinePool = <String>[
  'Your estimates have run short lately, sir.',
  'Things have been taking longer than you allow, sir.',
];

/// The note's opening line when the estimates ran long.
const List<String> estimateNoteLongLinePool = <String>[
  'Your estimates have run long lately, sir.',
  'You have been finishing ahead of your estimates, sir.',
];

/// The draw for the note's opening line — a raw random draw, not a pool
/// index. Pass [seed] for a deterministic draw in tests.
int estimateNoteLineDraw({int? seed}) =>
    (seed == null ? Random() : Random(seed)).nextInt(1 << 31);

/// The opening-line pool for [direction].
List<String> estimateNoteLinePool(EstimateNoteDirection direction) =>
    direction == EstimateNoteDirection.runningShort
        ? estimateNoteShortLinePool
        : estimateNoteLongLinePool;

/// The note's second line: what the week cost against the plan, and what that
/// may mean for today.
///
/// The condition guarantees a gap of a fifth or more, so the figure's wording
/// is never "As planned".
String estimateNoteSecondLine({
  required EstimateNoteDirection direction,
  required EstimatePeriodFigure figure,
}) {
  final tail = direction == EstimateNoteDirection.runningShort
      ? "A little padding on today's figures may serve."
      : 'Today may hold more than the bar suggests.';
  return 'Work took ${figure.wording} than planned over the last 7 days. $tail';
}

/// The note's sentence for a screen reader.
///
/// Flutter 3.47 has no note role, so the note is a labelled container with
/// this sentence on it.
String estimateNoteSemanticsLabel({
  required EstimateNoteDirection direction,
  required EstimatePeriodFigure figure,
}) {
  final verdict = direction == EstimateNoteDirection.runningShort
      ? 'Your estimates have run short.'
      : 'Your estimates have run long.';
  return 'Estimate note: over the last 7 days, work took ${figure.wording} '
      'than planned. $verdict';
}

/// The note's presentation: the row, its copy and its dismiss affordances.
///
/// Presentational so its tests need no store: [EstimateNote] is the widget
/// that reads the week and records the dismissal.
class EstimateNoteView extends StatelessWidget {
  const EstimateNoteView({
    super.key,
    required this.direction,
    required this.figure,
    required this.line1Draw,
    required this.onDismiss,
  });

  /// Which way the week ran against its estimates.
  final EstimateNoteDirection direction;

  /// The last seven days' totals.
  final EstimatePeriodFigure figure;

  /// The draw that picks the opening line from the pool.
  final int line1Draw;

  /// Called when the user swipes the note away or asks for it to be
  /// dismissed.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final pool = estimateNoteLinePool(direction);
    final line1 = pool[line1Draw % pool.length];
    final line2 =
        estimateNoteSecondLine(direction: direction, figure: figure);
    final label = estimateNoteSemanticsLabel(
      direction: direction,
      figure: figure,
    );

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        container: true,
        // The note's visible lines say the same thing as the sentence below,
        // so they are kept out of the semantics tree: a screen reader reads
        // the note once, as the sentence, and offers the Dismiss action.
        excludeSemantics: true,
        label: label,
        customSemanticsActions: {
          const CustomSemanticsAction(label: 'Dismiss'): onDismiss,
        },
        child: Dismissible(
          key: const ValueKey<String>('estimate-note'),
          direction: DismissDirection.horizontal,
          onDismissed: (_) => onDismiss(),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFFF9FAFB),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: const Color(0xFFE5E7EB)),
            ),
            padding:
                const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.history_toggle_off,
                  size: 20,
                  color: Color(0xFF4B5563),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        line1,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1A1A2E),
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        line2,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF6B7280),
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The note on the step: it reads the week once, and goes away for the rest
/// of the local day when the user dismisses it.
class EstimateNote extends ConsumerStatefulWidget {
  const EstimateNote({super.key});

  @override
  ConsumerState<EstimateNote> createState() => _EstimateNoteState();
}

class _EstimateNoteState extends ConsumerState<EstimateNote> {
  /// The draw for the opening line, taken once so the line does not change
  /// under the user as the step rebuilds.
  late final int _line1Draw = estimateNoteLineDraw();

  /// Set the moment the user dismisses the note, so it goes at once rather
  /// than at the next read.
  bool _dismissed = false;

  /// Hides the note and records the dismissal.
  ///
  /// The note goes at once. If the phone does not keep the dismissal, the
  /// provider remembers it and writes it again the next time the note is
  /// read, so the note does not come back today either way.
  void _dismiss() {
    if (_dismissed) return;
    setState(() => _dismissed = true);
    // The write is not waited for: the note has gone, and a dismissal the
    // phone did not keep is written again later.
    unawaited(dismissEstimateNoteToday(ref.read(clockProvider)()));
  }

  @override
  Widget build(BuildContext context) {
    if (_dismissed) return const SizedBox.shrink();
    final async = ref.watch(estimateNoteProvider);
    if (!async.hasValue) return const SizedBox.shrink();
    final reading = async.requireValue;
    if (reading == null) return const SizedBox.shrink();
    return EstimateNoteView(
      direction: reading.direction,
      figure: reading.figure,
      line1Draw: _line1Draw,
      onDismiss: _dismiss,
    );
  }
}
