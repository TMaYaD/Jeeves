/// The shared time-of-day picker and clock formatter (#1525): one place that
/// shows a minute of the day and one place that asks for one.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/time_of_day_picker.dart';

/// Keeps the minute the picker answered, and whether it answered at all — a
/// cancelled picker answers null, which a missing answer would look like.
class _Probe {
  int? answer;
  bool answered = false;
}

/// A button that opens the shared picker on [initialMinuteOfDay] and keeps
/// what it answers.
Widget _harness(_Probe probe, int initialMinuteOfDay) => MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              probe.answer = await pickMinuteOfDay(
                context,
                initialMinuteOfDay: initialMinuteOfDay,
              );
              probe.answered = true;
            },
            child: const Text('pick'),
          ),
        ),
      ),
    );

void main() {
  group('formatClock', () {
    test('shows a minute of the day as HH:MM', () {
      expect(formatClock(0), '00:00');
      expect(formatClock(545), '09:05');
      expect(formatClock(1439), '23:59');
    });

    test('shows the end of the day as 24:00', () {
      expect(formatClock(1440), '24:00');
    });
  });

  group('pickMinuteOfDay', () {
    testWidgets('the end of the day opens the picker on 23:59',
        (tester) async {
      final probe = _Probe();
      await tester.pumpWidget(_harness(probe, 24 * 60));
      await tester.tap(find.text('pick'));
      await tester.pumpAndSettle();

      // 24:00 is a valid value but not a clock the picker can show.
      expect(tester.takeException(), isNull);
      expect(find.byType(TimePickerDialog), findsOneWidget);

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(probe.answered, isTrue);
      expect(probe.answer, 23 * 60 + 59);
    });

    testWidgets('the picker answers the minute it opened on', (tester) async {
      final probe = _Probe();
      await tester.pumpWidget(_harness(probe, 9 * 60 + 5));
      await tester.tap(find.text('pick'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(probe.answered, isTrue);
      expect(probe.answer, 9 * 60 + 5);
    });

    testWidgets('a cancelled picker answers null', (tester) async {
      final probe = _Probe();
      await tester.pumpWidget(_harness(probe, 9 * 60 + 5));
      await tester.tap(find.text('pick'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(probe.answered, isTrue);
      expect(probe.answer, isNull);
    });
  });
}
