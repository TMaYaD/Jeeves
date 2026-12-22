/// The one place a time of day is shown and the one place it is asked for
/// (#1525). The time sheets share these, so a clock on one sheet cannot drift
/// from a clock on another.
library;

import 'package:flutter/material.dart';

/// `HH:MM` for a minute of the day, 0–1440; 1440 (end of day) reads `24:00`.
String formatClock(int minuteOfDay) =>
    '${(minuteOfDay ~/ 60).toString().padLeft(2, '0')}:'
    '${(minuteOfDay % 60).toString().padLeft(2, '0')}';

/// Opens the Material time picker on [initialMinuteOfDay] and answers the
/// picked minute of the day (0–1439), or null when the user cancels.
///
/// An end of 24:00 is a valid value but not a `TimeOfDay` (hours 0–23), so
/// the picker opens on 23:59.
Future<int?> pickMinuteOfDay(
  BuildContext context, {
  required int initialMinuteOfDay,
}) async {
  final initial = initialMinuteOfDay.clamp(0, 24 * 60 - 1);
  final picked = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(
      hour: initial ~/ 60,
      minute: initial % 60,
    ),
  );
  if (picked == null) return null;
  return picked.hour * 60 + picked.minute;
}
