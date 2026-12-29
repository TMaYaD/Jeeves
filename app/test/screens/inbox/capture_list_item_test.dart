/// Widget tests for the day an Inbox row says a Capture was made.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/screens/inbox/widgets/capture_list_item.dart';

void main() {
  /// Mounts the row for a Capture made at [createdAt], on a clock reading
  /// 23 November 2026, noon.
  Future<void> pumpRow(WidgetTester tester, DateTime createdAt) =>
      tester.pumpWidget(ProviderScope(
        overrides: [
          clockProvider.overrideWithValue(() => DateTime(2026, 11, 23, 12)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: CaptureListItem(
              capture: Capture(
                id: 'c1',
                title: 'Call the bank',
                createdAt: createdAt,
                userId: 'u1',
              ),
            ),
          ),
        ),
      ));

  testWidgets('a Capture made that day reads "Today"', (tester) async {
    await pumpRow(tester, DateTime(2026, 11, 23, 9));

    expect(find.text('– Today, 9:00 AM'), findsOneWidget);
  });

  testWidgets('a Capture made the day before reads its date', (tester) async {
    await pumpRow(tester, DateTime(2026, 11, 22, 9));

    expect(find.text('– Nov 22, 9:00 AM'), findsOneWidget);
  });
}
