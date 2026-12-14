import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/estimate_accuracy.dart';
import 'package:jeeves/screens/statistics/estimates_copy.dart';
import 'package:jeeves/screens/statistics/estimates_trend_glyph.dart';
import 'package:jeeves/screens/statistics/estimates_widget.dart';

final _now = DateTime.utc(2026, 12, 12, 12);

CountedOutcome _outcome(
  String id, {
  required int estimate,
  required int logged,
  required Duration ago,
}) => CountedOutcome(
  outcomeId: id,
  title: 'Outcome $id',
  estimateMinutes: estimate,
  loggedMinutes: logged,
  doneAtUtc: _now.subtract(ago),
);

/// Three counted Outcomes in the last 7 days: 100 minutes planned, 130
/// logged — "30% longer".
final _recent = [
  _outcome('r1', estimate: 30, logged: 45, ago: const Duration(days: 1)),
  _outcome('r2', estimate: 30, logged: 45, ago: const Duration(days: 2)),
  _outcome('r3', estimate: 40, logged: 40, ago: const Duration(days: 3)),
];

/// Three counted Outcomes in the 7 days before: 100 planned, 142 logged —
/// "42% longer", so the week improved by twelve points.
final _previousWeek = [
  _outcome('p1', estimate: 30, logged: 45, ago: const Duration(days: 8)),
  _outcome('p2', estimate: 30, logged: 45, ago: const Duration(days: 9)),
  _outcome('p3', estimate: 40, logged: 52, ago: const Duration(days: 10)),
];

/// Three counted Outcomes in the 30-day window but outside the 7-day one:
/// 100 planned, 106 logged.
final _older = [
  _outcome('o1', estimate: 30, logged: 36, ago: const Duration(days: 15)),
  _outcome('o2', estimate: 30, logged: 36, ago: const Duration(days: 16)),
  _outcome('o3', estimate: 40, logged: 34, ago: const Duration(days: 17)),
];

/// Three counted Outcomes in the 30 days before: planned and logged alike.
final _previousMonth = [
  _outcome('m1', estimate: 30, logged: 30, ago: const Duration(days: 35)),
  _outcome('m2', estimate: 30, logged: 30, ago: const Duration(days: 36)),
  _outcome('m3', estimate: 40, logged: 40, ago: const Duration(days: 37)),
];

EstimatesSummary _summary(List<CountedOutcome> outcomes) =>
    EstimatesSummary.from(outcomes, _now);

Widget _app(EstimatesSummary summary, {VoidCallback? onOpen}) => MaterialApp(
  home: Scaffold(
    body: EstimatesWidget(summary: summary, onOpen: onOpen ?? () {}),
  ),
);

