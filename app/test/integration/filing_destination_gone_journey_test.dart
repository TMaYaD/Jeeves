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
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/filing_report.dart';
import 'package:jeeves/widgets/project_picker.dart';
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// Filing from Outcome detail says when the filing did not happen (issue #1404).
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

Future<void> _insertTag(
    GtdDatabase db, String id, String type) =>
    db.tagDao.upsertTag(TagsCompanion(
      id: Value(id),
      name: Value(id),
      type: Value(type),
      userId: const Value('local'),
    ));

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  Future<void> insertOutcome(String intent) async {
    final now = DateTime.now();
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('o1'),
          title: const Value('Read a book'),
          userId: const Value('local'),
          intent: Value(intent),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
  }

  Future<Set<String>> linksOfOutcome() async {
    final rows = await db.select(db.todoTags).get();
    return {for (final r in rows.where((r) => r.todoId == 'o1')) r.tagId};
  }

  Future<void> pumpDetail(WidgetTester tester) async {
    final router = GoRouter(
      initialLocation: '/task/o1',
      routes: [
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
        ),
      ],
    );
    addTearDown(router.dispose);
    final container = ProviderContainer(overrides: [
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
    await _settle(tester);
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  Finder rowIn(String name) => find.descendant(
      of: find.byType(AlertDialog), matching: find.text(name));

  /// Opens the picker at [pickerFinder], deletes [goneId] as a sync landing
  /// would, then taps that row in the list the dialog captured on opening.
  Future<void> pickAfterDeleting(
    WidgetTester tester,
    Finder pickerFinder,
    String goneId,
  ) async {
    await tester.tap(pickerFinder);
    await tester.pumpAndSettle();
    await _real(tester, () => db.tagDao.deleteTag(goneId));
    await tester.tap(rowIn(goneId));
    await _settle(tester);
  }

  void expectNoFilingReport() {
    expect(find.byKey(filingDestinationGoneSnackBarKey), findsNothing);
    expect(find.byKey(filingFailedSnackBarKey), findsNothing);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  testWidgets('a Folder that has gone is reported and the Outcome stays put',
      (tester) async {
    await insertOutcome('next');
    await _insertTag(db, 'folder-a', 'project');
    await _insertTag(db, 'folder-b', 'project');
    await db.tagDao.enforceSingleProject('o1', 'local', 'folder-a');
    await pumpDetail(tester);
    try {
      await pickAfterDeleting(
          tester, find.byType(ProjectPickerWidget).first, 'folder-b');

      expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
      expect(find.byKey(filingFailedSnackBarKey), findsNothing);
      expect(await _real(tester, linksOfOutcome), {'folder-a'});
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a Sublist that has gone is reported and the Outcome stays put',
      (tester) async {
    await insertOutcome('maybe');
    await _insertTag(db, 's1', 'sublist');
    await _insertTag(db, 's2', 'sublist');
    await db.tagDao.setSublistOfOutcome('o1', 'local', 's1');
    await pumpDetail(tester);
    try {
      await pickAfterDeleting(
          tester, find.byKey(const Key('task_detail_sublist_picker')), 's2');

      expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
      expect(find.byKey(filingFailedSnackBarKey), findsNothing);
      expect(await _real(tester, linksOfOutcome), {'s1'});
    } finally {
      await finish(tester);
    }
  });

  testWidgets('choosing the Folder the Outcome is already in says nothing',
      (tester) async {
    await insertOutcome('next');
    await _insertTag(db, 'folder-a', 'project');
    await db.tagDao.enforceSingleProject('o1', 'local', 'folder-a');
    await pumpDetail(tester);
    try {
      await tester.tap(find.byType(ProjectPickerWidget).first);
      await tester.pumpAndSettle();
      await tester.tap(rowIn('folder-a'));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, linksOfOutcome), {'folder-a'});
    } finally {
      await finish(tester);
    }
  });

  testWidgets('choosing the Sublist the Outcome is already in says nothing',
      (tester) async {
    await insertOutcome('maybe');
    await _insertTag(db, 's1', 'sublist');
    await db.tagDao.setSublistOfOutcome('o1', 'local', 's1');
    await pumpDetail(tester);
    try {
      await tester.tap(find.byKey(const Key('task_detail_sublist_picker')));
      await tester.pumpAndSettle();
      await tester.tap(rowIn('s1'));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, linksOfOutcome), {'s1'});
    } finally {
      await finish(tester);
    }
  });

  testWidgets('filing into a live Folder moves the Outcome and says nothing',
      (tester) async {
    await insertOutcome('next');
    await _insertTag(db, 'folder-a', 'project');
    await _insertTag(db, 'folder-b', 'project');
    await db.tagDao.enforceSingleProject('o1', 'local', 'folder-a');
    await pumpDetail(tester);
    try {
      await tester.tap(find.byType(ProjectPickerWidget).first);
      await tester.pumpAndSettle();
      await tester.tap(rowIn('folder-b'));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, linksOfOutcome), {'folder-b'});
    } finally {
      await finish(tester);
    }
  });
}
