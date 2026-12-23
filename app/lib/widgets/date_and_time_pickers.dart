/// The pickers the app's future days go through.
///
/// One function per kind of picker, so the bounds and the header of a day
/// picker cannot drift apart between the screens that use it.
library;

import 'package:flutter/material.dart';

/// Opens the date picker for a day from today to a year ahead: the bounds of
/// every defer and follow-up picker.
///
/// [now] is the clock reading the bounds are counted from. [initialDay] is
/// the day the picker opens on; it is clamped into the bounds, because a
/// stored date can lie outside them and the picker asserts that the day it
/// opens on is inside them.
///
/// Answers the picked day at local midnight, or null when the user cancels.
Future<DateTime?> pickFutureDay(
  BuildContext context, {
  required DateTime now,
  DateTime? initialDay,
}) async {
  final today = DateTime(now.year, now.month, now.day);
  // Calendar arithmetic, not a duration: a daylight-saving change inside the
  // year must not move the last day.
  final lastDay = DateTime(today.year, today.month, today.day + 365);
  var openingDay = initialDay == null
      ? today
      : DateTime(initialDay.year, initialDay.month, initialDay.day);
  if (openingDay.isBefore(today)) openingDay = today;
  if (openingDay.isAfter(lastDay)) openingDay = lastDay;
  final picked = await showDatePicker(
    context: context,
    initialDate: openingDay,
    firstDate: today,
    lastDate: lastDay,
  );
  if (picked == null) return null;
  return DateTime(picked.year, picked.month, picked.day);
}
