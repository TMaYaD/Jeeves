/// The Statistics page: the Estimates card on it (issue #51).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/estimate_accuracy.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/estimates_provider.dart';
import 'package:jeeves/screens/statistics/estimates_copy.dart';
import 'package:jeeves/screens/statistics/estimates_widget.dart';
import 'package:jeeves/screens/statistics/statistics_screen.dart';

final _now = DateTime.utc(2026, 12, 12, 12);

Widget _app(List<CountedOutcome> ledger, {DateTime Function()? clock}) =>
    ProviderScope(
      overrides: [
        countedOutcomesProvider.overrideWithValue(
          AsyncValue<List<CountedOutcome>>.data(ledger),
        ),
        clockProvider.overrideWithValue(clock ?? () => _now),
      ],
      child: const MaterialApp(home: StatisticsScreen()),
    );

void main() {
  testWidgets('the page shows the Estimates card with the ledger\'s figure', (
    tester,
  ) async {
    final ledger = [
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
    ];

    await tester.pumpWidget(_app(ledger));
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
          countedOutcomesProvider.overrideWithValue(
            const AsyncValue<List<CountedOutcome>>.loading(),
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

  testWidgets('a failed read leaves the page with the empty card', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          countedOutcomesProvider.overrideWithValue(
            AsyncValue<List<CountedOutcome>>.error(
              StateError('the read failed'),
              StackTrace.current,
            ),
          ),
        ],
        child: const MaterialApp(home: StatisticsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // The card is there and says the ledger is empty: a failed read leaves
    // the page as it finds it rather than blank.
    expect(find.byType(EstimatesWidget), findsOneWidget);
    expect(find.text(estimatesEmptyWidgetLine), findsOneWidget);
  });

  testWidgets('the card dates the ledger when the page renders', (
    tester,
  ) async {
    var now = _now;
    final ledger = [
      CountedOutcome(
        outcomeId: 'a',
        title: 'Write the report',
        estimateMinutes: 30,
        loggedMinutes: 45,
        doneAtUtc: _now.subtract(const Duration(days: 6)),
      ),
      CountedOutcome(
        outcomeId: 'b',
        title: 'Plan the quarter',
        estimateMinutes: 30,
        loggedMinutes: 36,
        doneAtUtc: _now.subtract(const Duration(days: 20)),
      ),
    ];

    await tester.pumpWidget(_app(ledger, clock: () => now));
    await tester.pumpAndSettle();

    // The week holds the first Outcome, so the card's figure is the week's.
    expect(find.textContaining('over the last 7 days'), findsOneWidget);

    // Two days pass and the page is built again: the week holds nothing
    // now, and the card's figure is the month's.
    now = _now.add(const Duration(days: 2));
    await tester.pumpWidget(_app(List.of(ledger), clock: () => now));
    await tester.pumpAndSettle();

    expect(find.textContaining('over the last 30 days'), findsOneWidget);
  });
}
