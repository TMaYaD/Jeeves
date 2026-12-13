/// Widget tests for the Weekly Review wizard's Waiting For step (#293).
///
/// Promoting a Waiting For item to Next must capture a phrase via
/// [NextActionDialog] (the default-on `nextActionDialog` modifier) so the
/// freshly-promoted task does not land actionless on the Next list.
///
/// Drives the real [PeriodicReviewNotifier] over an in-memory [GtdDatabase]
/// so the snapshot, person-tag plumbing, and card render exercise the
/// production path.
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
import 'package:jeeves/screens/periodic_review/steps/waiting_for_step.dart';
import 'package:jeeves/widgets/next_action_dialog.dart';

import '../../../test_helpers.dart';

const _userId = 'local';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// Inserts a clarified, non-done, intent='next' todo carrying a single
/// person tag — the exact shape `watchPersonTagged` surfaces into the
/// Waiting For step.
Future<String> _insertWaitingForTodo(
  GtdDatabase db, {
  required String id,
  String title = 'Delegated task',
  String personName = 'Trixy',
  String personTagId = 'p-trixy',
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
  await db.into(db.tags).insert(TagsCompanion(
        id: Value(personTagId),
        name: Value(personName),
        type: const Value('person'),
        userId: const Value(_userId),
      ));
  await db.into(db.todoTags).insert(TodoTagsCompanion(
        id: Value('tt-$personTagId-$id'),
        todoId: Value(id),
        tagId: Value(personTagId),
        userId: const Value(_userId),
      ));
  return id;
}

ProviderContainer _container(
  GtdDatabase db, {
  /// Todo IDs whose todo/tag providers should be overridden with static
  /// streams so the inner ClarifyCard (rendered by the `reclarify` sub-flow)
  /// does not subscribe to drift's `watchTodo` / tag `watch()` queries — those
  /// subscriptions install a timer that never settles in `pumpAndSettle` and
  /// trips the post-test "Timer is still pending" invariant.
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

/// Pumps the step and loads the Waiting For snapshot via the real notifier
/// so the card renders against the production plumbing.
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
    await container.read(periodicReviewProvider.notifier).loadWaitingForSnapshot();
  });
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: const MaterialApp(home: Scaffold(body: WaitingForStep())),
  ));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('WaitingForStep — promote to Next captures a phrase (#293)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('tapping "Next Action…" opens NextActionDialog',
        (tester) async {
      await _insertWaitingForTodo(db, id: 'wf1');
      await _enterStep(tester, db);

      expect(find.text('Next Action…'), findsOneWidget);
      await tester.tap(find.text('Next Action…'));
      await tester.pumpAndSettle();

      expect(find.byType(NextActionDialog), findsOneWidget);
    });

    testWidgets(
        'phrase + Save sets the current Action, keeps the person tag, '
        'records a Next routing, and advances', (tester) async {
      await _insertWaitingForTodo(db, id: 'wf1');
      final container = await _enterStep(tester, db);

      await tester.tap(find.text('Next Action…'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(NextActionDialog),
          matching: find.byType(TextField),
        ),
        'Call Trixy for an update',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final row = await db.todoDao.getTodo('wf1');
      expect((await db.actionDao.getCurrentAction('wf1'))?.actionText,
          'Call Trixy for an update');
      expect(row?.intent, 'next');

      // intent ⊥ delegate: promoting to Next must not strip the delegate.
      final tagIds = await db.todoDao.getPersonTagIdsForTodo('wf1');
      expect(tagIds, contains('p-trixy'),
          reason: 'promotion to Next must keep the person tag attached');

      // #293: a phrase-backed promotion keeps the task out of the daily
      // re-clarification queue.
      final needsReview = await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff);
      expect(needsReview.map((t) => t.id), isNot(contains('wf1')));

      final state = container.read(periodicReviewProvider);
      expect(state.waitingForRoutings[0], RoutingKind.nextAction);
      expect(state.waitingForNav.isComplete, isTrue,
          reason: 'a phrase-backed promotion advances the cursor');
    });

    testWidgets(
        'blank Save falls back to the title, keeps the person tag, records a '
        'Next routing, and advances (#691)', (tester) async {
      await _insertWaitingForTodo(db, id: 'wf1', title: 'Chase the invoice');
      final container = await _enterStep(tester, db);

      await tester.tap(find.text('Next Action…'));
      await tester.pumpAndSettle();
      // Save without typing anything — the title stands in as the action.
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final state = container.read(periodicReviewProvider);
      expect(state.waitingForRoutings[0], RoutingKind.nextAction,
          reason: 'a blank promotion resolves the item like any other');
      expect(state.waitingForNav.isComplete, isTrue,
          reason: 'a blank promotion advances the cursor');

      expect((await db.actionDao.getCurrentAction('wf1'))?.actionText,
          'Chase the invoice');

      // intent ⊥ delegate: the delegate survives here exactly as it does on
      // the phrase-backed path.
      expect(await db.todoDao.getPersonTagIdsForTodo('wf1'),
          contains('p-trixy'));

      // The row is now legitimately on both Lists — CONTEXT.md's one
      // deliberate overlap: Next because the Action is doable, Waiting For
      // because the dependency is real. That also moves it out of the
      // actionless-AND-PersonBlocked quadrant Next excludes.
      final row = await db.todoDao.getTodo('wf1');
      expect(row?.intent, 'next');
      final needsReview = await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff);
      expect(needsReview.map((t) => t.id), isNot(contains('wf1')));
    });

    testWidgets('cancelling the dialog records no routing and does not advance',
        (tester) async {
      await _insertWaitingForTodo(db, id: 'wf1');
      final container = await _enterStep(tester, db);

      await tester.tap(find.text('Next Action…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(await db.actionDao.getCurrentAction('wf1'), isNull);
      final state = container.read(periodicReviewProvider);
      expect(state.waitingForRoutings, isEmpty);
      expect(state.waitingForNav.index, 0);
    });
  });
}
