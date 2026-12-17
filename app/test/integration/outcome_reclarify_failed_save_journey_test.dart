/// The failed-save journey on the re-clarify surface: a Priority pick that does
/// not reach the database says so, the picker goes back to what is stored, and
/// the same pick lands once the database accepts writes again (#1259).
///
/// The journey runs against a real database and the real [ReclarifyRoute], so
/// it covers the card, the write and the message together.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/process_to_handlers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  /// The Priority the stored row carries, read off the raw row rather than
  /// through `getTodo`'s projection.
  Future<int?> storedPriority(WidgetTester tester) async {
    final row = await tester.runAsync(
      () => (db.select(db.todos)..where((t) => t.id.equals('report'))).getSingle(),
    );
    return row!.priority;
  }

  OutcomePriority? shownPriority(WidgetTester tester) => tester
      .widget<ClarifyPriorityPicker>(find.byType(ClarifyPriorityPicker))
      .selected;

  /// Scrolls a level inside the Priority picker into view and taps it.
  Future<void> pickPriority(WidgetTester tester, String label) async {
    final target = find.descendant(
      of: find.byType(ClarifyPriorityPicker),
      matching: find.text(label),
    );
    for (var i = 0; i < 15 && target.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -200));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(target, findsOneWidget,
        reason: 'the $label option never came into view');
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(target);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    await db.into(db.todos).insert(TodosCompanion(
      id: const Value('report'),
      title: const Value('Write the report'),
      userId: const Value('local'),
      intent: const Value('next'),
      createdAt: Value(DateTime.now()),
    ));
  });
  tearDown(() async => db.close());

  testWidgets('a Priority pick that fails says so and leaves the stored one',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...pinAllOnOneScreen,databaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: ReclarifyRoute(todoId: 'report')),
      ),
    );
    try {
      await _settle(tester);

      // A pick that lands, so the card has a stored Priority to return to.
      await pickPriority(tester, 'High');
      await _settle(tester);
      expect(await storedPriority(tester), 1);
      expect(shownPriority(tester), OutcomePriority.high);

      // Now every write to `todos.priority` fails.
      await tester.runAsync(() => db.customStatement(
            'CREATE TRIGGER priority_save_fails BEFORE UPDATE OF priority '
            "ON todos BEGIN SELECT RAISE(ABORT, 'priority is unwritable'); END",
          ));

      await pickPriority(tester, 'Low');
      await _settle(tester);

      expect(find.text("Couldn't save the Priority. Try again."),
          findsOneWidget);
      expect(shownPriority(tester), OutcomePriority.high,
          reason: 'the card must show what is stored, not what was picked');
      expect(await storedPriority(tester), 1);

      // With the database accepting writes again, the same pick lands.
      await tester
          .runAsync(() => db.customStatement('DROP TRIGGER priority_save_fails'));
      await pickPriority(tester, 'Low');
      await _settle(tester);

      expect(await storedPriority(tester), 3);
      expect(shownPriority(tester), OutcomePriority.low);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
    }
  });
}
