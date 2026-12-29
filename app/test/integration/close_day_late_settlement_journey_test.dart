/// Close Day against a sync write that lands just before its close transaction
/// (#1630): another device settles, completes or dispositions an Outcome while
/// this device is closing the day. The Disposition the Outcome leaves with must
/// come from the state the close itself sees.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

// Must match currentUserIdProvider.build() default so the notifier finds tasks.
const _uid = 'local';

/// Monday 23 November 2026, 20:00. An ordinary shutdown, so the next plan is
/// for Tuesday.
final _monday = DateTime(2026, 11, 23, 20);

final _settledAt = DateTime.utc(2026, 11, 23, 10);

/// Runs [land] at the last instant before the next captured transaction opens —
/// the close transaction, when armed just before `closeDay()` — the way a sync
/// write from another device would arrive. No timing is involved.
class _LandsBeforeClose extends GtdDatabase {
  _LandsBeforeClose(super.executor);

  Future<void> Function()? land;
  int landedCount = 0;

  @override
  Future<T> capturing<T>(Future<T> Function() body) async {
    final pending = land;
    land = null; // once, and never for its own writes
    if (pending != null) {
      await pending();
      landedCount++;
    }
    return super.capturing(body);
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late _LandsBeforeClose db;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = _LandsBeforeClose(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      clockProvider.overrideWithValue(() => _monday),
    ]);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> seedOutcome(String id) async {
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value('Task $id'),
          intent: const Value('next'),
          userId: const Value(_uid),
          createdAt: Value(_settledAt),
          updatedAt: Value(_settledAt),
        ));
  }

  /// A session that started on the Monday morning, so an ordinary shutdown
  /// closes the Monday and rolls over to Tuesday.
  Future<String> openSession(List<String> taskIds) =>
      db.focusSessionDao.openSession(
        userId: _uid,
        taskIds: taskIds,
        now: DateTime(2026, 11, 23, 9),
      );

  /// The two facts that make [taskId] Settled: an Action of the Outcome
  /// completed inside [sessionId] (evidenced by a session-attributed TimeLog
  /// naming it), and a re-clarification stamp at or after that completion.
  Future<void> settleInSession(String sessionId, String taskId) async {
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
          startedAt: Value(_settledAt
              .subtract(const Duration(minutes: 25))
              .toIso8601String()),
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
  Future<void> seedNextMove(String taskId) =>
      db.into(db.actions).insert(ActionsCompanion(
            id: Value('cur-$taskId'),
            outcomeId: Value(taskId),
            userId: const Value(_uid),
            actionText: const Value('the next move'),
            role: const Value('current'),
            createdAt: Value(_settledAt.add(const Duration(minutes: 1))),
          ));

  Future<void> settleNext(String sessionId, String taskId) async {
    await settleInSession(sessionId, taskId);
    await seedNextMove(taskId);
  }

  /// Gives [taskId] a person Tag and no current Action, so it buckets as
  /// `waitingFor`.
  Future<void> delegate(String taskId) async {
    await db.into(db.tags).insert(const TagsCompanion(
          id: Value('tag-person'),
          name: Value('Trixy'),
          type: Value('person'),
          userId: Value(_uid),
        ));
    await db.into(db.todoTags).insert(TodoTagsCompanion(
          id: Value('tt-$taskId'),
          todoId: Value(taskId),
          tagId: const Value('tag-person'),
          userId: const Value(_uid),
        ));
  }

  Future<String?> planDisposition(String taskId) async =>
      (await (db.select(db.focusSessionTasks)
                ..where((fst) => fst.taskId.equals(taskId)))
              .getSingle())
          .disposition;

  /// The read behind both carry-over displays: Now's "Carried over from last
  /// session" and the next Daily Planning's pre-selection.
  Future<List<String>> rolloverIds() =>
      db.focusSessionDao.getLastClosedSessionRolloverTaskIds();

  /// Closes the day with [lateWrite] landing just before the close transaction.
  Future<void> closeDayAfter(Future<void> Function() lateWrite) async {
    // Loading the preferences opens a captured transaction of its own. It has
    // to be done before the write is armed, or that transaction takes it.
    await container.read(syncedPreferencesProvider.future);
    db.land = lateWrite;
    await container.read(eveningShutdownProvider.notifier).closeDay();
    expect(db.landedCount, 1, reason: 'the other device\'s write landed');
  }

  test('a Plan member settled as "more work later" just before the close '
      'carries over', () async {
    await seedOutcome('X');
    final sessionId = await openSession(['X']);

    await closeDayAfter(() => settleNext(sessionId, 'X'));

    expect(await planDisposition('X'), 'rollover');
    expect(await rolloverIds(), contains('X'));
  });

  test('an off-Plan Outcome whose stint and Settlement both land late carries '
      'over, and stays off the Plan', () async {
    await seedOutcome('P');
    await seedOutcome('X');
    final sessionId = await openSession(['P']);

    await closeDayAfter(() => settleNext(sessionId, 'X'));

    final rows = await db.select(db.focusSessionDispositions).get();
    expect({for (final r in rows) r.taskId: r.disposition}, {'X': 'rollover'});
    final planRows = await db.select(db.focusSessionTasks).get();
    expect(planRows.map((r) => r.taskId), ['P']);
    expect(await rolloverIds(), contains('X'));
  });

  test('a time that lands late, and does not open on the next plan\'s day, '
      'leaves the Outcome out', () async {
    await seedOutcome('X');
    final sessionId = await openSession(['X']);
    await settleNext(sessionId, 'X');
    // Wednesday only; the next plan is for Tuesday.
    final windowId = await db.timeWindowDao.createTimeWindow(
      name: 'Wednesdays',
      hours: {3: (startMinute: 9 * 60, endMinute: 17 * 60)},
      userId: _uid,
    );

    await closeDayAfter(
        () async => db.actionDao.setTimeWindow('cur-X', windowId));

    expect(await planDisposition('X'), 'leave');
    expect(await rolloverIds(), isNot(contains('X')));
  });

  test('a Disposition another device put on the row just before the close '
      'stands', () async {
    await seedOutcome('X');
    final sessionId = await openSession(['X']);
    await settleNext(sessionId, 'X');

    await closeDayAfter(() async {
      await (db.update(db.focusSessionTasks)
            ..where((fst) => fst.taskId.equals('X')))
          .write(const FocusSessionTasksCompanion(disposition: Value('leave')));
    });

    expect(await planDisposition('X'), 'leave');
  });

  test('an Outcome completed just before the close gets no Disposition',
      () async {
    await seedOutcome('X');
    final sessionId = await openSession(['X']);
    await settleNext(sessionId, 'X');

    await closeDayAfter(() async {
      await (db.update(db.todos)..where((t) => t.id.equals('X'))).write(
        TodosCompanion(doneAt: Value(_settledAt.toIso8601String())),
      );
    });

    expect(await planDisposition('X'), isNull);
  });

  test('an Outcome delegated just before the close leaves the session with '
      '"leave"', () async {
    await seedOutcome('X');
    final sessionId = await openSession(['X']);

    await closeDayAfter(() async {
      await settleInSession(sessionId, 'X');
      await delegate('X');
    });

    expect(await planDisposition('X'), 'leave');
  });

  test('the user\'s own choice beats a Settlement that lands late', () async {
    await seedOutcome('X');
    final sessionId = await openSession(['X']);
    final notifier = container.read(eveningShutdownProvider.notifier);
    await notifier.loadUnfinishedSnapshot();
    notifier.returnToNext('X');

    await closeDayAfter(() => settleNext(sessionId, 'X'));

    expect(await planDisposition('X'), 'leave');
  });
}
