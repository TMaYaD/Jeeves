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
import 'package:jeeves/screens/project/project_screen.dart';
import 'package:jeeves/screens/projects/projects_screen.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_title_bar_test_helpers.dart';
import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// The Projects tab journey: no Project at all, so the tab says how one begins
// and goes to Next; two Outcomes are each put in a Project of their own; the
// tab then lists both, and each opens and comes back (issue #1333).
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

Future<void> _back(WidgetTester tester) =>
    _tap(tester, find.byKey(appTitleBarLeadingKey));

/// The Project line's own words.
Finder _onLine(String text) => find.descendant(
    of: find.byKey(const Key('project_line')), matching: find.text(text));

/// The drawer's own entry, not the word wherever else it may stand.
Finder _menuEntry(String text) => find.descendant(
    of: find.byType(Drawer), matching: find.text(text));

Future<void> _openMenu(WidgetTester tester) async {
  await _tap(tester, find.byKey(appTitleBarLeadingKey));
  expect(find.byType(Drawer), findsOneWidget);
}

/// Opens the menu and taps one of its entries. The nav column is taller than
/// a short screen, so an entry below the fold is scrolled to first: a tile
/// that is not on screen cannot be tapped.
Future<void> _openMenuAt(WidgetTester tester, String entry) async {
  await _openMenu(tester);
  await tester.ensureVisible(_menuEntry(entry));
  await _settle(tester);
  await _tap(tester, _menuEntry(entry));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late GoRouter router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    for (final (id, title) in [
      ('o1', 'Pack the books'),
      ('o2', 'Book the removal men'),
    ]) {
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value(title),
            userId: const Value('local'),
            intent: const Value('next'),
            lastClarifiedAt: Value(now),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
    }
    router = GoRouter(
      initialLocation: '/next',
      routes: [
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: '/projects/:id',
          builder: (_, state) =>
              ProjectScreen(projectId: state.pathParameters['id']!),
        ),
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(path: '/next', builder: (_, _) => const NextScreen()),
            GoRoute(
                path: '/projects', builder: (_, _) => const ProjectsScreen()),
          ],
        ),
      ],
    );
  });
  tearDown(() async {
    router.dispose();
    await db.close();
  });

  testWidgets('the Projects tab lists two Projects, and each opens and '
      'returns', (tester) async {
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
    try {
      await _settle(tester);

      // With no Project at all the tab says how one begins, and goes to Next.
      await _openMenuAt(tester, 'Projects');
      expect(find.text('One begins when an Outcome needs a next step.'),
          findsOneWidget);
      expect(find.text('Go to Next'), findsOneWidget);
      await _tap(tester, find.text('Go to Next'));
      expect(find.text('Pack the books'), findsOneWidget);
      expect(find.text('Book the removal men'), findsOneWidget);

      // Each Outcome names a Project of its own.
      await _tap(tester, find.text('Pack the books'));
      expect(_onLine('No Project'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('project_line')));
      await tester.enterText(
          find.byKey(const Key('project_picker_field')), 'Move house');
      await _settle(tester);
      await _tap(tester, find.text('New Project “Move house”'));
      expect(_onLine('Move house'), findsOneWidget);
      await _back(tester);

      await _tap(tester, find.text('Book the removal men'));
      expect(_onLine('No Project'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('project_line')));
      await tester.enterText(
          find.byKey(const Key('project_picker_field')), 'Village concert');
      await _settle(tester);
      await _tap(tester, find.text('New Project “Village concert”'));
      expect(_onLine('Village concert'), findsOneWidget);
      await _back(tester);

      // The tab lists both, by name, each with its one open Outcome.
      await _openMenuAt(tester, 'Projects');
      expect(find.text('Move house'), findsOneWidget);
      expect(find.text('Village concert'), findsOneWidget);
      expect(find.text('1 open'), findsNWidgets(2));

      // Each opens, and Back returns to the tab.
      await _tap(tester, find.text('Move house'));
      expect(find.text('Pack the books'), findsOneWidget);
      expect(find.text('Book the removal men'), findsNothing);
      await _back(tester);
      expect(find.text('Move house'), findsOneWidget);
      expect(find.text('Village concert'), findsOneWidget);

      await _tap(tester, find.text('Village concert'));
      expect(find.text('Book the removal men'), findsOneWidget);
      expect(find.text('Pack the books'), findsNothing);
      await _back(tester);
      expect(find.text('Move house'), findsOneWidget);
      expect(find.text('Village concert'), findsOneWidget);

      final projects =
          await _real(tester, () => db.select(db.projects).get());
      expect(projects.map((p) => p.name).toSet(),
          {'Move house', 'Village concert'});
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }
  });
}
