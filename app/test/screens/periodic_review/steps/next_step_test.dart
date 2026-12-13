/// Widget tests for the Weekly Review wizard's Next step.
///
/// Covers the per-item action bar — including the `Re-clarify…` sub-flow
/// added in #294 — over the real [PeriodicReviewNotifier] and an in-memory
/// [GtdDatabase].
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/current_action_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/place_gate_provider.dart';
import 'package:jeeves/providers/place_hours_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';
import 'package:jeeves/widgets/outcome_review_card.dart';
import 'package:jeeves/screens/periodic_review/steps/next_step.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';
import 'package:jeeves/widgets/clarify_card.dart';

import '../../../helpers/settle.dart';
import '../../../test_helpers.dart';

const _userId = 'local';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// Inserts a clarified, non-done, intent='next' todo with no person tag —
/// the shape `getNextExcludingPersonTagged` surfaces into the step.
Future<String> _insertNextActionTodo(
  GtdDatabase db, {
  required String id,
  String title = 'Plain next action',
  String? currentActionText,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  // The Action row is what the step reads (ADR-0001 story 3).
  await seedCurrentAction(
    db,
    outcomeId: id,
    text: currentActionText,
    userId: _userId,
    createdAt: now,
  );
  return id;
}

ProviderContainer _container(
  GtdDatabase db, {
  /// Override the todo/tag providers for the listed IDs so the inner
  /// ClarifyCard rendered by the `reclarify` sub-flow does not subscribe to
  /// drift's `watchTodo` or tag `watch()` queries (whose timers never settle
  /// in `pumpAndSettle`).
  List<String> reclarifyIds = const [],
}) {
  return ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      for (final id in reclarifyIds) ...[
        taskDetailTodoProvider(id).overrideWith((ref) async* {
          yield await db.todoDao.getTodo(id);
        }),
        // The card watches the Outcome's current Action, to know whether the
        // Place and the time have an Action to ride on. A one-shot read
        // answers it without a drift `watch()` — and without the pending
        // timer its disposal leaves behind.
        currentActionProvider(id).overrideWith((ref) async* {
          yield await db.actionDao.getCurrentAction(id);
        }),
        taskTagsProvider(id).overrideWith((_) => Stream.value(const <Tag>[])),
      ],
      if (reclarifyIds.isNotEmpty) ...[
        contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        // The Place and the time chips read the Outcome's Place, its named
        // window and the hours of both through live drift row streams. Stubbed
        // like the streams above, for the same reason: a live `watch()` here
        // schedules a close timer that outlives the test.
        currentPlacesProvider.overrideWith((_) => Stream.value(const {})),
        currentTimeWindowsProvider.overrideWith((_) => Stream.value(const {})),
        placeHoursProvider.overrideWith((_) => Stream.value(const {})),
        // The hours read the current Actions to drop a replaced Action's.
        currentActionsProvider.overrideWith((_) => Stream.value(const {})),
      ],
    ],
  );
}

