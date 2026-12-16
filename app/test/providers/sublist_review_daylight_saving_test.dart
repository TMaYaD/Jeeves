/// The days until a Sublist is due are calendar days (issue #1306).
///
/// A Sublist reviewed every four weeks is due on the fourth week, even when a
/// daylight-saving change falls in between. Counting elapsed hours instead
/// of calendar days slips by an hour across the change: the Sublist then
/// misses the review it is due for and waits a whole week longer, or comes
/// back an hour early when the clocks go back.
///
/// The test finds the local zone's own daylight-saving change, so it means
/// something in any zone that has one. CI runs this file in such a zone (see
/// `.github/workflows/flutter-ci.yml`); a zone without one has no such day to
/// test, and the file says so rather than passing quietly.
@TestOn('!browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/sublist_review_provider.dart';

/// The offset from UTC the local zone keeps on [day], read at noon.
Duration _offsetOn(DateTime day) =>
    DateTime(day.year, day.month, day.day, 12).timeZoneOffset;

/// The day the local zone's clocks change in [year], if it has one.
///
/// The first day whose offset from UTC differs from the day before's. The
/// clocks go forward when the offset grows — the local clock jumps ahead, so
/// that day is an hour short — and go back when the offset shrinks, so that
/// day is an hour long.
DateTime? _clocksChangeDay(int year, {required bool forward}) {
  var previous = _offsetOn(DateTime(year, 1, 2));
  for (var day = DateTime(year, 1, 3);
      day.year == year;
      day = DateTime(day.year, day.month, day.day + 1)) {
    final offset = _offsetOn(day);
    final changed = forward ? offset > previous : offset < previous;
    if (changed) return DateTime(day.year, day.month, day.day);
    previous = offset;
  }
  return null;
}

/// A Sublist reviewed every [weeks] weeks, last reviewed seven days before
/// the local zone's clocks changed on [changeDay].
///
/// The seven days put the change inside the interval, so the days between the
/// last review and the due day are not all 24 hours long.
({DateTime lastReviewedAtUtc, DateTime dueDay}) _scenario(
  DateTime changeDay,
  int weeks,
) {
  final lastReviewDay =
      DateTime(changeDay.year, changeDay.month, changeDay.day - 7);
  return (
    lastReviewedAtUtc: lastReviewDay.toUtc(),
    dueDay: DateTime(lastReviewDay.year, lastReviewDay.month,
        lastReviewDay.day + 7 * weeks),
  );
}

void main() {
  final springForward = _clocksChangeDay(2026, forward: true);
  final fallBack = _clocksChangeDay(2026, forward: false);

  test(
    'a Sublist is due on its due day when the clocks go forward',
    () {
      final scenario = _scenario(springForward!, 4);

      expect(
        isSublistReviewDue(
          everyWeeks: 4,
          lastReviewedAtUtc: scenario.lastReviewedAtUtc,
          reviewDayLocal: scenario.dueDay,
        ),
        isTrue,
        reason: 'the fourth week has come round, clocks or not',
      );
      expect(
        isSublistReviewDue(
          everyWeeks: 4,
          lastReviewedAtUtc: scenario.lastReviewedAtUtc,
          reviewDayLocal: scenario.dueDay.subtract(const Duration(days: 1)),
        ),
        isFalse,
        reason: 'the fourth week has not come round yet',
      );
    },
    skip: springForward == null
        ? 'this zone has no daylight-saving change in 2026'
        : null,
  );

  test(
    'a Sublist is not due before its due day when the clocks go back',
    () {
      final scenario = _scenario(fallBack!, 4);

      expect(
        isSublistReviewDue(
          everyWeeks: 4,
          lastReviewedAtUtc: scenario.lastReviewedAtUtc,
          reviewDayLocal: scenario.dueDay.subtract(const Duration(minutes: 30)),
        ),
        isFalse,
        reason: 'the fourth week has not come round yet',
      );
      expect(
        isSublistReviewDue(
          everyWeeks: 4,
          lastReviewedAtUtc: scenario.lastReviewedAtUtc,
          reviewDayLocal: scenario.dueDay,
        ),
        isTrue,
        reason: 'the fourth week has come round, clocks or not',
      );
    },
    skip:
        fallBack == null ? 'this zone has no daylight-saving change in 2026' : null,
  );
}
