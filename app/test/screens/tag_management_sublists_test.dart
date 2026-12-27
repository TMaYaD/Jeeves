/// Managing the Sublists: rename, reorder, merge and delete (issue #1305).
///
/// The Sublists the user made are theirs to name and to order: the nav draws
/// them in the order they were put in, and deleting one leaves its Outcomes in
/// Someday/Maybe rather than losing them.
@TestOn('!browser')
library;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Intent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_session_planning_settings.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/inbox_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/sync_health_detail_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/tag_management/tag_management_screen.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart'
    show appTitleBarLeadingKey;
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

class _MockAuthNotifier extends AuthNotifier {
  @override
  Future<String?> build() async => null; // no FlutterSecureStorage call
}

class _MockFocusSessionPlanningNotifier extends FocusSessionPlanningNotifier {
  @override
  Future<void> reEnterPlanning() async {}
}

class _MockFocusSessionPlanningSettingsNotifier
    extends FocusSessionPlanningSettingsNotifier {
  _MockFocusSessionPlanningSettingsNotifier(this._settings);
  final FocusSessionPlanningSettings _settings;

  @override
  FocusSessionPlanningSettings build() => _settings;
}

/// A stand-in for the synced preferences that keeps the values in memory, so
/// the test can read back what the Sublist order was written as.
class _FakeSyncedPreferences extends SyncedPreferencesNotifier {
  final Map<String, dynamic> values = <String, dynamic>{};

  @override
  Future<SyncedPreferences> build() async => SyncedPreferences(Map.of(values));

  @override
  Future<void> set(String key, dynamic value) async {
    values[key] = value;
    state = AsyncData(SyncedPreferences(Map.of(values)));
  }
}

/// The sidebar's Label filter, held at a value the test chooses.
class _MockTagFilterNotifier extends TagFilterNotifier {
  _MockTagFilterNotifier(this.tagIds);

  final Set<String> tagIds;

  @override
  Set<String> build() => tagIds;
}

/// A Tag writer whose order write fails, so the screen has to say so.
class _FailingOrderNotifier extends TagNotifier {
  _FailingOrderNotifier(super.ref);