Future<ProviderContainer> _enterStep(
  WidgetTester tester,
  GtdDatabase db, {
  List<String> reclarifyIds = const [],
}) async {
  final container = _container(db, reclarifyIds: reclarifyIds);
  addTearDown(container.dispose);
  // Preference migration and its Drift subscription need the real event loop.
  await tester.runAsync(() async {
    await container.read(syncedPreferencesProvider.future);
    await container.read(periodicReviewProvider.notifier).loadNextSnapshot();
  });
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: const MaterialApp(home: Scaffold(body: NextStep())),
  ));
  // The card reads the current Actions live, and the drift query that feeds it
  // only emits on the real event loop.
  await settleWithRealAsync(tester);
  return container;
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('NextStep — current Action subtext (#473)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('empty Next uses the List name', (tester) async {
      await _enterStep(tester, db);
      expect(find.text('Nothing on Next to review'), findsOneWidget);
    });

    testWidgets('the subtext is the current Action, not the Outcome title',
        (tester) async {
      await _insertNextActionTodo(
        db,
        id: 'na1',
        title: 'Repaint the fence',
        currentActionText: 'Buy the primer',
      );
      await _enterStep(tester, db);

      expect(find.text('Buy the primer'), findsOneWidget);
    });

    testWidgets('an Actionless Outcome renders no subtext', (tester) async {
      await _insertNextActionTodo(db, id: 'na1', title: 'Repaint the fence');
      await _enterStep(tester, db);

      expect(find.text('Repaint the fence'), findsOneWidget);
      // The card must be handed no subtext at all — asserting only the title
      // would pass just as happily with a stale phrase rendered beneath it.
      final card = tester.widget<OutcomeReviewCard>(find.byType(OutcomeReviewCard));
      expect(card.currentActionText, isNull);
    });
  });

  group('NextStep — Re-clarify… sub-flow (#294)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    /// Enlarge the test viewport so the sub-flow's bottom action buttons
    /// (Trash, Done…) fit on screen for `tester.tap`.
    Future<void> useTallViewport(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1600));
      addTearDown(() async => tester.binding.setSurfaceSize(null));
    }

    testWidgets('Re-clarify… is rendered as a button on the action bar',
        (tester) async {
      await _insertNextActionTodo(db, id: 'na1');
      await _enterStep(tester, db);

      expect(find.text('Re-clarify…'), findsOneWidget);
    });

    testWidgets(
        'tapping Re-clarify… opens the ClarifyCard sub-flow on this item',
        (tester) async {
      await useTallViewport(tester);
      await _insertNextActionTodo(db, id: 'na1');
      await _enterStep(tester, db, reclarifyIds: const ['na1']);

      await tester.tap(find.text('Re-clarify…'));
      await tester.pumpAndSettle();

      expect(find.byType(ClarifyCard), findsOneWidget);
      // Shared AppTitleBar (#519), not a bespoke AppBar.
      expect(find.widgetWithText(AppTitleBar, 'Re-clarify'), findsOneWidget);
    });

    testWidgets(
        'routing to Someday inside the sub-flow records the routing and '
        'advances the cursor', (tester) async {
      await useTallViewport(tester);
      await _insertNextActionTodo(db, id: 'na1');
      final container =
          await _enterStep(tester, db, reclarifyIds: const ['na1']);

      await tester.tap(find.text('Re-clarify…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Someday'));
      await tester.pumpAndSettle();

      final row = await db.todoDao.getTodo('na1');
      expect(row?.intent, 'maybe');

      final state = container.read(periodicReviewProvider);
      expect(state.nextRoutings[0], RoutingKind.maybe);
      expect(state.nextNav.isComplete, isTrue);
    });

    testWidgets(
        'backing out of the sub-flow records no routing and advances like keep',
        (tester) async {
      await useTallViewport(tester);
      await _insertNextActionTodo(db, id: 'na1');
      final container =
          await _enterStep(tester, db, reclarifyIds: const ['na1']);

      await tester.tap(find.text('Re-clarify…'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      final state = container.read(periodicReviewProvider);
      expect(state.nextRoutings, isEmpty,
          reason: 'a back-out of the sub-flow records no routing');
      expect(state.nextNav.isComplete, isTrue);
      final row = await db.todoDao.getTodo('na1');
      expect(row?.intent, 'next');
    });

    testWidgets(
        'editing the title in the sub-flow persists via TodoDao on dispose',
        (tester) async {
      await useTallViewport(tester);
      await _insertNextActionTodo(
        db,
        id: 'na1',
        title: 'Old title',
        currentActionText: 'Email Bob',
      );
      await _enterStep(tester, db, reclarifyIds: const ['na1']);

      await tester.tap(find.text('Re-clarify…'));
      await tester.pumpAndSettle();

      // Edit the title field in the sub-flow.
      await tester.enterText(
        find.byType(TextField).first,
        'Updated title',
      );
      // Wait past the autosave debounce so the DAO write commits.
      await tester.pump(const Duration(milliseconds: 600));

      // Back out without routing — autosaved edits must persist.
      await tester.pageBack();
      await tester.pumpAndSettle();

      final row = await db.todoDao.getTodo('na1');
      expect(row?.title, 'Updated title');
      // Mirror guard: the Outcome already had a current Action, so the
      // ClarifyMode.reclarify back-out (no route) leaves it untouched — the
      // title edit must not overwrite a deliberate Action phrase.
      expect((await db.actionDao.getCurrentAction('na1'))?.actionText,
          'Email Bob');
    });
  });
}
