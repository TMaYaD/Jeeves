/// Widget tests for [showLoggedTimeSheet] — the sheet behind **Log time** in
/// Evening Shutdown (#1349).
///
/// The sheet asks how long the user spent on an Outcome and answers with the
/// minutes. It writes nothing: the surface that opened it holds the entry
/// until Close Day.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/logged_time_sheet.dart';

void main() {
  /// Opens the sheet over a button and answers with the minutes, or null.
  Future<void> openSheet(
    WidgetTester tester, {
    required void Function(int?) onAnswered,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              key: const Key('open_sheet'),
              onPressed: () async {
                final minutes = await showLoggedTimeSheet(
                  context,
                  outcomeTitle: 'Fix the bike',
                );
                onAnswered(minutes);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('open_sheet')));
    await tester.pumpAndSettle();
  }

  testWidgets('Log time takes no tap while the field is empty',
      (tester) async {
    int? answered;
    await openSheet(tester, onAnswered: (m) => answered = m);

    expect(find.text('Fix the bike'), findsOneWidget);
    final button = tester.widget<FilledButton>(
        find.byKey(const Key('logged_time_sheet_log_time')));
    expect(button.onPressed, isNull);
    expect(answered, isNull, reason: 'there is nothing to log');
  });

  testWidgets('typing minutes enables Log time, and it answers with them',
      (tester) async {
    int? answered;
    await openSheet(tester, onAnswered: (m) => answered = m);

    await tester.enterText(find.byKey(const Key('logged_time_field')), '30');
    await tester.pump();

    final button = tester.widget<FilledButton>(
        find.byKey(const Key('logged_time_sheet_log_time')));
    expect(button.onPressed, isNotNull);

    await tester.tap(find.byKey(const Key('logged_time_sheet_log_time')));
    await tester.pumpAndSettle();

    expect(answered, 30);
  });

  testWidgets('a value past the ceiling is not a time to log', (tester) async {
    int? answered;
    await openSheet(tester, onAnswered: (m) => answered = m);

    await tester.enterText(find.byKey(const Key('logged_time_field')), '601');
    await tester.pump();

    // The field says the time is too long, and the button refuses it rather
    // than taking it for "no time" and losing it without a word.
    expect(find.textContaining('more than'), findsOneWidget);
    final button = tester.widget<FilledButton>(
        find.byKey(const Key('logged_time_sheet_log_time')));
    expect(button.onPressed, isNull);
    expect(answered, isNull, reason: 'the time is not written');
  });

  testWidgets('backing out answers null', (tester) async {
    int? answered;
    await openSheet(tester, onAnswered: (m) => answered = m);

    // The sheet's own barrier dismissal.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(answered, isNull);
  });
}
