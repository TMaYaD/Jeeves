/// Saying what starts after what (issue #1334), on the real routes and store.
library;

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
import 'package:jeeves/screens/project/project_order_screen.dart';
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
// Two Outcomes go into a Project, one is said to start after the other, the
// earlier one is finished and reopened, and the later one is taken out and put
// back.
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

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late GoRouter router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    for (final (id, title, intent) in [
      ('quotes', 'Get quotes', 'next'),
      ('van', 'Book the van', 'next'),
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
        GoRoute(
          path: '/projects/:id/order',
          builder: (_, state) =>
              ProjectOrderScreen(projectId: state.pathParameters['id']!),
        ),
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
                path: '/next', builder: (_, _) => const NextScreen()),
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

  testWidgets('what starts after what is said, shown, released and cut',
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

      Future<String> links() async => (await _real(
              tester, () => db.select(db.outcomeStartsAfter).get()))
          .map((l) => '${l.outcomeId}>${l.startsAfterOutcomeId}')
          .join(',');

      // Move house, with both.
      await _tap(tester, find.text('Get quotes'));
      await _tap(tester, find.byKey(const Key('project_line')));
      await tester.enterText(
          find.byKey(const Key('project_picker_field')), 'Move house');
      await _settle(tester);
      await _tap(tester, find.text('New Project “Move house”'));
      await _back(tester);
      await _tap(tester, find.text('Book the van'));
      await _tap(tester, find.byKey(const Key('project_line')));
      await _tap(tester, find.text('Move house'));

      // Say it on "What needs what".
      await _tap(tester, find.byKey(const Key('project_line_open')));
      await _tap(tester, find.byKey(const Key('project_order_link')));
      await _tap(tester, find.byKey(const Key('order_add_van')));
      await _tap(
          tester, find.byKey(const Key('starts_after_option_quotes')));
      await _tap(tester, find.byKey(const Key('starts_after_save')));
      expect(find.text('Book the van starts after Get quotes'),
          findsOneWidget);
      expect(find.text('Starts after Get quotes'), findsOneWidget);
      expect(await links(), 'van>quotes');
      await _back(tester);

      // Under Later on the Project's page, and said on its own screen.
      expect(find.text('Later'), findsOneWidget);
      await _tap(tester, find.text('Book the van'));
      expect(find.text('Starts after Get quotes'), findsOneWidget);
      await _back(tester);

      // Finishing the earlier one releases it.
      await _real(tester, () => db.todoDao.markDone('quotes'));
      await _settle(tester);
      expect(find.text('Later'), findsNothing);
      expect(find.text('Can start now'), findsOneWidget);
      await _real(
          tester,
          () => (db.update(db.todos)..where((t) => t.id.equals('quotes')))
              .write(const TodosCompanion(doneAt: Value(null))));
      await _real(tester, () async => db.notifyTodosViewWrite());
      await _settle(tester);
      expect(find.text('Later'), findsOneWidget);

      // Taking it out cuts the link; Undo puts both back.
      await _tap(tester, find.text('Book the van'));
      await _tap(tester, find.byKey(const Key('project_line')));
      await _tap(tester, find.byKey(const Key('project_picker_take_out')));
      expect(await links(), isEmpty);
      expect(find.byKey(const Key('starts_after_line')), findsNothing);
      await _tap(
          tester,
          find.descendant(
              of: find.byKey(projectChangedSnackBarKey),
              matching: find.text('Undo')));
      expect(await links(), 'van>quotes');
      expect(find.text('Starts after Get quotes'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }
  });
}
