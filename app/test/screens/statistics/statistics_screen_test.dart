/// The Statistics page: the Estimates card on it (issue #51).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/estimate_accuracy.dart';
import 'package:jeeves/providers/estimates_provider.dart';
import 'package:jeeves/screens/statistics/estimates_widget.dart';
import 'package:jeeves/screens/statistics/statistics_screen.dart';

final _now = DateTime.utc(2026, 12, 12, 12);

Widget _app(EstimatesSummary summary) => ProviderScope(
  overrides: [
    estimatesSummaryProvider.overrideWithValue(
      AsyncValue<EstimatesSummary>.data(summary),
    ),
  ],
  child: const MaterialApp(home: StatisticsScreen()),
);

void main() {
  testWidgets('the page shows the Estimates card with the ledger\'s figure', (
    tester,
  ) async {
    final summary = EstimatesSummary.from([
      CountedOutcome(
        outcomeId: 'a',
        title: 'Write the report',
        estimateMinutes: 30,
        loggedMinutes: 45,
        doneAtUtc: _now.subtract(const Duration(days: 1)),
      ),
      CountedOutcome(
        outcomeId: 'b',
        title: 'Review the deck',
        estimateMinutes: 30,
        loggedMinutes: 45,
        doneAtUtc: _now.subtract(const Duration(days: 2)),
      ),
      CountedOutcome(
        outcomeId: 'c',
        title: 'Send the invoice',
        estimateMinutes: 40,
        loggedMinutes: 40,
        doneAtUtc: _now.subtract(const Duration(days: 3)),
      ),
      // A fourth, outside the week but inside the month: 130 planned
      // against 166 logged — "28% longer", so the two periods differ.
      CountedOutcome(
        outcomeId: 'd',
        title: 'Plan the quarter',
        estimateMinutes: 30,
        loggedMinutes: 36,
        doneAtUtc: _now.subtract(const Duration(days: 15)),
      ),
    ], _now);

    await tester.pumpWidget(_app(summary));
    await tester.pumpAndSettle();

    expect(find.byType(EstimatesWidget), findsOneWidget);
    expect(
      find.text('30% longer'),
      findsNWidgets(2),
      reason: 'the headline and the seven-day line carry the same figure',
    );
    expect(
      find.text('28% longer'),
      findsOneWidget,
      reason: 'the thirty-day line carries the month\'s own figure',
    );
  });

  testWidgets('the page says nothing while the ledger is still being read', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          estimatesSummaryProvider.overrideWithValue(
            const AsyncValue<EstimatesSummary>.loading(),
          ),
        ],
        child: const MaterialApp(home: StatisticsScreen()),
      ),
    );
    await tester.pump();

    // The read is local and quick: no spinner, nothing said.
    expect(find.byType(EstimatesWidget), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
