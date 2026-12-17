import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';

import '../test_helpers.dart';

// currentUserIdProvider defaults to 'local' — no override needed.
const _userId = 'local';

ProviderContainer _makeContainer(GtdDatabase db) => ProviderContainer(
      overrides: [
        databaseProvider.overrideWith((_) => db),
      ],
    );

Future<Todo> _insertTask(GtdDatabase db) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
    title: Value('Test Task'),
    userId: Value(_userId),
    createdAt: Value(now),
  ));
  final rows = await db.select(db.todos).get();
  return rows.last;
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('FocusModeState.elapsed', () {
    test('returns zero when no session active', () {
      const s = FocusModeState();
      expect(s.elapsed, Duration.zero);
    });

    test('returns net elapsed when running', () {
      final start = DateTime.now().subtract(const Duration(minutes: 5));
      final s = FocusModeState(sessionStart: start);
      expect(s.elapsed.inMinutes, 5);
    });
  });

  group('FocusModeNotifier — pure state transitions', () {
    late ProviderContainer container;

    setUp(() {
      container = ProviderContainer();
    });

    tearDown(() => container.dispose());

    test('initial state is inactive', () {
      final s = container.read(focusModeProvider);
      expect(s.isActive, isFalse);
      expect(s.activeTodoId, isNull);
    });

    test('resumeFrom sets active session', () {
      final since = DateTime.now().subtract(const Duration(minutes: 5));
      container.read(focusModeProvider.notifier).resumeFrom('id-1', since);
      final s = container.read(focusModeProvider);
      expect(s.isActive, isTrue);
      expect(s.activeTodoId, 'id-1');
      expect(s.sessionStart, since);
    });
  });

  group('FocusModeNotifier — resumeFromActiveLogOn', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _makeContainer(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('resumes the open stint when the stint is the Outcome\'s', () async {
      final todo = await _insertTask(db);
      final startedAt = DateTime.utc(2026, 12, 17, 9, 30);
      await db.timeLogDao.openLog(
        taskId: todo.id,
        userId: _userId,
        now: startedAt,
      );

      final resumed = await container
          .read(focusModeProvider.notifier)
          .resumeFromActiveLogOn(todo.id);

      expect(resumed, isTrue);
      final state = container.read(focusModeProvider);
      expect(state.activeTodoId, todo.id);
      expect(state.sessionStart, startedAt);
    });

    test('leaves the Focus alone when the open stint is another Outcome\'s',
        () async {
      final todo = await _insertTask(db);
      final other = await _insertTask(db);
      await db.timeLogDao.openLog(taskId: other.id, userId: _userId);

      final resumed = await container
          .read(focusModeProvider.notifier)
          .resumeFromActiveLogOn(todo.id);

      expect(resumed, isFalse);
      expect(container.read(focusModeProvider).activeTodoId, isNull);
    });

    test('answers false when no stint is open', () async {
      final todo = await _insertTask(db);

      final resumed = await container
          .read(focusModeProvider.notifier)
          .resumeFromActiveLogOn(todo.id);

      expect(resumed, isFalse);
      expect(container.read(focusModeProvider).activeTodoId, isNull);
    });
  });

  group('FocusModeNotifier — startFocus / endFocus (integration)', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _makeContainer(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('activates session and opens a time log', () async {
      final todo = await _insertTask(db);
      // An open session must exist before startFocus is called.
      await db.focusSessionDao.openSession(userId: _userId, taskIds: [todo.id]);

      await container.read(focusModeProvider.notifier).startFocus(todo.id);

      final s = container.read(focusModeProvider);
      expect(s.activeTodoId, todo.id);
      expect(s.isActive, isTrue);
      expect(s.sessionStart, isNotNull);

      // A time log must have been opened by setCurrentTask.
      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log, isNotNull);
      expect(log!.taskId, todo.id);
      expect(DateTime.parse(log.startedAt), s.sessionStart!.toUtc());

      // Session's current_task_id must point to the focused task.
      final session = await db.focusSessionDao.getActiveSession();
      expect(session?.currentTaskId, todo.id);

      // The time log must be linked to the session.
      expect(log.focusSessionId, session?.id);
    });

    test('throws StateError when a different task is already active', () async {
      final todo1 = await _insertTask(db);
      final todo2 = await _insertTask(db);
      await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [todo1.id, todo2.id]);

      await container.read(focusModeProvider.notifier).startFocus(todo1.id);

      expect(
        () => container.read(focusModeProvider.notifier).startFocus(todo2.id),
        throwsA(isA<StateError>()),
      );
    });

    test(
        'concurrent startFocus for a different task throws StateError '
        'without opening a second engagement', () async {
      final todo1 = await _insertTask(db);
      final todo2 = await _insertTask(db);

      // Fire both before awaiting either: the second must be rejected by
      // the in-flight guard even though state is still inactive while the
      // first call's DB writes are in progress.
      final first =
          container.read(focusModeProvider.notifier).startFocus(todo1.id);
      await expectLater(
        () => container.read(focusModeProvider.notifier).startFocus(todo2.id),
        throwsA(isA<StateError>()),
      );
      await first;

      final s = container.read(focusModeProvider);
      expect(s.activeTodoId, todo1.id,
          reason: 'the first start wins; the second must not overwrite it');
      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log!.taskId, todo1.id,
          reason: 'exactly one engagement TimeLog may be open');
    });

    test('concurrent startFocus for the same task defers to the first call',
        () async {
      final todo = await _insertTask(db);
      final notifier = container.read(focusModeProvider.notifier);

      // The duplicate must await the first call's in-flight transition, not
      // return immediately: an immediate return would complete `second`
      // before `first` (whose DB writes are still pending), letting callers
      // proceed before the engagement exists — and hiding the first call's
      // error if the transition fails.
      final order = <String>[];
      final first = notifier.startFocus(todo.id).then((_) {
        order.add('first');
      });
      final second = notifier.startFocus(todo.id).then((_) {
        order.add('second');
      });
      await Future.wait([first, second]);

      expect(order, ['first', 'second'],
          reason: 'the duplicate completes with (not before) the original');

      final s = container.read(focusModeProvider);
      expect(s.activeTodoId, todo.id);
      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log!.taskId, todo.id);
    });

    test(
        'opens an ad-hoc TimeLog when no open focus session exists '
        '(ADR-0005: engagement is independent of FocusSession)', () async {
      final todo = await _insertTask(db);
      // No session opened — engagement must not be gated on one.
      await container.read(focusModeProvider.notifier).startFocus(todo.id);

      final s = container.read(focusModeProvider);
      expect(s.activeTodoId, todo.id);
      expect(s.isActive, isTrue);

      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log, isNotNull);
      expect(log!.taskId, todo.id);
      expect(log.focusSessionId, isNull,
          reason: 'ad-hoc engagement carries a null session FK');
    });

    test('endFocus closes the ad-hoc TimeLog when no session exists',
        () async {
      final todo = await _insertTask(db);
      await container.read(focusModeProvider.notifier).startFocus(todo.id);

      await container.read(focusModeProvider.notifier).endFocus();

      final s = container.read(focusModeProvider);
      expect(s.isActive, isFalse);
      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log, isNull);
    });

    test(
        'attributes the TimeLog to the open session when engaging an '
        'off-Plan task (Focus may point off-Plan, CONTEXT.md § Engagement)',
        () async {
      final planned = await _insertTask(db);
      final offPlan = await _insertTask(db);
      await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [planned.id]);

      await container.read(focusModeProvider.notifier).startFocus(offPlan.id);

      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log, isNotNull);
      expect(log!.taskId, offPlan.id);

      final session = await db.focusSessionDao.getActiveSession();
      expect(log.focusSessionId, session?.id,
          reason: 'a session open at engagement time attributes the TimeLog');
      expect(session?.currentTaskId, offPlan.id,
          reason: 'the Focus pointer may reference an off-Plan Outcome');
    });

    test('endFocus clears provider state and closes time log', () async {
      final todo = await _insertTask(db);
      await db.focusSessionDao.openSession(userId: _userId, taskIds: [todo.id]);
      await container.read(focusModeProvider.notifier).startFocus(todo.id);

      await container.read(focusModeProvider.notifier).endFocus();

      final s = container.read(focusModeProvider);
      expect(s.isActive, isFalse);
      expect(s.sessionStart, isNull);

      // Time log must be closed.
      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log, isNull);

      // Session's current_task_id must be cleared.
      final session = await db.focusSessionDao.getActiveSession();
      expect(session?.currentTaskId, isNull);
    });

    test(
        'endFocus ends the engagement while the Outcome still owns it',
        () async {
      final todo = await _insertTask(db);
      final notifier = container.read(focusModeProvider.notifier);
      await notifier.startFocus(todo.id);

      await notifier.endFocus(expectedTodoId: todo.id);

      expect(container.read(focusModeProvider).activeTodoId, isNull);
      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log, isNull, reason: 'the stint of the ended engagement closes');
    });

    test(
        'endFocus leaves an engagement another Outcome owns alone', () async {
      final first = await _insertTask(db);
      final second = await _insertTask(db);
      final notifier = container.read(focusModeProvider.notifier);

      await notifier.startFocus(first.id);
      // Another Outcome takes the engagement over while the first Outcome's
      // Done is still running.
      await notifier.advanceTo(second.id);

      await notifier.endFocus(expectedTodoId: first.id);

      expect(container.read(focusModeProvider).activeTodoId, second.id,
          reason: 'the engagement another Outcome owns must not be ended');
      final log = await db.timeLogDao.watchActiveLog().first;
      expect(log!.taskId, second.id,
          reason: "the new engagement's stint stays open");
    });

    test(
        'endFocus leaves a newer engagement alone when the takeover lands '
        'while the session read is pending', () async {
      final first = await _insertTask(db);
      final second = await _insertTask(db);
      final notifier = container.read(focusModeProvider.notifier);

      await notifier.startFocus(first.id);

      // Another Outcome takes the engagement over while the first Outcome's
      // Done is still running: the takeover lands between endFocus's owner
      // check and its write.
      await db.timeLogDao.closeLog(taskId: first.id);
      await db.timeLogDao.openLog(
        taskId: second.id,
        userId: _userId,
        now: DateTime.now(),
      );
      final ending = notifier.endFocus(expectedTodoId: first.id);
      notifier.resumeFrom(second.id, DateTime.now());
      await ending;

      expect(container.read(focusModeProvider).activeTodoId, second.id,
          reason: 'the engagement another Outcome owns must not be ended');
      final log = await db.timeLogDao.getActiveLog();
      expect(log?.taskId, second.id,
          reason: "the new engagement's stint stays open");
    });
  });
}
