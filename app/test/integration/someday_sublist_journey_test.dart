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
import 'package:jeeves/screens/someday_maybe/someday_maybe_screen.dart';
import 'package:jeeves/screens/someday_maybe/sublist_screen.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_title_bar_test_helpers.dart';
import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// The Sublist journey: file an Outcome under a Sublist from its own detail,
// find it in the nav, and move it back (issue #1305).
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

/// Opens the drawer and scrolls it far enough to show the Sublist rows,
/// which sit below Someday/Maybe.
Future<void> _openDrawerOnSublists(WidgetTester tester) async {
  await tester.tap(find.byKey(appTitleBarLeadingKey));
  await tester.pumpAndSettle();
  await tester.drag(find.byType(Drawer), const Offset(0, -300));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late GoRouter router;

  /// The Outcome's clarification moment before the journey starts.
  final clarifiedAt = DateTime.utc(2026, 1, 2, 3, 4, 5);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('o1'),
          title: const Value('Read a book'),
          userId: const Value('local'),
          intent: const Value('maybe'),
          lastClarifiedAt: Value(clarifiedAt),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
    router = GoRouter(
      initialLocation: '/task/o1',
      routes: [
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
        ),
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(path: '/next', builder: (_, _) => const NextScreen()),
            GoRoute(
                path: '/someday-maybe', builder: (_, _) => const SomedayMaybeScreen()),
            GoRoute(
              path: '/sublists/:id',
              builder: (_, state) =>
                  SublistScreen(sublistTagId: state.pathParameters['id']!),
            ),
          ],
        ),
      ],
    );
  });
  tearDown(() async {
    router.dispose();
    await db.close();
  });

  testWidgets(
      'file an Outcome under a Sublist from its detail, and move it back',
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

      // The Sublist row sits under the Folder row and reads where the
      // Outcome is: the default Someday/Maybe list.
      expect(find.byKey(const Key('task_detail_sublist_picker')),
          findsOneWidget);
      expect(find.text('Someday/Maybe'), findsOneWidget);

      // Open the chooser and make a Sublist from it.
      await tester.tap(find.byKey(const Key('task_detail_sublist_picker')));
      await tester.pumpAndSettle();
      expect(find.text('Move to Sublist'), findsOneWidget);

      await tester.tap(find.text('New Sublist'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)),
        'Books to read',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await _settle(tester);

      // The Outcome is filed under the new Sublist.
      expect(find.text('Books to read'), findsOneWidget);
      final links =
          await _real(tester, () => db.tagDao.sublistOfOutcomes({'o1'}));
      expect(links, hasLength(1));
      final sublistId = links['o1']!;
      final sublist = await _real(
          tester, () => db.select(db.tags).getSingle());
      expect(sublist.name, 'Books to read');
      expect(sublist.type, 'sublist');

      // Filing an Outcome under a Sublist is not a clarification.
      final after = await _real(tester, () => db.select(db.todos).getSingle());
      expect(after.lastClarifiedAt, clarifiedAt);

      // The nav lists the Sublist under Someday/Maybe, and the Outcome is
      // gone from the default list.
      router.go('/someday-maybe');
      await _settle(tester);
      expect(find.text('Read a book'), findsNothing);

      await _openDrawerOnSublists(tester);
      expect(find.text('Books to read'), findsOneWidget);
      await tester.tap(find.text('Books to read'));
      await _settle(tester);
      expect(find.text('Read a book'), findsOneWidget);

      // Promoting it to Next takes it off both lists, and its Sublist keeps
      // it: it comes back when the Outcome returns to Someday/Maybe.
      router.go('/task/o1');
      await _settle(tester);
      await tester.tap(find.byKey(const Key('status_pill')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Next Action'));
      await _settle(tester);

      router.go('/next');
      await _settle(tester);
      expect(find.text('Read a book'), findsOneWidget);
      router.go('/someday-maybe');
      await _settle(tester);
      expect(find.text('Read a book'), findsNothing);
      router.go('/sublists/$sublistId');
      await _settle(tester);
      expect(find.text('Read a book'), findsNothing);

      // Back to Someday/Maybe: the status menu asks which Sublist, with the
      // one it was in preselected (issue #1521).
      router.go('/task/o1');
      await _settle(tester);
      await tester.tap(find.byKey(const Key('status_pill')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Someday'));
      await _settle(tester);
      final heldSublist = find.byKey(Key('sublist_chooser_$sublistId'));
      expect(
        find.descendant(of: heldSublist, matching: find.byIcon(Icons.check)),
        findsOneWidget,
      );
      await tester.tap(heldSublist);
      await _settle(tester);

      router.go('/sublists/$sublistId');
      await _settle(tester);
      expect(find.text('Read a book'), findsOneWidget);

      // And "Back to Someday/Maybe" puts it in the default list.
      router.go('/task/o1');
      await _settle(tester);
      await tester.tap(find.byKey(const Key('task_detail_sublist_picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Back to Someday/Maybe'));
      await _settle(tester);

      router.go('/someday-maybe');
      await _settle(tester);
      expect(find.text('Read a book'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });
}
