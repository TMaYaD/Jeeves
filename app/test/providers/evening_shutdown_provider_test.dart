/// Tests for [EveningShutdownNotifier] and the stream providers that drive
/// the shutdown ritual UI. Exercises the rewired surface that sits on top of
/// [FocusSessionDao] (post-#185).
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/sublist_choice.dart';
import 'package:jeeves/models/habit_commitment.dart' show habitDayKey;
import 'package:jeeves/models/time_choice.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/current_action_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/providers/place_hours_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart'
    show shutdownThenPlanProvider;
import 'package:jeeves/services/notification_service.dart';
import '../test_helpers.dart';

// Must match currentUserIdProvider.build() default so the notifier finds tasks.
const _uid = 'local';

ProviderContainer _container(GtdDatabase db) => ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
      ],
    );

/// As [_container], but with the Settlement stream under the test's control so
/// it can hold the map back while the review-surface stream emits.
ProviderContainer _containerWithSettlements(
  GtdDatabase db,
  Stream<Map<String, SessionSettlement>> settlements,
) =>
    ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        performanceSettlementsProvider.overrideWith((_) => settlements),
      ],
    );

Future<String> _insertTodo(
  GtdDatabase db, {
  required String id,
  String? doneAt,
  String intent = 'next',
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Task $id'),
        intent: Value(intent),
        doneAt: Value(doneAt),
        userId: const Value(_uid),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  return id;
}

Future<String> _openSessionWith(
  GtdDatabase db,
  List<String> taskIds,
) =>
    db.focusSessionDao.openSession(userId: _uid, taskIds: taskIds);

final _settledAt = DateTime.utc(2026, 5, 1, 10);

/// Stages the two facts that make [taskId] **Settled** under arm (b): an Action
/// of the Outcome completed inside [sessionId] (evidenced by a
/// session-attributed TimeLog naming it), and a re-clarification stamp at or
/// after that completion.
Future<void> _settleInSession(
  GtdDatabase db, {
  required String sessionId,
  required String taskId,
}) async {
  await db.into(db.actions).insert(ActionsCompanion(
        id: Value('act-$taskId'),
        outcomeId: Value(taskId),
        userId: const Value(_uid),
        actionText: const Value('the finished move'),
        role: const Value('done'),
        doneAt: Value(_settledAt),
        createdAt: Value(_settledAt.subtract(const Duration(hours: 1))),
      ));
  await db.into(db.timeLogs).insert(TimeLogsCompanion(
        id: Value('tl-act-$taskId'),
        userId: const Value(_uid),
        taskId: Value(taskId),
        actionId: Value('act-$taskId'),
        startedAt: Value(
            _settledAt.subtract(const Duration(minutes: 25)).toIso8601String()),
        endedAt: Value(_settledAt.toIso8601String()),
        focusSessionId: Value(sessionId),
      ));
  await (db.update(db.todos)..where((t) => t.id.equals(taskId))).write(
    TodosCompanion(
      lastClarifiedAt: Value(_settledAt.add(const Duration(seconds: 5))),
    ),
  );
}

/// Gives [taskId] a current Action, so it buckets as `next`.
Future<void> _seedNextMove(GtdDatabase db, String taskId) =>
    db.into(db.actions).insert(ActionsCompanion(
          id: Value('cur-$taskId'),
          outcomeId: Value(taskId),
          userId: const Value(_uid),
          actionText: const Value('the next move'),
          role: const Value('current'),
          createdAt: Value(_settledAt.add(const Duration(minutes: 1))),
        ));

/// Gives [taskId] a person Tag and no current Action, so it buckets as
/// `waitingFor`.
Future<void> _delegate(GtdDatabase db, String taskId) async {
  await db.into(db.tags).insert(
        const TagsCompanion(
          id: Value('tag-person'),
          name: Value('Trixy'),
          type: Value('person'),
          userId: Value(_uid),
        ),
        mode: InsertMode.insertOrReplace,
      );
  await db.into(db.todoTags).insert(TodoTagsCompanion(
        id: Value('tt-$taskId'),
        todoId: Value(taskId),
        tagId: const Value('tag-person'),
        userId: const Value(_uid),
      ));
}

const _rivalSessionId = 'rival';
final _rivalStartedAt = DateTime.utc(2026, 5, 2, 9);

/// Lands an open FocusSession the way a pull lands one: straight into the
/// table, past `openSession`'s guard — which is the *sole* enforcement of the
/// single-open-session invariant (ADR-0020), so two open rows is a reachable
/// state rather than a contrived one.
Future<void> _projectOpenSession(
  GtdDatabase db, {
  required String id,
  required DateTime startedAt,
}) =>
    db.into(db.focusSessions).insert(FocusSessionsCompanion(
          id: Value(id),
          userId: const Value(_uid),
          startedAt: Value(startedAt.toUtc().toIso8601String()),
          endedAt: const Value(null),
        ));

/// The active-session read fails, so the rule's third source is an error.
class _SessionReadFailed implements Exception {
  const _SessionReadFailed();
}

/// A preference store that refuses the first write it is given.
///
/// The completion preference is written after the review is committed, so a
/// store that refuses it stands for a failure that lands between the two.
class _RefusesFirstWritePreferences extends SyncedPreferencesNotifier {
  bool _refusesNext = true;

  @override
  Future<SyncedPreferences> build() async => const SyncedPreferences({});

  @override
  Future<void> set(String key, dynamic value) async {
    if (_refusesNext) {
      _refusesNext = false;
      throw StateError('the preference store refused the write');
    }
    await super.set(key, value);
  }
}

/// Makes the active-session winner change *between* two awaits, deterministically.
///
/// `closeDay` picks the session to close, then reads the Settlements it will
/// commit. Between those two reads a pull can land a rival open session with a
/// later `started_at`, which wins every subsequent active-session read. Wall
/// clock cannot schedule a write into that window; intercepting the executor
/// can — the write lands the moment the active-session read answers, and
/// nothing else about the database is faked.
class _RivalSessionInGap extends QueryInterceptor {
  _RivalSessionInGap(this.landRival);

  /// Projects the rival session row. Runs at most once.
  final Future<void> Function() landRival;

  /// Set immediately before the call under test: the fixture's own reads of
  /// `focus_sessions` must not spend the fault.
  bool armed = false;

  /// How many times the rival actually landed, so a test can assert the gap was
  /// reached rather than passing because the interleave never happened.
  int firedCount = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    // The active-session read is the one select that names focus_sessions
    // without joining todos; the Settlement read that follows names both.
    if (armed &&
        statement.contains('focus_sessions') &&
        !statement.contains('todos')) {
      armed = false;
      firedCount++;
      await landRival();
    }
    return rows;
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('EveningShutdownNotifier', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    // ---- Step navigation -----------------------------------------------------

    test('starts at step 0', () {
      final state = container.read(eveningShutdownProvider);
      expect(state.currentStep, equals(0));
    });

    test('advanceStep increments currentStep', () {
      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.advanceStep();
      expect(container.read(eveningShutdownProvider).currentStep, equals(1));
    });

    test('advanceStep clamps at max step', () {
      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.goToStep(2); // at max
      notifier.advanceStep(); // try to go beyond
      expect(container.read(eveningShutdownProvider).currentStep, equals(2));
    });

    test('goToStep sets step directly', () {
      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.goToStep(2);
      expect(container.read(eveningShutdownProvider).currentStep, equals(2));
    });

    // ---- closeDay ------------------------------------------------------------

    test('closeDay persists completion date to SharedPreferences', () async {
      await _openSessionWith(db, []);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.closeDay();

      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString('shutdown_ritual_completed_date');
      expect(stored, isNotNull);
    });

    test('closeDay resets step to 0', () async {
      await _openSessionWith(db, []);

      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.goToStep(2);
      await notifier.closeDay();
      expect(container.read(eveningShutdownProvider).currentStep, equals(0));
    });

    test('closeDay closes the active focus session', () async {
      final sessionId = await _openSessionWith(db, []);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.closeDay();

      final session = await db.focusSessionDao.getActiveSession();
      expect(session, isNull,
          reason: 'closeDay should close the open session');

      final closed = await (db.select(db.focusSessions)
            ..where((s) => s.id.equals(sessionId)))
          .getSingle();
      expect(closed.endedAt, isNotNull);
    });

    test('closeDay tolerates running with no active session', () async {
      // No session opened; closeDay should still complete without throwing
      // (e.g. the shutdown-time notification is tapped with no session open).
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.closeDay();
      // No assertion — the absence of an exception is the contract.
    });

    // Disposition recording (rollover/leave/maybe) is covered by the
    // "Unfinished snapshot navigation" group below, which asserts both the
    // recorded disposition and the index advance for each of the three verbs.

    // ---- closeDay end-to-end with dispositions -------------------------------

    test('closeDay seeds rollover task ids for tomorrow\'s session', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.rolloverTask('t1');
      notifier.returnToNext('t2');
      await notifier.closeDay();

      final rolloverIds =
          await db.focusSessionDao.getLastClosedSessionRolloverTaskIds();
      expect(rolloverIds, contains('t1'));
      expect(rolloverIds, isNot(contains('t2')));
    });

    test('closeDay flips intent to "maybe" for deferred tasks', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.deferTask('t1');
      await notifier.closeDay();

      final after = await (db.select(db.todos)
            ..where((t) => t.id.equals('t1')))
          .getSingle();
      expect(after.intent, equals('maybe'));
    });

    Future<void> insertSublist(String id) => db.tagDao.upsertTag(
          TagsCompanion(
            id: Value(id),
            name: Value(id),
            type: const Value('sublist'),
            userId: const Value(_uid),
          ),
        );

    test('closeDay files a deferred Outcome in the held Sublist', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);
      await insertSublist('books');

      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.deferTask('t1', sublist: const SublistChoice.sublist('books'));
      expect(await db.tagDao.sublistOfOutcomes({'t1'}), isEmpty);
      await notifier.closeDay();

      expect((await db.todoDao.getTodo('t1'))?.intent, 'maybe');
      expect(await db.tagDao.sublistOfOutcomes({'t1'}), {'t1': 'books'});
    });

    test('closeDay lands the Outcome in the default list when the held Sublist '
        'has gone', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);
      await insertSublist('books');
      await db.tagDao.setSublistOfOutcome('t1', _uid, 'books');

      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.deferTask('t1', sublist: const SublistChoice.sublist('gone'));
      await notifier.closeDay();

      expect((await db.todoDao.getTodo('t1'))?.intent, 'maybe');
      expect(await db.tagDao.sublistOfOutcomes({'t1'}), isEmpty);
    });

    test('Roll Over after a held Someday drops the held Sublist', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);
      await insertSublist('books');

      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.deferTask('t1', sublist: const SublistChoice.sublist('books'));
      notifier.rolloverTask('t1');
      expect(
        container.read(eveningShutdownProvider).heldSublistByOutcomeId,
        isEmpty,
      );
      await notifier.closeDay();

      expect((await db.todoDao.getTodo('t1'))?.intent, 'next');
      expect(await db.tagDao.sublistOfOutcomes({'t1'}), isEmpty);
    });

    test('closeDay does NOT mutate intent for "leave" disposition', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.returnToNext('t1');
      await notifier.closeDay();

      final after = await (db.select(db.todos)
            ..where((t) => t.id.equals('t1')))
          .getSingle();
      expect(after.intent, equals('next'),
          reason: 'leave-dispositioned tasks remain in Next');
    });

    // ---- Stream providers ----------------------------------------------------

    test(
        'sessionSettlementGroupsProvider groups the day\'s Settled Outcomes '
        'and omits the empty buckets', () async {
      await _insertTodo(db,
          id: 't_done',
          doneAt: DateTime.now().toUtc().toIso8601String());
      await _insertTodo(db, id: 't_open');
      await _openSessionWith(db, ['t_done', 't_open']);

      // Sanity: DAO stream emits as expected.
      final raw = await db.focusSessionDao
          .watchActiveSessionTasks()
          .first
          .timeout(const Duration(seconds: 5));
      expect(raw.map((t) => t.id), containsAll(['t_done', 't_open']));

      // Subscribe explicitly so the StreamProvider has a listener.
      final sub = container.listen(sessionSettlementGroupsProvider, (_, _) {});
      final groups = await container
          .read(sessionSettlementGroupsProvider.future)
          .timeout(const Duration(seconds: 5));
      sub.close();
      expect(groups.keys, equals([SessionSettlement.done]),
          reason: 'only the completed group has members');
      expect(groups[SessionSettlement.done]!.map((t) => t.id), ['t_done']);
    });

    test(
        'unfinishedSelectedTodayProvider hides tasks once a disposition is recorded',
        () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _openSessionWith(db, ['t1', 't2']);

      // Hold an active listener so the StreamProvider stays subscribed
      // across the dispositions change below; without a listener, the
      // provider can dispose between reads.
      final sub = container.listen<AsyncValue<List<Todo>>>(
          unfinishedSelectedTodayProvider, (_, _) {});

      final before = await container
          .read(unfinishedSelectedTodayProvider.future)
          .timeout(const Duration(seconds: 5));
      expect(before.map((t) => t.id), containsAll(['t1', 't2']));

      container.read(eveningShutdownProvider.notifier).rolloverTask('t1');

      final after = await container
          .read(unfinishedSelectedTodayProvider.future)
          .timeout(const Duration(seconds: 5));
      sub.close();
      expect(after.map((t) => t.id), equals(['t2']));
    });

    test(
        'unfinishedSelectedTodayProvider surfaces an off-Plan engaged Outcome '
        'and closeDay persists its disposition (issue #418)', () async {
      await _insertTodo(db, id: 'plan1'); // Plan member
      await _insertTodo(db, id: 'off1'); // off-Plan engaged
      final sessionId = await _openSessionWith(db, ['plan1']);
      // Off-Plan engagement: a TimeLog against the session, no Plan row.
      await db.into(db.timeLogs).insert(TimeLogsCompanion(
            id: const Value('tl-off1'),
            userId: const Value(_uid),
            taskId: const Value('off1'),
            startedAt: Value(DateTime.now().toUtc().toIso8601String()),
            focusSessionId: Value(sessionId),
          ));

      final sub = container.listen<AsyncValue<List<Todo>>>(
          unfinishedSelectedTodayProvider, (_, _) {});
      final surfaced = await container
          .read(unfinishedSelectedTodayProvider.future)
          .timeout(const Duration(seconds: 5));
      expect(surfaced.map((t) => t.id), containsAll(['plan1', 'off1']),
          reason: 'the off-Plan engaged Outcome must appear in Review.');

      // Disposition the off-Plan Outcome and close the ritual.
      container.read(eveningShutdownProvider.notifier).rolloverTask('off1');
      container.read(eveningShutdownProvider.notifier).returnToNext('plan1');
      sub.close();
      await container.read(eveningShutdownProvider.notifier).closeDay();

      // The off-Plan rollover is durably stored and pre-selects next time.
      final rollover =
          await db.focusSessionDao.getLastClosedSessionRolloverTaskIds();
      expect(rollover, contains('off1'));
    });
  });

  // ---------------------------------------------------------------------------
  // Settlement consumption (#694)
  // ---------------------------------------------------------------------------

  group('Evening Shutdown consumes the Settlement signal', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    /// A session where one Outcome settled into each bucket, plus one the user
    /// never touched.
    Future<String> stageOneOfEach() async {
      await _insertTodo(db,
          id: 'done1', doneAt: DateTime.now().toUtc().toIso8601String());
      await _insertTodo(db, id: 'next1');
      await _insertTodo(db, id: 'wait1');
      await _insertTodo(db, id: 'some1', intent: 'maybe');
      await _insertTodo(db, id: 'open1');
      final sessionId = await _openSessionWith(
          db, ['done1', 'next1', 'wait1', 'some1', 'open1']);

      await _settleInSession(db, sessionId: sessionId, taskId: 'next1');
      await _seedNextMove(db, 'next1');
      await _settleInSession(db, sessionId: sessionId, taskId: 'wait1');
      await _delegate(db, 'wait1');
      await _settleInSession(db, sessionId: sessionId, taskId: 'some1');
      return sessionId;
    }

    test('the summary groups every Settled Outcome, in render order (AC1–AC3)',
        () async {
      await stageOneOfEach();

      final sub = container.listen(sessionSettlementGroupsProvider, (_, _) {});
      final groups = await container
          .read(sessionSettlementGroupsProvider.future)
          .timeout(const Duration(seconds: 5));
      sub.close();

      expect(groups.keys, orderedEquals(sessionSettlementRenderOrder));
      expect(groups[SessionSettlement.done]!.map((t) => t.id), ['done1']);
      expect(groups[SessionSettlement.next]!.map((t) => t.id), ['next1']);
      expect(groups[SessionSettlement.waitingFor]!.map((t) => t.id), ['wait1']);
      expect(groups[SessionSettlement.someday]!.map((t) => t.id), ['some1']);
      expect(
        groups.values.expand((g) => g).map((t) => t.id),
        isNot(contains('open1')),
        reason: 'an untouched Outcome settled nothing',
      );
    });

    test(
        'neither consumer reads a not-yet-emitted settlement map as '
        '"nothing Settled"', () async {
      await stageOneOfEach();

      // A settlement stream this test controls, so the review-surface stream
      // can emit first — the ordering the two independent Drift watches make
      // reachable in the app.
      final settlements =
          StreamController<Map<String, SessionSettlement>>.broadcast();
      addTearDown(settlements.close);
      final gated = _containerWithSettlements(db, settlements.stream);
      addTearDown(gated.dispose);

      final groupsSub = gated.listen(sessionSettlementGroupsProvider, (_, _) {});
      final unfinishedSub = gated.listen<AsyncValue<List<Todo>>>(
          unfinishedSelectedTodayProvider, (_, _) {});
      // The review surface is ready and would emit; only the settlement map
      // is outstanding.
      await db.focusSessionDao
          .watchActiveSessionReviewSurface()
          .first
          .timeout(const Duration(seconds: 5));
      await pumpEventQueue();

      expect(
        gated.read(sessionSettlementGroupsProvider).hasValue,
        isFalse,
        reason: 'an empty-groups AsyncData renders "nothing resolved today" '
            'over a day that resolved four things',
      );
      expect(
        gated.read(unfinishedSelectedTodayProvider).hasValue,
        isFalse,
        reason: 'a first emission here counts every Settled Outcome as '
            'unfinished work',
      );

      settlements.add(await db.focusSessionDao.getActiveSessionSettlements());

      final groups = await gated
          .read(sessionSettlementGroupsProvider.future)
          .timeout(const Duration(seconds: 5));
      expect(groups.keys, orderedEquals(sessionSettlementRenderOrder));
      final unfinished = await gated
          .read(unfinishedSelectedTodayProvider.future)
          .timeout(const Duration(seconds: 5));
      expect(unfinished.map((t) => t.id), ['open1']);

      groupsSub.close();
      unfinishedSub.close();
    });

    test('the disposition step only presents unhandled work (AC4/AC5)',
        () async {
      await stageOneOfEach();

      final sub = container.listen<AsyncValue<List<Todo>>>(
          unfinishedSelectedTodayProvider, (_, _) {});
      final unfinished = await container
          .read(unfinishedSelectedTodayProvider.future)
          .timeout(const Duration(seconds: 5));
      sub.close();

      expect(unfinished.map((t) => t.id), ['open1']);
    });

    test('loadUnfinishedSnapshot — the list the step actually iterates — '
        'excludes Settled Outcomes', () async {
      await stageOneOfEach();

      await container
          .read(eveningShutdownProvider.notifier)
          .loadUnfinishedSnapshot();

      expect(
        container
            .read(eveningShutdownProvider)
            .unfinishedNav
            .items!
            .map((t) => t.id),
        ['open1'],
      );
    });

    test(
        'closeDay mints the implicit Dispositions: next → rollover, '
        'waitingFor / someday → leave', () async {
      final sessionId = await stageOneOfEach();

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.returnToNext('open1');
      await notifier.closeDay();

      final rollover =
          await db.focusSessionDao.getLastClosedSessionRolloverTaskIds();
      expect(rollover, ['next1'],
          reason: '"more work later" is what tomorrow expects to see');

      final planRows = await (db.select(db.focusSessionTasks)
            ..where((fst) => fst.focusSessionId.equals(sessionId)))
          .get();
      final byTask = {for (final r in planRows) r.taskId: r.disposition};
      expect(byTask['next1'], 'rollover');
      expect(byTask['wait1'], 'leave');
      expect(byTask['some1'], 'leave');
    });

    test(
        'a done-Settled Outcome gets no Disposition in either home',
        () async {
      final sessionId = await stageOneOfEach();

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.returnToNext('open1');
      await notifier.closeDay();

      final planRow = await (db.select(db.focusSessionTasks)
            ..where((fst) =>
                fst.focusSessionId.equals(sessionId) &
                fst.taskId.equals('done1')))
          .getSingle();
      expect(planRow.disposition, isNull,
          reason: 'Completed Outcomes need no Disposition (CONTEXT.md)');

      final offPlan = await (db.select(db.focusSessionDispositions)
            ..where((d) => d.taskId.equals('done1')))
          .get();
      expect(offPlan, isEmpty);
    });

    test(
        'a someday-Settled Outcome takes `leave`, not `maybe` — its Intent was '
        'already set by the verdict and must not be re-stamped at close time',
        () async {
      await _insertTodo(db, id: 'some1', intent: 'maybe');
      final sessionId = await _openSessionWith(db, ['some1']);
      await _settleInSession(db, sessionId: sessionId, taskId: 'some1');
      final stampBefore = (await db.todoDao.getTodo('some1'))!.lastClarifiedAt;

      await container.read(eveningShutdownProvider.notifier).closeDay();

      final after = await db.todoDao.getTodo('some1');
      expect(after!.intent, 'maybe');
      expect(after.lastClarifiedAt, stampBefore,
          reason: 'the stamp belongs to the moment the user decided');
    });

    test('an off-Plan Settled Outcome lands its Disposition in the second '
        'home and still rolls over', () async {
      await _insertTodo(db, id: 'plan1');
      await _insertTodo(db, id: 'off1');
      final sessionId = await _openSessionWith(db, ['plan1']);
      await _settleInSession(db, sessionId: sessionId, taskId: 'off1');
      await _seedNextMove(db, 'off1');

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.returnToNext('plan1');
      await notifier.closeDay();

      final offPlan = await (db.select(db.focusSessionDispositions)
            ..where((d) => d.taskId.equals('off1')))
          .getSingle();
      expect(offPlan.disposition, 'rollover');
      expect(offPlan.focusSessionId, sessionId);
      expect(
        await db.focusSessionDao.getLastClosedSessionRolloverTaskIds(),
        contains('off1'),
      );
    });

    test('an explicit tap beats the implied Disposition', () async {
      await _insertTodo(db, id: 'next1');
      final sessionId = await _openSessionWith(db, ['next1']);
      await _settleInSession(db, sessionId: sessionId, taskId: 'next1');
      await _seedNextMove(db, 'next1');

      // The user reaches it anyway (it settled after the snapshot froze) and
      // chooses Someday. Their choice must win.
      final notifier = container.read(eveningShutdownProvider.notifier);
      notifier.deferTask('next1');
      await notifier.closeDay();

      expect(await db.focusSessionDao.getLastClosedSessionRolloverTaskIds(),
          isEmpty);
      final row = await db.todoDao.getTodo('next1');
      expect(row!.intent, 'maybe');
    });

    test('a second closeDay writes nothing — there is no open session left',
        () async {
      await _insertTodo(db, id: 'next1');
      final sessionId = await _openSessionWith(db, ['next1']);
      await _settleInSession(db, sessionId: sessionId, taskId: 'next1');
      await _seedNextMove(db, 'next1');

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.closeDay();
      final after = await db.select(db.focusSessionTasks).get();

      await notifier.closeDay();
      expect(await db.select(db.focusSessionTasks).get(), equals(after));
      expect(await db.select(db.focusSessionDispositions).get(), isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  // Held off-Plan time
  // ---------------------------------------------------------------------------

  group('Held off-Plan time', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    /// An Outcome off the Plan, with a current Action to hold the time.
    Future<Todo> offPlanOutcome(String id) async {
      await _insertTodo(db, id: id);
      await _seedNextMove(db, id);
      return (await db.todoDao.getTodo(id))!;
    }

    /// The local calendar day the session started on — the day
    /// [EveningShutdownNotifier.closeAfterAllDone] is given.
    ///
    /// The closing day is the session's own day, not the wall clock's: a
    /// session that opened at 23:59 and a close that runs at 00:01 are the
    /// same day's work, and the wall clock would call them two.
    Future<String> closingDayOfSession(String sessionId) async {
      final session = await db.focusSessionDao.getSessionById(sessionId);
      return habitDayKey(DateTime.parse(session!.startedAt).toLocal());
    }

    test('holding time on an Outcome sums the minutes', () async {
      final notifier = container.read(eveningShutdownProvider.notifier);
      final outcome = await offPlanOutcome('X');

      await notifier.holdOffPlanTime(outcome, 30);
      await notifier.holdOffPlanTime(outcome, 15);

      final held = container.read(eveningShutdownProvider).heldOffPlanTimes;
      expect(held['X']!.minutes, 45);
      expect(held['X']!.outcome.id, 'X');
    });

    test('holding time of no minutes is ignored', () async {
      final notifier = container.read(eveningShutdownProvider.notifier);
      final outcome = await offPlanOutcome('X');

      await notifier.holdOffPlanTime(outcome, 0);

      expect(container.read(eveningShutdownProvider).heldOffPlanTimes, isEmpty);
    });

    test('removing an entry drops it', () async {
      final notifier = container.read(eveningShutdownProvider.notifier);
      final outcome = await offPlanOutcome('X');
      await notifier.holdOffPlanTime(outcome, 30);

      notifier.removeOffPlanTime('X');

      expect(container.read(eveningShutdownProvider).heldOffPlanTimes, isEmpty);
    });

    test('a new session resets the question', () async {
      await _insertTodo(db, id: 'X');
      final notifier = container.read(eveningShutdownProvider.notifier);
      await _openSessionWith(db, []);
      await notifier.markStarted();
      notifier.finishAnythingElseStep();
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);
      expect(container.read(eveningShutdownProvider).anythingElseStepDone, isTrue);
      expect(container.read(eveningShutdownProvider).heldOffPlanTimes,
          hasLength(1));

      // A different session is a new performance: the question is owed again.
      // The session that was open closed without this device's Close Day, so
      // the time the user stated belongs to that day and must not be written
      // on the next one.
      await db.focusSessionDao.closeSession(
          sessionId: (await db.focusSessionDao.getActiveSession())!.id);
      await _openSessionWith(db, []);
      await notifier.markStarted();

      expect(container.read(eveningShutdownProvider).anythingElseStepDone, isFalse);
      expect(container.read(eveningShutdownProvider).heldOffPlanTimes, isEmpty);
    });

    test('closeDay writes the held entries as closed stints, and resets the '
        'state', () async {
      await _insertTodo(db, id: 'X');
      await _seedNextMove(db, 'X');
      final sessionId = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      await notifier.closeDay();

      final logs = await db.select(db.timeLogs).get();
      expect(logs, hasLength(1));
      expect(logs.single.taskId, 'X');
      expect(logs.single.focusSessionId, sessionId);
      final started = DateTime.parse(logs.single.startedAt);
      final ended = DateTime.parse(logs.single.endedAt!);
      expect(ended.difference(started), const Duration(minutes: 30));

      final state = container.read(eveningShutdownProvider);
      expect(state.heldOffPlanTimes, isEmpty);
      expect(state.anythingElseStepDone, isFalse);
    });

    test('closeAfterAllDone with no held entries closes the session', () async {
      final sessionId = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);

      final closingDay = await closingDayOfSession(sessionId);
      final result = await notifier.closeAfterAllDone(closingDay);
      expect(result.closed, isTrue);
      expect(result.unsavedDurations, isEmpty);
      expect(await db.focusSessionDao.getActiveSession(), isNull);
    });

    test('closeAfterAllDone with held entries and an all-done surface closes '
        'and writes', () async {
      await _insertTodo(db, id: 'X');
      await _seedNextMove(db, 'X');
      await _insertTodo(db, id: 'A', doneAt: DateTime.now().toIso8601String());
      final sessionId = await _openSessionWith(db, ['A']);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      final closingDay = await closingDayOfSession(sessionId);
      final result = await notifier.closeAfterAllDone(closingDay);
      expect(result.closed, isTrue);
      expect(result.unsavedDurations, isEmpty);
      expect(await db.focusSessionDao.getActiveSession(), isNull);

      final logs = await db.select(db.timeLogs).get();
      expect(logs, hasLength(1));
      expect(logs.single.taskId, 'X');
      expect(logs.single.focusSessionId, sessionId);
    });

    test('closeAfterAllDone names the Outcomes whose stated minutes were not '
        'written', () async {
      // The Outcome was thrown away before the close, so the minutes the
      // user stated have nowhere to go: the day closes, and the Outcome is
      // named so the user learns it.
      await _insertTodo(db, id: 'X', intent: 'trash');
      await _seedNextMove(db, 'X');
      final sessionId = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      final closingDay = await closingDayOfSession(sessionId);
      final result = await notifier.closeAfterAllDone(closingDay);

      expect(result.closed, isTrue);
      expect(result.unsavedDurations.keys, ['X']);
      expect(result.unsavedDurations['X'], 'Task X');
      expect(await db.select(db.timeLogs).get(), isEmpty);
    });

    test('closeAfterAllDone with held entries and an unfinished surface '
        'refuses, writes nothing and keeps the entries', () async {
      await _insertTodo(db, id: 'X');
      await _seedNextMove(db, 'X');
      await _insertTodo(db, id: 'A');
      final sessionId = await _openSessionWith(db, ['A']);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      final closingDay = await closingDayOfSession(sessionId);
      final result = await notifier.closeAfterAllDone(closingDay);
      expect(result.closed, isFalse);
      expect(await db.focusSessionDao.getActiveSession(), isNotNull);
      expect(await db.select(db.timeLogs).get(), isEmpty);
      expect(
          container.read(eveningShutdownProvider).heldOffPlanTimes['X']!.minutes,
          30);
    });

    test('the held time is written against the session it was stated in, not a '
        'newer one', () async {
      await _insertTodo(db, id: 'X');
      await _seedNextMove(db, 'X');
      final sessionId = await db.focusSessionDao.openSession(
        userId: _uid,
        taskIds: [],
        now: DateTime.utc(2026, 5, 1, 9),
      );
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.markStarted();
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      // A newer session lands through sync while the ritual is open: from
      // here on it wins every active-session read.
      await _projectOpenSession(
        db,
        id: _rivalSessionId,
        startedAt: _rivalStartedAt,
      );

      await notifier.closeDay();

      final logs = await db.select(db.timeLogs).get();
      expect(logs, hasLength(1));
      expect(logs.single.focusSessionId, sessionId,
          reason: 'the stint is the work of the session it was stated in');
      expect((await db.focusSessionDao.getSessionById(sessionId))!.endedAt,
          isNotNull,
          reason: 'the session the ritual reviewed is the one that closed');
      expect((await db.focusSessionDao.getSessionById(_rivalSessionId))!.endedAt,
          isNull,
          reason: 'a session this ritual never reviewed is left open');
    });

    test('a stint with nowhere to go keeps the entries and the session open',
        () async {
      // An Outcome with no Action and no title: there is nothing to put the
      // minutes on, and none can be minted for it.
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('X'),
            title: const Value(''),
            intent: const Value('next'),
            userId: const Value(_uid),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      final sessionId = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      await expectLater(
        notifier.closeDay(),
        throwsA(isA<ManualTimeLogRefused>()),
      );

      final session = await db.focusSessionDao.getSessionById(sessionId);
      expect(session!.endedAt, isNull,
          reason: 'the close rolled back: the session is still open');
      expect(await db.select(db.timeLogs).get(), isEmpty);
      expect(
          container.read(eveningShutdownProvider).heldOffPlanTimes['X']!.minutes,
          30,
          reason: 'the minutes the user stated stay held');
    });

    test('closeAfterAllDone closes the session whose surface it checked, not a '
        'newer one', () async {
      await _insertTodo(db, id: 'X');
      await _seedNextMove(db, 'X');
      await _insertTodo(db, id: 'A', doneAt: DateTime.now().toIso8601String());
      final sessionId = await db.focusSessionDao.openSession(
        userId: _uid,
        taskIds: ['A'],
        now: DateTime.utc(2026, 5, 1, 9),
      );
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.markStarted();
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      // A newer session lands through sync while the ritual is open.
      await _projectOpenSession(
        db,
        id: _rivalSessionId,
        startedAt: _rivalStartedAt,
      );

      final closingDay = habitDayKey(DateTime.utc(2026, 5, 1, 9).toLocal());
      final result = await notifier.closeAfterAllDone(closingDay);
      expect(result.closed, isTrue);

      final logs = await db.select(db.timeLogs).get();
      expect(logs, hasLength(1));
      expect(logs.single.focusSessionId, sessionId,
          reason: 'the stint belongs to the session it was stated in');
      expect((await db.focusSessionDao.getSessionById(sessionId))!.endedAt,
          isNotNull,
          reason:
              'the session whose surface was checked is the one that closed');
      expect((await db.focusSessionDao.getSessionById(_rivalSessionId))!.endedAt,
          isNull,
          reason: 'the newer session was never reviewed here');
    });
  });

  // ---------------------------------------------------------------------------
  // The ritual reads its own session
  // ---------------------------------------------------------------------------

  group('The ritual reads its own session', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    /// Opens the ritual's own session, [startedAt] in the past so it is
    /// always older than the rival a pull lands later.
    Future<String> openRitualSession(List<String> taskIds) =>
        db.focusSessionDao.openSession(
          userId: _uid,
          taskIds: taskIds,
          now: DateTime.utc(2026, 5, 1, 9),
        );

    /// Lands a newer open session with [planTaskId] on its Plan, the way a
    /// pull lands one: straight into the tables, past `openSession`'s guard.
    /// From here on it wins every active-session read.
    Future<void> projectRivalSession(String planTaskId) async {
      await _projectOpenSession(
        db,
        id: _rivalSessionId,
        startedAt: _rivalStartedAt,
      );
      await db.into(db.focusSessionTasks).insert(FocusSessionTasksCompanion(
            focusSessionId: const Value(_rivalSessionId),
            taskId: Value(planTaskId),
            position: const Value(0),
            userId: const Value(_uid),
          ));
    }

    test('the picker leaves out the ritual\'s own Outcomes, not a newer '
        'session\'s', () async {
      await _insertTodo(db, id: 'P');
      await _insertTodo(db, id: 'R');
      await openRitualSession(['P']);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.markStarted();

      // A newer session lands through sync while the ritual is open.
      await projectRivalSession('R');

      final excluded = await notifier.reviewSurfaceOutcomeIds();
      expect(excluded, contains('P'),
          reason: 'the Outcome this ritual already reviewed is not offered '
              'again');
      expect(excluded, isNot(contains('R')),
          reason: 'the newer session was never reviewed here');
    });

    test('the unfinished snapshot is the ritual\'s own session\'s', () async {
      await _insertTodo(db, id: 'P');
      await _insertTodo(db, id: 'R');
      await openRitualSession(['P']);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.markStarted();
      await projectRivalSession('R');

      await notifier.loadUnfinishedSnapshot();

      final items = container.read(eveningShutdownProvider).unfinishedNav.items;
      expect(items?.map((t) => t.id), ['P'],
          reason: 'the ritual asks about its own session\'s open work');
    });

    test('the summary groups the ritual\'s own Settlements', () async {
      await _insertTodo(db, id: 'P');
      await _insertTodo(db, id: 'R');
      final sessionId = await openRitualSession(['P']);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.markStarted();
      await _settleInSession(db, sessionId: sessionId, taskId: 'P');
      await projectRivalSession('R');

      final sub = container.listen(sessionSettlementGroupsProvider, (_, _) {});
      final groups = await container
          .read(sessionSettlementGroupsProvider.future)
          .timeout(const Duration(seconds: 5));
      sub.close();

      expect(groups[SessionSettlement.next]!.map((t) => t.id), ['P'],
          reason: 'the summary describes the session the ritual reviewed');
      expect(groups.values.expand((g) => g).map((t) => t.id),
          isNot(contains('R')),
          reason: 'the newer session was never reviewed here');
    });
  });

  // ---------------------------------------------------------------------------
  // The session closes under the ritual
  // ---------------------------------------------------------------------------

  group('The session closes under the ritual', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('closeDay refuses, and the minutes the user stated stay held',
        () async {
      await _insertTodo(db, id: 'X');
      await _seedNextMove(db, 'X');
      final sessionId = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.markStarted();
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      // The session was closed on another device, or by a sync that brought
      // its close in, while the ritual was open here.
      await db.focusSessionDao.closeSession(sessionId: sessionId);

      await expectLater(
        notifier.closeDay(),
        throwsA(isA<SessionAlreadyClosed>()),
      );

      expect(await db.select(db.timeLogs).get(), isEmpty);
      expect(
        container.read(eveningShutdownProvider).heldOffPlanTimes['X']!.minutes,
        30,
        reason: 'the minutes the user stated stay held',
      );
    });

    test('closeAfterAllDone does not report a close that never happened',
        () async {
      await _insertTodo(db, id: 'X');
      await _seedNextMove(db, 'X');
      await _insertTodo(db, id: 'A', doneAt: DateTime.now().toIso8601String());
      final sessionId = await db.focusSessionDao.openSession(
        userId: _uid,
        taskIds: ['A'],
        now: DateTime.utc(2026, 5, 1, 9),
      );
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.markStarted();
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);

      // The session ended while the ritual was open here.
      await db.focusSessionDao.closeSession(sessionId: sessionId);

      final closingDay = habitDayKey(DateTime.utc(2026, 5, 1, 9).toLocal());
      await expectLater(
        notifier.closeAfterAllDone(closingDay),
        throwsA(isA<SessionAlreadyClosed>()),
        reason: 'a close that never happened is not a success',
      );
      expect(await db.select(db.timeLogs).get(), isEmpty);
      expect(
        container.read(eveningShutdownProvider).heldOffPlanTimes['X']!.minutes,
        30,
        reason: 'the minutes the user stated stay held',
      );
    });
  });

  // ---------------------------------------------------------------------------
  // closeDay commits against the session it selected
  // ---------------------------------------------------------------------------

  group('closeDay derives the implied Dispositions from the session it closes',
      () {
    late GtdDatabase db;
    late ProviderContainer container;
    late _RivalSessionInGap gap;

    setUp(() {
      gap = _RivalSessionInGap(() => _projectOpenSession(
            db,
            id: _rivalSessionId,
            startedAt: _rivalStartedAt,
          ));
      db = GtdDatabase(NativeDatabase.memory().interceptWith(gap));
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test(
        'a rival session winning the active-session race mid-close changes '
        'nothing about what is committed', () async {
      // On the closing session's Plan and Settled *in it* — so it owes an
      // implied `rollover`, the record tomorrow's pre-selection reads.
      await _insertTodo(db, id: 'mine');
      // Also on the closing session's Plan — so a Disposition for it would be
      // accepted by the Review-surface filter — but its only settlement
      // evidence belongs to the rival session. The closing session never saw
      // it resolve, so it must take no implied Disposition here.
      //
      // The rival session Settles it as `next`, so its Settlement would mint
      // a `rollover` — a Disposition the sweep never writes. A rival
      // Settlement that implied `leave` would be indistinguishable from what
      // the close itself writes, and the assertion below would hold however
      // the close read the rival's Settlements.
      await _insertTodo(db, id: 'theirs');

      final sessionId = await db.focusSessionDao.openSession(
        userId: _uid,
        taskIds: ['mine', 'theirs'],
        now: DateTime.utc(2026, 5, 1, 9),
      );
      await _settleInSession(db, sessionId: sessionId, taskId: 'mine');
      await _seedNextMove(db, 'mine');
      await _settleInSession(db, sessionId: _rivalSessionId, taskId: 'theirs');
      await _seedNextMove(db, 'theirs');

      // Arm only now: every earlier read of focus_sessions belongs to the
      // fixture, and the gap being asserted is the one inside closeDay.
      gap.armed = true;
      await container.read(eveningShutdownProvider.notifier).closeDay();

      expect(gap.firedCount, 1,
          reason: 'the rival must actually have landed in the gap, or this '
              'test proves nothing');
      final rival = await (db.select(db.focusSessions)
            ..where((s) => s.id.equals(_rivalSessionId)))
          .getSingle();
      expect(rival.endedAt, isNull,
          reason: 'closeDay closed the session it selected, not the winner');

      final planRows = await (db.select(db.focusSessionTasks)
            ..where((fst) => fst.focusSessionId.equals(sessionId)))
          .get();
      final byTask = {for (final r in planRows) r.taskId: r.disposition};

      expect(byTask['mine'], 'rollover',
          reason: 'the closing session\'s own next-Settled Outcome still '
              'carries over; deriving from the rival would drop it');
      expect(byTask['theirs'], 'leave',
          reason: 'a Settlement reached in another session must not mint a '
              'Disposition against this one; the rival session Settles it as '
              'next, so taking that Settlement would carry it over as '
              'rollover, while the close leaves the Plan member the review '
              'said nothing about with the same leave Disposition it gives '
              'any undecided Plan member');
    });
  });

  // ---------------------------------------------------------------------------
  // Unfinished snapshot navigation
  // ---------------------------------------------------------------------------

  group('Unfinished snapshot navigation', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('loadUnfinishedSnapshot populates state with only unfinished tasks',
        () async {
      await _insertTodo(db,
          id: 'done1',
          doneAt: DateTime.now().toUtc().toIso8601String());
      await _insertTodo(db, id: 'open1');
      await _insertTodo(db, id: 'open2');
      await _openSessionWith(db, ['done1', 'open1', 'open2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final state = container.read(eveningShutdownProvider);
      expect(state.unfinishedNav.items, isNotNull);
      expect(state.unfinishedNav.items!.map((t) => t.id),
          containsAll(['open1', 'open2']));
      expect(state.unfinishedNav.items!.map((t) => t.id),
          isNot(contains('done1')));
    });

    test('loadUnfinishedSnapshot is idempotent', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      final firstSnapshot =
          container.read(eveningShutdownProvider).unfinishedNav.items;

      // Mark the in-session task done in the DB directly — snapshot must not change.
      final doneAt = DateTime.now().toUtc().toIso8601String();
      await (db.update(db.todos)..where((t) => t.id.equals('t1')))
          .write(TodosCompanion(doneAt: Value(doneAt)));
      await notifier.loadUnfinishedSnapshot(); // should be a no-op

      final secondSnapshot =
          container.read(eveningShutdownProvider).unfinishedNav.items;
      expect(identical(firstSnapshot, secondSnapshot), isTrue,
          reason: 'second call must not replace the snapshot object');
    });

    test('rolloverTask records disposition and advances index', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final snapshot =
          container.read(eveningShutdownProvider).unfinishedNav.items!;
      final firstId = snapshot[0].id;

      notifier.rolloverTask(firstId);

      final state = container.read(eveningShutdownProvider);
      expect(state.dispositions[firstId], equals('rollover'));
      expect(state.unfinishedNav.index, equals(1));
    });

    test('returnToNext records disposition and advances index', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final snapshot =
          container.read(eveningShutdownProvider).unfinishedNav.items!;
      final firstId = snapshot[0].id;

      notifier.returnToNext(firstId);

      final state = container.read(eveningShutdownProvider);
      expect(state.dispositions[firstId], equals('leave'));
      expect(state.unfinishedNav.index, equals(1));
    });

    test('deferTask records disposition and advances index', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final snapshot =
          container.read(eveningShutdownProvider).unfinishedNav.items!;
      final firstId = snapshot[0].id;

      notifier.deferTask(firstId);

      final state = container.read(eveningShutdownProvider);
      expect(state.dispositions[firstId], equals('maybe'));
      expect(state.unfinishedNav.index, equals(1));
    });

    test('resolving the last unfinished item auto-advances the step',
        () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      // Drive into the unfinished step (where the user actually resolves
      // tasks) so the assertion exercises the real terminal transition
      // (1 → 2 / CloseDay), not the 0 → 1 transition.
      notifier.goToStep(1);
      expect(container.read(eveningShutdownProvider).currentStep, equals(1));

      notifier.rolloverTask('t1'); // index would become 1 >= length 1 → advanceStep

      final state = container.read(eveningShutdownProvider);
      expect(state.currentStep, equals(2),
          reason: 'final disposition should advance off step 1');
    });

    test(
        'previousUnfinishedTask is pure navigation: disposition is preserved',
        () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final snapshot =
          container.read(eveningShutdownProvider).unfinishedNav.items!;
      final firstId = snapshot[0].id;

      notifier.rolloverTask(firstId); // index → 1, disposition set
      expect(container.read(eveningShutdownProvider).unfinishedNav.index, equals(1));

      notifier.previousUnfinishedTask(); // index → 0, disposition preserved

      final state = container.read(eveningShutdownProvider);
      expect(state.unfinishedNav.index, equals(0));
      expect(state.dispositions[firstId], equals('rollover'),
          reason:
              'Back must not clear dispositions; the previously-selected '
              'affordance reads them on revisit.');
    });

    test('re-tapping a different disposition replaces the prior one', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final id =
          container.read(eveningShutdownProvider).unfinishedNav.items!.first.id;

      notifier.rolloverTask(id);
      expect(container.read(eveningShutdownProvider).dispositions[id],
          equals('rollover'));

      // Snapshot only had one item, so rolloverTask called advanceStep.
      // Drive back to the resolution UI for re-tap by going back to step 1.
      notifier.goToStep(1);
      notifier.previousUnfinishedTask(); // pure nav — no-op at index 0
      notifier.deferTask(id);

      expect(container.read(eveningShutdownProvider).dispositions[id],
          equals('maybe'));
    });

    test('previousUnfinishedTask is clamped at 0', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      expect(container.read(eveningShutdownProvider).unfinishedNav.index, equals(0));

      notifier.previousUnfinishedTask(); // already at 0

      expect(container.read(eveningShutdownProvider).unfinishedNav.index, equals(0));
    });

    test('closeDay commits all accumulated dispositions after snapshot use',
        () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final snapshot =
          container.read(eveningShutdownProvider).unfinishedNav.items!;
      notifier.rolloverTask(snapshot[0].id);
      notifier.deferTask(snapshot[1].id); // auto-advances step

      await notifier.closeDay();

      final rolloverIds =
          await db.focusSessionDao.getLastClosedSessionRolloverTaskIds();
      expect(rolloverIds, contains(snapshot[0].id));

      final deferred = await (db.select(db.todos)
            ..where((t) => t.id.equals(snapshot[1].id)))
          .getSingle();
      expect(deferred.intent, equals('maybe'));
    });

    test('snapshot does not drift when DB changes mid-session', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final snapshotBefore =
          container.read(eveningShutdownProvider).unfinishedNav.items!;
      expect(snapshotBefore.length, equals(2));

      // Mark t1 done in DB directly (simulates background update).
      final doneAt = DateTime.now().toUtc().toIso8601String();
      await (db.update(db.todos)..where((t) => t.id.equals('t1')))
          .write(TodosCompanion(doneAt: Value(doneAt)));

      final snapshotAfter =
          container.read(eveningShutdownProvider).unfinishedNav.items!;
      expect(snapshotAfter.length, equals(2),
          reason: 'snapshot must not drift after DB changes');
      expect(snapshotAfter.map((t) => t.id), containsAll(['t1', 't2']));
    });
  });

  // ---------------------------------------------------------------------------
  // A time chosen with the Disposition (#1235).
  // ---------------------------------------------------------------------------

  group('A time chosen with the Disposition', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('deferUntilTime holds the leave and the time, and writes the time '
        'at Close Day', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _seedNextMove(db, 't1');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      final time = TimeContext.create(days: {4})!;
      notifier.deferUntilTime(
        't1',
        actionId: 'cur-t1',
        time: OneTimeDraft(time),
      );

      final state = container.read(eveningShutdownProvider);
      expect(state.dispositions['t1'], 'leave');
      expect(state.deferredTimes['t1'],
          (actionId: 'cur-t1', time: OneTimeDraft(time)));
      expect(state.unfinishedNav.index, 1,
          reason: 'the card moves on to the next one');

      // Nothing is written until Close Day.
      expect((await db.actionDao.getCurrentAction('t1'))!.timeContext, isNull);

      await notifier.closeDay();

      expect((await db.actionDao.getCurrentAction('t1'))!.timeContext,
          time.encode());
    });

    test('a time that opens on the next plan\'s day is still a leave, and the '
        'Outcome is not preselected', () async {
      // This test's own container, on a Monday evening, so the close and the
      // expected day share one reading.
      final now = DateTime(2026, 11, 23, 20);
      final container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => now),
      ]);
      addTearDown(container.dispose);

      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      await db.focusSessionDao.openSession(
          userId: _uid, taskIds: ['t1'], now: DateTime(2026, 11, 23, 9));

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      // Tomorrow's weekday, Tuesday, the day the next plan is for.
      const tomorrow = DateTime.tuesday;
      notifier.deferUntilTime(
        't1',
        actionId: 'cur-t1',
        time: OneTimeDraft(TimeContext.create(days: {tomorrow})!),
      );

      await notifier.closeDay();

      final rows = await db.customSelect(
        'SELECT disposition FROM focus_session_tasks '
        'WHERE focus_session_id = (SELECT id FROM focus_sessions '
        'WHERE ended_at IS NOT NULL LIMIT 1) AND task_id = ?',
        variables: [Variable('t1')],
      ).get();
      expect(rows.single.read<String?>('disposition'), 'leave');

      final rolloverIds =
          await db.focusSessionDao.getLastClosedSessionRolloverTaskIds();
      expect(rolloverIds, isNot(contains('t1')),
          reason: 'the user put the Outcome down; it is not preselected.');
    });

    /// Defers a task to a time, goes back, and chooses [choice] instead: the
    /// time the user chose is gone, and the Action carries no time.
    Future<void> deferThenChooseAgain(String choice) async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _seedNextMove(db, 't1');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      notifier.deferUntilTime(
        't1',
        actionId: 'cur-t1',
        time: OneTimeDraft(TimeContext.create(days: {4})!),
      );
      notifier.previousUnfinishedTask();

      switch (choice) {
        case 'rollover':
          notifier.rolloverTask('t1');
        case 'leave':
          notifier.returnToNext('t1');
        case 'maybe':
          notifier.deferTask('t1');
      }

      expect(container.read(eveningShutdownProvider).deferredTimes, isEmpty,
          reason: "a '$choice' replaces the time the user chose");

      await notifier.closeDay();

      expect((await db.actionDao.getCurrentAction('t1'))!.timeContext, isNull);
    }

    test('going back and choosing Roll Over drops the time', () async {
      await deferThenChooseAgain('rollover');
    });

    test('going back and choosing Return to Next drops the time', () async {
      await deferThenChooseAgain('leave');
    });

    test('going back and choosing Someday/Maybe drops the time', () async {
      await deferThenChooseAgain('maybe');
    });

    test('an abandoned time leaves the Action\'s own window alone', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _seedNextMove(db, 't1');
      final windowId = await db.timeWindowDao.createTimeWindow(
        name: 'Store hours',
        hours: <int, DayHours>{4: (startMinute: 9 * 60, endMinute: 12 * 60)},
        userId: _uid,
      );
      await db.actionDao.setTimeWindow('cur-t1', windowId);
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      notifier.deferUntilTime(
        't1',
        actionId: 'cur-t1',
        time: OneTimeDraft(TimeContext.create(days: {5})!),
      );
      notifier.previousUnfinishedTask();
      notifier.rolloverTask('t1');

      await notifier.closeDay();

      final action = await db.actionDao.getCurrentAction('t1');
      expect(action!.timeWindowId, windowId,
          reason: 'the abandoned time was never written');
      expect(action.timeContext, isNull);
    });

    test('recordVerdict drops a held time', () async {
      await _insertTodo(db, id: 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      notifier.deferUntilTime(
        't1',
        actionId: 'cur-t1',
        time: OneTimeDraft(TimeContext.create(days: {4})!),
      );
      expect(container.read(eveningShutdownProvider).deferredTimes, isNotEmpty);

      notifier.recordVerdict('t1', RoutingKind.done);

      expect(container.read(eveningShutdownProvider).deferredTimes, isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  // A time spent typed with the Disposition (#1348).
  // ---------------------------------------------------------------------------

  group('A time spent typed with the Disposition', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Map<String, int> held() =>
        container.read(eveningShutdownProvider).heldLoggedMinutesByOutcomeId;

    test('every Disposition holds the minutes with it', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _insertTodo(db, id: 't3');
      await _insertTodo(db, id: 't4');
      await _seedNextMove(db, 't1');
      await _seedNextMove(db, 't4');
      await _openSessionWith(db, ['t1', 't2', 't3', 't4']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      notifier.rolloverTask('t1', loggedMinutes: 40);
      notifier.returnToNext('t2', loggedMinutes: 30);
      notifier.deferTask('t3', loggedMinutes: 20);
      notifier.deferUntilTime(
        't4',
        actionId: 'cur-t4',
        time: OneTimeDraft(TimeContext.create(days: {4})!),
        loggedMinutes: 10,
      );

      expect(held(), {'t1': 40, 't2': 30, 't3': 20, 't4': 10});
    });

    test('choosing again without minutes drops the ones held', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      notifier.rolloverTask('t1', loggedMinutes: 40);
      notifier.previousUnfinishedTask();
      notifier.rolloverTask('t1');

      expect(held(), isEmpty,
          reason: "a choice without a duration takes the duration with it");
    });

    test('choosing again with other minutes replaces them', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      notifier.rolloverTask('t1', loggedMinutes: 40);
      notifier.previousUnfinishedTask();
      notifier.rolloverTask('t1', loggedMinutes: 25);

      expect(held(), {'t1': 25});
    });

    test('recordVerdict drops them', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      notifier.rolloverTask('t1', loggedMinutes: 40);
      notifier.recordVerdict('t1', RoutingKind.nextAction);

      expect(held(), isEmpty,
          reason: 'Done logs its own time at once, so it holds none');
    });

    test('closeDay writes them — one row each — and resets the state',
        () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _seedNextMove(db, 't1');
      await _openSessionWith(db, ['t1', 't2']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();

      notifier.rolloverTask('t1', loggedMinutes: 40);
      notifier.deferTask('t2', loggedMinutes: 15);

      await notifier.closeDay();

      final logs = await db.select(db.timeLogs).get();
      expect(logs, hasLength(2));
      final forT1 = logs.firstWhere((l) => l.taskId == 't1');
      expect(forT1.endedAt, isNotNull);
      expect(await db.timeLogDao.totalMinutesForTask('t1'), 40);
      expect(await db.timeLogDao.totalMinutesForTask('t2'), 15);
      expect(held(), isEmpty, reason: 'the state is reset at Close Day');
    });

    test('a session closed elsewhere: the close refuses and the day is not '
        'recorded', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      final sessionId = await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      // The ritual is performed for the session that was open when it
      // started, so the close is aimed at that one and not at whatever is
      // open when the close runs.
      await notifier.markStarted();
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 40);

      // Closed on another device while the ritual was open.
      await db.focusSessionDao.closeSession(sessionId: sessionId);

      await expectLater(
        notifier.closeDay(),
        throwsA(isA<SessionAlreadyClosed>()),
        reason: 'the session the ritual is for is closed, and no retry can '
            'write to it',
      );

      expect(await db.select(db.timeLogs).get(), isEmpty);
      expect(held(), {'t1': 40},
          reason: 'the minutes the user typed are still held, not lost');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shutdown_ritual_completed_date'), isNull,
          reason: 'the day is not recorded as done when the review was not '
              'written');
      expect(container.read(eveningShutdownProvider).dispositions, contains('t1'),
          reason: 'the choices the user made are still held: the ritual '
              'offers the way out, not another round of questions');
    });

    test('a retry with no session to write to ends the day and names the '
        'minutes that had nowhere to go', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      final sessionId = await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 40);

      // Closed on another device while the ritual was open.
      await db.focusSessionDao.closeSession(sessionId: sessionId);

      final first = await notifier.closeDay();

      expect(first.sessionMissing, isTrue,
          reason: 'there was no session to write the review to, and the '
              'result says so');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shutdown_ritual_completed_date'), isNull,
          reason: 'the day is not recorded as done when the review was not '
              'written');

      // The ritual asks again, and there is still no session to write to:
      // there is nothing the minutes could go with, and a day that cannot be
      // ended is worse than one that ends with its minutes named.
      final second = await notifier.closeDay();

      expect(second.sessionMissing, isFalse,
          reason: 'the day ends: there is nothing left that could be written');
      expect(second.unsavedDurations.keys, contains('t1'),
          reason: 'the minutes the user typed are named, not dropped');
      expect(second.unsavedDurations['t1'], 'Task t1',
          reason: 'the user knows the Outcome by its name');
      expect(held(), isEmpty,
          reason: 'the minutes were dropped with the review they went with');
      expect(await db.select(db.timeLogs).get(), isEmpty);
      expect(prefs.getString('shutdown_ritual_completed_date'), isNotNull,
          reason: 'the day is recorded once there is nothing left to write');
    });

    test('the session closes between the read and the commit: the close '
        'refuses and the day is not recorded', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      final sessionId = await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 40);

      // The session is closed while Close Day runs — after the ritual read
      // the open session, before the review is written.
      final closing = notifier.closeDay();
      await db.focusSessionDao.closeSession(sessionId: sessionId);

      await expectLater(
        closing,
        throwsA(isA<SessionAlreadyClosed>()),
        reason: 'nothing was written into a session that was closed',
      );
      expect(await db.select(db.timeLogs).get(), isEmpty);
      expect(held(), {'t1': 40},
          reason: 'the minutes the user typed are still held, not lost');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shutdown_ritual_completed_date'), isNull,
          reason: 'the day is not recorded as done when the review was not '
              'written');
    });

    test('a session that changed under the ritual: the duration is not '
        'written into a session it was never typed in', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      final first = await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 40);

      // The session the ritual is about closes on another device, and
      // another session is open in its place.
      await db.focusSessionDao.closeSession(sessionId: first);
      await db.focusSessionDao.openSession(userId: _uid, taskIds: ['t1']);

      final result = await notifier.closeDay();

      expect(await db.select(db.timeLogs).get(), isEmpty,
          reason: 'the duration belongs to the session it was typed in');
      expect(result.unsavedDurations, isEmpty,
          reason: 'the duration is still held, so it can go with the choice '
              'the user makes again');
      expect(result.sessionMissing, isFalse,
          reason: 'a session was there to write to: the one that was open was '
              'closed as asked');
      expect(result.sessionChanged, isTrue,
          reason: 'the review was not written into the replacement session');
      expect(await db.focusSessionDao.getActiveSession(), isNotNull,
          reason: 'the replacement session is not closed on the user\'s behalf');
      expect(held(), {'t1': 40},
          reason: 'the minutes the user typed are still held, not lost');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shutdown_ritual_completed_date'), isNull,
          reason: 'the day is not recorded as done when the review was not '
              'written');
    });

    test('the ritual asks again: the duration is written only after the '
        'Outcome is chosen again', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      final first = await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 40);

      // The session the ritual is about closes on another device, and
      // another session with the same Outcome is open in its place.
      await db.focusSessionDao.closeSession(sessionId: first);
      await db.focusSessionDao.openSession(userId: _uid, taskIds: ['t1']);

      final result = await notifier.closeDay();

      expect(result.sessionChanged, isTrue,
          reason: 'the review was not written into the replacement session');
      expect(await db.select(db.timeLogs).get(), isEmpty,
          reason: 'the duration belongs to the session it was typed in');
      expect(container.read(eveningShutdownProvider).dispositions, isEmpty,
          reason: 'the choices are made again, not carried over: a choice held '
              'from the session that was reviewed could skip the Outcome on '
              'the retry');
      expect(held(), {'t1': 40},
          reason: 'the minutes the user typed are still held, not lost');
      expect(container.read(eveningShutdownProvider).reviewNotSaved, isTrue,
          reason: 'the ritual is told the review was not written');

      // The ritual asks again: the cards are the replacement session's, and
      // the Outcome is offered once more.
      await notifier.loadUnfinishedSnapshot();
      expect(
        container
            .read(eveningShutdownProvider)
            .unfinishedNav
            .items
            ?.map((t) => t.id),
        ['t1'],
        reason: 'the Outcome is offered again, so it is not skipped',
      );

      // The user chooses again, with the minutes they typed.
      notifier.rolloverTask('t1', loggedMinutes: 40);
      final second = await notifier.closeDay();

      expect(second.sessionChanged, isFalse);
      expect(await db.timeLogDao.totalMinutesForTask('t1'), 40,
          reason: 'the duration is written once the Outcome is chosen again');
      expect(held(), isEmpty,
          reason: 'the minutes are written, so none are held');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shutdown_ritual_completed_date'), isNotNull,
          reason: 'the day is recorded once the review is written');
    });

    test('a duration held for an Outcome that is not on the replacement '
        'session is named as not saved', () async {
      await _insertTodo(db, id: 't1');
      await _insertTodo(db, id: 't2');
      await _seedNextMove(db, 't1');
      final first = await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 40);

      // The session the ritual is about closes on another device, and a
      // session with another Outcome is open in its place.
      await db.focusSessionDao.closeSession(sessionId: first);
      await db.focusSessionDao.openSession(userId: _uid, taskIds: ['t2']);

      final refused = await notifier.closeDay();

      expect(refused.sessionChanged, isTrue,
          reason: 'the review was not written into the replacement session');
      expect(held(), {'t1': 40},
          reason: 'the minutes the user typed are still held, not lost');

      // The ritual asks again: the cards are the replacement session's, and
      // the Outcome the minutes were typed for is not among them.
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t2');
      final second = await notifier.closeDay();

      expect(second.sessionChanged, isFalse);
      expect(second.unsavedDurations.keys, contains('t1'),
          reason: 'the minutes had no stint to land in, and the user is told '
              'which Outcome they were for');
      expect(second.unsavedDurations['t1'], 'Task t1',
          reason: 'the user knows the Outcome by its name, even though it is '
              'not one of the cards the ritual asked about');
      expect(await db.timeLogDao.totalMinutesForTask('t1'), 0,
          reason: 'the duration was not written into the replacement session');
      expect(await db.timeLogDao.totalMinutesForTask('t2'), 0,
          reason: 'the duration belongs to the Outcome it was typed for');
      expect(held(), isEmpty,
          reason: 'the minutes were dropped with the review they went with');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shutdown_ritual_completed_date'), isNotNull,
          reason: 'the day is recorded once the review is written');
    });

    test('a retained duration is not written into the replacement session '
        'without a choice made there', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      final first = await _openSessionWith(db, ['t1']);

      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 30);

      // The session the ritual is about closes on another device, and
      // another session is open in its place.
      await db.focusSessionDao.closeSession(sessionId: first);
      final second = await _openSessionWith(db, ['t1']);
      // The Outcome is Settled in the replacement session, so it is not
      // offered as a card: the user cannot choose it there.
      await _settleInSession(db, sessionId: second, taskId: 't1');

      final refused = await notifier.closeDay();

      expect(refused.sessionChanged, isTrue,
          reason: 'the review was not written into the replacement session');
      expect(held(), {'t1': 30},
          reason: 'the minutes the user typed are still held, not lost');

      // The ritual asks again: the Outcome is Settled, so no card is offered
      // and no choice can be made for it.
      await notifier.loadUnfinishedSnapshot();
      expect(container.read(eveningShutdownProvider).unfinishedNav.items,
          isEmpty,
          reason: 'the Outcome is not offered as a card');

      final result = await notifier.closeDay();

      expect(result.unsavedDurations.keys, contains('t1'),
          reason: 'the minutes had no choice to go with, and the user is told '
              'which Outcome they were for');
      final logs = await (db.select(db.timeLogs)
            ..where((l) => l.taskId.equals('t1')))
          .get();
      expect(logs, hasLength(1),
          reason: 'the only stint on the Outcome is the one it was settled '
              'with: the held minutes were not written');
      expect(await db.timeLogDao.totalMinutesForTask('t1'), 25,
          reason: 'the minutes belong to the choice made in the session that '
              'was reviewed, and to no other');
    });

    test('a completion preference that fails does not make the saved review '
        'look unsaved', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      await _openSessionWith(db, ['t1']);

      final refusing = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          notificationServiceProvider
              .overrideWithValue(StubNotificationService()),
          syncedPreferencesProvider
              .overrideWith(_RefusesFirstWritePreferences.new),
        ],
      );
      addTearDown(refusing.dispose);

      final notifier = refusing.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 40);

      // The completion preference is refused after the review is committed.
      await expectLater(notifier.closeDay(), throwsA(isA<StateError>()));

      expect(await db.timeLogDao.totalMinutesForTask('t1'), 40,
          reason: 'the review was written before the preference failed');
      expect(await db.focusSessionDao.getActiveSession(), isNull,
          reason: 'the session was closed');

      // The retry records the day: the review was written, so it is not
      // reported as one that was not saved, and the minutes are not named.
      final result = await notifier.closeDay();

      expect(result.sessionMissing, isFalse,
          reason: 'the review was written here, so no session was missing');
      expect(result.sessionChanged, isFalse);
      expect(result.unsavedDurations, isEmpty,
          reason: 'the minutes were written, so none are unsaved');
      expect(await db.timeLogDao.totalMinutesForTask('t1'), 40,
          reason: 'the minutes are written once, not twice');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shutdown_ritual_completed_date'), isNotNull,
          reason: 'the day is recorded');
    });

    test('a completion preference that fails keeps the unsaved duration '
        'pending, so the next attempt names the Outcome', () async {
      await _insertTodo(db, id: 't1');
      await _seedNextMove(db, 't1');
      final sessionId = await _openSessionWith(db, ['t1']);

      final refusing = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          notificationServiceProvider
              .overrideWithValue(StubNotificationService()),
          syncedPreferencesProvider
              .overrideWith(_RefusesFirstWritePreferences.new),
        ],
      );
      addTearDown(refusing.dispose);

      final notifier = refusing.read(eveningShutdownProvider.notifier);
      await notifier.loadUnfinishedSnapshot();
      notifier.rolloverTask('t1', loggedMinutes: 40);

      // Closed on another device while the ritual was open.
      await db.focusSessionDao.closeSession(sessionId: sessionId);

      // The ritual asks again: there is nothing to write the review to, and
      // the minutes stay held for the choice made next.
      final first = await notifier.closeDay();
      expect(first.sessionMissing, isTrue,
          reason: 'there was no session to write the review to, and the '
              'result says so');

      // There is still no session to write to: the minutes are named, and the
      // completion preference is refused on the way out.
      await expectLater(notifier.closeDay(), throwsA(isA<StateError>()));

      // The screen never received that report, so it is still pending: the
      // next attempt names the Outcome again, and writes nothing.
      final third = await notifier.closeDay();

      expect(third.unsavedDurations['t1'], 'Task t1',
          reason: 'the user is told which Outcome the duration was for');
      expect(await db.select(db.timeLogs).get(), isEmpty,
          reason: 'the duration had nowhere to go, and is not written twice');
      expect(
        refusing.read(eveningShutdownProvider).heldLoggedMinutesByOutcomeId,
        isEmpty,
        reason: 'the minutes were dropped with the review they went with',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shutdown_ritual_completed_date'), isNotNull,
          reason: 'the day is recorded once there is nothing left to write');
    });
  });

  group('EveningShutdownNotifier.recordVerdict', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() async {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
      for (final id in ['a', 'b', 'c']) {
        await _insertTodo(db, id: id);
      }
      await _openSessionWith(db, ['a', 'b', 'c']);
      await container
          .read(eveningShutdownProvider.notifier)
          .loadUnfinishedSnapshot();
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    List<String> ids() => container
        .read(eveningShutdownProvider)
        .unfinishedNav
        .items!
        .map((t) => t.id)
        .toList();

    test('implies rollover / leave / leave for the non-done verdicts', () {
      final n = container.read(eveningShutdownProvider.notifier);
      n.recordVerdict('a', RoutingKind.nextAction);
      n.recordVerdict('b', RoutingKind.waitingFor);
      n.recordVerdict('c', RoutingKind.maybe);
      expect(container.read(eveningShutdownProvider).dispositions,
          {'a': 'rollover', 'b': 'leave', 'c': 'leave'});
    });

    test('done clears a Disposition held earlier and drops the task', () {
      final n = container.read(eveningShutdownProvider.notifier);
      n.rolloverTask('a');
      n.previousUnfinishedTask();
      n.recordVerdict('a', RoutingKind.done);
      final state = container.read(eveningShutdownProvider);
      expect(state.dispositions.containsKey('a'), isFalse);
      expect(ids(), ['b', 'c']);
      expect(state.unfinishedNav.current!.id, 'b');
    });

    test('mid-list verdict keeps the cursor on the following task', () {
      final n = container.read(eveningShutdownProvider.notifier);
      n.nextUnfinishedTask();
      n.recordVerdict('b', RoutingKind.done);
      expect(ids(), ['a', 'c']);
      expect(container.read(eveningShutdownProvider).unfinishedNav.current!.id,
          'c');
    });

    test('verdict on the last task advances the ritual', () {
      final n = container.read(eveningShutdownProvider.notifier);
      n.goToStep(1);
      n.nextUnfinishedTask();
      n.nextUnfinishedTask();
      n.recordVerdict('c', RoutingKind.done);
      expect(container.read(eveningShutdownProvider).currentStep, 2);
    });

    test('trash is rejected', () {
      final n = container.read(eveningShutdownProvider.notifier);
      expect(() => n.recordVerdict('a', RoutingKind.trash),
          throwsArgumentError);
    });
  });

  group('rolloverTimeNotOpenOutcomeIdsProvider', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = GtdDatabase(NativeDatabase.memory());
      // 2026-11-23 is a Monday: tomorrow is Tuesday.
      container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => DateTime(2026, 11, 23, 20)),
      ]);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<String> outcomeWithAction(String id) async {
      await _insertTodo(db, id: id);
      await seedCurrentAction(db, outcomeId: id, text: 'work', userId: _uid);
      return (await db.actionDao.getCurrentAction(id))!.id;
    }

    Future<void> attachWindow(String actionId, Map<int, DayHours> hours) async {
      final windowId = await db.timeWindowDao
          .createTimeWindow(name: 'W$actionId', hours: hours, userId: _uid);
      await db.actionDao.setTimeWindow(actionId, windowId);
    }

    // Waits for the provider's first value, keeping the listener open
    // (awaiting `.future` through `container.read` can hang; see
    // docs/TESTING.md).
    Future<void> firstValue<T>(ProviderListenable<AsyncValue<T>> provider) {
      final ready = Completer<void>();
      final sub = container.listen(provider, (_, next) {
        if (next.hasValue && !ready.isCompleted) ready.complete();
      }, fireImmediately: true);
      addTearDown(sub.close);
      return ready.future.timeout(const Duration(seconds: 5));
    }

    Future<Set<String>> read() async {
      final sub = container.listen(rolloverTimeNotOpenOutcomeIdsProvider,
          (_, _) {});
      addTearDown(sub.close);
      container.listen(currentTimesProvider, (_, _) {});
      container.listen(shutdownClosingDayProvider, (_, _) {});
      await Future.wait([
        firstValue(currentTimesProvider),
        firstValue(shutdownClosingDayProvider),
      ]);
      // The rule waits for its live sources, so it says it does not know yet
      // until they have all answered. A loading answer is not an empty set.
      for (var i = 0; i < 200; i++) {
        final value = sub.read();
        if (value.hasValue) return value.requireValue;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return sub.read().requireValue;
    }

    test('is loading until the time streams have a value', () async {
      final sub = container.listen(rolloverTimeNotOpenOutcomeIdsProvider,
          (_, _) {});
      addTearDown(sub.close);

      // Nothing has answered yet. The rule says it does not know, rather than
      // answering "no Outcome is left out" — which would be a wrong answer
      // wearing the shape of a right one.
      expect(sub.read().isLoading, isTrue);
      expect(sub.read().hasValue, isFalse);

      // …and once they have, it answers.
      await outcomeWithAction('plain');
      expect(await read(), isEmpty);
    });

    test('is an error when the closing day cannot be read', () async {
      // The closing day is one of the rule's three sources, and a source that
      // failed is an error, not a spinner that never resolves: the summary
      // says "Could not load today's summary" instead of waiting for an answer
      // that will never come.
      final failing = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => DateTime(2026, 11, 23, 20)),
        shutdownClosingDayProvider.overrideWith(
          (ref) => Future<String>.error(const _SessionReadFailed()),
        ),
      ]);
      addTearDown(failing.dispose);

      final sub =
          failing.listen(rolloverTimeNotOpenOutcomeIdsProvider, (_, _) {});
      addTearDown(sub.close);

      for (var i = 0; i < 200; i++) {
        if (sub.read().hasError) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final value = sub.read();
      expect(value.hasError, isTrue);
      expect(value.error, isA<_SessionReadFailed>(),
          reason: 'the closing-day read is what failed');
    });

    test('names the Outcomes whose time does not open tomorrow', () async {
      final wednesdayOnly = await outcomeWithAction('wed');
      await attachWindow(
          wednesdayOnly, {3: (startMinute: 16 * 60, endMinute: 20 * 60)});
      final tuesdayOpen = await outcomeWithAction('tue');
      await attachWindow(
          tuesdayOpen, {2: (startMinute: 9 * 60, endMinute: 17 * 60)});
      final contextWednesday = await outcomeWithAction('ctx');
      await db.actionDao
          .setTimeContext(contextWednesday, TimeContext.create(days: {3})!);
      await outcomeWithAction('plain');

      expect(await read(), {'wed', 'ctx'});
    });

    test('is empty when no Outcome has a time', () async {
      await outcomeWithAction('plain');
      expect(await read(), isEmpty);
    });

    test('re-answers at midnight, when the day the next plan is for changes',
        () async {
      // A session that started on the Monday morning: the closing day is the
      // Monday, so the next plan is for the Tuesday.
      final wednesdayOnly = await outcomeWithAction('wed');
      await attachWindow(
          wednesdayOnly, {3: (startMinute: 16 * 60, endMinute: 20 * 60)});
      await db.focusSessionDao.openSession(
        userId: _uid,
        taskIds: const ['wed'],
        now: DateTime(2026, 11, 23, 9),
      );

      // One second before the Monday is over.
      var clock = DateTime(2026, 11, 23, 23, 59, 59);
      final midnight = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWith((ref) => () => clock),
      ]);
      addTearDown(midnight.dispose);

      final sub =
          midnight.listen(rolloverTimeNotOpenOutcomeIdsProvider, (_, _) {});
      addTearDown(sub.close);
      midnight.listen(currentTimesProvider, (_, _) {});

      // Before midnight the next plan is for the Tuesday, and the Wednesday
      // window does not open on it.
      Set<String>? beforeMidnight;
      for (var i = 0; i < 200; i++) {
        beforeMidnight = sub.read().value;
        if (beforeMidnight != null) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(beforeMidnight, {'wed'});

      // Midnight: the day that has just begun counts as well, so the window
      // opens on one of the two days and the Outcome is no longer left out.
      // The rule re-reads the clock at the local midnight, so the answer
      // changes without anything else happening.
      clock = DateTime(2026, 11, 24, 0, 0, 1);
      Set<String>? afterMidnight;
      for (var i = 0; i < 300; i++) {
        afterMidnight = sub.read().value;
        if (afterMidnight != null && afterMidnight.isEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(afterMidnight, isEmpty,
          reason: 'the rule re-answers when the day changes');
    });

    test('follows Daily Planning\'s day when it launched the shutdown',
        () async {
      // Monday-only, 21:00-23:00: still to come in the Monday being planned,
      // but Tuesday (an ordinary shutdown's "tomorrow") has no hours. Only the
      // Daily Planning rule leaves it out of the set.
      final mondayOnly = await outcomeWithAction('mon');
      await attachWindow(
          mondayOnly, {1: (startMinute: 21 * 60, endMinute: 23 * 60)});
      final wednesdayOnly = await outcomeWithAction('wed');
      await attachWindow(
          wednesdayOnly, {3: (startMinute: 16 * 60, endMinute: 20 * 60)});
      await outcomeWithAction('plain');

      expect(await read(), {'mon', 'wed'});
      container.read(shutdownThenPlanProvider.notifier).set(true);
      expect(await read(), {'wed'});
    });

    test('re-answers when the clock passes the end of a window, when Daily '
        'Planning launched the shutdown', () async {
      // A window that closes inside the day being planned. Daily Planning's
      // rule asks whether the time opens in that day, so the window's end
      // moves the Outcome from "carries over" to "left out".
      final mondayOnly = await outcomeWithAction('mon');
      await attachWindow(
          mondayOnly, {1: (startMinute: 12 * 60, endMinute: 14 * 60)});

      // One second before the window closes.
      var clock = DateTime(2026, 11, 23, 13, 59, 59);
      final planning = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWith((ref) => () => clock),
      ]);
      addTearDown(planning.dispose);

      planning.read(shutdownThenPlanProvider.notifier).set(true);
      final sub =
          planning.listen(rolloverTimeNotOpenOutcomeIdsProvider, (_, _) {});
      addTearDown(sub.close);
      planning.listen(currentTimesProvider, (_, _) {});

      // The window is open, so the Outcome carries over to the plan.
      Set<String>? before;
      for (var i = 0; i < 200; i++) {
        before = sub.read().value;
        if (before != null) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(before, isEmpty,
          reason: 'the window is open, so the Outcome carries over');

      // The window closes. The rule re-reads the clock, so the Outcome is left
      // out of the plan being made, without anything else happening.
      clock = DateTime(2026, 11, 23, 14, 0, 1);
      Set<String>? after;
      for (var i = 0; i < 300; i++) {
        after = sub.read().value;
        if (after != null && after.contains('mon')) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(after, {'mon'},
          reason: 'the rule re-answers when the window closes');
    });
  });
  group('Close Day leaves work out of the next plan when its time is not open',
      () {
    late GtdDatabase db;
    late ProviderContainer container;

    /// Monday 23 November 2026, 20:00. An ordinary shutdown, so the next plan
    /// is for Tuesday.
    final monday = DateTime(2026, 11, 23, 20);

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = GtdDatabase(NativeDatabase.memory());
      container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => monday),
      ]);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    /// A session that started on the Monday morning, so an ordinary shutdown
    /// closes the Monday and rolls over to Tuesday.
    Future<String> session(List<String> taskIds) =>
        db.focusSessionDao.openSession(
          userId: _uid,
          taskIds: taskIds,
          now: DateTime(2026, 11, 23, 9),
        );

    /// Settles [id] as "more work later" and gives its current Action a time:
    /// a named window open on [windowDay], or a one-time Time context.
    Future<void> settledNext(
      String sessionId, {
      required String id,
      int? windowDay,
      TimeContext? context,
    }) async {
      await _settleInSession(db, sessionId: sessionId, taskId: id);
      await _seedNextMove(db, id);
      final actionId = 'cur-$id';
      if (windowDay != null) {
        final windowId = await db.timeWindowDao.createTimeWindow(
          name: 'W$id',
          hours: {windowDay: (startMinute: 9 * 60, endMinute: 17 * 60)},
          userId: _uid,
        );
        await db.actionDao.setTimeWindow(actionId, windowId);
      }
      if (context != null) {
        await db.actionDao.setTimeContext(actionId, context);
      }
    }

    Future<List<String>> rolloverIds() =>
        db.focusSessionDao.getLastClosedSessionRolloverTaskIds();

    test('a window open on the next plan\'s day carries over; one that opens '
        'later is left out', () async {
      await _insertTodo(db, id: 'tue');
      await _insertTodo(db, id: 'wed');
      final sessionId = await session(['tue', 'wed']);
      await settledNext(sessionId, id: 'tue', windowDay: 2);
      await settledNext(sessionId, id: 'wed', windowDay: 3);

      await container.read(eveningShutdownProvider.notifier).closeDay();

      final rollover = await rolloverIds();
      expect(rollover, contains('tue'));
      expect(rollover, isNot(contains('wed')),
          reason: 'its time does not open on the day the next plan is for');
    });

    test('a Time context for the next plan\'s day carries over; one for a '
        'later day is left out', () async {
      await _insertTodo(db, id: 'tue');
      await _insertTodo(db, id: 'thu');
      final sessionId = await session(['tue', 'thu']);
      await settledNext(sessionId, id: 'tue',
          context: TimeContext.create(days: {2})!);
      await settledNext(sessionId, id: 'thu',
          context: TimeContext.create(days: {4})!);

      await container.read(eveningShutdownProvider.notifier).closeDay();

      final rollover = await rolloverIds();
      expect(rollover, contains('tue'));
      expect(rollover, isNot(contains('thu')));
    });

    test('an Outcome with no time still carries over', () async {
      await _insertTodo(db, id: 'plain');
      final sessionId = await session(['plain']);
      await settledNext(sessionId, id: 'plain');

      await container.read(eveningShutdownProvider.notifier).closeDay();

      expect(await rolloverIds(), contains('plain'));
    });

    test('a cold container still leaves the work out: the rule reads the '
        'store, not a provider nobody has listened to', () async {
      await _insertTodo(db, id: 'wed');
      final sessionId = await session(['wed']);
      await settledNext(sessionId, id: 'wed', windowDay: 3);

      // A fresh container: nothing has listened to the time streams, so the
      // live provider would answer with empty maps — and every Outcome would
      // wrongly carry over.
      final cold = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => monday),
      ]);
      await cold.read(eveningShutdownProvider.notifier).closeDay();
      cold.dispose();

      expect(await rolloverIds(), isNot(contains('wed')));
    });

    test('a "more work later" verdict holds its rollover until Close Day, '
        'where its time decides', () async {
      await _insertTodo(db, id: 'thu');
      final sessionId = await session(['thu']);
      await settledNext(sessionId, id: 'thu', windowDay: 4);

      final notifier = container.read(eveningShutdownProvider.notifier);
      // The user answers for the Thursday one during the day.
      notifier.recordVerdict('thu', RoutingKind.nextAction);

      await notifier.closeDay();

      expect(await rolloverIds(), isNot(contains('thu')),
          reason: 'its time does not open on the day the next plan is for');
    });

    test('a tapped Roll Over is never changed, even when its time does not '
        'open that day', () async {
      await _insertTodo(db, id: 'thu');
      final sessionId = await session(['thu']);
      await settledNext(sessionId, id: 'thu', windowDay: 4);

      final notifier = container.read(eveningShutdownProvider.notifier);
      // The user reaches the card and taps Roll Over.
      notifier.rolloverTask('thu');

      await notifier.closeDay();

      expect(await rolloverIds(), contains('thu'),
          reason: 'an explicit choice always wins over the implied one');
    });

    test('a tapped Roll Over after a "more work later" verdict is never '
        'changed either', () async {
      await _insertTodo(db, id: 'thu');
      final sessionId = await session(['thu']);
      await settledNext(sessionId, id: 'thu', windowDay: 4);

      final notifier = container.read(eveningShutdownProvider.notifier);
      // The user answers for it during the day…
      notifier.recordVerdict('thu', RoutingKind.nextAction);
      // …and then taps Roll Over on the card.
      notifier.rolloverTask('thu');

      await notifier.closeDay();

      expect(await rolloverIds(), contains('thu'),
          reason: 'the tap took the verdict out of the held set');
    });

    test('a follow-up date on "Waiting on someone…" given during the day '
        'leaves the work out of the next plan', () async {
      await _insertTodo(db, id: 'asked');
      final sessionId = await session(['asked']);
      await _settleInSession(db, sessionId: sessionId, taskId: 'asked');
      // The user is waiting on someone, with a date to follow up on. The date
      // needs an Action to live on, so the Outcome gets one — and an Outcome
      // with a current Action settles as "more work later", not as blocked.
      await _delegate(db, 'asked');
      await _seedNextMove(db, 'asked');
      await db.actionDao.setTimeContext(
        'cur-asked',
        TimeContext.create(fromDate: DateTime(2026, 11, 26))!,
      );

      await container.read(eveningShutdownProvider.notifier).closeDay();

      expect(await rolloverIds(), isNot(contains('asked')),
          reason: 'the follow-up date does not open on the next plan\'s day');
    });

    test('a session closed after midnight counts today as well, so the work '
        'is not dropped from the day that has just begun', () async {
      // Tuesday 00:30, closing the Monday's session.
      final afterMidnight = DateTime(2026, 11, 24, 0, 30);
      await _insertTodo(db, id: 'tue');
      await _insertTodo(db, id: 'wed');
      await _insertTodo(db, id: 'thu');
      final sessionId = await db.focusSessionDao.openSession(
        userId: _uid,
        taskIds: ['tue', 'wed', 'thu'],
        now: DateTime(2026, 11, 23, 9),
      );
      await settledNext(sessionId, id: 'tue', windowDay: 2);
      await settledNext(sessionId, id: 'wed', windowDay: 3);
      await settledNext(sessionId, id: 'thu', windowDay: 4);

      final late = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => afterMidnight),
      ]);
      await late.read(eveningShutdownProvider.notifier).closeDay();
      late.dispose();

      final rollover = await rolloverIds();
      expect(rollover, contains('tue'));
      expect(rollover, contains('wed'));
      expect(rollover, isNot(contains('thu')));
    });

    test('Daily Planning\'s own day answers when it launched the shutdown',
        () async {
      // The shutdown runs at 18:00 on the Monday, and the next plan is
      // minutes away: the day being planned is the Monday, so a window that
      // opens this afternoon still counts, and one that opens on Tuesday does
      // not.
      await _insertTodo(db, id: 'thisAfternoon');
      await _insertTodo(db, id: 'tomorrow');
      final sessionId = await db.focusSessionDao.openSession(
        userId: _uid,
        taskIds: ['thisAfternoon', 'tomorrow'],
        now: DateTime(2026, 11, 22, 9),
      );
      await settledNext(sessionId, id: 'thisAfternoon', windowDay: 1);
      await settledNext(sessionId, id: 'tomorrow', windowDay: 2);

      final planning = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => DateTime(2026, 11, 23, 9)),
      ]);
      planning
          .read(shutdownThenPlanProvider.notifier)
          .set(true);
      await planning.read(eveningShutdownProvider.notifier).closeDay();
      planning.dispose();

      final rollover = await rolloverIds();
      expect(rollover, contains('thisAfternoon'));
      expect(rollover, isNot(contains('tomorrow')));
    });
  });

  group('splitMoreWorkOutcomes', () {
    Todo todo(String id) => Todo(
          id: id,
          title: 'Work $id',
          createdAt: DateTime(2026, 11, 23),
          intent: 'next',
          userId: _uid,
        );

    test('work that carries over, work its time holds back, and work the '
        'user chose are three different groups', () {
      final split = splitMoreWorkOutcomes(
        [todo('later'), todo('thu'), todo('left'), todo('someday')],
        notOpenOutcomeIds: const {'thu'},
        dispositions: const {'left': 'leave', 'someday': 'maybe'},
        moreWorkVerdictOutcomeIds: const {},
      );

      expect(split.later.map((t) => t.id), ['later']);
      expect(split.whenItOpens.map((t) => t.id), ['thu']);
      expect(split.notCarriedOver.map((t) => t.id), ['left', 'someday']);
    });

    test('a Disposition the user chose is not the time rule\'s to explain', () {
      // Someday/Maybe moves the Outcome off Next, so it cannot sit under the
      // heading that says the work stays on Next.
      final split = splitMoreWorkOutcomes(
        [todo('someday')],
        notOpenOutcomeIds: const {'someday'},
        dispositions: const {'someday': 'maybe'},
        moreWorkVerdictOutcomeIds: const {},
      );

      expect(split.whenItOpens, isEmpty);
      expect(split.notCarriedOver.map((t) => t.id), ['someday']);
    });

    test('an Outcome its time holds back stays in the time half, whoever '
        'chose its Disposition', () {
      final split = splitMoreWorkOutcomes(
        [todo('left')],
        notOpenOutcomeIds: const {'left'},
        dispositions: const {'left': 'leave'},
        moreWorkVerdictOutcomeIds: const {},
      );

      expect(split.whenItOpens.map((t) => t.id), ['left']);
      expect(split.notCarriedOver, isEmpty);
    });

    test('a tapped Roll Over carries over even when the time says otherwise',
        () {
      final split = splitMoreWorkOutcomes(
        [todo('tapped')],
        notOpenOutcomeIds: const {'tapped'},
        dispositions: const {'tapped': 'rollover'},
        moreWorkVerdictOutcomeIds: const {},
      );

      expect(split.later.map((t) => t.id), ['tapped']);
      expect(split.whenItOpens, isEmpty);
    });

    test('a held "more work later" verdict is still the rule\'s to decide', () {
      final split = splitMoreWorkOutcomes(
        [todo('held')],
        notOpenOutcomeIds: const {'held'},
        dispositions: const {'held': 'rollover'},
        moreWorkVerdictOutcomeIds: const {'held'},
      );

      expect(split.whenItOpens.map((t) => t.id), ['held']);
      expect(split.notCarriedOver, isEmpty);
    });
  });

  group("rolloverTimeNotOpenOutcomeIdsProvider follows a Place's hours", () {
    late GtdDatabase db;

    /// Monday to Friday, 11:00 to 20:00, with no zone: read on the test
    /// machine's clock.
    final storeHours = TimeWindowHours.create({
      for (var day = 1; day <= 5; day++)
        day: (startMinute: 11 * 60, endMinute: 20 * 60),
    })!;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = GtdDatabase(NativeDatabase.memory());
    });

    tearDown(() async => db.close());

    ProviderContainer containerAt(DateTime clock) {
      final container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => clock),
      ]);
      addTearDown(container.dispose);
      return container;
    }

    /// An Outcome with a current Action, whose Action is [actionId].
    Future<String> outcome(String id) async {
      await _insertTodo(db, id: id);
      await seedCurrentAction(
        db,
        outcomeId: id,
        text: 'work',
        userId: _uid,
        id: 'cur-$id',
      );
      return id;
    }

    Future<String> namedPlace(String name, {TimeWindowHours? hours}) async {
      final placeId = await db.placeDao.createNamedPlace(
        name: name,
        latitudeDegrees: 52.37,
        longitudeDegrees: 4.89,
        radiusMeters: 150,
        userId: _uid,
      );
      expect(placeId, isNotNull);
      if (hours != null) {
        await db.placeDao.setPlaceHours(placeId: placeId!, hours: hours);
      }
      return placeId!;
    }

    Future<void> attachWindow(String actionId, Map<int, DayHours> hours) async {
      final windowId = await db.timeWindowDao
          .createTimeWindow(name: 'W$actionId', hours: hours, userId: _uid);
      await db.actionDao.setTimeWindow(actionId, windowId);
    }

    /// Reads the rule, waiting for every live source it depends on — the
    /// current times, the Place's hours and the closing day. An answer that
    /// arrives before the hours do would be an empty set that means nothing.
    Future<Set<String>> read(ProviderContainer container) async {
      final sub =
          container.listen(rolloverTimeNotOpenOutcomeIdsProvider, (_, _) {});
      addTearDown(sub.close);

      Future<void> firstValue<T>(
        ProviderListenable<AsyncValue<T>> provider,
      ) {
        final ready = Completer<void>();
        final source = container.listen(provider, (_, next) {
          if (next.hasValue && !ready.isCompleted) ready.complete();
        }, fireImmediately: true);
        addTearDown(source.close);
        return ready.future.timeout(const Duration(seconds: 5));
      }

      await Future.wait([
        firstValue(currentTimesProvider),
        firstValue(placeHoursProvider),
        firstValue(shutdownClosingDayProvider),
      ]);
      for (var i = 0; i < 200; i++) {
        final value = sub.read();
        if (value.hasValue) return value.requireValue;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return sub.read().requireValue;
    }

    test("names the Outcome whose Place does not open on the next plan's day",
        () async {
      final store = await namedPlace('Hardware store', hours: storeHours);
      final atStore = await outcome('store');
      await db.actionDao.setNamedPlace('cur-$atStore', store);
      // A Place with no hours hides nothing.
      final bare = await namedPlace('Somewhere');
      final atBare = await outcome('bare');
      await db.actionDao.setNamedPlace('cur-$atBare', bare);
      // An Action's own time wins over its Place's hours.
      final ownTime = await outcome('own');
      await db.actionDao.setNamedPlace('cur-$ownTime', store);
      await attachWindow('cur-$ownTime', {
        7: (startMinute: 9 * 60, endMinute: 17 * 60),
      });

      // Saturday 28 November 2026, 20:00: the next plan is for the Sunday.
      expect(await read(containerAt(DateTime(2026, 11, 28, 20))), {'store'});
    });

    test('is empty when the Place opens on the day the next plan is for',
        () async {
      final store = await namedPlace('Hardware store', hours: storeHours);
      final atStore = await outcome('store');
      await db.actionDao.setNamedPlace('cur-$atStore', store);

      // Sunday 29 November 2026, 20:00: the next plan is for the Monday, when
      // the store opens.
      expect(await read(containerAt(DateTime(2026, 11, 29, 20))), isEmpty);
    });

    test("follows Daily Planning's day when it launched the shutdown",
        () async {
      final store = await namedPlace('Hardware store', hours: storeHours);
      final atStore = await outcome('store');
      await db.actionDao.setNamedPlace('cur-$atStore', store);

      // Sunday 09:00: the plan being made is for the Sunday, when the store
      // is shut.
      final sunday = containerAt(DateTime(2026, 11, 29, 9));
      sunday.read(shutdownThenPlanProvider.notifier).set(true);
      expect(await read(sunday), {'store'});

      // Monday 09:00: the plan being made is for the Monday, when it opens.
      final monday = containerAt(DateTime(2026, 11, 30, 9));
      monday.read(shutdownThenPlanProvider.notifier).set(true);
      expect(await read(monday), isEmpty);
    });
  });

  group("Close Day follows a Place's hours", () {
    late GtdDatabase db;

    /// Monday to Friday, 11:00 to 20:00, with no zone: read on the test
    /// machine's clock.
    final storeHours = TimeWindowHours.create({
      for (var day = 1; day <= 5; day++)
        day: (startMinute: 11 * 60, endMinute: 20 * 60),
    })!;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = GtdDatabase(NativeDatabase.memory());
    });

    tearDown(() async => db.close());

    ProviderContainer containerAt(DateTime clock) {
      final container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        clockProvider.overrideWithValue(() => clock),
      ]);
      addTearDown(container.dispose);
      return container;
    }

    Future<String> namedPlace(String name, {TimeWindowHours? hours}) async {
      final placeId = await db.placeDao.createNamedPlace(
        name: name,
        latitudeDegrees: 52.37,
        longitudeDegrees: 4.89,
        radiusMeters: 150,
        userId: _uid,
      );
      expect(placeId, isNotNull);
      if (hours != null) {
        await db.placeDao.setPlaceHours(placeId: placeId!, hours: hours);
      }
      return placeId!;
    }

    /// Settles [id] as "more work later" and puts its current Action at
    /// [placeId], with a named window on [windowDay] when one is given.
    Future<void> settledAt(
      String sessionId, {
      required String id,
      String? placeId,
      int? windowDay,
    }) async {
      await _settleInSession(db, sessionId: sessionId, taskId: id);
      await _seedNextMove(db, id);
      final actionId = 'cur-$id';
      if (placeId != null) {
        await db.actionDao.setNamedPlace(actionId, placeId);
      }
      if (windowDay != null) {
        final windowId = await db.timeWindowDao.createTimeWindow(
          name: 'W$id',
          hours: {windowDay: (startMinute: 9 * 60, endMinute: 17 * 60)},
          userId: _uid,
        );
        await db.actionDao.setTimeWindow(actionId, windowId);
      }
    }

    /// A session that started on the morning of [day], so an ordinary
    /// shutdown closes [day] and rolls over to the next day.
    Future<String> session(List<String> taskIds, DateTime day) =>
        db.focusSessionDao.openSession(
          userId: _uid,
          taskIds: taskIds,
          now: DateTime(day.year, day.month, day.day, 9),
        );

    Future<List<String>> rolloverIds() =>
        db.focusSessionDao.getLastClosedSessionRolloverTaskIds();

    test("leaves out work whose Place does not open on the next plan's day",
        () async {
      final store = await namedPlace('Hardware store', hours: storeHours);
      final bare = await namedPlace('Somewhere');
      final saturday = DateTime(2026, 11, 28);

      await _insertTodo(db, id: 'store');
      await _insertTodo(db, id: 'bare');
      await _insertTodo(db, id: 'own');
      final sessionId = await session(['store', 'bare', 'own'], saturday);
      await settledAt(sessionId, id: 'store', placeId: store);
      await settledAt(sessionId, id: 'bare', placeId: bare);
      // An Action's own time wins: a Sunday window opens tomorrow.
      await settledAt(sessionId, id: 'own', placeId: store, windowDay: 7);

      await containerAt(DateTime(2026, 11, 28, 20))
          .read(eveningShutdownProvider.notifier)
          .closeDay();

      final rollover = await rolloverIds();
      expect(rollover, isNot(contains('store')),
          reason: 'the store does not open on the Sunday');
      expect(rollover, contains('bare'),
          reason: 'a Place with no hours hides nothing');
      expect(rollover, contains('own'),
          reason: "the Action's own time wins over its Place's hours");
    });

    test("carries over work whose Place opens on the next plan's day",
        () async {
      final store = await namedPlace('Hardware store', hours: storeHours);
      final sunday = DateTime(2026, 11, 29);

      await _insertTodo(db, id: 'store');
      final sessionId = await session(['store'], sunday);
      await settledAt(sessionId, id: 'store', placeId: store);

      await containerAt(DateTime(2026, 11, 29, 20))
          .read(eveningShutdownProvider.notifier)
          .closeDay();

      expect(await rolloverIds(), contains('store'),
          reason: 'the store opens on the Monday');
    });

    test("a Place that opens every day, with the Action's own window on "
        'another day, is still left out', () async {
      final always = await namedPlace(
        'Corner shop',
        hours: TimeWindowHours.create({
          for (var day = 1; day <= 7; day++)
            day: (startMinute: 9 * 60, endMinute: 17 * 60),
        })!,
      );
      final saturday = DateTime(2026, 11, 28);

      await _insertTodo(db, id: 'own');
      final sessionId = await session(['own'], saturday);
      await settledAt(sessionId, id: 'own', placeId: always, windowDay: 3);

      await containerAt(DateTime(2026, 11, 28, 20))
          .read(eveningShutdownProvider.notifier)
          .closeDay();

      expect(await rolloverIds(), isNot(contains('own')),
          reason: "the Action's own window does not open on the Sunday");
    });

    test('a tapped Roll Over carries over even when the Place is shut', () async {
      final store = await namedPlace('Hardware store', hours: storeHours);
      final saturday = DateTime(2026, 11, 28);

      await _insertTodo(db, id: 'store');
      final sessionId = await session(['store'], saturday);
      await settledAt(sessionId, id: 'store', placeId: store);

      final container = containerAt(DateTime(2026, 11, 28, 20));
      final notifier = container.read(eveningShutdownProvider.notifier);
      // The user reads the note and taps Roll Over anyway.
      notifier.rolloverTask('store');
      await notifier.closeDay();

      expect(await rolloverIds(), contains('store'),
          reason: 'an explicit choice always wins over the implied one');
    });

    test("Daily Planning's own day answers when it launched the shutdown",
        () async {
      final store = await namedPlace('Hardware store', hours: storeHours);
      final sunday = DateTime(2026, 11, 29);

      await _insertTodo(db, id: 'store');
      final sessionId = await session(['store'], sunday);
      await settledAt(sessionId, id: 'store', placeId: store);

      final planning = containerAt(DateTime(2026, 11, 29, 9));
      planning.read(shutdownThenPlanProvider.notifier).set(true);
      await planning.read(eveningShutdownProvider.notifier).closeDay();

      expect(await rolloverIds(), isNot(contains('store')),
          reason: 'the store does not open on the Sunday being planned');
    });
  });
}
