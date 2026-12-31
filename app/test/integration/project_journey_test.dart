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
import 'package:jeeves/screens/someday_maybe/someday_maybe_screen.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:jeeves/widgets/project_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_title_bar_test_helpers.dart';
import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// The Project journey: name a Project from one Outcome, put a second one from
// Someday/Maybe in it, look at its page, rename it, and take one out and undo
// (issue #1761).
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

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late GoRouter router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    for (final (id, title, intent) in [
      ('o1', 'Pack the books', 'next'),
      ('o2', 'Book the removal men', 'maybe'),
    ]) {
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value(title),
            userId: const Value('local'),
            intent: Value(intent),
            lastClarifiedAt: Value(now),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
    }
    router = GoRouter(
      initialLocation: '/next-actions',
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
            GoRoute(
                path: '/next-actions', builder: (_, _) => const NextScreen()),
            GoRoute(
                path: '/someday-maybe',
                builder: (_, _) => const SomedayMaybeScreen()),
          ],
        ),
      ],
    );
  });
  tearDown(() async {
    router.dispose();
    await db.close();
  });

  testWidgets('two Outcomes go into a new Project and show on its page',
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
    try {
      await _settle(tester);

      // An Outcome with no Project names one.
      await _tap(tester, find.text('Pack the books'));
      expect(_onLine('No Project'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('project_line')));
      await tester.enterText(
          find.byKey(const Key('project_picker_field')), 'Move house');
      await _settle(tester);
      await _tap(tester, find.text('New Project “Move house”'));
      expect(_onLine('Move house'), findsOneWidget);
      await _back(tester);

      // A second one, from Someday/Maybe, finds it in the picker.
      router.go('/someday-maybe');
      await _settle(tester);
      await _tap(tester, find.text('Book the removal men'));
      await _tap(tester, find.byKey(const Key('project_line')));
      await _tap(tester, find.text('Move house'));
      expect(
          find.text(
              'Put in Move house. It has left Someday/Maybe for Next.'),
          findsOneWidget);

      // The arrow opens the page, with both.
      await _tap(tester, find.byKey(const Key('project_line_open')));
      expect(find.text('2 open'), findsOneWidget);
      expect(find.text('Pack the books'), findsOneWidget);
      expect(find.text('Book the removal men'), findsOneWidget);
      await _back(tester);
      await _back(tester);

      // The second is on Next now.
      router.go('/next-actions');
      await _settle(tester);
      expect(find.text('Book the removal men'), findsOneWidget);

      // Rename the Project from its page, and go back to the new name.
      await _tap(tester, find.text('Book the removal men'));
      await _tap(tester, find.byKey(const Key('project_line_open')));
      await tapBarAction(tester, const Key('project_rename'));
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'Move to the country');
      await _settle(tester);
      await _tap(tester, find.byKey(const Key('rename_project_save')));
      expect(find.text('Move to the country'), findsOneWidget);
      await _back(tester);
      expect(_onLine('Move to the country'), findsOneWidget);

      // Take it out, and undo.
      await _tap(tester, find.byKey(const Key('project_line')));
      await _tap(tester, find.byKey(const Key('project_picker_take_out')));
      expect(_onLine('No Project'), findsOneWidget);
      await _tap(
          tester,
          find.descendant(
              of: find.byKey(projectChangedSnackBarKey),
              matching: find.text('Undo')));
      expect(_onLine('Move to the country'), findsOneWidget);

      final project =
          await _real(tester, () => db.select(db.projects).getSingle());
      final outcomes =
          await _real(tester, () => db.select(db.todos).get());
      expect(outcomes.map((t) => t.projectId), everyElement(project.id));
      expect(outcomes.map((t) => t.intent), everyElement('next'));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }
  });
}
