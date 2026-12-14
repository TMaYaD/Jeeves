/// The estimate ledger's figures, wording and trend (issue #51).
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/estimate_accuracy.dart';

CountedOutcome _outcome({
  required String id,
  required DateTime doneAtUtc,
  int estimateMinutes = 30,
  int loggedMinutes = 30,
  String title = 'Outcome',
}) {
  return CountedOutcome(
    outcomeId: id,
    title: title,
    estimateMinutes: estimateMinutes,
    loggedMinutes: loggedMinutes,
    doneAtUtc: doneAtUtc,
  );
}

EstimatePeriodFigure _figure({
  required int loggedMinutesTotal,
  required int estimateMinutesTotal,
  int outcomeCount = 3,
}) {
  return EstimatePeriodFigure(
    outcomeCount: outcomeCount,
    estimateMinutesTotal: estimateMinutesTotal,
    loggedMinutesTotal: loggedMinutesTotal,
  );
}

void main() {
  group('the wording', () {
    test('a minute over the plan reads as one percent longer', () {
      expect(
        estimateWording(loggedMinutes: 201, estimateMinutes: 200),
        '1% longer',
      );
    });

    test('four minutes over a long plan is no difference worth saying', () {
      expect(
        estimateWording(loggedMinutes: 1004, estimateMinutes: 1000),
        'As planned',
      );
    });

    test('time under the plan reads as less time', () {
      expect(
        estimateWording(loggedMinutes: 70, estimateMinutes: 100),
        '30% less time',
      );
    });

    test('the plan met exactly reads as planned', () {
      expect(
        estimateWording(loggedMinutes: 100, estimateMinutes: 100),
        'As planned',
      );
    });

    test('an exact half rounds away from zero, either way', () {
      expect(
        estimateWording(loggedMinutes: 201, estimateMinutes: 200),
        '1% longer',
      );
      expect(
        estimateWording(loggedMinutes: 199, estimateMinutes: 200),
        '1% less time',
      );
    });

    test('a plan of nothing has no wording against it', () {
      expect(
        estimateWording(loggedMinutes: 30, estimateMinutes: 0),
        'As planned',
      );
    });

    test('the wording carries the second line only when there is one', () {
      const over = EstimatePeriodFigure(
        outcomeCount: 3,
        estimateMinutesTotal: 100,
        loggedMinutesTotal: 130,
      );
      expect(over.wording, '30% longer');
      expect(over.plannedSuffix, ' than planned');

      const onPlan = EstimatePeriodFigure(
        outcomeCount: 3,
        estimateMinutesTotal: 100,
        loggedMinutesTotal: 100,
      );
      expect(onPlan.wording, 'As planned');
      expect(onPlan.plannedSuffix, '');
    });
  });

  group('the window', () {
    final now = DateTime.utc(2026, 12, 12, 9);

    test('an Outcome done now is in the window', () {
      final outcomes = countedOutcomesInWindow(
        [_outcome(id: 'a', doneAtUtc: now)],
        nowUtc: now,
        period: EstimatePeriod.last7Days,
      );
      expect(outcomes.map((o) => o.outcomeId), ['a']);
    });

    test('the boundary minute belongs to the period before', () {
      final onBoundary = now.subtract(const Duration(days: 7));
      final all = [_outcome(id: 'a', doneAtUtc: onBoundary)];

      expect(
        countedOutcomesInWindow(
          all,
          nowUtc: now,
          period: EstimatePeriod.last7Days,
        ),
        isEmpty,
      );
      expect(
        countedOutcomesInWindow(
          all,
          nowUtc: now,
          period: EstimatePeriod.last7Days,
          periodsBack: 1,
        ).map((o) => o.outcomeId),
        ['a'],
      );
    });

    test('a microsecond inside the window is in it', () {
      final justInside = now
          .subtract(const Duration(days: 7))
          .add(const Duration(microseconds: 1));
      final outcomes = countedOutcomesInWindow(
        [_outcome(id: 'a', doneAtUtc: justInside)],
        nowUtc: now,
        period: EstimatePeriod.last7Days,
      );
      expect(outcomes.map((o) => o.outcomeId), ['a']);
    });

    test('the thirty-day window holds the same boundaries', () {
      final onBoundary = now.subtract(const Duration(days: 30));
      final all = [_outcome(id: 'a', doneAtUtc: onBoundary)];

      expect(
        countedOutcomesInWindow(
          all,
          nowUtc: now,
          period: EstimatePeriod.last30Days,
        ),
        isEmpty,
      );
      expect(
        countedOutcomesInWindow(
          all,
          nowUtc: now,
          period: EstimatePeriod.last30Days,
          periodsBack: 1,
        ).map((o) => o.outcomeId),
        ['a'],
      );
    });

    test('the period before reaches back twice the window', () {
      final longAgo = now.subtract(const Duration(days: 10));
      final tooOld = now.subtract(const Duration(days: 15));
      final all = [
        _outcome(id: 'long-ago', doneAtUtc: longAgo),
        _outcome(id: 'too-old', doneAtUtc: tooOld),
      ];
      final outcomes = countedOutcomesInWindow(
        all,
        nowUtc: now,
        period: EstimatePeriod.last7Days,
        periodsBack: 1,
      );
      expect(outcomes.map((o) => o.outcomeId), ['long-ago']);
    });
  });

  group('the trend', () {
    test('ten points of error less reads as improving', () {
      final trend = estimateTrend(
        now: _figure(loggedMinutesTotal: 170, estimateMinutesTotal: 100),
        before: _figure(loggedMinutesTotal: 180, estimateMinutesTotal: 100),
      );
      expect(trend, EstimateTrend.improving);
    });

    test('ten points of error more reads as getting worse', () {
      final trend = estimateTrend(
        now: _figure(loggedMinutesTotal: 180, estimateMinutesTotal: 100),
        before: _figure(loggedMinutesTotal: 170, estimateMinutesTotal: 100),
      );
      expect(trend, EstimateTrend.gettingWorse);
    });

    test('a hair under ten points still reads as getting worse', () {
      final trend = estimateTrend(
        now: _figure(loggedMinutesTotal: 115, estimateMinutesTotal: 100),
        before: _figure(loggedMinutesTotal: 105, estimateMinutesTotal: 100),
      );
      expect(trend, EstimateTrend.gettingWorse);
    });

    test('a move under ten points reads as steady', () {
      final trend = estimateTrend(
        now: _figure(loggedMinutesTotal: 10999, estimateMinutesTotal: 10000),
        before: _figure(loggedMinutesTotal: 10000, estimateMinutesTotal: 10000),
      );
      expect(trend, EstimateTrend.steady);
    });

    test('a period with two Outcomes is too thin to compare', () {
      final trend = estimateTrend(
        now: _figure(
          loggedMinutesTotal: 180,
          estimateMinutesTotal: 100,
          outcomeCount: 2,
        ),
        before: _figure(loggedMinutesTotal: 170, estimateMinutesTotal: 100),
      );
      expect(trend, isNull);
    });

    test('a period with two Outcomes before it is too thin to compare', () {
      final trend = estimateTrend(
        now: _figure(loggedMinutesTotal: 180, estimateMinutesTotal: 100),
        before: _figure(
          loggedMinutesTotal: 170,
          estimateMinutesTotal: 100,
          outcomeCount: 2,
        ),
      );
      expect(trend, isNull);
    });

    test('three Outcomes each is enough to compare', () {
      final trend = estimateTrend(
        now: _figure(loggedMinutesTotal: 180, estimateMinutesTotal: 100),
        before: _figure(loggedMinutesTotal: 170, estimateMinutesTotal: 100),
      );
      expect(trend, isNotNull);
    });

    test('the trend reads as a word', () {
      expect(EstimateTrend.improving.label, 'Improving');
      expect(EstimateTrend.steady.label, 'Steady');
      expect(EstimateTrend.gettingWorse.label, 'Getting worse');
    });
  });

  group('the phrases', () {
    test('the week before is named for the seven-day period', () {
      expect(
        earlierPeriodPhrase(
          period: EstimatePeriod.last7Days,
          wording: '42% longer',
        ),
        'Was 42% longer the week before',
      );
    });

    test('the month before is named for the thirty-day period', () {
      expect(
        earlierPeriodPhrase(
          period: EstimatePeriod.last30Days,
          wording: asPlannedWording,
        ),
        'Was as planned the month before',
      );
    });

    test('the tooltip names the trend, the window and the wording', () {
      expect(
        estimateTrendTooltip(
          trend: EstimateTrend.improving,
          period: EstimatePeriod.last7Days,
          wording: '42% longer',
        ),
        'Improving: the 7 days before took 42% longer',
      );
    });

    test('the tooltip for the longer window says thirty days', () {
      expect(
        estimateTrendTooltip(
          trend: EstimateTrend.gettingWorse,
          period: EstimatePeriod.last30Days,
          wording: asPlannedWording,
        ),
        'Getting worse: the 30 days before took as planned',
      );
    });
  });

  group('the summary', () {
    final now = DateTime.utc(2026, 12, 12, 9);

    test('an empty history has never held a counted Outcome', () {
      final summary = EstimatesSummary.from(const [], now);
      expect(summary.hasEverCountedOutcome, isFalse);
      expect(summary.isEmpty, isTrue);
      expect(summary.last7Days.figure.outcomeCount, 0);
      expect(summary.last30Days.figure.outcomeCount, 0);
    });

    test('an old Outcome still counts as having been measured', () {
      final old = _outcome(
        id: 'old',
        doneAtUtc: now.subtract(const Duration(days: 90)),
      );
      final summary = EstimatesSummary.from([old], now);
      expect(summary.hasEverCountedOutcome, isTrue);
      expect(summary.isEmpty, isTrue);
    });

    test('the Outcomes are newest first', () {
      final older = _outcome(
        id: 'older',
        doneAtUtc: now.subtract(const Duration(days: 2)),
      );
      final newer = _outcome(
        id: 'newer',
        doneAtUtc: now.subtract(const Duration(hours: 3)),
      );
      final summary = EstimatesSummary.from([older, newer], now);
      expect(
        summary.last7Days.outcomes.map((o) => o.outcomeId),
        ['newer', 'older'],
      );
    });

    test('the seven days sit inside the thirty days', () {
      final recent = _outcome(
        id: 'recent',
        doneAtUtc: now.subtract(const Duration(days: 3)),
      );
      final older = _outcome(
        id: 'older',
        doneAtUtc: now.subtract(const Duration(days: 20)),
      );
      final summary = EstimatesSummary.from([recent, older], now);
      expect(summary.last7Days.figure.outcomeCount, 1);
      expect(summary.last30Days.figure.outcomeCount, 2);
      expect(summary.isEmpty, isFalse);
    });

    test('the periods are read in order', () {
      final summary = EstimatesSummary.from(const [], now);
      expect(
        summary.periods.map((p) => p.period),
        [EstimatePeriod.last7Days, EstimatePeriod.last30Days],
      );
      expect(summary.period(EstimatePeriod.last30Days), summary.last30Days);
    });
  });
}
