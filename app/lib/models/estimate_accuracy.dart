/// The estimate ledger: how long finished Outcomes took against the plan.
///
/// Pure figures — no Flutter, no database — so any surface that holds a list
/// of [CountedOutcome] can ask for a period's totals, its wording and its
/// trend without knowing where the Outcomes came from.
library;

/// The wording for a figure that sits on the plan.
const String asPlannedWording = 'As planned';

/// The points a period's error must move before it reads as a trend.
const double estimateTrendThresholdPoints = 10;

/// The slack the trend threshold carries, so a pair of figures that lands on
/// the threshold exactly still reads as a trend rather than as steady.
const double estimateTrendThresholdTolerance = 1e-9;

/// The counted Outcomes a period needs before it can be compared with
/// another. Two is a story about two Outcomes.
const int estimateTrendMinimumOutcomes = 3;

/// One Outcome that counts towards the ledger.
///
/// A counted Outcome is Done, not trashed, carries an estimate above zero and
/// has time logged against it. Without those four there is nothing to compare
/// a plan with.
class CountedOutcome {
  const CountedOutcome({
    required this.outcomeId,
    required this.title,
    required this.estimateMinutes,
    required this.loggedMinutes,
    required this.doneAtUtc,
  });

  /// The Outcome's id.
  final String outcomeId;

  /// The Outcome's title.
  final String title;

  /// The estimate in minutes: the current Action's estimate when there is one,
  /// else the Outcome's own.
  final int estimateMinutes;

  /// The minutes logged against the Outcome.
  final int loggedMinutes;

  /// When the Outcome was marked Done, in UTC.
  final DateTime doneAtUtc;
}

/// The windows the ledger reads, each ending now.
enum EstimatePeriod {
  /// The last seven days.
  last7Days(7),

  /// The last thirty days.
  last30Days(30);

  const EstimatePeriod(this.days);

  /// The window's length in days.
  final int days;
}

/// How a period's estimate accuracy sits against the period before it.
enum EstimateTrend {
  /// The gap between planned and actual time shrank by ten points or more.
  improving,

  /// The gap moved by less than ten points either way.
  steady,

  /// The gap between planned and actual time grew by ten points or more.
  gettingWorse,
}

/// The word a trend reads as on screen.
extension EstimateTrendLabel on EstimateTrend {
  /// "Improving", "Steady" or "Getting worse".
  String get label => switch (this) {
    EstimateTrend.improving => 'Improving',
    EstimateTrend.steady => 'Steady',
    EstimateTrend.gettingWorse => 'Getting worse',
  };
}

/// The totals of one period's counted Outcomes.
class EstimatePeriodFigure {
  const EstimatePeriodFigure({
    required this.outcomeCount,
    required this.estimateMinutesTotal,
    required this.loggedMinutesTotal,
  });

  /// The totals over a period's counted Outcomes.
  factory EstimatePeriodFigure.from(List<CountedOutcome> outcomes) {
    var estimateMinutesTotal = 0;
    var loggedMinutesTotal = 0;
    for (final outcome in outcomes) {
      estimateMinutesTotal += outcome.estimateMinutes;
      loggedMinutesTotal += outcome.loggedMinutes;
    }
    return EstimatePeriodFigure(
      outcomeCount: outcomes.length,
      estimateMinutesTotal: estimateMinutesTotal,
      loggedMinutesTotal: loggedMinutesTotal,
    );
  }

  /// How many counted Outcomes the period holds.
  final int outcomeCount;

  /// The summed estimate in minutes.
  final int estimateMinutesTotal;

  /// The summed logged time in minutes.
  final int loggedMinutesTotal;

  /// Logged time over planned time; null when the period holds no counted
  /// Outcome.
  double? get ratio {
    if (outcomeCount == 0 || estimateMinutesTotal == 0) return null;
    return loggedMinutesTotal / estimateMinutesTotal;
  }

