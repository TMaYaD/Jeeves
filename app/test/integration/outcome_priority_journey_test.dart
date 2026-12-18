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
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/priority_label.dart';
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
        overrides: [
          ...pinAllOnOneScreen,databaseProvider.overrideWithValue(db)],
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

  testWidgets('a Priority picked while clarifying lands on the Outcome', (
    tester,
  ) async {
    await db.captureDao.insertCapture(CapturesCompanion(
      id: const Value('c1'),
      title: const Value('Buy hinges'),
      userId: const Value('local'),
      createdAt: Value(DateTime.now()),
      updatedAt: Value(DateTime.now()),
    ));

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => GtdListScreen(provider: nextProvider),
        ),
        GoRoute(
          path: '/inbox/:id/clarify',
          builder: (_, state) =>
              InboxClarifyScreen(captureId: state.pathParameters['id']!),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...pinAllOnOneScreen,
          databaseProvider.overrideWithValue(db),
          notificationServiceProvider.overrideWithValue(StubNotificationService()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    try {
      await _settle(tester);

      router.push('/inbox/c1/clarify');
      await _settle(tester);

      // The Priority picker sits below the fold and the clarify form builds
      // its children lazily, so the drag comes first.
      final label = find.text('PRIORITY');
      for (var i = 0; i < 15 && label.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(Scrollable).last, const Offset(0, -200));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(label, findsOneWidget,
          reason: 'the Priority picker never came into view');

      // Energy uses the same three words, so the finder is scoped to the
      // Priority picker.
      final medium = find.descendant(
        of: find.byType(ClarifyPriorityPicker),
        matching: find.text('Medium'),
      );
      await tester.ensureVisible(medium);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(medium);
      await _settle(tester);

      // Route it to Next.
      await tester.scrollUntilVisible(
        find.text('Next Action'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(find.text('Next Action'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Next Action'));
      await _settle(tester);
      await tester.tap(find.text('Save'));
      await _settle(tester);

      final ids = await tester.runAsync(
        () => db.captureDao.outcomeIdsForCapture('c1'),
      );
      final outcomeId = ids!.single;
      expect(
        (await tester.runAsync(() => db.todoDao.getTodo(outcomeId)))!.priority,
        2,
        reason: 'the Priority the user picked is on the Outcome the '
            'clarification created',
      );

      // And the Next list shows the label.
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...pinAllOnOneScreen,
            databaseProvider.overrideWithValue(db),
            notificationServiceProvider.overrideWithValue(StubNotificationService()),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await _settle(tester);
      expect(find.byType(PriorityLabel), findsOneWidget);
      expect(find.text('Medium'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      router.dispose();
    }
  });
}
