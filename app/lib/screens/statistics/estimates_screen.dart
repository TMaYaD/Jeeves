/// The Estimates page: the ledger in full (issue #51).
///
/// The card on the Statistics page holds one figure; this page holds the
/// whole ledger — both periods, what the period before each of them said,
/// and the counted Outcomes each period is made of.
///
/// The two period cards are toggle buttons: one of them is selected, and the
/// selection swaps the list below. The selection is widget state and is not
/// persisted; each time the page opens it starts on the last seven days,
/// unless those hold nothing and the last thirty days hold something.
///
/// The figures carry no colour of their own: DESIGN.md spends amber on "worth
/// your eye" and red on "a passed limit", and neither is true of an
/// estimate. The two colours that do appear — the estimate blue and the
/// logged green — name what a number is, not how it went: the Actual chip is
/// always green, whichever way the two came out.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../models/estimate_accuracy.dart';
import '../../providers/clock_provider.dart';
import '../../providers/estimates_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/meta_chip.dart' show MetaChip, formatMinutesLabel;
import 'estimates_copy.dart';
import 'estimates_style.dart';
import 'estimates_trend_glyph.dart';

/// The page's intro, above the period cards.
const String estimatesPageIntro =
    'How long your finished Outcomes took against what you planned. '
    'Pick a period to see its Outcomes.';

/// The list header's note, under the period's name.
const String estimatesListNote =
    'Done, with an estimate and logged time. Newest first.';

/// The Estimates page, outside the shell: a page over the Statistics page,
/// with a way back to it.
class EstimatesScreen extends ConsumerWidget {
  const EstimatesScreen({super.key});

  /// The route the Estimates card opens.
  static const String routePath = '/statistics/estimates';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ledger = ref.watch(countedOutcomesProvider);
    final outcomes = ledger.value;
    final nowUtc = ref.watch(clockProvider)().toUtc();

    // The summary is dated at the moment the page renders: the periods end
    // at "now", and "now" moves. Each surface dates the ledger at its own
    // opening, so the page never shows a figure the Statistics card read
    // before the page opened (#51 § 1, Live: recompute on each open).
    final summary = outcomes == null
        ? null
        : EstimatesSummary.from(outcomes, nowUtc);

    return Scaffold(
      appBar: const AppTitleBar(
        title: 'Estimates',
        leading: AppTitleBarLeading.back,
        // The way out names where it leads, because "Back" alone does not say
        // which of the app's pages it is.
        leadingTooltip: 'Back to Statistics',
      ),
      backgroundColor: Colors.white,
      body: _body(ledger, summary, nowUtc),
    );
  }

  /// The page's body.
  ///
  /// Nothing until the ledger has answered: the read is local and quick, and
  /// a spinner would say more than the page knows. A failed read has no
  /// state of its own — the page's empty state stands in for it, and the
  /// read is tried again when the page is opened next (#51 § 6).
  Widget _body(
    AsyncValue<List<CountedOutcome>> ledger,
    EstimatesSummary? summary,
    DateTime nowUtc,
  ) {
    if (summary == null) {
      return ledger.hasError
          ? const _EmptyEstimates(hasEverCountedOutcome: false)
          : const SizedBox.shrink();
    }
    if (summary.isEmpty) {
      return _EmptyEstimates(
        hasEverCountedOutcome: summary.hasEverCountedOutcome,
      );
    }
    return EstimatesView(summary: summary, nowUtc: nowUtc);
  }
}

/// The ledger, laid out: the intro, the period cards, and the selected
/// period's Outcomes.
class EstimatesView extends StatefulWidget {
  const EstimatesView({super.key, required this.summary, required this.nowUtc});

  /// The ledger, read at the moment the view was built.
  final EstimatesSummary summary;

  /// Now, in UTC: the day the rows are counted from.
  final DateTime nowUtc;

  @override
  State<EstimatesView> createState() => _EstimatesViewState();
}

class _EstimatesViewState extends State<EstimatesView> {
  /// The selected period.
  ///
  /// The last seven days each time the page opens, unless they hold nothing
  /// and the last thirty days hold something.
  late EstimatePeriod _selected = _defaultPeriod(widget.summary);