  /// The figure's wording — "42% longer", "42% less time" or "As planned".
  String get wording => estimateWording(
    loggedMinutes: loggedMinutesTotal,
    estimateMinutes: estimateMinutesTotal,
  );

  /// The clause that follows the wording: " than planned", or nothing at all
  /// after "As planned".
  String get plannedSuffix =>
      wording == asPlannedWording ? '' : ' than planned';

  /// The distance between planned and actual time, as a percentage.
  double? get errorPoints {
    final figureRatio = ratio;
    if (figureRatio == null) return null;
    return (figureRatio - 1).abs() * 100;
  }
}

/// The wording for one figure: how far the logged time sits from the plan.
///
/// The percentage is the whole-number distance between the two totals,
/// rounded half away from zero. 201 minutes logged against 200 planned reads
/// "1% longer"; 1004 against 1000 reads "As planned", because half a percent
/// is not a difference worth saying; 70 against 100 reads "30% less time".
String estimateWording({
  required int loggedMinutes,
  required int estimateMinutes,
}) {
  if (estimateMinutes <= 0) return asPlannedWording;
  final difference = (loggedMinutes - estimateMinutes).abs();
  final percentage =
      (200 * difference + estimateMinutes) ~/ (2 * estimateMinutes);
  if (percentage == 0) return asPlannedWording;
  return loggedMinutes > estimateMinutes
      ? '$percentage% longer'
      : '$percentage% less time';
}

/// The counted Outcomes whose completion falls inside a period's window.
///
/// The window is `(now − days × 24h, now]`, so an Outcome done at exactly
/// `now − days × 24h` belongs to the period before, and one done a
/// microsecond later belongs to this one.
List<CountedOutcome> countedOutcomesInWindow(
  List<CountedOutcome> all, {
  required DateTime nowUtc,
  required EstimatePeriod period,
  int periodsBack = 0,
}) {
  final windowEnd = nowUtc.toUtc().subtract(
    Duration(days: period.days * periodsBack),
  );
  final windowStart = windowEnd.subtract(Duration(days: period.days));
  return all
      .where(
        (outcome) =>
            outcome.doneAtUtc.toUtc().isAfter(windowStart) &&
            !outcome.doneAtUtc.toUtc().isAfter(windowEnd),
      )
      .toList();
}

/// The trend between two periods, or null when either is too thin to compare.
///
/// A period needs [estimateTrendMinimumOutcomes] counted Outcomes before it
/// can be compared with another.
EstimateTrend? estimateTrend({
  required EstimatePeriodFigure now,
  required EstimatePeriodFigure before,
}) {
  if (now.outcomeCount < estimateTrendMinimumOutcomes ||
      before.outcomeCount < estimateTrendMinimumOutcomes) {
    return null;
  }
  final nowError = now.errorPoints;
  final beforeError = before.errorPoints;
  if (nowError == null || beforeError == null) return null;
  return estimateTrendFromErrors(errorNow: nowError, errorBefore: beforeError);
}

/// The trend for two periods' error percentages.
///
/// The error is the distance between logged and planned time as a percentage,
/// unrounded. Ten points of movement decides the trend, and a hair under ten
/// still counts, so a pair of figures that lands on 9.9999999999 reads
/// "Getting worse" rather than "Steady".
EstimateTrend estimateTrendFromErrors({
  required double errorNow,
  required double errorBefore,
}) {
  final delta = errorNow - errorBefore;
  if (delta <=
      -estimateTrendThresholdPoints + estimateTrendThresholdTolerance) {
    return EstimateTrend.improving;
  }
  if (delta >= estimateTrendThresholdPoints - estimateTrendThresholdTolerance) {
    return EstimateTrend.gettingWorse;
  }
  return EstimateTrend.steady;
}

/// The phrase naming the period before, with its own wording.
///
/// "Was 42% longer the week before", "Was as planned the month before".
String earlierPeriodPhrase({
  required EstimatePeriod period,
  required String wording,
}) {
  final lowerWording = wording.toLowerCase();
  return period == EstimatePeriod.last7Days
      ? 'Was $lowerWording the week before'
      : 'Was $lowerWording the month before';
}

