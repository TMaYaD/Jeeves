/// Widget tests for the routing buttons on the [TaskReviewStep] card.
///
/// Taps the real card, so each route goes through `ProcessToHandlers` and the
/// real notifier over an in-memory [GtdDatabase].
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/planning/steps/task_review_step.dart';

import '../../../helpers/settle.dart';
import '../../../test_helpers.dart';

const _userId = 'local';

/// The Person seeded for the Waiting For picker.
const _personId = 'p-trixy';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// A Stale Outcome: an Action was completed after the last clarification.
Future<String> _insertStaleTask(GtdDatabase db) async {
  final now = DateTime.now();
  final id = 'stale-${now.microsecondsSinceEpoch}';
  final clarifiedAt = now.subtract(const Duration(hours: 2)).toUtc();
  final completedAt = now.subtract(const Duration(hours: 1)).toUtc();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: const Value('Stale task'),
        userId: const Value(_userId),
        createdAt: Value(now),
        lastClarifiedAt: Value(clarifiedAt),
      ));
  await db.into(db.actions).insert(ActionsCompanion(
        id: Value('done-$id'),
        outcomeId: Value(id),
        userId: const Value(_userId),
        actionText: const Value('Earlier step'),
        role: const Value('done'),
        createdAt: Value(completedAt),
        doneAt: Value(completedAt),
      ));
  await seedCurrentAction(
    db,
    outcomeId: id,
    text: 'Do the thing',
    userId: _userId,
    createdAt: now,
  );
  return id;
}

/// An Actionless Outcome: no current Action.
Future<String> _insertActionlessTask(GtdDatabase db) async {
  final now = DateTime.now();
  final id = 'actionless-${now.microsecondsSinceEpoch}';
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: const Value('Actionless task'),
        userId: const Value(_userId),
        createdAt: Value(now),
      ));
  return id;
}

Future<void> _insertPerson(GtdDatabase db) async {
  await db.into(db.tags).insert(const TagsCompanion(
        id: Value(_personId),
        name: Value('Trixy'),
        type: Value('person'),
        userId: Value(_userId),
      ));
}

Widget _harness(GtdDatabase db) {
  return ProviderScope(
    overrides: [
      databaseProvider.overrideWithValue(db),
      // A single-value stream: the picker would otherwise subscribe to a live
      // Drift watch, which hangs a widget test (docs/TESTING.md).
      personTagsProvider.overrideWith((ref) => Stream.value(const [
            Tag(id: _personId, name: 'Trixy', type: 'person', userId: _userId),
          ])),
    ],
    child: const MaterialApp(
      home: Scaffold(body: TaskReviewStep()),
    ),
  );
}

/// Loads the review snapshot via the real notifier: intro (0) → Clarify Inbox
/// (1) → Review Tasks (2).
Future<ProviderContainer> _enterReviewStep(
    WidgetTester tester, GtdDatabase db) async {
  await tester.pumpWidget(_harness(db));
  final container = ProviderScope.containerOf(
    tester.element(find.byType(TaskReviewStep)),
  );
  final notifier = container.read(focusSessionPlanningProvider.notifier);
  await notifier.advanceStep();
  await notifier.advanceStep();
  await tester.pumpAndSettle();
  return container;
}

/// Taps the card's button labelled [label] and waits for the route to land.
Future<void> _tapRoute(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
  await drainRealAsync(tester);
  await tester.pumpAndSettle();
}

/// Taps Waiting For, picks the seeded Person and confirms the picker.
Future<void> _routeToWaitingFor(WidgetTester tester) async {
  await _tapRoute(tester, 'Waiting For');
  await tester.tap(find.widgetWithText(CheckboxListTile, 'Trixy'));
  await tester.pumpAndSettle();
  // The card's Done route has the same label; the picker's confirm is the
  // FilledButton.
  await tester.tap(find.widgetWithText(FilledButton, 'Done'));
  await tester.pumpAndSettle();
  await drainRealAsync(tester);
  await tester.pumpAndSettle();
}

/// Goes back to the previous card, which the cursor has just left.
Future<void> _reviewBack(
    WidgetTester tester, ProviderContainer container) async {
  container.read(focusSessionPlanningProvider.notifier).reviewBack();
  await tester.pumpAndSettle();
}

Future<List<Todo>> _needsReview(GtdDatabase db, {DateTime? cutoff}) =>
    db.todoDao.getNeedsReview(
        actionlessReviewCutoff: cutoff ?? actionlessGateOpenCutoff);