  @override
  Future<void> setSublistOrder(List<String> sublistIds) async {
    throw StateError('the preference store is not reachable');
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  late GtdDatabase db;
  late _FakeSyncedPreferences preferences;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = GtdDatabase(NativeDatabase.memory());
    preferences = _FakeSyncedPreferences();
  });
  tearDown(() => db.close());

  Future<void> sublist(String id, String name) => db.tagDao.upsertTag(
        TagsCompanion(
          id: Value(id),
          name: Value(name),
          type: const Value('sublist'),
          userId: const Value('test-user'),
        ),
      );

  Future<void> outcome(String id, {String intent = 'maybe'}) =>
      db.into(db.todos).insert(
            TodosCompanion(
              id: Value(id),
              title: Value(id),
              intent: Value(intent),
              userId: const Value('test-user'),
              createdAt: Value(DateTime.utc(2026, 12, 14, 9)),
              updatedAt: Value(DateTime.utc(2026, 12, 14, 9)),
            ),
          );

  /// The app with the management list and the shell that draws the nav.
  Widget buildApp({
    String initialLocation = '/manage/sublists',
    Set<String> tagIds = const {},
    bool failOrderSave = false,
  }) {
    final router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/someday-maybe',
              builder: (_, _) => const Scaffold(body: Text('Someday body')),
            ),
          ],
        ),
        GoRoute(
          path: '/manage/sublists',
          builder: (_, _) =>
              const TagManagementScreen(kind: TagManagementKind.sublists),
        ),
      ],
    );
    return ProviderScope(
      overrides: [
        outboxRefusalsProvider.overrideWith((_) => Stream.value(const [])),
        databaseProvider.overrideWithValue(db),
        syncedPreferencesProvider.overrideWith(() => preferences),
        authTokenProvider.overrideWith(() => _MockAuthNotifier()),
        inboxItemsProvider.overrideWith((_) => Stream.value([])),
        nextProvider.overrideWith((_) => Stream.value([])),
        waitingForProvider.overrideWith((_) => Stream.value([])),
        somedayMaybeProvider.overrideWith((_) => Stream.value([])),
        projectTagsProvider.overrideWith((_) => Stream.value([])),
        contextTagsProvider.overrideWith((_) => Stream.value([])),
        contextTagsWithCountProvider.overrideWith((_) => Stream.value([])),
        focusSessionPlanningSelectedTasksProvider.overrideWith(
          (_) => Stream.value([]),
        ),
        focusSessionPlanningProvider.overrideWith(
          () => _MockFocusSessionPlanningNotifier(),
        ),
        focusSessionPlanningSettingsProvider.overrideWith(
          () => _MockFocusSessionPlanningSettingsNotifier(
            const FocusSessionPlanningSettings(bannerEnabled: false),
          ),
        ),
        activeSessionProvider.overrideWith((_) => Stream.value(null)),
        activeSessionTasksProvider.overrideWith((_) => Stream.value([])),
        nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
        // The Nudge head would otherwise reach for a real store.
        nudgeSurfaceHeadProvider.overrideWith((ref) => null),
        tagFilterProvider.overrideWith(() => _MockTagFilterNotifier(tagIds)),
        if (failOrderSave)
          tagNotifierProvider.overrideWith((ref) => _FailingOrderNotifier(ref)),
      ],
      child: MaterialApp.router(routerConfig: router),
    );
  }

  /// Opens the drawer, where the nav lists the Sublists.
  Future<void> openDrawer(WidgetTester tester) async {
    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Drawer), const Offset(0, -300));
    await tester.pumpAndSettle();
  }

  /// Takes the widget tree down, so the database streams it holds are
  /// cancelled and settled before the test ends.
  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  group('managing the Sublists', () {
    testWidgets('the list holds the Sublists the user made', (tester) async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      expect(find.text('Books'), findsOneWidget);
      expect(find.text('Trips'), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('renaming a Sublist shows in the nav', (tester) async {
      await sublist('s1', 'Books');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('tag_management_row_s1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Reading');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Reading'), findsOneWidget);

      // The nav draws the same name.
      await tester.pumpWidget(buildApp(initialLocation: '/someday-maybe'));
      await tester.pumpAndSettle();
      await openDrawer(tester);

      expect(find.text('Reading'), findsOneWidget);
      expect(find.text('Books'), findsNothing);
      await dispose(tester);
    });

    testWidgets('dragging a Sublist puts it in a new order, in the nav too', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      final handle = find.byKey(const Key('sublist_drag_s1'));
      expect(handle, findsOneWidget);
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(0, 24));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await gesture.up();
      await tester.pumpAndSettle();

      // The order is written down, so it survives a restart and syncs.
      expect(preferences.values[kSublistOrderPrefKey], ['s2', 's1']);

      await tester.pumpWidget(buildApp(initialLocation: '/someday-maybe'));
      await tester.pumpAndSettle();
      await openDrawer(tester);

      final drawer = find.byType(Drawer);
      expect(
        tester
            .getTopLeft(
              find.descendant(of: drawer, matching: find.text('Trips')),
            )
            .dy,
        lessThan(
          tester
              .getTopLeft(
                find.descendant(of: drawer, matching: find.text('Books')),
              )
              .dy,
        ),
      );
      await dispose(tester);
    });

    testWidgets('a save that fails says the order was not saved', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');

      await tester.pumpWidget(buildApp(failOrderSave: true));
      await tester.pumpAndSettle();

      final handle = find.byKey(const Key('sublist_drag_s1'));
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(0, 24));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await gesture.up();
      await tester.pumpAndSettle();

      expect(find.text('The Sublist order was not saved.'), findsOneWidget,
          reason: 'the drag is not lost without a word');
      await dispose(tester);
    });

    testWidgets('the count is not narrowed by the sidebar filters', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      await outcome('o1');
      await outcome('o2');
      await db.tagDao.setSublistOfOutcome('o1', 'test-user', 's1');
      await db.tagDao.setSublistOfOutcome('o2', 'test-user', 's1');
      // A Label the sidebar filters on: it narrows the lists, not the number
      // of Outcomes a Sublist holds.
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('home'),
        name: const Value('Home'),
        type: const Value('context'),
        userId: const Value('test-user'),
      ));
      await db.tagDao.assignTag('o1', 'home', 'test-user');

      await tester.pumpWidget(buildApp(tagIds: {'home'}));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const Key('tag_management_row_s1')),
          matching: find.text('2'),
        ),
        findsOneWidget,
        reason: 'the Sublist holds two Outcomes, filter or no filter',
      );
      await dispose(tester);
    });

    testWidgets('merging one Sublist into another moves its Outcomes', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Reading');
      await outcome('o1');
      await db.tagDao.setSublistOfOutcome('o1', 'test-user', 's1');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('tag_management_row_s1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();

      // Renaming onto an existing Sublist asks whether to merge them.
      await tester.enterText(find.byType(TextField), 'Reading');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // The namesake is a question, not a silent rename: the user is asked
      // whether the two Sublists should become one.
      expect(find.text('Name already in use'), findsOneWidget);
      await tester.tap(find.text('Merge'));
      await tester.pumpAndSettle();

      // The Outcome now waits in the Sublist it was merged into.
      await drainRealAsync(tester);
      final links = await db.tagDao.sublistOfOutcomes({'o1'});
      expect(links['o1'], 's2');
      final inMerged = await db.todoDao.watchSublistOutcomes('s2').first;
      expect(inMerged.map((todo) => todo.id), contains('o1'));
      await dispose(tester);
    });

    testWidgets('deleting a Sublist leaves its Outcomes in the default list', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      await outcome('o1');
      await db.tagDao.setSublistOfOutcome('o1', 'test-user', 's1');
      // An Outcome that left for Next keeps the link dormant.
      await outcome('o2', intent: 'next');
      await db.tagDao.setSublistOfOutcome('o2', 'test-user', 's1');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('tag_management_row_s1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      // The waiting Outcome is still a Someday/Maybe one, in the default list.
      await drainRealAsync(tester);
      final waiting = await db.todoDao.getTodo('o1');
      expect(waiting!.intent, 'maybe');
      expect(await db.tagDao.sublistOfOutcomes({'o1'}), isEmpty);
      final defaultList = await db.todoDao.watchSomedayDefaultList().first;
      expect(defaultList.map((todo) => todo.id), contains('o1'));

      // The dormant one keeps its intent, and comes back to the default list.
      final dormant = await db.todoDao.getTodo('o2');
      expect(dormant!.intent, 'next');
      expect(await db.tagDao.sublistOfOutcomes({'o2'}), isEmpty);
      await db.todoDao.setIntent('o2', Intent.maybe);
      final back = await db.todoDao.watchSomedayDefaultList().first;
      expect(back.map((todo) => todo.id), contains('o2'));
      await dispose(tester);
    });
  });
}
