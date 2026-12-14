/// The words the Estimates surfaces show that are not figures: the Jeeves
/// lines of the empty states.
///
/// One file, so the final lines from the design are a one-file change. The
/// pools are drawn once per occasion, as `screens/next/next_empty_state.dart`
/// does, and the surfaces never repeat themselves.
library;

import 'dart:math';

import '../../models/estimate_accuracy.dart';

/// A period's name, as the Estimates surfaces show it.
String estimatesPeriodLabel(EstimatePeriod period) =>
    period == EstimatePeriod.last7Days ? 'Last 7 days' : 'Last 30 days';

/// The empty state's first line, when no counted Outcome has ever existed.
const estimatesEmptyNeverMeasuredLines = <String>[
  'Nothing to measure yet, sir.',
  'I have no figures to show you, sir.',
  'The ledger is blank, sir.',
];

/// The empty state's first line, when counted Outcomes exist but none of them
/// falls in the last 30 days.
const estimatesEmptyNothingRecentLine =
    'Nothing measured in the last 30 days, sir.';

/// The empty widget's second line.
const estimatesEmptyWidgetLine =
    'Time a Done Outcome in Focus, or log it at Evening Shutdown, and I '
    'shall start the ledger.';

/// The empty page's second line.
const estimatesEmptyPageLine =
    'Give an Outcome an estimate, then time it in Focus or log it at Evening '
    'Shutdown, and mark it Done. I shall set what it took beside what you '
    'expected.';

/// The empty state's first line.
///
/// A counted Outcome that has ever existed but none recent says so in one
/// line of its own; a ledger that has never held one draws from the pool, so
/// the app does not say the same thing twice.
String estimatesEmptyFirstLine({
  required bool hasEverCountedOutcome,
  required Random random,
}) {
  if (hasEverCountedOutcome) return estimatesEmptyNothingRecentLine;
  final pool = estimatesEmptyNeverMeasuredLines;
  return pool[random.nextInt(pool.length)];
}
