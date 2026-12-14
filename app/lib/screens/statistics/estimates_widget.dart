import 'dart:math';

import 'package:flutter/material.dart';

import '../../models/estimate_accuracy.dart';
import 'estimates_copy.dart';
import 'estimates_style.dart';
import 'estimates_trend_glyph.dart';

/// The Estimates widget on the Statistics page.
///
/// The card is one tap target: it opens the Estimates page. The trend glyphs
/// inside it are their own tap targets — a tap on one says what the trend
/// means and leaves the page where it was.
///
/// The figures and the trend carry no colour of their own: DESIGN.md spends
/// amber on "worth your eye" and red on "a limit passed", and neither is
/// true of an estimate. The words carry the meaning, and the glyph always has
/// a way to give its word back (the tooltip).
class EstimatesWidget extends StatefulWidget {
  const EstimatesWidget({
    super.key,
    required this.summary,
    required this.onOpen,
  });

  /// The ledger, read at the moment the widget was built.
  final EstimatesSummary summary;

  /// Opens the Estimates page.
  final VoidCallback onOpen;

  @override
  State<EstimatesWidget> createState() => _EstimatesWidgetState();
}

class _EstimatesWidgetState extends State<EstimatesWidget> {
  final Random _random = Random();

  /// The empty state's first line, drawn once so it does not change under
  /// the reader while they look at it.
  late final String _emptyFirstLine = estimatesEmptyFirstLine(
    hasEverCountedOutcome: widget.summary.hasEverCountedOutcome,
    random: _random,
  );

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    final isEmpty = summary.last30Days.figure.outcomeCount == 0;

    return Semantics(
      container: true,
      button: true,
      label: estimatesWidgetSemanticsLabel(summary),
      onTap: widget.onOpen,
      // The trend glyphs are their own nodes: each carries the tooltip
      // message, so a screen reader can read the trend without the card's
      // sentence having to spell it out twice.
      explicitChildNodes: true,
      child: Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: const BorderSide(color: estimatesBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          // The card's own semantics node carries the label and the press;
          // the ink's would only add a second, blank button.
          excludeFromSemantics: true,
          onTap: widget.onOpen,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const _HeaderRow(),
                const SizedBox(height: 12),
                if (isEmpty) ..._emptyContent() else ..._figureContent(summary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The card's own figure: the last seven days, or the last thirty when the
  /// seven hold nothing.
  List<Widget> _figureContent(EstimatesSummary summary) {
    final headline = summary.last7Days.figure.outcomeCount > 0
        ? summary.last7Days
        : summary.last30Days;
    final days = headline.period == EstimatePeriod.last7Days ? 7 : 30;
    final wording = headline.figure.wording;
    return [
      _QuietText(wording, style: estimatesHeadlineStyle),
      const SizedBox(height: 2),
      _QuietText(
        wording == asPlannedWording
            ? 'over the last $days days'
            : 'than planned, over the last $days days',
        style: estimatesSublineStyle,
      ),
      const SizedBox(height: 12),
      _PeriodLine(summary: summary.last7Days),
      // The two period lines are 12 px apart, as the card is drawn. The room
      // a trend glyph's 44 px target needs comes out of the line that holds
      // the glyph, not out of this gap, so the lines stay 12 px apart whether
      // a trend is shown or not.
      const SizedBox(height: 12),
      _PeriodLine(summary: summary.last30Days),
    ];
  }

  /// The empty card: the header row and the Jeeves pair.
  List<Widget> _emptyContent() => [
    _QuietText(_emptyFirstLine, style: estimatesEmptyFirstStyle),
    const SizedBox(height: 4),
    _QuietText(estimatesEmptyWidgetLine, style: estimatesEmptySecondStyle),
  ];
}

/// The card's header row: the timer and the eyebrow on the left, the
/// chevron on the right.
class _HeaderRow extends StatelessWidget {
  const _HeaderRow();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // The timer names the estimate, so it wears the estimate's colour —
        // the same blue the Est chip wears on the Estimates page.
        const Icon(
          Icons.timer_outlined,
          size: 16,
          color: estimatesEstimateBlue,
        ),
        const SizedBox(width: 6),
        const Expanded(
          child: _QuietText('ESTIMATES', style: estimatesEyebrowStyle),
        ),
        const Icon(Icons.chevron_right, size: 22, color: estimatesMutedText),
      ],
    );
  }
}

/// One period's line: its name on the left, its figure and its trend on the
/// right.
class _PeriodLine extends StatelessWidget {
  const _PeriodLine({required this.summary});

  final EstimatePeriodSummary summary;

  @override
  Widget build(BuildContext context) {
    final figure = summary.figure;
    final trend = summary.trend;
    return Container(
      padding: const EdgeInsets.only(top: 8),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: estimatesHairline)),
      ),
      child: Row(
        // The glyph's 44 px target makes this row taller than its words.
        // The words stay at the top of it, so the hairline keeps its 8 px
        // above them, and the glyph's icon stands on the same line. The room
        // the target needs is this line's own: the gap between the two lines
        // stays 12 px, whether a trend is shown or not.
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _QuietText(
              estimatesPeriodLabel(summary.period),
              style: estimatesPeriodLabelStyle,
            ),
          ),
          if (figure.outcomeCount == 0)
            const _QuietText('No data yet', style: estimatesNoDataStyle)
          else ...[
            _QuietText(figure.wording, style: estimatesPeriodFigureStyle),
            if (trend != null)
              EstimatesTrendGlyph(trend: trend, tooltip: summary.trendTooltip!),
          ],
        ],
      ),
    );
  }
}

/// A piece of the card's visible text.
///
/// The card is one button and reads as one sentence, so the visible words are
/// kept out of the semantics tree; the card's own label says them.
class _QuietText extends StatelessWidget {
  const _QuietText(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) =>
      ExcludeSemantics(child: Text(text, style: style));
}

// ---- The card's sentence ---------------------------------------------------

/// The card's semantics label, one sentence.
///
/// "Estimates: last 7 days, work took 30% longer than planned, improving;
/// last 30 days, 18% longer, getting worse. Open Estimates."
///
/// The first period says what the work took; the later ones give the figure
/// on its own, as the sentence in the issue does.
///
/// A hidden trend takes its word with it: the sentence says what it knows.
String estimatesWidgetSemanticsLabel(EstimatesSummary summary) {
  if (summary.last30Days.figure.outcomeCount == 0) {
    final state = summary.hasEverCountedOutcome
        ? 'nothing measured in the last 30 days'
        : 'nothing to measure yet';
    return 'Estimates: $state. Open Estimates.';
  }
  return 'Estimates: ${_periodClause(summary.last7Days, withWorkTook: true)}; '
      '${_periodClause(summary.last30Days)}. Open Estimates.';
}

/// One period's clause of the card's sentence.
String _periodClause(
  EstimatePeriodSummary summary, {
  bool withWorkTook = false,
}) {
  final days = summary.period == EstimatePeriod.last7Days ? 7 : 30;
  final figure = summary.figure;
  if (figure.outcomeCount == 0) {
    return 'last $days days, no data yet';
  }
  final wording = figure.wording.toLowerCase();
  final suffix = withWorkTook && figure.wording != asPlannedWording
      ? ' than planned'
      : '';
  final trend = summary.trend;
  final trendClause = trend == null ? '' : ', ${trend.label.toLowerCase()}';
  final lead = withWorkTook ? 'work took ' : '';
  return 'last $days days, $lead$wording$suffix$trendClause';
}
