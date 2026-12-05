import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/action_place_and_time_window.dart';
import 'package:jeeves/models/place_time_zone.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_opens_on_day.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:timezone/timezone.dart' as tz;

// 2026-11-23 is a Monday.
final _monday = DateTime(2026, 11, 23);
final _tuesday = DateTime(2026, 11, 24);
final _wednesday = DateTime(2026, 11, 25);
final _sunday = DateTime(2026, 11, 22);

TimeWindowHours _hours(Map<int, DayHours> byDay) =>
    TimeWindowHours.create(byDay)!;

/// A Place's hours: [hours], read on [location]'s clock, or on the phone's
/// when [location] is null.
PlaceHours _placeHours(TimeWindowHours hours, {tz.Location? location}) => (
      timeWindowId: null,
      timeWindowName: null,
      hours: hours,
      location: location,
    );

void main() {
  group('timeOpensOnDay', () {
    test('an Outcome with no time opens on every day', () {
      expect(timeOpensOnDay(day: _tuesday), isTrue);
    });

    test('a named window opens on a day it has hours for', () {
      final hours = _hours({3: (startMinute: 16 * 60, endMinute: 20 * 60)});
      expect(timeOpensOnDay(windowHours: hours, day: _wednesday), isTrue);
      expect(timeOpensOnDay(windowHours: hours, day: _tuesday), isFalse);
    });

    test('a window that runs past midnight belongs to the day it starts', () {
      final hours = _hours({1: (startMinute: 22 * 60, endMinute: 2 * 60)});
      expect(timeOpensOnDay(windowHours: hours, day: _monday), isTrue);
      expect(timeOpensOnDay(windowHours: hours, day: _tuesday), isFalse);
    });

    test('a Time context opens only on its weekly days', () {
      final context = TimeContext.create(days: {3})!;
      expect(timeOpensOnDay(timeContext: context, day: _wednesday), isTrue);
      expect(timeOpensOnDay(timeContext: context, day: _tuesday), isFalse);
    });

    test('a Time context opens from its from-date on', () {
      final context = TimeContext.create(fromDate: _tuesday)!;
      expect(timeOpensOnDay(timeContext: context, day: _monday), isFalse);
      expect(timeOpensOnDay(timeContext: context, day: _tuesday), isTrue);
      expect(timeOpensOnDay(timeContext: context, day: _wednesday), isTrue);
    });

    test('the day after 31 December is read across the year boundary', () {
      // 2026-12-31 is a Thursday; 2027-01-01 a Friday.
      final context = TimeContext.create(days: {5})!;
      final newYearsDay = DateTime(2026, 12, 31 + 1);
      expect(timeOpensOnDay(timeContext: context, day: newYearsDay), isTrue);
      expect(
          timeOpensOnDay(timeContext: context, day: DateTime(2026, 12, 31)),
          isFalse);
    });

    test("a Place's hours open on a day they start on", () {
      final placeHours = _placeHours(_hours({
        for (var day = 1; day <= 5; day++)
          day: (startMinute: 11 * 60, endMinute: 20 * 60),
      }));
      expect(timeOpensOnDay(placeHours: placeHours, day: _monday), isTrue);
      expect(timeOpensOnDay(placeHours: placeHours, day: _sunday), isFalse);
    });

    test("an Action's own time wins over its Place's hours", () {
      final placeHours = _placeHours(_hours({
        2: (startMinute: 11 * 60, endMinute: 20 * 60),
      }));
      final window = _hours({3: (startMinute: 16 * 60, endMinute: 20 * 60)});
      final context = TimeContext.create(days: {3})!;

      expect(
        timeOpensOnDay(
          windowHours: window,
          placeHours: placeHours,
          day: _wednesday,
        ),
        isTrue,
      );
      expect(
        timeOpensOnDay(
          windowHours: window,
          placeHours: placeHours,
          day: _tuesday,
        ),
        isFalse,
      );
      expect(
        timeOpensOnDay(
          timeContext: context,
          placeHours: placeHours,
          day: _wednesday,
        ),
        isTrue,
      );
      expect(
        timeOpensOnDay(
          timeContext: context,
          placeHours: placeHours,
          day: _tuesday,
        ),
        isFalse,
      );
    });

    test("a Place's hours are read on the Place's own clock", () {
      final auckland = placeTimeZoneLocation('Pacific/Auckland')!;
      final placeHours = _placeHours(
        _hours({2: (startMinute: 5 * 60, endMinute: 6 * 60)}),
        location: auckland,
      );
      // Tuesday 24 November, 05:00 on the Place's clock. The instant, not the
      // Place's wall clock: `toLocal()` would read it on `tz.local`, which is
      // UTC in tests.
      final opening = DateTime.fromMillisecondsSinceEpoch(
        tz.TZDateTime(auckland, 2026, 11, 24, 5).millisecondsSinceEpoch,
      );

      // The hours open on the phone's day the opening instant falls in.
      final local = opening.toLocal();
      final openingDay = DateTime(local.year, local.month, local.day);
      expect(timeOpensOnDay(placeHours: placeHours, day: openingDay), isTrue);
      expect(
        timeOpensOnDay(
          placeHours: placeHours,
          day: DateTime(local.year, local.month, local.day - 1),
        ),
        isFalse,
      );
      expect(
        timeOpensOnDay(
          placeHours: placeHours,
          day: DateTime(local.year, local.month, local.day + 1),
        ),
        isFalse,
      );
    });
  });
}