void main() {
  group('EstimatesWidget', () {
    testWidgets('the card shows the seven-day figure and both period lines', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          _summary([
            ..._recent,
            ..._previousWeek,
            ..._older,
            ..._previousMonth,
          ]),
        ),
      );

      expect(find.text('ESTIMATES'), findsOneWidget);
      expect(find.text('Last 7 days'), findsOneWidget);
      expect(find.text('Last 30 days'), findsOneWidget);
      expect(
        find.text('30% longer'),
        findsNWidgets(2),
        reason: 'the headline and the seven-day line carry the same figure',
      );
      expect(
        find.text('26% longer'),
        findsOneWidget,
        reason: 'the thirty days hold the two older weeks as well',
      );
      expect(find.text('than planned, over the last 7 days'), findsOneWidget);
      expect(find.text('No data yet'), findsNothing);
    });

    testWidgets('the headline falls back to the thirty days when the week is '
        'empty', (tester) async {
      await tester.pumpWidget(_app(_summary(_older)));

      expect(
        find.text('6% longer'),
        findsNWidgets(2),
        reason: 'the headline and the thirty-day line carry the same figure',
      );
      expect(find.text('than planned, over the last 30 days'), findsOneWidget);
      expect(find.text('No data yet'), findsOneWidget);
    });

    testWidgets('a period with nothing in it says so', (tester) async {
      await tester.pumpWidget(_app(_summary(_older)));

      expect(find.text('No data yet'), findsOneWidget);
      expect(find.text('6% longer'), findsNWidgets(2));
    });

    testWidgets('the trend glyph appears only where there is a trend', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_summary(_recent)));
      expect(find.byIcon(Icons.trending_up), findsNothing);
      expect(find.byIcon(Icons.trending_flat), findsNothing);
      expect(find.byIcon(Icons.trending_down), findsNothing);

      await tester.pumpWidget(
        _app(
          _summary([
            ..._recent,
            ..._previousWeek,
            ..._older,
            ..._previousMonth,
          ]),
        ),
      );
      expect(
        find.byIcon(Icons.trending_up),
        findsOneWidget,
        reason: 'the week improved on the week before',
      );
      expect(
        find.byIcon(Icons.trending_down),
        findsOneWidget,
        reason: 'the month fell away from the month before',
      );
    });

    testWidgets('the two period lines are twelve pixels apart when no trend '
        'is shown', (tester) async {
      await tester.pumpWidget(_app(_summary([..._recent, ..._older])));

      // Neither period has a period before it to compare with, so neither
      // shows a trend, and neither line has room taken for one.
      expect(find.byIcon(Icons.trending_up), findsNothing);
      expect(find.byIcon(Icons.trending_flat), findsNothing);
      expect(find.byIcon(Icons.trending_down), findsNothing);

      final week = tester.getRect(find.text('Last 7 days'));
      // The month line's hairline is the top of its box.
      final month = tester.getRect(
        find
            .ancestor(
              of: find.text('Last 30 days'),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );

      expect(
        month.top - week.bottom,
        12,
        reason: 'the two period lines are 12 px apart',
      );
    });

    testWidgets('a period without a trend reserves no space for one', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_summary(_recent)));
      final withoutTrend = tester.getSize(find.byType(EstimatesWidget)).height;

      await tester.pumpWidget(_app(_summary([..._recent, ..._previousWeek])));
      final withTrend = tester.getSize(find.byType(EstimatesWidget)).height;

      expect(
        withoutTrend,
        lessThan(withTrend),
        reason: 'the glyph\'s target is only as tall as it needs to be',
      );
    });

    testWidgets('tapping the trend glyph says what it means and does not '
        'open the page', (tester) async {
      var opened = false;
      await tester.pumpWidget(
        _app(
          _summary([
            ..._recent,
            ..._previousWeek,
            ..._older,
            ..._previousMonth,
          ]),
          onOpen: () => opened = true,
        ),
      );

      await tester.tap(find.byIcon(Icons.trending_up));
      await tester.pump();

      expect(
        find.text('Improving: the 7 days before took 42% longer'),
        findsOneWidget,
      );
      expect(opened, isFalse);
    });

    testWidgets('a tap beside the glyph still says what it means', (
      tester,
    ) async {
      var opened = false;
      await tester.pumpWidget(
        _app(
          _summary([
            ..._recent,
            ..._previousWeek,
            ..._older,
            ..._previousMonth,
          ]),
          onOpen: () => opened = true,
        ),
      );

      final target = tester.getRect(
        find.ancestor(
          of: find.byIcon(Icons.trending_up),
          matching: find.byType(EstimatesTrendGlyph),
        ),
      );
      expect(
        target.size,
        const Size(44, 44),
        reason: 'the glyph is a 44 by 44 target',
      );

      // Near the glyph but off its ink: the target is bigger than the line
      // it stands in, so a tap below the icon is still the glyph's.
      await tester.tapAt(target.center + const Offset(0, 16));
      await tester.pump();

      expect(
        find.text('Improving: the 7 days before took 42% longer'),
        findsOneWidget,
      );
      expect(
        opened,
        isFalse,
        reason: 'a tap on the glyph never opens the page',
      );
    });

    testWidgets('the glyph says its sentence once', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          _summary([
            ..._recent,
            ..._previousWeek,
            ..._older,
            ..._previousMonth,
          ]),
        ),
      );

      const sentence = 'Improving: the 7 days before took 42% longer';
      final labelled = find.bySemanticsLabel(sentence);
      expect(labelled, findsOneWidget, reason: 'one node carries the sentence');
      final node = tester.getSemantics(labelled);
      expect(node.label, sentence);
      expect(
        node.tooltip,
        isEmpty,
        reason: 'the sentence is the label, and it is not said twice',
      );
      handle.dispose();
    });

    testWidgets('tapping the card opens the Estimates page', (tester) async {
      var opened = false;
      await tester.pumpWidget(
        _app(
          _summary([..._recent, ..._previousWeek]),
          onOpen: () => opened = true,
        ),
      );

      await tester.tap(find.text('30% longer').first);
      await tester.pump();

      expect(opened, isTrue);
    });

    testWidgets('an empty ledger shows the Jeeves pair', (tester) async {
      await tester.pumpWidget(_app(_summary(const [])));

      expect(find.text(estimatesEmptyWidgetLine), findsOneWidget);
      final lines = tester
          .widgetList<Text>(find.byType(Text))
          .map((text) => text.data)
          .whereType<String>();
      expect(
        estimatesEmptyNeverMeasuredLines.any(lines.contains),
        isTrue,
        reason: 'the first line is drawn from the pool',
      );
    });

    testWidgets('an empty ledger that has counted before says so', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          _summary([
            _outcome(
              'long-ago',
              estimate: 30,
              logged: 30,
              ago: const Duration(days: 400),
            ),
          ]),
        ),
      );

      expect(find.text(estimatesEmptyNothingRecentLine), findsOneWidget);
      expect(find.text(estimatesEmptyWidgetLine), findsOneWidget);
    });

    testWidgets('the card reads as one sentence', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          _summary([
            ..._recent,
            ..._previousWeek,
            ..._older,
            ..._previousMonth,
          ]),
        ),
      );

      const label =
          'Estimates: last 7 days, work took 30% longer than planned, '
          'improving; last 30 days, 26% longer, getting worse. '
          'Open Estimates.';
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node.label, label);
      expect(
        node.getSemanticsData().actions,
        isNot(0),
        reason: 'the card is a button, and a button can be pressed',
      );
      handle.dispose();
    });

    testWidgets('the figures and the glyph wear no colour of their own', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          _summary([
            ..._recent,
            ..._previousWeek,
            ..._older,
            ..._previousMonth,
          ]),
        ),
      );

      final headline = tester.widget<Text>(find.text('30% longer').first);
      expect(headline.style?.color, const Color(0xFF1A1A2E));
      final figure = tester.widget<Text>(find.text('26% longer'));
      expect(figure.style?.color, const Color(0xFF1A1A2E));
      final glyph = tester.widget<Icon>(find.byIcon(Icons.trending_up));
      expect(glyph.color, const Color(0xFF4B5563));
      expect(glyph.size, 20);
    });

    testWidgets('the header names the estimate in the estimate\'s colour', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_summary([..._recent, ..._previousWeek])));

      final timer = tester.widget<Icon>(find.byIcon(Icons.timer_outlined));
      expect(timer.color, const Color(0xFF2563EB));
      expect(timer.size, 16);
    });
  });
}
