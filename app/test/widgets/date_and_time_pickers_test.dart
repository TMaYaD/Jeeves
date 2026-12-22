import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/date_and_time_pickers.dart';

void main() {
  // Thursday 17 December 2026, two in the morning: before the day's planning
  // time, the hour in which the defer and follow-up pickers used to offer
  // yesterday.
  final now = DateTime(2026, 12, 17, 2);
  final today = DateTime(2026, 12, 17);
  final lastDay = DateTime(2027, 12, 17);

  DateTime? answer;

  /// Opens the picker through [pickFutureDay] and waits for the dialog.
  Future<void> open(
    WidgetTester tester, {
    DateTime? initialDay,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                answer = await pickFutureDay(
                  context,
                  now: now,
                  initialDay: initialDay,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  DatePickerDialog dialog(WidgetTester tester) =>
      tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));

  /// Every text in the dialog, so a failed expectation says what was there.
  List<String> texts(WidgetTester tester) => tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>()
      .toList();

  testWidgets('the picker offers today through a year ahead', (tester) async {
    await open(tester);
    expect(dialog(tester).firstDate, today);
    expect(dialog(tester).lastDate, lastDay);
    expect(dialog(tester).initialDate, today);
  });

  testWidgets('an opening day before today opens on today', (tester) async {
    await open(tester, initialDay: DateTime(2026, 12, 16));
    expect(tester.takeException(), isNull);
    expect(dialog(tester).initialDate, today);
  });

  testWidgets('an opening day past the last day opens on the last day', (
    tester,
  ) async {
    await open(tester, initialDay: DateTime(2028, 1, 1));
    expect(tester.takeException(), isNull);
    expect(dialog(tester).initialDate, lastDay);
  });

  testWidgets('the picker carries the default header', (tester) async {
    await open(tester);
    // Every future-day picker opens through this one function, so they all
    // carry the same header.
    expect(find.text('Select date'), findsOneWidget,
        reason: 'dialog texts: ${texts(tester)}');
  });

  testWidgets('OK answers with the day, without a time', (tester) async {
    await open(tester);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(answer, today);
  });

  testWidgets('Cancel answers with nothing', (tester) async {
    await open(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(answer, isNull);
  });
}
