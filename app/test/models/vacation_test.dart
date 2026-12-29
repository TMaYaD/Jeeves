/// A Vacation's days, its silence and its stored form.
library;

import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/vacation.dart';

const _eightAm = TimeOfDay(hour: 8, minute: 0);

Vacation _vacation({
  required int firstYear,
  required int firstMonth,
  required int firstDay,
  required int lastYear,
  required int lastMonth,
  required int lastDay,
  DateTime? endedEarlyAt,
}) =>
    Vacation(
      id: 'v1',
      firstDay: DateTime.utc(firstYear, firstMonth, firstDay),
      lastDay: DateTime.utc(lastYear, lastMonth, lastDay),
      endedEarlyAt: endedEarlyAt,
    );

void main() {
  group('silence', () {
    test('24 Dec to 2 Jan with planning at 08:00 is quiet from 24 Dec 08:00 to '
        '3 Jan 08:00', () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 12,
        firstDay: 24,
        lastYear: 2027,
        lastMonth: 1,
        lastDay: 2,
      ).silence(_eightAm)!;

      expect(silence.start, DateTime(2026, 12, 24, 8));
      expect(silence.end, DateTime(2027, 1, 3, 8));
    });

    test('the start is included and the end is excluded', () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 12,
        firstDay: 24,
        lastYear: 2027,
        lastMonth: 1,
        lastDay: 2,
      ).silence(_eightAm)!;

      expect(silence.covers(DateTime(2026, 12, 24, 7, 59)), isFalse);
      expect(silence.covers(DateTime(2026, 12, 24, 8)), isTrue);
      expect(silence.covers(DateTime(2027, 1, 3, 7, 59)), isTrue);
      expect(silence.covers(DateTime(2027, 1, 3, 8)), isFalse);
    });

    test('a planning time other than 08:00 moves both edges', () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 12,
        firstDay: 24,
        lastYear: 2027,
        lastMonth: 1,
        lastDay: 2,
      ).silence(const TimeOfDay(hour: 21, minute: 30))!;

      expect(silence.start, DateTime(2026, 12, 24, 21, 30));
      expect(silence.end, DateTime(2027, 1, 3, 21, 30));
    });

    test('a one-day Vacation ends at the planning time the next day', () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 6,
        firstDay: 10,
        lastYear: 2026,
        lastMonth: 6,
        lastDay: 10,
      ).silence(_eightAm)!;

      expect(silence.start, DateTime(2026, 6, 10, 8));
      expect(silence.end, DateTime(2026, 6, 11, 8));
    });

    test('the last day rolls over a month', () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 2,
        firstDay: 27,
        lastYear: 2026,
        lastMonth: 2,
        lastDay: 28,
      ).silence(_eightAm)!;

      expect(silence.end, DateTime(2026, 3, 1, 8),
          reason: '2026 is not a leap year');
    });

    test('the last day rolls over a year', () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 12,
        firstDay: 30,
        lastYear: 2026,
        lastMonth: 12,
        lastDay: 31,
      ).silence(_eightAm)!;

      expect(silence.end, DateTime(2027, 1, 1, 8));
    });

    test('ending early ends the silence at that instant', () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 12,
        firstDay: 24,
        lastYear: 2027,
        lastMonth: 1,
        lastDay: 2,
        endedEarlyAt: DateTime.utc(2026, 12, 26, 9, 15),
      ).silence(_eightAm)!;

      expect(silence.end, DateTime.utc(2026, 12, 26, 9, 15));
      expect(silence.covers(DateTime.utc(2026, 12, 26, 9, 14)), isTrue);
      expect(silence.covers(DateTime.utc(2026, 12, 26, 9, 15)), isFalse);
    });

    test('an early end later than the last day leaves the last day in place',
        () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 12,
        firstDay: 24,
        lastYear: 2026,
        lastMonth: 12,
        lastDay: 25,
        endedEarlyAt: DateTime.utc(2027, 1, 5),
      ).silence(_eightAm)!;

      expect(silence.end, DateTime(2026, 12, 26, 8));
    });

    test('an early end before the start leaves no silence', () {
      final silence = _vacation(
        firstYear: 2026,
        firstMonth: 12,
        firstDay: 24,
        lastYear: 2026,
        lastMonth: 12,
        lastDay: 25,
        endedEarlyAt: DateTime.utc(2026, 12, 23),
      ).silence(_eightAm);

      expect(silence, isNull);
    });
  });

  group('daysRun', () {
    Vacation vacation({DateTime? endedEarlyAt}) => Vacation(
          id: 'v',
          firstDay: DateTime.utc(2026, 3, 11),
          lastDay: DateTime.utc(2026, 3, 20),
          endedEarlyAt: endedEarlyAt,
        );

    test('a full Vacation runs its first day to its last', () {
      expect(vacation().daysRun, (
        firstDay: DateTime.utc(2026, 3, 11),
        lastDay: DateTime.utc(2026, 3, 20),
      ));
    });

    test('one ended on its fourth day ran three days', () {
      expect(
        vacation(endedEarlyAt: DateTime(2026, 3, 14, 10).toUtc()).daysRun,
        (
          firstDay: DateTime.utc(2026, 3, 11),
          lastDay: DateTime.utc(2026, 3, 13),
        ),
      );
    });

    test('one ended on its first day ran none', () {
      expect(
        vacation(endedEarlyAt: DateTime(2026, 3, 11, 10).toUtc()).daysRun,
        isNull,
      );
    });

    test('a day span starts and ends at local midnight', () {
      expect(vacationDaySpans([vacation()]), [
        (start: DateTime(2026, 3, 11), end: DateTime(2026, 3, 21)),
      ]);
    });
  });

  group('nextAnchorOutsideSilences', () {
    const week = Duration(days: 7);
    // 1 to 14 April, quiet from 1 April 08:00 to 15 April 08:00.
    final first = _vacation(
      firstYear: 2026,
      firstMonth: 4,
      firstDay: 1,
      lastYear: 2026,
      lastMonth: 4,
      lastDay: 14,
    ).silence(_eightAm)!;

    DateTime next(DateTime anchor, [List<VacationSilence>? silences]) =>
        nextAnchorOutsideSilences(anchor,
            period: week, silences: silences ?? [first]);

    test('an anchor outside every silence is unchanged', () {
      expect(next(DateTime(2026, 3, 28, 12)), DateTime(2026, 3, 28, 12));
      expect(next(DateTime(2026, 4, 20, 12)), DateTime(2026, 4, 20, 12));
    });

    test('an anchor inside moves by whole periods to the first one after the '
        'end', () {
      final oneAway = DateTime(2026, 4, 10, 12);
      expect(next(oneAway), oneAway.add(week));

      final twoAway = DateTime(2026, 4, 3, 12);
      expect(next(twoAway), twoAway.add(week * 2));
    });

    test('an anchor at the start moves; one at the end does not', () {
      expect(next(first.start), first.start.add(week * 2));
      expect(next(first.end), first.end);
    });

    test('an anchor exactly one period before the end lands on the end', () {
      final anchor = first.end.subtract(week);
      expect(next(anchor), first.end);
    });

    test('an anchor that lands in a second Vacation moves again, whatever the '
        'order of the silences', () {
      final second = _vacation(
        firstYear: 2026,
        firstMonth: 4,
        firstDay: 16,
        lastYear: 2026,
        lastMonth: 4,
        lastDay: 20,
      ).silence(_eightAm)!;
      final anchor = DateTime(2026, 4, 3, 12);

      expect(next(anchor, [first, second]), anchor.add(week * 3));
      expect(next(anchor, [second, first]), anchor.add(week * 3));
    });
  });

  group('stored form', () {
    test('round trips through the stored value', () {
      final vacation = Vacation(
        id: 'abc',
        firstDay: DateTime.utc(2026, 12, 24),
        lastDay: DateTime.utc(2027, 1, 2),
        endedEarlyAt: DateTime.utc(2026, 12, 26, 9, 15),
      );

      expect(Vacation.fromStored('abc', vacation.toStored()), vacation);
    });

    test('a Vacation that has not ended early stores a null instant', () {
      final stored = _vacation(
        firstYear: 2026,
        firstMonth: 12,
        firstDay: 24,
        lastYear: 2026,
        lastMonth: 12,
        lastDay: 25,
      ).toStored();

      expect(stored['ended_early_at'], isNull);
      expect(stored['first_day'], '2026-12-24');
      expect(stored['last_day'], '2026-12-25');
    });

    test('the key is vacation.<id>', () {
      expect(vacationKey('abc'), 'vacation.abc');
    });

    test('malformed values read as nothing', () {
      final good = {
        'first_day': '2026-12-24',
        'last_day': '2026-12-25',
        'ended_early_at': null,
      };
      expect(Vacation.fromStored('abc', good), isNotNull);

      expect(Vacation.fromStored('abc', null), isNull);
      expect(Vacation.fromStored('abc', 'nonsense'), isNull);
      expect(Vacation.fromStored('abc', <String, dynamic>{}), isNull);
      expect(
          Vacation.fromStored('abc', {...good, 'first_day': '24/12/2026'}),
          isNull);
      expect(Vacation.fromStored('abc', {...good, 'first_day': 20261224}),
          isNull);
      expect(Vacation.fromStored('abc', {...good, 'last_day': '2026-02-30'}),
          isNull);
      expect(Vacation.fromStored('abc', {...good, 'ended_early_at': 'soon'}),
          isNull);
      expect(Vacation.fromStored('abc', {...good, 'ended_early_at': 42}),
          isNull);
    });

    test('a last day before the first day reads as nothing', () {
      expect(
        Vacation.fromStored('abc', {
          'first_day': '2026-12-25',
          'last_day': '2026-12-24',
          'ended_early_at': null,
        }),
        isNull,
      );
    });
  });
}