/// The tooltip on a trend glyph.
///
/// "Improving: the 7 days before took 42% longer".
String estimateTrendTooltip({
  required EstimateTrend trend,
  required EstimatePeriod period,
  required String wording,
}) {
  return '${trend.label}: the ${period.days} days before took '
      '${wording.toLowerCase()}';
}

/// One period's Outcomes, its figure and its trend.
class EstimatePeriodSummary {
  const EstimatePeriodSummary({
    required this.period,
    required this.outcomes,
    required this.figure,
    required this.previousFigure,
    required this.trend,
  });

  /// The period read out of the whole history.
  factory EstimatePeriodSummary.from(
    List<CountedOutcome> all, {
    required DateTime nowUtc,
    required EstimatePeriod period,
  }) {
    final outcomes = countedOutcomesInWindow(
      all,
      nowUtc: nowUtc,
      period: period,
    )..sort((a, b) => b.doneAtUtc.compareTo(a.doneAtUtc));
    final previousOutcomes = countedOutcomesInWindow(
      all,
      nowUtc: nowUtc,
      period: period,
      periodsBack: 1,
    );
    final figure = EstimatePeriodFigure.from(outcomes);
    final previousFigure = EstimatePeriodFigure.from(previousOutcomes);
    return EstimatePeriodSummary(
      period: period,
      outcomes: outcomes,
      figure: figure,
      previousFigure: previousFigure,
      trend: estimateTrend(now: figure, before: previousFigure),
    );
  }

  /// The period this summary covers.
  final EstimatePeriod period;

  /// The period's counted Outcomes, newest first.
  final List<CountedOutcome> outcomes;

  /// The period's totals.
  final EstimatePeriodFigure figure;

  /// The totals of the period before this one.
  final EstimatePeriodFigure previousFigure;

  /// The trend against the period before, or null when there is not enough to
  /// compare.
  final EstimateTrend? trend;

  /// The phrase naming the period before, with its own wording.
  String get previousPeriodPhrase =>
      earlierPeriodPhrase(period: period, wording: previousFigure.wording);

  /// The tooltip on the trend glyph.
  String? get trendTooltip {
    final periodTrend = trend;
    if (periodTrend == null) return null;
    return estimateTrendTooltip(
      trend: periodTrend,
      period: period,
      wording: previousFigure.wording,
    );
  }
}

/// The whole ledger read: both periods, and whether the ledger has ever held
/// a counted Outcome.
class EstimatesSummary {
  const EstimatesSummary({
    required this.last7Days,
    required this.last30Days,
    required this.hasEverCountedOutcome,
  });

  /// The ledger read out of the whole history.
  factory EstimatesSummary.from(List<CountedOutcome> all, DateTime nowUtc) {
    return EstimatesSummary(
      last7Days: EstimatePeriodSummary.from(
        all,
        nowUtc: nowUtc,
        period: EstimatePeriod.last7Days,
      ),
      last30Days: EstimatePeriodSummary.from(
        all,
        nowUtc: nowUtc,
        period: EstimatePeriod.last30Days,
      ),
      hasEverCountedOutcome: all.isNotEmpty,
    );
  }

  /// The last seven days.
  final EstimatePeriodSummary last7Days;

  /// The last thirty days.
  final EstimatePeriodSummary last30Days;

  /// Whether any counted Outcome has ever existed — the ledger is empty only
  /// while nothing has ever been measured.
  final bool hasEverCountedOutcome;

  /// The periods in the order they are shown.
  List<EstimatePeriodSummary> get periods => [last7Days, last30Days];

  /// The summary for [period].
  EstimatePeriodSummary period(EstimatePeriod period) =>
      period == EstimatePeriod.last7Days ? last7Days : last30Days;

  /// Nothing has been measured in the last thirty days.
  bool get isEmpty => last30Days.figure.outcomeCount == 0;
}
