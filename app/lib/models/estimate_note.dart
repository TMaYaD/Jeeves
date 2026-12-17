/// The Estimate note's condition: which way the last seven days ran against
/// their estimates, and whether the user has dismissed the note today.
///
/// Pure Dart, no Flutter — the same figures the estimate ledger reads, so the
/// note can never disagree with the ledger about a week (issue #1361).
library;

import 'estimate_accuracy.dart';

/// Which way the last seven days ran against their estimates.
enum EstimateNoteDirection {
  /// The work took longer than the estimates allowed: the estimates ran short.
  runningShort,

  /// The work took less time than the estimates allowed: the estimates ran
  /// long.
  runningLong,
}

/// The direction the note reads, or null when there is nothing to say.
///
/// The bounds are strict — a week at exactly 1.2 or exactly 0.8 is not a
/// note — and they are compared in whole minutes, so a week that lands on a
/// bound exactly can never slip through on a rounding.
///
/// A period needs [estimateTrendMinimumOutcomes] counted Outcomes before it
/// says anything: two is a story about two Outcomes.
EstimateNoteDirection? estimateNoteDirection(EstimatePeriodFigure last7Days) {
  if (last7Days.outcomeCount < estimateTrendMinimumOutcomes) return null;
  final estimateMinutes = last7Days.estimateMinutesTotal;
  if (estimateMinutes <= 0) return null;
  final loggedMinutes = last7Days.loggedMinutesTotal;
  // logged / estimate > 1.2  <=>  logged * 5 > estimate * 6
  if (loggedMinutes * 5 > estimateMinutes * 6) {
    return EstimateNoteDirection.runningShort;
  }
  // logged / estimate < 0.8  <=>  logged * 5 < estimate * 4
  if (loggedMinutes * 5 < estimateMinutes * 4) {
    return EstimateNoteDirection.runningLong;
  }
  return null;
}

/// The local calendar day a dismissal belongs to: `YYYY-MM-DD`.
///
/// The local day, not the UTC one: the note is dismissed "for the rest of the
/// day" as the user sees it.
String estimateNoteDayKey(DateTime nowLocal) {
  final year = nowLocal.year.toString().padLeft(4, '0');
  final month = nowLocal.month.toString().padLeft(2, '0');
  final day = nowLocal.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

/// Whether the note was dismissed on the local day of [nowLocal].
///
/// A dismissal expires at the next local day: the note is a word for today.
bool estimateNoteDismissedToday({
  String? dismissedOnDayKey,
  required DateTime nowLocal,
}) {
  if (dismissedOnDayKey == null) return false;
  return dismissedOnDayKey == estimateNoteDayKey(nowLocal);
}