/// The cursor has moved past the one card, which recorded [kind].
void _expectRecorded(ProviderContainer container, ReviewActionKind kind) {
  final state = container.read(focusSessionPlanningProvider);
  expect(state.reviewNav.index, 1);
  expect(state.reviewActions[0]?.kind, kind);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() => db = _openInMemory());
  tearDown(() async => db.close());

  group('TaskReviewStep — routing a deleted Outcome', () {
    for (final (label, route) in <(String, Future<void> Function(WidgetTester))>[
      ('Still relevant', (t) => _tapRoute(t, 'Still relevant')),
      ('Waiting For', _routeToWaitingFor),
      ('Someday', (t) => _tapRoute(t, 'Someday')),
      ('Done', (t) => _tapRoute(t, 'Done')),
      ('Trash', (t) => _tapRoute(t, 'Trash')),
    ]) {
      testWidgets('$label records nothing when the Outcome was deleted',
          (tester) async {
        final id = await _insertStaleTask(db);
        await _insertPerson(db);
        final container = await _enterReviewStep(tester, db);
        await db.todoDao.deleteOutcome(id);

        await route(tester);

        // The bar disables its buttons while a route is running, so this says
        // the route has finished: the absences below are its verdict.
        expect(
          tester
              .widget<OutlinedButton>(
                  find.widgetWithText(OutlinedButton, label))
              .onPressed,
          isNotNull,
          reason: 'the route must have finished',
        );
        expect(find.byType(SnackBar), findsNothing,
            reason: 'a vanished Outcome is not a failed write');
        expect(await db.todoDao.getTodo(id), isNull);
        expect(await db.actionDao.getCurrentAction(id), isNull);
        expect(await db.todoDao.getPersonTagIdsForTodo(id), isEmpty);
        final state = container.read(focusSessionPlanningProvider);
        expect(state.reviewNav.index, 0);
        expect(state.reviewActions, isEmpty);
      });
    }
  });

  group('TaskReviewStep — a completion that lands after the snapshot (#1568)',
      () {
    testWidgets('Someday keeps it Done and records nothing', (tester) async {
      final id = await _insertStaleTask(db);
      final container = await _enterReviewStep(tester, db);
      final doneAt = await tester.runAsync(() async {
        await db.todoDao.markDone(id);
        return (await db.todoDao.getTodo(id))!.doneAt;
      });

      await _tapRoute(tester, 'Someday');

      final task = await db.todoDao.getTodo(id);
      expect(task?.doneAt, doneAt);
      expect(task?.intent, 'next');
      expect(
          find.text('This Outcome is already done, so it was not moved. '
              'To reopen it, use Restore.'),
          findsOneWidget);
      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 0);
      expect(state.reviewActions, isEmpty);
    });
  });

  group('TaskReviewStep — routing a Stale Outcome', () {
    testWidgets('Still relevant takes it out of the review queue',
        (tester) async {
      await _insertStaleTask(db);
      final container = await _enterReviewStep(tester, db);
      expect(await _needsReview(db), hasLength(1));

      await _tapRoute(tester, 'Still relevant');

      expect(await _needsReview(db), isEmpty);
      _expectRecorded(container, ReviewActionKind.stillRelevant);
    });

    testWidgets('Waiting For puts the picked Person on the Outcome',
        (tester) async {
      final id = await _insertStaleTask(db);
      await _insertPerson(db);
      final container = await _enterReviewStep(tester, db);
      expect(await _needsReview(db), hasLength(1));

      await _routeToWaitingFor(tester);

      expect(await db.todoDao.getPersonTagIdsForTodo(id), {_personId});
      expect(await _needsReview(db), isEmpty);
      _expectRecorded(container, ReviewActionKind.waitingFor);
    });

    testWidgets('Done completes the Outcome', (tester) async {
      final id = await _insertStaleTask(db);
      final container = await _enterReviewStep(tester, db);

      await _tapRoute(tester, 'Done');

      expect((await db.todoDao.getTodo(id))?.doneAt, isNotNull);
      expect(await _needsReview(db), isEmpty);
      _expectRecorded(container, ReviewActionKind.markDone);
    });

    testWidgets('Someday moves the Outcome to Someday/Maybe', (tester) async {
      final id = await _insertStaleTask(db);
      final container = await _enterReviewStep(tester, db);

      await _tapRoute(tester, 'Someday');

      expect((await db.todoDao.getTodo(id))?.intent, 'maybe');
      expect(await _needsReview(db), isEmpty);
      _expectRecorded(container, ReviewActionKind.sendToSomeday);
    });

    testWidgets('Trash trashes the Outcome', (tester) async {
      final id = await _insertStaleTask(db);
      final container = await _enterReviewStep(tester, db);

      await _tapRoute(tester, 'Trash');

      expect((await db.todoDao.getTodo(id))?.intent, 'trash');
      expect(await _needsReview(db), isEmpty);
      _expectRecorded(container, ReviewActionKind.trash);
    });
  });

  group('TaskReviewStep — routing an Actionless Outcome', () {
    testWidgets(
        'Still relevant leaves it Actionless but out of the queue for the '
        'review interval', (tester) async {
      final id = await _insertActionlessTask(db);
      final container = await _enterReviewStep(tester, db);

      await _tapRoute(tester, 'Still relevant');

      expect(await db.actionDao.getCurrentAction(id), isNull);
      expect(
        await _needsReview(db,
            cutoff: container.read(actionlessReviewCutoffProvider)()),
        isEmpty,
      );
      _expectRecorded(container, ReviewActionKind.stillRelevant);
    });

    testWidgets('Someday takes it out of the review queue', (tester) async {
      await _insertActionlessTask(db);
      final container = await _enterReviewStep(tester, db);

      await _tapRoute(tester, 'Someday');

      expect(await _needsReview(db), isEmpty);
      _expectRecorded(container, ReviewActionKind.sendToSomeday);
    });

    testWidgets('Waiting For mints no Action', (tester) async {
      final id = await _insertActionlessTask(db);
      await _insertPerson(db);
      final container = await _enterReviewStep(tester, db);
      expect(await _needsReview(db), hasLength(1));

      await _routeToWaitingFor(tester);

      expect(await db.actionDao.getCurrentAction(id), isNull,
          reason: 'orthogonality: routing must not mint a current Action');
      _expectRecorded(container, ReviewActionKind.waitingFor);
    });
  });

  group('TaskReviewStep — going back and choosing again', () {
    testWidgets('Done, back, Someday: done_at cleared, intent maybe',
        (tester) async {
      final id = await _insertStaleTask(db);
      final container = await _enterReviewStep(tester, db);

      await _tapRoute(tester, 'Done');
      expect((await db.todoDao.getTodo(id))?.doneAt, isNotNull);

      await _reviewBack(tester, container);
      await _tapRoute(tester, 'Someday');

      final task = await db.todoDao.getTodo(id);
      expect(task?.doneAt, isNull, reason: 'done_at must be cleared');
      expect(task?.intent, 'maybe');
    });

    testWidgets('Trash, back, Done: done_at set', (tester) async {
      final id = await _insertStaleTask(db);
      final container = await _enterReviewStep(tester, db);

      await _tapRoute(tester, 'Trash');
      expect((await db.todoDao.getTodo(id))?.intent, 'trash');

      await _reviewBack(tester, container);
      await _tapRoute(tester, 'Done');

      expect((await db.todoDao.getTodo(id))?.doneAt, isNotNull);
    });

    testWidgets('set an Action, back, Someday: the Action is preserved',
        (tester) async {
      final id = await _insertActionlessTask(db);
      final container = await _enterReviewStep(tester, db);

      // The Action write is not the subject here — choosing again is — so it
      // goes straight to the DAO.
      await db.todoDao.setCurrentActionText(id, 'Draft the brief');
      await container
          .read(focusSessionPlanningProvider.notifier)
          .recordNextActionReviewAndAdvance(id);
      await tester.pumpAndSettle();
      _expectRecorded(container, ReviewActionKind.updateNextAction);

      await _reviewBack(tester, container);
      expect(container.read(focusSessionPlanningProvider).reviewNav.index, 0);
      await _tapRoute(tester, 'Someday');

      expect((await db.todoDao.getTodo(id))?.intent, 'maybe');
      expect((await db.actionDao.getCurrentAction(id))?.actionText,
          'Draft the brief',
          reason: 'the current Action must not be reverted going to Someday');
    });

    for (final label in ['Trash', 'Done', 'Someday']) {
      testWidgets('$label, back, Still relevant: the Outcome is back on Next',
          (tester) async {
        final id = await _insertStaleTask(db);
        final container = await _enterReviewStep(tester, db);

        await _tapRoute(tester, label);
        await _reviewBack(tester, container);
        await _tapRoute(tester, 'Still relevant');

        final task = await db.todoDao.getTodo(id);
        expect(task?.doneAt, isNull);
        expect(task?.intent, 'next');
        expect((await db.actionDao.getCurrentAction(id))?.actionText,
            'Do the thing');
        _expectRecorded(container, ReviewActionKind.stillRelevant);
      });
    }

    testWidgets(
        'Still relevant with no earlier choice on the card only stamps the '
        'Outcome', (tester) async {
      final id = await _insertStaleTask(db);
      await _enterReviewStep(tester, db);
      // Trashed somewhere else after the step loaded its snapshot.
      await db.todoDao.applyRouting(id, to: RoutingKind.trash);

      await _tapRoute(tester, 'Still relevant');

      expect((await db.todoDao.getTodo(id))?.intent, 'trash');
    });
  });
}
