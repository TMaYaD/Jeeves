/// The Estimate note on Plan Summary: the condition read from the store, and
/// the device-local record of the user dismissing it (issue #1361).
///
/// The dismissal is device-local on purpose: it belongs to this phone's today,
/// and nothing about it is synced.
library;

import 'package:flutter/foundation.dart';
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

/// The dismissal the phone has not kept yet.
///
/// A write can be refused by the phone's storage, or come back as an error
/// instead of a refusal. The dismissal is kept here so it can be written
/// again, and so the note stays away for the rest of the local day even when
/// the phone did not keep it.
String? _pendingDismissalDayKey;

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
  // The store is watched before the first await: a provider used after it has
  // been disposed is a provider that throws.
  final todoDao = ref.watch(databaseProvider).todoDao;
  final prefs = await SharedPreferences.getInstance();
  // A dismissal the phone did not keep is written again, now that the note is
  // read.
  await _writePendingDismissal(prefs, now);
  final dismissedOn = prefs.getString(estimateNoteDismissedOnKey);
  final dismissed = estimateNoteDismissedToday(
    dismissedOnDayKey: dismissedOn,
    nowLocal: now,
  );
  // A dismissal the phone did not keep still holds the note away for the
  // rest of the day.
  final dismissalPending = estimateNoteDismissedToday(
    dismissedOnDayKey: _pendingDismissalDayKey,
    nowLocal: now,
  );
  if (dismissed || dismissalPending) return null;
  final all = await todoDao.countedOutcomes();
  final figure = EstimatesSummary.from(all, now.toUtc()).last7Days.figure;
  final direction = estimateNoteDirection(figure);
  if (direction == null) return null;
  return EstimateNoteReading(direction: direction, figure: figure);
});

/// Records that the note was dismissed on [nowLocal]'s day.
///
/// Says whether the phone kept the dismissal. A phone whose storage has
/// failed does not always say no: the write can come back as an error
/// instead of a refusal. Both mean the same thing here — the dismissal was
/// not kept — and both leave the dismissal remembered, so it is written again
/// the next time the note is read.
Future<bool> dismissEstimateNoteToday(DateTime nowLocal) async {
  final dayKey = estimateNoteDayKey(nowLocal);
  _pendingDismissalDayKey = dayKey;
  try {
    final prefs = await SharedPreferences.getInstance();
    if (await _keptByPhone(prefs, dayKey)) {
      _pendingDismissalDayKey = null;
      return true;
    }
  } catch (error) {
    debugPrint('The phone would not keep the estimate note dismissal: $error');
  }
  return false;
}

/// Writes the dismissal the phone did not keep, if it is still today's.
///
/// A dismissal from an earlier day has expired: the note comes back then
/// anyway, so there is nothing left to write.
Future<void> _writePendingDismissal(
  SharedPreferences prefs,
  DateTime now,
) async {
  final pending = _pendingDismissalDayKey;
  if (pending == null) return;
  if (pending != estimateNoteDayKey(now)) {
    _pendingDismissalDayKey = null;
    return;
  }
  if (await _keptByPhone(prefs, pending)) {
    _pendingDismissalDayKey = null;
  }
}

/// Puts the dismissal to the phone, and says whether the phone kept it.
Future<bool> _keptByPhone(SharedPreferences prefs, String dayKey) async {
  try {
    return await prefs.setString(estimateNoteDismissedOnKey, dayKey);
  } catch (error) {
    debugPrint('The phone would not keep the estimate note dismissal: $error');
    return false;
  }
}
