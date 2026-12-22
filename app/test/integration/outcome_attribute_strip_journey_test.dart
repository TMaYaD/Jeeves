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
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/widgets/meta_chip.dart';
import 'package:jeeves/widgets/outcome_attribute_strip.dart';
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
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    await db
        .into(db.todos)
        .insert(
          TodosCompanion(
            id: const Value('report'),
            title: const Value('Write the report'),
            userId: const Value('local'),
            intent: const Value('next'),
            energyLevel: const Value('high'),
            timeEstimate: const Value(125),
            dueDate: Value(DateTime(2030, 3, 15)),
            createdAt: Value(DateTime.now()),
          ),
        );
    await db.tagDao.findOrCreateTag('Alice', 'person', 'local');
    await db.tagDao.findOrCreateTag('Bob', 'person', 'local');
  });
  tearDown(() async => db.close());

  testWidgets('detail attribute chips edit and clear the stored Outcome', (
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
      expect(find.text('Write the report'), findsOneWidget);
      expect(find.byType(OutcomeMetaLine), findsOneWidget);
      expect(find.text('High'), findsOneWidget);
      expect(find.text('2h 5m'), findsOneWidget);
      expect(find.text('Mar 15, 2030'), findsOneWidget);
      await tester.tap(find.text('2h 5m'));
      await _settle(tester);
      expect(find.byType(TaskDetailScreen), findsOneWidget);
      expect(
        tester.widget<TaskDetailScreen>(find.byType(TaskDetailScreen)).todoId,
        'report',
      );
      expect(find.byType(OutcomeAttributeStrip), findsOneWidget);
      expect(find.byType(BoundOutcomeAttributeStrip), findsOneWidget);
      final detail = find.byType(TaskDetailScreen);
      final chips = find.descendant(
        of: detail,
        matching: find.byType(MetaChip),
      );
      expect(chips, findsNWidgets(4));
      expect(tester.widgetList<MetaChip>(chips).map((chip) => chip.label), [
        'Priority',
        'High',
        '2h 5m',
        'Mar 15, 2030',
      ]);
      // People row: empty until a Person is picked, then shown for any status.
      final delegates = find.byKey(const Key('task_detail_delegates'));
      expect(
        find.descendant(of: delegates, matching: find.text('Nobody')),
        findsOneWidget,
      );
      await tester.tap(delegates);
      await _settle(tester);
      await tester.tap(find.text('Alice'));
      await _settle(tester);
      await tester.tap(find.text('Bob'));
      await _settle(tester);
      await tester.tap(find.text('Done'));
      await _settle(tester);
      expect(
        find.descendant(of: delegates, matching: find.text('Alice, Bob')),
        findsOneWidget,
      );
      final personTagNames = (await tester.runAsync(() async {
        final ids = await db.todoDao.getPersonTagIdsForTodo('report');
        final rows = await (db.select(db.tags)
              ..where((t) => t.id.isIn(ids)))
            .get();
        return rows.map((t) => t.name).toSet();
      }))!;
      expect(personTagNames, {'Alice', 'Bob'});
      await tester.tap(
        find.descendant(of: detail, matching: find.text('High')),
      );
      await _settle(tester);
      await tester.tap(find.text('Low').last);
      await _settle(tester);
      await tester.tap(find.text('2h 5m'));
      await _settle(tester);
      // The estimate sheet is a stepper, not a list of options (issue #923):
      // 2h 5m is off the ladder, so it steps down to 120, 90, 60, 45 and 30.
      for (var step = 0; step < 5; step++) {
        await tester.tap(find.byKey(const Key('estimate_sheet_less')));
        await _settle(tester);
      }
      expect(
        tester
            .widget<Text>(find.byKey(const Key('estimate_sheet_value')))
            .data,
        '30m',
      );
      await tester.tap(find.byKey(const Key('estimate_sheet_save')));
      await _settle(tester);
      await tester.tap(find.text('Mar 15, 2030'));
      await _settle(tester);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      final beforeClear = (await tester.runAsync(
        () => db.todoDao.getTodo('report'),
      ))!;
      expect(beforeClear.dueDate, DateTime(2030, 3, 15));
      await tester.tap(find.byTooltip('Clear date'));
      await _settle(tester);
      final saved = (await tester.runAsync(
        () => db.todoDao.getTodo('report'),
      ))!;
      expect(saved.energyLevel, 'low');
      expect(saved.timeEstimate, 30);
      expect(saved.dueDate, isNull);
      expect(saved.intent, 'next');
      expect(find.text('Due'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      router.dispose();
    }
  });
}
