import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_session_planning_settings.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/sync_health_detail_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/next/next_screen.dart';
import 'package:jeeves/screens/project/add_outcomes_screen.dart';
import 'package:jeeves/screens/project/project_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// Several Outcomes into a Project (issue #1775): select two on Next, name a
// Project for them, open it, bring in two more from its page, and undo.
// ---------------------------------------------------------------------------

class _StubNotificationService extends NotificationService {
  _StubNotificationService() : super.forTesting();

  @override
  Future<bool> areNotificationsAllowed() async => true;

  @override
  Future<void> cancelReminder(int id) async {}
  @override
  Future<void> cancelAll() async {}
}

class _MockAuthNotifier extends AuthNotifier {
  @override
  Future<String?> build() async => null; // no FlutterSecureStorage call
}

class _MockFocusSessionPlanningNotifier
    extends FocusSessionPlanningNotifier {
  @override
  Future<void> reEnterPlanning() async {}
}

class _MockFocusSessionPlanningSettingsNotifier
    extends FocusSessionPlanningSettingsNotifier {
  @override
  FocusSessionPlanningSettings build() =>
      const FocusSessionPlanningSettings(bannerEnabled: false);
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

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late GoRouter router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    await db.into(db.projects).insert(ProjectsCompanion(
          id: const Value('concert'),
          userId: const Value('local'),
          name: const Value('Village concert'),
          createdAt: Value(now),
        ));
    var made = 0;
    for (final (id, title, projectId) in [
      ('o1', 'Get quotes', null),
      ('o2', 'Pack', null),
      ('o3', 'Hire a piano', 'concert'),
      ('o4', 'Dig the garden', null),
    ]) {
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value(title),
            userId: const Value('local'),
            intent: const Value('next'),
            projectId: Value(projectId),
            lastClarifiedAt: Value(now),
            createdAt: Value(now.add(Duration(seconds: made++))),
            updatedAt: Value(now),
          ));
    }
    router = GoRouter(
      initialLocation: '/next',
      routes: [
        GoRoute(
          path: '/projects/:id',
          builder: (_, state) =>
              ProjectScreen(projectId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: '/projects/:id/add',
          builder: (_, state) =>
              AddOutcomesScreen(projectId: state.pathParameters['id']!),
        ),
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(path: '/next', builder: (_, _) => const NextScreen()),
          ],
        ),
      ],
    );
  });
  tearDown(() async {
    router.dispose();
    await db.close();
  });

  testWidgets('several Outcomes go into a Project, and one Undo takes them out',
      (tester) async {
    final container = ProviderContainer(overrides: [
      outboxRefusalsProvider.overrideWith((_) => Stream.value(const [])),
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider
          .overrideWithValue(_StubNotificationService()),
      authTokenProvider.overrideWith(() => _MockAuthNotifier()),
      focusSessionPlanningSelectedTasksProvider
          .overrideWith((_) => Stream.value([])),
      focusSessionPlanningProvider
          .overrideWith(() => _MockFocusSessionPlanningNotifier()),
      focusSessionPlanningSettingsProvider.overrideWith(
          () => _MockFocusSessionPlanningSettingsNotifier()),
      activeSessionProvider.overrideWith((_) => Stream.value(null)),
      activeSessionTasksProvider.overrideWith((_) => Stream.value([])),
      nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
      nudgeSurfaceHeadProvider.overrideWith((ref) => null),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    Future<Map<String, String?>> projectOfEach() async => {
          for (final row
              in await _real(tester, () => db.select(db.todos).get()))
            row.id: row.projectId,
        };

    try {
      await _settle(tester);

      // Two on Next, into a Project named on the spot.
      await tester.longPress(find.text('Get quotes'));
      await _settle(tester);
      await _tap(tester, find.text('Pack'));
      await _tap(tester, find.text('Project'));
      await tester.enterText(
          find.byKey(const Key('project_picker_field')), 'Move house');
      await _settle(tester);
      await _tap(tester, find.text('New Project “Move house”'));
      expect(find.text('2 Outcomes in Move house'), findsOneWidget);

      await _tap(tester, find.text('Open'));
      expect(find.text('2 open'), findsOneWidget);
      expect(find.text('Get quotes'), findsOneWidget);
      expect(find.text('Pack'), findsOneWidget);

      // Two more from its page, one of them from another Project.
      await _tap(tester, find.byKey(const Key('project_add_outcomes')));
      final piano = find.byKey(const Key('add_outcomes_row_o3'));
      expect(
          tester.getTopLeft(find.text('In another Project')).dy,
          lessThan(tester.getTopLeft(piano).dy));
      expect(find.descendant(of: piano, matching: find.text('Village concert')),
          findsOneWidget);
      await _tap(tester, piano);
      await _tap(tester, find.text('Dig the garden'));
      await _tap(tester, find.text('Add 2'));
      expect(find.text('4 open'), findsOneWidget);
      expect(find.text('2 Outcomes in Move house'), findsOneWidget);

      await _tap(tester, find.text('Undo'));
      expect(find.text('2 open'), findsOneWidget);
      final after = await projectOfEach();
      expect(after['o3'], 'concert');
      expect(after['o4'], isNull);
      expect(after['o1'], allOf(isNotNull, after['o2']));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }
  });
}
