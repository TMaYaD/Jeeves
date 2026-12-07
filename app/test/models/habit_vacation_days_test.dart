/// The Vacation days the Habit streak engine reads, worked out from the stored
/// Vacations. Pure: no clock, no database.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/habit_vacation_days.dart';
import 'package:jeeves/models/vacation.dart';

Vacation _vacation(
  DateTime firstDay,
  DateTime lastDay, {
  String id = 'v1',
  DateTime? endedEarlyAt,
}) =>
    Vacation(
      id: id,
      firstDay: firstDay,
      lastDay: lastDay,
      endedEarlyAt: endedEarlyAt,
    );

void main() {
  test('a Vacation covers its first day to its last day, both included', () {
    expect(
      habitVacationDayKeys([
        _vacation(DateTime.utc(2026, 12, 24), DateTime.utc(2026, 12, 26)),
      ]),
      {'2026-12-24', '2026-12-25', '2026-12-26'},
    );
  });

  test('a Vacation ended early on its fourth day covers three days', () {
    expect(
      habitVacationDayKeys([
        _vacation(
          DateTime.utc(2026, 12, 24),
          DateTime.utc(2026, 12, 30),
          endedEarlyAt: DateTime.utc(2026, 12, 27, 10),
        ),
      ]),
      {'2026-12-24', '2026-12-25', '2026-12-26'},
    );
  });

  test('a Vacation ended early on its first day covers no day', () {
    expect(
      habitVacationDayKeys([
        _vacation(
          DateTime.utc(2026, 12, 24),
          DateTime.utc(2026, 12, 30),
          endedEarlyAt: DateTime.utc(2026, 12, 24, 10),
        ),
      ]),
      isEmpty,
    );
  });

  test('two overlapping Vacations merge into one set', () {
    expect(
      habitVacationDayKeys([
        _vacation(DateTime.utc(2026, 12, 24), DateTime.utc(2026, 12, 26),
            id: 'a'),
        _vacation(DateTime.utc(2026, 12, 25), DateTime.utc(2026, 12, 27),
            id: 'b'),
      ]),
      {'2026-12-24', '2026-12-25', '2026-12-26', '2026-12-27'},
    );
  });

  test('a Vacation runs across a month and a year end', () {
    expect(
      habitVacationDayKeys([
        _vacation(DateTime.utc(2026, 12, 30), DateTime.utc(2027, 1, 2)),
      ]),
      {'2026-12-30', '2026-12-31', '2027-01-01', '2027-01-02'},
    );
  });

  test('no Vacation gives no days', () {
    expect(habitVacationDayKeys(const []), isEmpty);
  });

  test('a runaway Vacation is cut off at the walk bound', () {
    final keys = habitVacationDayKeys([
      _vacation(DateTime.utc(2026, 12, 24), DateTime.utc(9999, 12, 31)),
    ]);
    expect(keys.length, kMaxHabitVacationDays);
    expect(keys.first, '2026-12-24');
  });
}
