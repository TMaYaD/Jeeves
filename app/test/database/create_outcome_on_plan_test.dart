/// Tests for `FocusSessionDao.createOutcomeOnPlan` — the write behind the
/// `Create "<term>"` row on "Add to Today's Plan" (issue #1358).
///
/// The contract this file pins down: one transaction, one new Outcome on
/// Next with no Capture and no provenance link, and a Plan that carries the
/// ticked Outcomes first and the new one last, all marked as added during
/// the day.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/new_outcome_draft.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/ids.dart' show focusSessionTaskIdFor;
import '../test_helpers.dart';

const _userId = 'test-user';

/// A Plan member, inserted the way a fixture needs it: a plain row, no ops.
Future<void> _insertTodo(
  GtdDatabase db, {
  required String id,
  required String title,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
    id: Value(id),
    title: Value(title),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late RecordingDomainOpCapture capture;
  final at = DateTime.utc(2026, 11, 16, 10);

  setUp(() {
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() async => db.close());

  /// The raw `todos` row — read raw, not through `getTodo`, whose D2
  /// projection COALESCEs the current Action's values over the Outcome's
  /// columns and would make the effort assertions unfalsifiable.
  Future<Todo> rawTodo(String id) => (db.select(db.todos)
        ..where((t) => t.id.equals(id)))
      .getSingle();

  group('createOutcomeOnPlan — the Outcome it creates', () {
    test('creates the Outcome with the drafted fields, on Next', () async {
      final sessionId =
          await db.focusSessionDao.openSession(userId: _userId, taskIds: []);

      final id = (await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(
          title: '  Book the dentist  ',
          notes: '  Ring at nine  ',
          priority: OutcomePriority.high,
          energyLevel: 'medium',
          timeEstimateMinutes: 45,
        ),
        now: at,
      )).outcomeId;

      final todo = await rawTodo(id);
      expect(todo.title, 'Book the dentist', reason: 'the title is trimmed');
      expect(todo.notes, 'Ring at nine');
      expect(todo.priority, OutcomePriority.high.storedRank);
      expect(todo.energyLevel, 'medium');
      expect(todo.timeEstimate, 45);
      expect(todo.dueDate, isNull);
      expect(todo.intent, 'next');
      expect(todo.userId, _userId);
    });

    test('keeps the due date the user picked', () async {
      final sessionId =
          await db.focusSessionDao.openSession(userId: _userId, taskIds: []);
      final due = DateTime.utc(2026, 11, 20, 12);

      final id = (await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: NewOutcomeDraft(
          title: 'Book the dentist',
          dueDate: due,
        ),
        now: at,
      )).outcomeId;

      final todo = await rawTodo(id);
      expect(todo.dueDate!.toUtc(), due);
    });

    test('writes no Capture and no provenance link', () async {
      final sessionId =
          await db.focusSessionDao.openSession(userId: _userId, taskIds: []);

      final id = (await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        now: at,
      )).outcomeId;

      final todo = await rawTodo(id);
      expect(todo.captureSource, isNull,
          reason: 'the Outcome did not come from a Capture');
      expect(await db.select(db.captureOutcomes).get(), isEmpty,
          reason: 'no Capture claims this Outcome');
    });

    test('gives it one current Action, whose text is the title', () async {
      final sessionId =
          await db.focusSessionDao.openSession(userId: _userId, taskIds: []);

      final id = (await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        now: at,
      )).outcomeId;

      final actions = await (db.select(db.actions)
            ..where((a) => a.outcomeId.equals(id)))
          .get();
      expect(actions, hasLength(1));
      expect(actions.single.role, 'current');
      expect(actions.single.actionText, 'Book the dentist');
    });
  });

  group('createOutcomeOnPlan — the Plan it joins', () {
    test('lands on the Plan last, marked as added during the day', () async {
      await _insertTodo(db, id: 'a', title: 'A');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['a']);

      final id = (await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        now: at,
      )).outcomeId;

      final rows = await (db.select(db.focusSessionTasks)
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
      expect(rows.map((r) => r.taskId), ['a', id]);
      expect(rows.last.position, 1);
      expect(rows.last.addedDuringExecutionAt!.isAtSameMomentAs(at), isTrue);
      expect(
        await db.focusSessionDao
            .watchActiveSessionAddedDuringExecutionTaskIds()
            .first,
        {id},
        reason: 'it shows as added during the day on Now',
      );
    });

    test('adds the ticked Outcomes first, in the order given', () async {
      await _insertTodo(db, id: 'a', title: 'A');
      await _insertTodo(db, id: 'b', title: 'B');
      await _insertTodo(db, id: 'c', title: 'C');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['a']);

      final id = (await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        alsoAddTaskIds: ['b', 'c'],
        now: at,
      )).outcomeId;

      final rows = await (db.select(db.focusSessionTasks)
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
      expect(rows.map((r) => r.taskId), ['a', 'b', 'c', id]);
      expect(
        await db.focusSessionDao
            .watchActiveSessionAddedDuringExecutionTaskIds()
            .first,
        {'b', 'c', id},
        reason: 'the ticks count as added during the day too',
      );
    });

    test('skips a ticked Outcome that is already on the Plan', () async {
      await _insertTodo(db, id: 'a', title: 'A');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['a']);

      final id = (await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        alsoAddTaskIds: ['a'],
        now: at,
      )).outcomeId;

      final rows = await (db.select(db.focusSessionTasks)
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
      expect(rows.map((r) => r.taskId), ['a', id]);
      expect(rows.first.addedDuringExecutionAt, isNull,
          reason: 'a morning entry keeps its own mark');
    });

    test('leaves off a ticked Outcome that is done by the time it runs',
        () async {
      await _insertTodo(db, id: 'a', title: 'A');
      await _insertTodo(db, id: 'b', title: 'B');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['a']);
      // The Outcome is done while the user is away in the create state.
      await db.todoDao.markDone('b', now: at);

      final created = await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        alsoAddTaskIds: ['b'],
        now: at,
      );

      expect(created.omittedTaskIds, ['b'],
          reason: 'the stale tick is named, not lost quietly');
      final rows = await (db.select(db.focusSessionTasks)
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
      expect(rows.map((r) => r.taskId), ['a', created.outcomeId],
          reason: 'the Plan does not take a finished Outcome');
    });

    test('leaves off a ticked Outcome that was thrown away by the time it '
        'runs', () async {
      await _insertTodo(db, id: 'a', title: 'A');
      await _insertTodo(db, id: 'b', title: 'B');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['a']);
      // The Outcome is thrown away while the user is away in the create
      // state, so it is no longer on offer.
      await db.todoDao.applyRouting('b', to: RoutingKind.trash, now: at);

      final created = await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        alsoAddTaskIds: ['b'],
        now: at,
      );

      expect(created.omittedTaskIds, ['b'],
          reason: 'the stale tick is named, not lost quietly');
      final rows = await (db.select(db.focusSessionTasks)
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
      expect(rows.map((r) => r.taskId), ['a', created.outcomeId],
          reason: 'the Plan does not take a thrown-away Outcome');
    });

    test('names a ticked Outcome that has gone', () async {
      final sessionId =
          await db.focusSessionDao.openSession(userId: _userId, taskIds: []);

      final created = await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        alsoAddTaskIds: ['gone'],
        now: at,
      );

      expect(created.omittedTaskIds, ['gone']);
    });
  });

  group('createOutcomeOnPlan — the ops it authors', () {
    test('records the Outcome, its Action and its Plan entry', () async {
      final sessionId =
          await db.focusSessionDao.openSession(userId: _userId, taskIds: []);
      capture.clear();

      final id = (await db.focusSessionDao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: const NewOutcomeDraft(title: 'Book the dentist'),
        now: at,
      )).outcomeId;

      expect(capture.forCollection(todosCollection), isNotEmpty,
          reason: 'the Outcome is an op');
      expect(capture.forCollection(actionsCollection), isNotEmpty,
          reason: 'the current Action is an op');
      expect(capture.forCollection(focusSessionTasksCollection), isNotEmpty,
          reason: 'the Plan entry is an op');
      expect(capture.keys, contains('todos/$id'));
      expect(capture.keys,
          contains('focus_session_tasks/${focusSessionTaskIdFor(sessionId, id)}'));
    });
  });

  group('createOutcomeOnPlan — what it refuses', () {
    test('refuses a closed session and writes nothing', () async {
      final sessionId =
          await db.focusSessionDao.openSession(userId: _userId, taskIds: []);
      await db.focusSessionDao.closeSession(sessionId: sessionId);
      capture.clear();

      await expectLater(
        db.focusSessionDao.createOutcomeOnPlan(
          sessionId: sessionId,
          draft: const NewOutcomeDraft(title: 'Book the dentist'),
          now: at,
        ),
        throwsStateError,
      );

      expect(await db.select(db.todos).get(), isEmpty);
      expect(await db.select(db.focusSessionTasks).get(), isEmpty);
      expect(capture.recorded, isEmpty, reason: 'no op for a refused write');
    });

    test('refuses a blank title and writes nothing', () async {
      final sessionId =
          await db.focusSessionDao.openSession(userId: _userId, taskIds: []);
      capture.clear();

      await expectLater(
        db.focusSessionDao.createOutcomeOnPlan(
          sessionId: sessionId,
          draft: const NewOutcomeDraft(title: '   '),
          now: at,
        ),
        throwsArgumentError,
      );

      expect(await db.select(db.todos).get(), isEmpty);
      expect(await db.select(db.focusSessionTasks).get(), isEmpty);
      expect(capture.recorded, isEmpty, reason: 'no op for a refused write');
    });

    test('leaves the Plan untouched when the write is refused', () async {
      await _insertTodo(db, id: 'a', title: 'A');
      await _insertTodo(db, id: 'b', title: 'B');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['a']);

      await expectLater(
        db.focusSessionDao.createOutcomeOnPlan(
          sessionId: sessionId,
          draft: const NewOutcomeDraft(title: '   '),
          alsoAddTaskIds: ['b'],
          now: at,
        ),
        throwsArgumentError,
      );

      final rows = await db.select(db.focusSessionTasks).get();
      expect(rows.map((r) => r.taskId), ['a'],
          reason: 'the ticked Outcome joins with the new one, or not at all');
    });
  });
}