  static EstimatePeriod _defaultPeriod(EstimatesSummary summary) =>
      summary.last7Days.figure.outcomeCount == 0 &&
          summary.last30Days.figure.outcomeCount > 0
      ? EstimatePeriod.last30Days
      : EstimatePeriod.last7Days;

  @override
  Widget build(BuildContext context) {
    final period = widget.summary.period(_selected);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: [
        const Text(
          estimatesPageIntro,
          style: TextStyle(
            fontSize: 14,
            height: 1.45,
            color: estimatesSecondaryText,
          ),
        ),
        const SizedBox(height: 16),
        _PeriodCards(
          summary: widget.summary,
          selected: _selected,
          onSelect: (period) => setState(() => _selected = period),
        ),
        const SizedBox(height: 16),
        _ListHeader(period: period),
        const SizedBox(height: 8),
        for (final outcome in period.outcomes) ...[
          _OutcomeRow(outcome: outcome, nowUtc: widget.nowUtc),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

/// The two period cards, side by side. One of them is selected.
class _PeriodCards extends StatelessWidget {
  const _PeriodCards({
    required this.summary,
    required this.selected,
    required this.onSelect,
  });

  final EstimatesSummary summary;
  final EstimatePeriod selected;
  final ValueChanged<EstimatePeriod> onSelect;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Period',
      // The two cards stand side by side at the same height. A list gives its
      // children an unbounded height, so the equal height is measured first.
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _PeriodCard(
                summary: summary.last7Days,
                selected: selected == EstimatePeriod.last7Days,
                onSelect: () => onSelect(EstimatePeriod.last7Days),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _PeriodCard(
                summary: summary.last30Days,
                selected: selected == EstimatePeriod.last30Days,
                onSelect: () => onSelect(EstimatePeriod.last30Days),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One period's card: its figure, its count, and its trend.
class _PeriodCard extends StatelessWidget {
  const _PeriodCard({
    required this.summary,
    required this.selected,
    required this.onSelect,
  });

  final EstimatePeriodSummary summary;
  final bool selected;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final figure = summary.figure;
    final trend = summary.trend;
    final hasOutcomes = figure.outcomeCount > 0;

    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: _semanticsLabel(),
      onTap: onSelect,
      child: Material(
        color: selected ? estimatesBrandSoft : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(
            color: selected ? estimatesBrand : estimatesBorder,
            width: 2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          // The card's own semantics node carries the label, the state and
          // the press; the ink's would only add a second, blank button.
          excludeFromSemantics: true,
          onTap: onSelect,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _QuietText(
                  estimatesPeriodLabel(summary.period).toUpperCase(),
                  style: _eyebrowStyle,
                ),
                const SizedBox(height: 8),
                _QuietText(
                  hasOutcomes ? figure.wording : 'No data yet',
                  style: _figureStyle,
                ),
                if (hasOutcomes && figure.plannedSuffix.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  _QuietText('than planned', style: _plannedStyle),
                ],
                const SizedBox(height: 8),
                _QuietText(
                  _countLabel(figure.outcomeCount),
                  style: _countStyle,
                ),
                if (trend != null) ...[
                  const SizedBox(height: 8),
                  _TrendBlock(summary: summary),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The card's count: "9 Outcomes", "1 Outcome", "0 Outcomes".
  String _countLabel(int count) =>
      '$count ${count == 1 ? 'Outcome' : 'Outcomes'}';

  /// The card's sentence.
  String _semanticsLabel() {
    final days = summary.period.days;
    final figure = summary.figure;
    if (figure.outcomeCount == 0) {
      return 'Last $days days: no data yet.';
    }
    final wording = figure.wording;
    final took = wording == asPlannedWording
        ? 'work took as long as planned'
        : 'work took ${wording.toLowerCase()} than planned';
    final sentence =
        'Last $days days: $took, from ${figure.outcomeCount} '
        '${figure.outcomeCount == 1 ? 'Outcome' : 'Outcomes'}.';
    final tooltip = summary.trendTooltip;
    if (tooltip == null) return sentence;
    return '$sentence $tooltip.';
  }
}

/// A card's trend block: the glyph, the word, and what the period before
/// said.
class _TrendBlock extends StatelessWidget {
  const _TrendBlock({required this.summary});

  final EstimatePeriodSummary summary;

  @override
  Widget build(BuildContext context) {
    final trend = summary.trend!;

    return Container(
      padding: const EdgeInsets.only(top: 8),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: estimatesHairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                estimateTrendIcon(trend),
                size: 18,
                color: estimatesSecondaryText,
              ),
              const SizedBox(width: 4),
              _QuietText(trend.label, style: _trendWordStyle),
            ],
          ),
          const SizedBox(height: 4),
          _QuietText(summary.previousPeriodPhrase, style: _earlierStyle),
        ],
      ),
    );
  }
}

/// The list's header: the period's name and how many Outcomes it holds.
class _ListHeader extends StatelessWidget {
  const _ListHeader({required this.period});

  final EstimatePeriodSummary period;

  @override
  Widget build(BuildContext context) {
    final count = period.figure.outcomeCount;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _QuietText(
          '${estimatesPeriodLabel(period.period).toUpperCase()} · '
          '$count ${count == 1 ? 'OUTCOME' : 'OUTCOMES'}',
          style: estimatesEyebrowStyle,
        ),
        const SizedBox(height: 4),
        // The note is the one visible word with no sentence carrying it: it
        // says what the list holds and how it is ordered, so a screen reader
        // hears it.
        Text(estimatesListNote, style: _listNoteStyle),
      ],
    );
  }
}

/// One counted Outcome: what it took, beside what was expected.
class _OutcomeRow extends StatelessWidget {
  const _OutcomeRow({required this.outcome, required this.nowUtc});

  final CountedOutcome outcome;
  final DateTime nowUtc;

  @override
  Widget build(BuildContext context) {
    final wording = estimateWording(
      loggedMinutes: outcome.loggedMinutes,
      estimateMinutes: outcome.estimateMinutes,
    );
    final longest = outcome.estimateMinutes > outcome.loggedMinutes
        ? outcome.estimateMinutes
        : outcome.loggedMinutes;

    return Semantics(
      container: true,
      label: _semanticsLabel(wording),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: estimatesDoneRowFill,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: estimatesDoneRowBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.check_circle,
                  size: 20,
                  color: estimatesLoggedGreen,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _QuietText(outcome.title, style: _rowTitleStyle),
                ),
                const SizedBox(width: 10),
                _QuietText(wording, style: _rowWordingStyle),
              ],
            ),
            const SizedBox(height: 6),
            // The row's sentence already says the date, the estimate and the
            // time taken; the chips and the date say them again, in pieces.
            ExcludeSemantics(
              child: Row(
                children: [
                  const SizedBox(width: 30),
                  Expanded(
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _QuietText(
                          _completionDateLabel(outcome.doneAtUtc, nowUtc),
                          style: _rowDateStyle,
                        ),
                        MetaChip(
                          icon: Icons.timer_outlined,
                          label:
                              'Est ${formatMinutesLabel(outcome.estimateMinutes)}',
                          color: estimatesEstimateBlue,
                        ),
                        MetaChip(
                          icon: Icons.history_toggle_off_outlined,
                          label:
                              'Actual ${formatMinutesLabel(outcome.loggedMinutes)}',
                          color: estimatesLoggedGreen,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            // The bars say the same thing as the numbers above them; a screen
            // reader has no use for them.
            ExcludeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _Bar(
                    minutes: outcome.estimateMinutes,
                    longest: longest,
                    color: estimatesEstimateBlue,
                  ),
                  const SizedBox(height: 2),
                  _Bar(
                    minutes: outcome.loggedMinutes,
                    longest: longest,
                    color: estimatesLoggedGreen,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The row's sentence: "Draft Q1 budget memo, done Today. Estimated 30m,
  /// took 45m: 50% longer."
  String _semanticsLabel(String wording) =>
      '${outcome.title}, done ${_completionDateLabel(outcome.doneAtUtc, nowUtc)}. '
      'Estimated ${formatMinutesLabel(outcome.estimateMinutes)}, '
      'took ${formatMinutesLabel(outcome.loggedMinutes)}: $wording.';

  /// The day the Outcome was completed: "Today", "Yesterday", or the date.
  ///
  /// The days are counted on the calendar, not on the clock: across a
  /// daylight-saving change two consecutive local midnights can be 23 hours
  /// apart, and counting hours would call yesterday's Outcome "today".
  String _completionDateLabel(DateTime doneAtUtc, DateTime nowUtc) {
    final done = doneAtUtc.toLocal();
    final today = nowUtc.toLocal();
    final days = DateTime.utc(
      today.year,
      today.month,
      today.day,
    ).difference(DateTime.utc(done.year, done.month, done.day)).inDays;
    if (days == 0) return 'Today';
    if (days == 1) return 'Yesterday';
    return DateFormat('EEE, MMM d').format(done);
  }
}

/// One of the row's two bars: the value against the longer of the two.
class _Bar extends StatelessWidget {
  const _Bar({
    required this.minutes,
    required this.longest,
    required this.color,
  });

  final int minutes;
  final int longest;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 4,
      child: FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: longest == 0 ? 0 : minutes / longest,
        child: Container(
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}

/// The empty page: the ledger has nothing in it.
///
/// The page says so in Jeeves' words, and offers the way back to work.
class _EmptyEstimates extends StatefulWidget {
  const _EmptyEstimates({required this.hasEverCountedOutcome});

  /// Whether the ledger has ever held a counted Outcome.
  final bool hasEverCountedOutcome;

  @override
  State<_EmptyEstimates> createState() => _EmptyEstimatesState();
}

class _EmptyEstimatesState extends State<_EmptyEstimates> {
  final Random _random = Random();

  /// The first line, drawn once so it does not change under the reader
  /// while they look at it.
  late final String _firstLine = estimatesEmptyFirstLine(
    hasEverCountedOutcome: widget.hasEverCountedOutcome,
    random: _random,
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            child: Column(
              // Bottom-weighted: the empty page sits low, the way a page that
              // has nothing to show does.
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const _EmptyGlyph(),
                const SizedBox(height: 16),
                Text(
                  _firstLine,
                  style: estimatesEmptyFirstStyle,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  estimatesEmptyPageLine,
                  style: _emptySecondStyle,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () => context.go('/focus'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: estimatesBrand,
                    side: const BorderSide(color: estimatesBorder),
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(2),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: const Text('Go to Now'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The empty page's mark: the insight glyph on a soft brand circle.
class _EmptyGlyph extends StatelessWidget {
  const _EmptyGlyph();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 64,
      height: 64,
      decoration: const BoxDecoration(
        color: estimatesBrandSoft,
        shape: BoxShape.circle,
      ),
      child: const Icon(Icons.insights, size: 32, color: estimatesBrand),
    );
  }
}

/// A piece of the Estimates page's visible text.
///
/// The page reads its parts aloud in sentences, so the visible words are
/// kept out of the semantics tree and the sentences carry them.
class _QuietText extends StatelessWidget {
  const _QuietText(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) =>
      ExcludeSemantics(child: Text(text, style: style));
}

// ---- The page's type --------------------------------------------------------

const _eyebrowStyle = TextStyle(
  fontSize: 10,
  fontWeight: FontWeight.w700,
  letterSpacing: 1.6,
  color: estimatesMutedText,
);

const _figureStyle = TextStyle(
  fontSize: 21,
  fontWeight: FontWeight.w700,
  letterSpacing: -0.21,
  color: estimatesInk,
);

const _plannedStyle = TextStyle(fontSize: 13, color: estimatesSecondaryText);

const _countStyle = TextStyle(fontSize: 12, color: estimatesMutedText);

const _trendWordStyle = TextStyle(
  fontSize: 13,
  fontWeight: FontWeight.w600,
  color: estimatesInk,
);

const _earlierStyle = TextStyle(fontSize: 12, color: estimatesMutedText);

const _listNoteStyle = TextStyle(fontSize: 12, color: estimatesMutedText);

const _rowTitleStyle = TextStyle(
  fontSize: 15,
  fontWeight: FontWeight.w600,
  color: estimatesInk,
);

const _rowWordingStyle = TextStyle(
  fontSize: 13,
  fontWeight: FontWeight.w600,
  color: estimatesInk,
  fontFeatures: estimatesTabularFigures,
);

const _rowDateStyle = TextStyle(fontSize: 12, color: estimatesMutedText);

const _emptySecondStyle = TextStyle(
  fontSize: 14,
  fontWeight: FontWeight.w500,
  color: estimatesMutedText,
);
