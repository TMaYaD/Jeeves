/// Journey: one Outcome, reviewed in Daily Planning's Review Tasks step and in
/// the Weekly Review, carries the same keep and next labels in both, and shows
/// the Person it waits on the same way (#1522).
///
/// One in-memory database, the real notifiers and the real step widgets. Each
/// ceremony gets its own provider container, and nothing is pressed: the two
/// are compared by what they render.
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/periodic_review/steps/next_step.dart';
import 'package:jeeves/screens/periodic_review/steps/waiting_for_step.dart';
import 'package:jeeves/screens/planning/steps/task_review_step.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The last clarification sits before the Action that finished, which is what
/// makes the Outcome Stale — the state both ceremonies review it in.
const _clarifiedOffset = Duration(hours: 2);
const _completedOffset = Duration(hours: 1);

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// The clock both ceremonies run on, and the one the seeds count from.
final _now = DateTime(2026, 11, 23, 12);

/// Inserts one reviewable Outcome: a current Action, and an Action that
/// finished after the last clarification.
///
/// [followUpFrom] is the **Follow-up** the wait carries, as the current
/// Action's Time context. A delegated Outcome is only on Next — and so only in
/// Daily Planning's review queue — once that date has come.
Future<String> _insertOutcome(
  GtdDatabase db, {
  required String id,
  required String title,
  required String actionText,
  DateTime? followUpFrom,
}) async {
  final now = _now;
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        userId: const Value(_userId),
        intent: const Value('next'),
        createdAt: Value(now),
        updatedAt: Value(now),
        lastClarifiedAt: Value(now.subtract(_clarifiedOffset).toUtc()),
      ));
  // A non-blank phrase seeds an Action row, which is what both ceremonies
  // read for the current Action (ADR-0001 story 3).
  await seedCurrentAction(
    db,
    outcomeId: id,
    text: actionText,
    userId: _userId,
    createdAt: now,
  );
  if (followUpFrom != null) {
    await db.actionDao.setTimeContext(
      'action-$id',
      TimeContext.create(fromDate: followUpFrom)!,
    );
  }
  final completedAt = now.subtract(_completedOffset).toUtc();
  await db.into(db.actions).insert(ActionsCompanion(
        id: Value('done-$id'),
        outcomeId: Value(id),
        userId: const Value(_userId),
        actionText: const Value('earlier step'),
        role: const Value('done'),
        createdAt: Value(completedAt),
        doneAt: Value(completedAt),
      ));
  return id;
}

Future<void> _attachPerson(
  GtdDatabase db, {
  required String todoId,
  required String name,
  required String tagId,
}) async {
  await db.into(db.tags).insert(TagsCompanion(
        id: Value(tagId),
        name: Value(name),
        type: const Value('person'),
        userId: const Value(_userId),
      ));
  await db.into(db.todoTags).insert(TodoTagsCompanion(
        id: Value('tt-$tagId-$todoId'),
        todoId: Value(todoId),
        tagId: Value(tagId),
        userId: const Value(_userId),
      ));
}

/// Shows the Outcome in Daily Planning's Review Tasks step, through the real
/// notifier: the review snapshot loads on entry into step 2 — intro (0) →
/// Clarify Inbox (1) → Review Tasks (2).
Future<void> _showInDailyPlanning(WidgetTester tester, GtdDatabase db) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => _now),
    ],
    child: const MaterialApp(home: Scaffold(body: TaskReviewStep())),
  ));
  final container = ProviderScope.containerOf(
    tester.element(find.byType(TaskReviewStep)),
  );
  final notifier = container.read(focusSessionPlanningProvider.notifier);
  await notifier.advanceStep();
  await notifier.advanceStep();
  await tester.pumpAndSettle();
}

/// Shows the same Outcome in one of the Weekly Review's list steps, in its own
/// provider container, loading that step's snapshot through the real notifier.
Future<void> _showInWeeklyReview(
  WidgetTester tester,
  GtdDatabase db, {
  required Widget step,
  required Future<void> Function(PeriodicReviewNotifier notifier) load,
}) async {
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => _now),
    ],
  );
  addTearDown(container.dispose);
  // Preference migration and its Drift subscription need the real event loop.
  await tester.runAsync(() async {
    await container.read(syncedPreferencesProvider.future);
    await load(container.read(periodicReviewProvider.notifier));
  });
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(home: Scaffold(body: step)),
  ));
  // The Next step's card reads the current Actions live, and the drift query
  // that feeds it only emits on the real event loop.
  await settleWithRealAsync(tester, rounds: 3);
}

/// The choices an Outcome on Waiting For offers, in [ceremony].
void _expectWaitingForChoices(WidgetTester tester, String ceremony) {
  expect(find.text('Still waiting'), findsOneWidget,
      reason: '$ceremony should word the keep choice "Still waiting"');
  expect(find.text('Update next action…'), findsOneWidget,
      reason: '$ceremony should word the next choice "Update next action…" '
          'while the Outcome has a current Action');
  expect(find.byKey(const ValueKey('person-chip-Trixy')), findsOneWidget,
      reason: '$ceremony should show the Person it waits on as a chip');
  expect(find.text('Keep waiting'), findsNothing,
      reason: '$ceremony must not use the old keep wording');
  expect(find.text('Next Action…'), findsNothing,
      reason: '$ceremony must not use the old next wording');
}

/// The keep choice an Outcome on Next offers, in [ceremony].
void _expectNextChoices(WidgetTester tester, String ceremony) {
  expect(find.text('Still relevant'), findsOneWidget,
      reason: '$ceremony should word the keep choice "Still relevant"');
  expect(find.text('Keep'), findsNothing,
      reason: '$ceremony must not fall back to the default "Keep" label');
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('an Outcome on Waiting For', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('carries the same keep and next labels in both ceremonies',
        (tester) async {
      final id = await _insertOutcome(
        db,
        id: 'waiting',
        title: 'Waiting on Trixy',
        actionText: 'Email Trixy',
        followUpFrom: DateTime(_now.year, _now.month, _now.day),
      );
      await _attachPerson(db, todoId: id, name: 'Trixy', tagId: 'p-trixy');

      await _showInDailyPlanning(tester, db);
      _expectWaitingForChoices(tester, 'Daily Planning');

      await _showInWeeklyReview(
        tester,
        db,
        step: const WaitingForStep(),
        load: (notifier) => notifier.loadWaitingForSnapshot(),
      );
      _expectWaitingForChoices(tester, 'the Weekly Review');
    });
  });

  group('an Outcome on Next', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('carries the same keep label in both ceremonies',
        (tester) async {
      await _insertOutcome(
        db,
        id: 'next',
        title: 'Repaint the fence',
        actionText: 'Buy the primer',
      );

      await _showInDailyPlanning(tester, db);
      _expectNextChoices(tester, 'Daily Planning');

      await _showInWeeklyReview(
        tester,
        db,
        step: const NextStep(),
        load: (notifier) => notifier.loadNextSnapshot(),
      );
      _expectNextChoices(tester, 'the Weekly Review');
    });
  });
}
