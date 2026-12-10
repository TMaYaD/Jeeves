/// Removing a Person (issue #1184): the record stays, the open waits end.
///
/// The journey the user takes: Settings → Manage → People → Remove. Alice
/// stops being offered, the Outcome that was waiting on her leaves Waiting
/// For, and the done Outcome that named her still names her. Typing her name
/// again brings the same Person back.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/screens/common/tag_cloud.dart';
import 'package:jeeves/screens/settings/settings_screen.dart';
import 'package:jeeves/screens/tag_management/tag_management_screen.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/screens/waiting_for/waiting_for_screen.dart';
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
    // An open Outcome waiting on Alice, and a done Outcome that named her.
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('o1'),
          title: const Value('Outcome o1'),
          userId: const Value('local'),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('o2'),
          title: const Value('Outcome o2'),
          intent: const Value('next'),
          doneAt: Value(now.toUtc().toIso8601String()),
          userId: const Value('local'),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
    await db.tagDao.upsertTag(TagsCompanion(
      id: const Value('alice'),
      name: const Value('Alice'),
      type: const Value('person'),
      userId: const Value('local'),
    ));
    await db.tagDao.assignTag('o1', 'alice', 'local');
    await db.tagDao.assignTag('o2', 'alice', 'local');
    // A Label, so the drawer's label cloud has something to show: the drawer
    // lists Labels, never People.
    await db.tagDao.upsertTag(TagsCompanion(
      id: const Value('home'),
      name: const Value('Home'),
      type: const Value('context'),
      userId: const Value('local'),
    ));
    await db.tagDao.assignTag('o1', 'home', 'local');
  });
  tearDown(() => db.close());

  testWidgets(
      'Settings → People: removing Alice ends the open wait and keeps her '
      'record', (tester) async {
    final drawerKey = GlobalKey<ScaffoldState>();
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
        GoRoute(
            path: '/waiting-for',
            builder: (_, _) => const WaitingForScreen()),
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: '/drawer',
          builder: (_, _) => Scaffold(
            key: drawerKey,
            drawer: const Drawer(child: TagCloud()),
            body: const SizedBox.shrink(),
          ),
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
      await tester.scrollUntilVisible(
          find.byKey(const Key('manage_people_tile')), 200);
      await tester.ensureVisible(find.byKey(const Key('manage_people_tile')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('manage_people_tile')));
      await _settle(tester);
      expect(find.byType(TagManagementScreen), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);

      // Remove her.
      await tester.tap(find.byKey(const Key('tag_management_row_alice')));
      await _settle(tester);
      await tester.tap(find.widgetWithText(ListTile, 'Remove'));
      await _settle(tester);
      expect(find.text('Remove person'), findsOneWidget);
      expect(
        find.textContaining('Done and trashed outcomes keep their name'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await _settle(tester);

      // She is no longer offered.
      expect(find.text('Alice'), findsNothing);
      expect(find.byKey(const Key('tag_management_empty')), findsOneWidget);

      // The open wait ended; the done Outcome still names her.
      final links = await _real(tester, () => db.select(db.todoTags).get());
      expect(
        links.where((row) => row.tagId == 'alice').map((row) => row.todoId),
        {'o2'},
      );
      final row = await _real(
          tester,
          () => (db.select(db.tags)..where((t) => t.id.equals('alice')))
              .getSingle());
      expect(row.name, 'Alice');
      expect(row.removedAt, isNotNull);

      // The done Outcome still names her on its own screen.
      router.go('/task/o2');
      await _settle(tester);
      expect(find.text('Alice'), findsWidgets,
          reason: 'the done Outcome still names her');

      // The drawer lists Labels, never People.
      router.go('/drawer');
      await _settle(tester);
      drawerKey.currentState!.openDrawer();
      await _settle(tester);
      expect(find.textContaining('Home'), findsOneWidget,
          reason: 'the drawer shows the Labels');
      expect(find.textContaining('Alice'), findsNothing,
          reason: 'the drawer shows no People');

      // Waiting For has no Alice group and no Outcome waiting on her.
      router.go('/waiting-for');
      await _settle(tester);
      expect(find.text('Alice'), findsNothing);
      expect(find.text('Outcome o1'), findsNothing);
      expect(find.text('Nothing waiting on anyone'), findsOneWidget);

      // The picker does not offer her — and typing her name brings the same
      // Person back, with her record.
      router.go('/task/o1');
      await _settle(tester);
      await tester.tap(find.byKey(const Key('status_pill')));
      await _settle(tester);
      await tester.tap(find.text('Waiting For ›'));
      await _settle(tester);
      expect(find.text('Alice'), findsNothing);

      final searchField = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.hintText == 'Search people…');
      await tester.enterText(searchField, 'Alice');
      await _settle(tester);
      await tester.tap(find.text('Add "Alice"'));
      await _settle(tester);

      final restored = await _real(
          tester,
          () => (db.select(db.tags)..where((t) => t.id.equals('alice')))
              .getSingle());
      expect(restored.removedAt, isNull,
          reason: 'the same Person comes back, with her record');
      final linksAfter = await _real(tester, () => db.select(db.todoTags).get());
      expect(
        linksAfter.where((l) => l.tagId == 'alice').map((l) => l.todoId),
        {'o2'},
        reason: 'the done Outcome still names her',
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });
}
