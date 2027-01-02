import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/screens/tag_management/tag_management_screen.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

class _StubNotificationService extends NotificationService {
  _StubNotificationService() : super.forTesting();

  @override
  Future<bool> areNotificationsAllowed() async => true;

  @override
  Future<void> cancelReminder(int id) async {}
  @override
  Future<void> cancelAll() async {}
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// Reads through a real-async turn: a Drift query awaited inside `testWidgets`
/// would otherwise wait on a clock that never ticks (docs/TESTING.md).
Future<T> _real<T>(WidgetTester tester, Future<T> Function() body) async {
  final result = await tester.runAsync(body);
  return result as T;
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    for (final id in ['o1', 'o2']) {
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value('Outcome $id'),
            userId: const Value('local'),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
    }
    await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('f1'),
        name: Value('Home renovation'),
        type: Value('project'),
        userId: Value('local')));
    await db.tagDao.assignTag('o1', 'f1', 'local');
    await db.tagDao.assignTag('o2', 'f1', 'local');
  });
  tearDown(() async => db.close());

  testWidgets(
    'Settings → Folders: delete a folder, its Outcomes stay and lose it',
    (tester) async {
      final router = GoRouter(
        initialLocation: TagManagementKind.folders.routePath,
        routes: [
          GoRoute(
            path: '/task/:id',
            builder: (_, state) =>
                TaskDetailScreen(todoId: state.pathParameters['id']!),
          ),
          for (final kind in TagManagementKind.values)
            GoRoute(
              path: kind.routePath,
              builder: (_, _) => TagManagementScreen(kind: kind),
            ),
        ],
      );
      final container = ProviderContainer(overrides: [
        nudgeBoundaryTickProvider.overrideWithValue(0),
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(_StubNotificationService()),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      try {
        await _settle(tester);

        // The list is called Folders, and the old word is nowhere on screen.
        expect(find.text('Folders'), findsOneWidget);
        expect(find.text('Home renovation'), findsOneWidget);
        expect(find.textContaining(RegExp('project', caseSensitive: false)),
            findsNothing);

        // Delete the folder: the sheet and the dialog name it a folder.
        await tester.tap(find.byKey(const Key('tag_management_row_f1')));
        await _settle(tester);
        await tester.tap(find.widgetWithText(ListTile, 'Delete'));
        await _settle(tester);
        expect(find.text('Delete folder'), findsOneWidget);
        expect(find.textContaining('Its outcomes stay, without a folder.'),
            findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await _settle(tester);

        expect(find.byKey(const Key('tag_management_empty')), findsOneWidget);
        expect(find.text('No folders yet.'), findsOneWidget);
        expect(find.textContaining(RegExp('project', caseSensitive: false)),
            findsNothing);

        // The Outcomes stay; the deleted folder leaves them without one.
        final junctions = await _real(tester, () => db.select(db.todoTags).get());
        expect(junctions, isEmpty);
        expect(await _real(tester, () => db.select(db.todos).get()),
            hasLength(2));

        router.go('/task/o1');
        for (var i = 0; i < 4; i++) {
          await _settle(tester);
        }
        expect(find.text('ADD FOLDER'), findsOneWidget);
        // The Folder is never called a project. The one use of the word here
        // is the Outcome's Project line, which is a different thing.
        expect(
            find.textContaining(
                RegExp(r'^(?!No Project$).*project', caseSensitive: false)),
            findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    },
  );
}
