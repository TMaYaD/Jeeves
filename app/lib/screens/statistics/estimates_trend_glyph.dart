/// The trend's glyph, and the tooltip that gives the word back.
///
/// Shared by the Estimates card and the Estimates page, so the same trend
/// reads the same way wherever it is shown.
///
/// On the card the glyph stands alone, so it carries the tooltip: tapping it
/// says what the trend means and leaves the reader where they were. On the
/// page the word is beside it, so the page needs only the glyph.
library;

import 'package:flutter/material.dart';

import '../../models/estimate_accuracy.dart';
import 'estimates_style.dart';

/// The glyph for a trend.
///
/// Material's outlined trend glyphs, in the neutral grey every figure and
/// trend on these surfaces uses.
IconData estimateTrendIcon(EstimateTrend trend) => switch (trend) {
  EstimateTrend.improving => Icons.trending_up,
  EstimateTrend.steady => Icons.trending_flat,
  EstimateTrend.gettingWorse => Icons.trending_down,
};

/// The trend's glyph on the card: neutral, 20 px in a 44 px target, with
/// the tooltip that gives the word back.
///
/// The target is larger than the line so the glyph can be hit without
/// looking, and it overflows the line rather than stretching it.
class EstimatesTrendGlyph extends StatelessWidget {
  const EstimatesTrendGlyph({
    super.key,
    required this.trend,
    required this.tooltip,
  });

  /// The trend the glyph stands for.
  final EstimateTrend trend;

  /// What the glyph says when it is tapped, and what a screen reader reads.
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        triggerMode: TooltipTriggerMode.tap,
        preferBelow: true,
        constraints: const BoxConstraints(maxWidth: 200),
        decoration: BoxDecoration(
          color: estimatesInk,
          borderRadius: BorderRadius.circular(4),
        ),
        textStyle: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
        child: SizedBox(
          width: 44,
          height: 24,
          child: OverflowBox(
            alignment: Alignment.center,
            maxWidth: 44,
            maxHeight: 44,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: Icon(
                  estimateTrendIcon(trend),
                  size: 20,
                  color: estimatesSecondaryText,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
