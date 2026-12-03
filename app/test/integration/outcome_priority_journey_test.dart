/// The Priority journey: set it, change it and clear it from Outcome detail,
/// and see the label on the Outcome's row afterwards (#1243).
///
/// The journey runs against a real database and the real detail screen, so it
/// covers the write, the sheet and the row together.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/screens/common/gtd_list_screen.dart';
import 'package:jeeves/screens/inbox/inbox_clarify_screen.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/priority_label.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  /// The Priority the stored row carries, read off the raw row.
  Future<int?> storedPriority(WidgetTester tester, String todoId) async {
    return (await tester.runAsync(() => db.todoDao.getTodo(todoId)))!.priority;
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

  testWidgets('a Priority is set, changed and cleared from Outcome detail', (
    tester,
  ) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => GtdListScreen(provider: nextProvider),
        ),
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    try {
      await _settle(tester);

      // A new Outcome carries no Priority, and the row shows no label.
      expect(find.byType(PriorityLabel), findsNothing);

      await tester.tap(find.text('Write the report'));
      await _settle(tester);
      expect(find.byType(TaskDetailScreen), findsOneWidget);

      // Set it to High from the attribute strip.
      await tester.tap(find.byKey(const Key('outcome_attribute_priority')));
      await _settle(tester);
      await tester.tap(find.text('High').last);
      await _settle(tester);
      expect(await storedPriority(tester, 'report'), 1);

      // Back on the list, the row carries the label.
      router.pop();
      await _settle(tester);
      expect(find.byType(PriorityLabel), findsOneWidget);
      expect(find.text('High'), findsOneWidget);

      // Change it to Low.
      await tester.tap(find.text('Write the report'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('outcome_attribute_priority')));
      await _settle(tester);
      await tester.tap(find.text('Low').last);
      await _settle(tester);
      expect(await storedPriority(tester, 'report'), 3);

      router.pop();
      await _settle(tester);
      expect(find.text('Low'), findsOneWidget);
      expect(find.text('High'), findsNothing);

      // Clear it: the sheet's selected level is tapped again.
      await tester.tap(find.text('Write the report'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('outcome_attribute_priority')));
      await _settle(tester);
      await tester.tap(find.text('Low').last);
      await _settle(tester);
      expect(await storedPriority(tester, 'report'), isNull);

      router.pop();
      await _settle(tester);
      expect(find.byType(PriorityLabel), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      router.dispose();
    }
  });

}
