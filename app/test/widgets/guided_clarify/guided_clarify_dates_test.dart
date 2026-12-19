import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_dates.dart';

void main() {
  const planning = TimeOfDay(hour: 7, minute: 30);

  group('planningDayOf', () {
    test('is the same day at and after the planning time', () {
      expect(
        planningDayOf(DateTime(2026, 12, 17, 7, 30), planning),
        DateTime(2026, 12, 17),
      );
      expect(
        planningDayOf(DateTime(2026, 12, 17, 23, 59), planning),
        DateTime(2026, 12, 17),
      );
    });

    test('is still yesterday before the planning time', () {
      expect(
        planningDayOf(DateTime(2026, 12, 17, 7, 29), planning),
        DateTime(2026, 12, 16),
      );
      expect(
        planningDayOf(DateTime(2026, 12, 17, 0, 5), planning),
        DateTime(2026, 12, 16),
      );
    });

    test('rolls back across a month boundary', () {
      expect(
        planningDayOf(DateTime(2026, 12, 1, 3), planning),
        DateTime(2026, 11, 30),
      );
    });
  });

  group('planningDayOf across daylight saving', () {
    // Run with TZ=America/New_York to exercise the 23-hour day; under other
    // zones it still pins the calendar-day rule.
    test('goes back one calendar day on the spring-forward Monday', () {
      expect(
        planningDayOf(DateTime(2026, 3, 9, 6), planning),
        DateTime(2026, 3, 8),
      );
    });

    test('goes back one calendar day just after the fall-back Sunday', () {
      expect(
        planningDayOf(DateTime(2026, 11, 2, 6), planning),
        DateTime(2026, 11, 1),
      );
    });
  });

  group('deferOptions', () {
    // 2026-12-14 is a Monday.
    final mondayOf = DateTime(2026, 12, 14);
    DateTime on(int weekday) => mondayOf.add(Duration(days: weekday - 1));

    Map<String, DateTime> options(int weekday) => {
      for (final o in deferOptions(on(weekday))) o.label: o.date,
    };

    test('Monday: tomorrow, the coming Saturday, next Monday', () {
      expect(options(DateTime.monday), {
        'Tomorrow': DateTime(2026, 12, 15),
        'This weekend': DateTime(2026, 12, 19),
        'Next week': DateTime(2026, 12, 21),
      });
    });

    test('Friday: the weekend is tomorrow, next week is in three days', () {
      expect(options(DateTime.friday), {
        'Tomorrow': DateTime(2026, 12, 19),
        'This weekend': DateTime(2026, 12, 19),
        'Next week': DateTime(2026, 12, 21),
      });
    });

    test('Saturday: this weekend is Sunday', () {
      expect(options(DateTime.saturday), {
        'Tomorrow': DateTime(2026, 12, 20),
        'This weekend': DateTime(2026, 12, 20),
        'Next week': DateTime(2026, 12, 21),
      });
    });

    test('Sunday: the weekend row is hidden', () {
      expect(options(DateTime.sunday), {
        'Tomorrow': DateTime(2026, 12, 21),
        'Next week': DateTime(2026, 12, 21),
      });
    });

    test('every weekday gives next week a Monday after the planning day', () {
      for (var weekday = 1; weekday <= 7; weekday++) {
        final next = deferOptions(on(weekday)).last;
        expect(next.label, 'Next week');
        expect(next.date.weekday, DateTime.monday);
        expect(next.date.isAfter(on(weekday)), isTrue);
      }
    });
  });

  group('followUpOptions', () {
    test('Tomorrow, In three days and Next week', () {
      final options = followUpOptions(DateTime(2026, 12, 17)); // Thursday
      expect(
        [for (final o in options) o.label],
        ['Tomorrow', 'In three days', 'Next week'],
      );
      expect(
        [for (final o in options) o.date],
        [
          DateTime(2026, 12, 18),
          DateTime(2026, 12, 20),
          DateTime(2026, 12, 21),
        ],
      );
    });

    test('Next week from a Monday is the following Monday', () {
      expect(
        followUpOptions(DateTime(2026, 12, 14)).last.date,
        DateTime(2026, 12, 21),
      );
    });
  });
}
