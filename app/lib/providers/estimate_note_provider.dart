/// The Estimate note on Plan Summary: the condition read from the store, and
/// the device-local record of the user dismissing it (issue #1361).
///
/// The dismissal is device-local on purpose: it belongs to this phone's today,
/// and nothing about it is synced.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/estimate_accuracy.dart';
import '../models/estimate_note.dart';
import 'clock_provider.dart';
import 'database_provider.dart';

/// The device-local key that records the day the note was dismissed.
///
/// Not a synced preference: the dismissal is this device's, and the next
/// local day lifts it.
const String estimateNoteDismissedOnKey = 'estimate_note_dismissed_on';

/// The note's reading: which way the week ran, and the figure behind it.
class EstimateNoteReading {
  const EstimateNoteReading({
    required this.direction,
    required this.figure,
  });

  /// Which way the last seven days ran against their estimates.
  final EstimateNoteDirection direction;

  /// The last seven days' totals.
  final EstimatePeriodFigure figure;
}

/// The note, read once each time the surface opens.
///
/// A one-shot read, not a watch: the note is about a finished week, and the
/// step's other rows already hold live Drift watches. A watch here would also
/// never settle in a widget test (docs/TESTING.md).
///
/// The clock is read once, so the window ends at the moment the note was
/// read; a week that rolls over is read again the next time the step opens.
final estimateNoteProvider =
    FutureProvider.autoDispose<EstimateNoteReading?>((ref) async {
  final now = ref.watch(clockProvider)();
  final prefs = await SharedPreferences.getInstance();
  final dismissedOn = prefs.getString(estimateNoteDismissedOnKey);
  if (estimateNoteDismissedToday(
    dismissedOnDayKey: dismissedOn,
    nowLocal: now,
  )) {
    return null;
  }
  final all = await ref.watch(databaseProvider).todoDao.countedOutcomes();
  final figure = EstimatesSummary.from(all, now.toUtc()).last7Days.figure;
  final direction = estimateNoteDirection(figure);
  if (direction == null) return null;
  return EstimateNoteReading(direction: direction, figure: figure);
});

/// Records that the note was dismissed on [nowLocal]'s day.
Future<void> dismissEstimateNoteToday(DateTime nowLocal) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
    estimateNoteDismissedOnKey,
    estimateNoteDayKey(nowLocal),
  );
}
