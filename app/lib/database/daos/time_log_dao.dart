/// DAO for [TimeLogs]: open/close focus stints and query per-task totals.
library;

import 'package:drift/drift.dart';
import '../../utils/uuid.dart';

import '../../sync/collection_codecs.dart';
import '../gtd_database.dart';
import 'action_dao.dart';
import 'sprint_dao.dart';

part 'time_log_dao.g.dart';

@DriftAccessor(tables: [TimeLogs, Todos, Actions])
class TimeLogDao extends DatabaseAccessor<GtdDatabase>
    with _$TimeLogDaoMixin {
  TimeLogDao(super.db);

  /// Opens a new focus log for [taskId] / [userId].
  ///
  /// Any currently-open log is defensively closed first to enforce the global
  /// single-open-log invariant (handles offline edge-cases with stale rows).
  ///
  /// [focusSessionId] links this log to the active [FocusSession] row; callers
  /// that manage sessions directly (e.g. [FocusSessionDao.setCurrentTask]) pass
  /// it; legacy callers omit it and the field is left null.
  ///
  /// [now] is injectable for deterministic testing; defaults to [DateTime.now].
  Future<void> openLog({
    required String taskId,
    required String userId,
    String? focusSessionId,
    DateTime? now,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc();
    var wroteAction = false;
    await attachedDatabase.capturing(() async {
      // Resolve the Outcome's current Action *inside* the transaction so a
      // concurrent supersede between resolve and insert cannot mis-attribute,
      // and so attributing to a planned/terminated row is impossible by
      // construction — the resolver filters `role = 'current'` (issue #476).
      final resolved =
          await ActionDao.ensureCurrentActionIdFor(attachedDatabase, taskId, ts);
      final actionId = resolved.actionId;
      wroteAction = resolved.wroteAction;
      // Close any pre-existing open log.
      final stillOpen =
          await (select(timeLogs)..where((t) => t.endedAt.isNull())).get();
      await (update(timeLogs)..where((t) => t.endedAt.isNull()))
          .write(TimeLogsCompanion(endedAt: Value(ts.toIso8601String())));
      for (final row in stillOpen) {
        captureLogClosed(row.id, ts);
      }
      // A Sprint never outlives its TimeLog (issue #910).
      await SprintDao.closeRunningSprintsOfLogs(attachedDatabase, ts, stillOpen);
      // Insert the new open log.
      final id = uuid.v4();
      await into(timeLogs).insert(TimeLogsCompanion(
        id: Value(id),
        userId: Value(userId),
        taskId: Value(taskId),
        actionId: Value(actionId),
        startedAt: Value(ts.toIso8601String()),
        endedAt: const Value(null),
        focusSessionId: Value(focusSessionId),
      ));
      captureLogOpened(
        attachedDatabase,
        id: id,
        userId: userId,
        taskId: taskId,
        actionId: actionId,
        startedAtIso: ts.toIso8601String(),
        focusSessionId: focusSessionId,
      );
    });
    if (wroteAction) {
      attachedDatabase.notifyActionsViewWrite();
      attachedDatabase.notifyTodosViewWrite();
    }
  }

  /// A stint's full field set — the create assertion every peer builds the row
  /// from. `started_at` / `ended_at` are TEXT columns, so their stored strings
  /// travel opaque (see `collection_codecs.dart`).
  ///
  /// [endedAtIso] is null for a stint that is still running. A manual log
  /// (issue #1347) is written closed, so it carries its end here and the
  /// assertion travels the whole row at once.
  static void captureLogOpened(
    GtdDatabase db, {
    required String id,
    required String userId,
    required String taskId,
    required String? actionId,
    required String startedAtIso,
    required String? focusSessionId,
    String? endedAtIso,
  }) {
    db.opCapture.write(
      collection: timeLogsCollection,
      entityId: id,
      fields: {
        'user_id': userId,
        'task_id': taskId,
        'action_id': actionId,
        'started_at': startedAtIso,
        'ended_at': endedAtIso,
        'focus_session_id': focusSessionId,
      },
    );
  }

  void captureLogClosed(String id, DateTime ts) => captureLogClosedOn(
        attachedDatabase,
        id,
        ts,
      );

  static void captureLogClosedOn(GtdDatabase db, String id, DateTime ts) {
    db.opCapture.write(
      collection: timeLogsCollection,
      entityId: id,
      fields: {'ended_at': ts.toIso8601String()},
    );
  }

  /// Writes a **closed** stint of [minutes] minutes against the Outcome's
  /// current Action, typed by hand (issue #1347).
  ///
  /// The counterpart of [openLog]: a stint the user states rather than one a
  /// clock measures. It is written closed in one go, because there is no stint
  /// to run — and it lands on the Action the caller's own write goes on to
  /// complete, in the same transaction.
  ///
  /// The interval ends at the earlier of [ts] and the start of the earliest
  /// open row, so a manual log can never overlap an open stint: two devices
  /// can each leave one open (see [_newestOpenLogQuery]), and this waits for
  /// the earlier of them.
  ///
  /// The Action is resolved inside the caller's transaction, the
  /// title-as-action fallback included, so an Actionless Outcome gets a real
  /// Action to hold the log. The open FocusSession is the attribution; there
  /// is none on an ordinary day, which is ordinary ad-hoc engagement.
  /// [focusSessionId] names the session to attribute the stint to when the
  /// caller knows it — Close Day writes the time the user spent on an
  /// Outcome it never planned against the session it is closing, which is
  /// still open and so the same session, but stated rather than looked up.
  ///
  /// Writes nothing when [minutes] is not positive, when the Outcome is gone,
  /// or when it carries no Action and none can be minted for it.
  ///
  /// Returns the log's id, and whether the fallback had to mint an Action.
  Future<({String? logId, bool wroteAction})> applyManualTimeLog({
    required String outcomeId,
    required int minutes,
    required DateTime ts,
    String? focusSessionId,
  }) async {
    if (minutes <= 0) return (logId: null, wroteAction: false);
    final now = ts.toUtc();
    final outcome = await (attachedDatabase.select(attachedDatabase.todos)
          ..where((t) => t.id.equals(outcomeId)))
        .getSingleOrNull();
    if (outcome == null) return (logId: null, wroteAction: false);
    final resolved = await ActionDao.ensureCurrentActionIdFor(
        attachedDatabase, outcomeId, now);
    final actionId = resolved.actionId;
    if (actionId == null) return (logId: null, wroteAction: false);
    final session = focusSessionId != null
        ? null
        : await attachedDatabase.focusSessionDao.getActiveSession();
    final attributedSessionId = focusSessionId ?? session?.id;
    // The end is the earlier of now and the earliest open stint's start: a
    // manual log waits for the open stint rather than overlapping it.
    var end = now;
    final open =
        await (select(timeLogs)..where((t) => t.endedAt.isNull())).get();
    for (final row in open) {
      final started = DateTime.tryParse(row.startedAt);
      if (started == null) continue;
      if (started.isBefore(end)) end = started.toUtc();
    }
    final start = end.subtract(Duration(minutes: minutes));
    final id = uuid.v4();
    await into(timeLogs).insert(TimeLogsCompanion(
          id: Value(id),
          userId: Value(outcome.userId),
          taskId: Value(outcomeId),
          actionId: Value(actionId),
          startedAt: Value(start.toIso8601String()),
          endedAt: Value(end.toIso8601String()),
          focusSessionId: Value(attributedSessionId),
        ));
    captureLogOpened(
      attachedDatabase,
      id: id,
      userId: outcome.userId,
      taskId: outcomeId,
      actionId: actionId,
      startedAtIso: start.toIso8601String(),
      focusSessionId: attributedSessionId,
      endedAtIso: end.toIso8601String(),
    );
    return (logId: id, wroteAction: resolved.wroteAction);
  }

  /// Closes the open log for [taskId], if any.
  ///
  /// [now] is injectable for deterministic testing; defaults to [DateTime.now].
  Future<void> closeLog({required String taskId, DateTime? now}) async {
    final ts = (now ?? DateTime.now()).toUtc();
    await attachedDatabase.capturing(() async {
      final open = await (select(timeLogs)
            ..where((t) => t.taskId.equals(taskId) & t.endedAt.isNull()))
          .get();
      await (update(timeLogs)
            ..where((t) => t.taskId.equals(taskId) & t.endedAt.isNull()))
          .write(TimeLogsCompanion(endedAt: Value(ts.toIso8601String())));
      for (final row in open) {
        captureLogClosed(row.id, ts);
      }
      // A Sprint never outlives its TimeLog (issue #910).
      await SprintDao.closeRunningSprintsOfLogs(attachedDatabase, ts, open);
    });
  }

  /// Stream that emits the currently-open log, or null.
  Stream<TimeLog?> watchActiveLog() {
    return _newestOpenLogQuery().watchSingleOrNull();
  }

  /// The currently-open log, or null — read once, not watched.
  ///
  /// The one-shot counterpart of [watchActiveLog], for a caller that needs the
  /// open stint's task and start time and does not want a live watch: the
  /// focus list's Resume reads the row a restart left behind. Not
  /// `watchActiveLog().first` — a Drift watch reached from a widget test
  /// never delivers its first event (docs/TESTING.md § Frontend).
  Future<TimeLog?> getActiveLog() async {
    final rows = await _newestOpenLogQuery().get();
    return rows.isEmpty ? null : rows.first;
  }

  /// The open stint, newest first.
  ///
  /// Two devices can each open a stint while offline, and after sync both
  /// rows are open: nothing in the sync or import path closes one of them.
  /// The live engagement is therefore the **newest** open stint — the same
  /// pick the Sprint timer makes (`sprint_timer_provider.dart`), so the timer
  /// and the recovery never name different tasks.
  ///
  /// The query is limited to one row: a single-row read (`getSingleOrNull`,
  /// `watchSingleOrNull`) throws a [StateError] when two rows are open.
  Selectable<TimeLog> _newestOpenLogQuery() {
    return (select(timeLogs)
          ..where((t) => t.endedAt.isNull())
          ..orderBy([(t) => OrderingTerm.desc(t.startedAt)])
          ..limit(1));
  }

  /// One stint's minutes, ceiling-rounded, for a `time_logs` row under SQL alias
  /// [logAlias].
  ///
  /// The single spelling of the arithmetic every time-spent derivation below
  /// shares: an open row (`ended_at IS NULL`) is valued at the current UTC time.
  /// Ceiling is applied **per stint**, not to the sum, so three 30-second stints
  /// read as three minutes — which is what makes two derivations at different
  /// grains comparable only when they share this expression verbatim.
  ///
  /// SQLite has no `CEIL()`, so the ceiling is spelled as integer division:
  /// `ceil(a / b) == (a + b - 1) / b` for a non-negative integer `a`, because
  /// SQLite's `/` on two integers truncates toward zero. The operand is an
  /// **exact integer millisecond count**, which is the whole point of this
  /// spelling (issue #615): the arithmetic must not run in floating point.
  /// `unixepoch(…, 'subsec')` yields seconds-since-epoch of magnitude ~1.7e9,
  /// so `ROUND(… * 1000)` lands on an exact millisecond; `julianday()` — the
  /// obvious alternative — returns days-since-4714-BC of magnitude ~2.46e6,
  /// whose double-precision grain is ~47µs of error **in either direction**.
  /// A whole-minute stint therefore reads as `1.00000061` minutes about half
  /// the time under `julianday()`, so *any* true ceiling over that float
  /// inflates ordinary stints by a full minute. The `+ 0.9999` epsilon this
  /// replaced masked that noise, at the cost of swallowing every genuine
  /// remainder under 6ms.
  ///
  /// `MAX(0, …)` clamps a clock-skewed row (`ended_at`, or `now` for an open
  /// row, before `started_at`) to zero elapsed. Skew is not merely mis-rounded
  /// without it: a negative summand would *reduce* an Outcome's total, so a
  /// skewed stint could cancel out a real one.
  static String _stintMinutesCeilSql(String logAlias) => 'CAST('
      '  (MAX(0, CAST(ROUND('
      '     (unixepoch(COALESCE($logAlias.ended_at, \'now\'), \'subsec\')'
      '      - unixepoch($logAlias.started_at, \'subsec\')) * 1000'
      '   ) AS INTEGER)) + 59999) / 60000 '
      'AS INTEGER)';

  /// Correlated SQL subquery: ceiling-rounded total minutes across all
  /// `time_logs` rows whose `task_id` equals [taskIdRef] (a SQL expression,
  /// e.g. `'t.id'` or a bound `'?'`). The inner alias `dtl` is chosen to avoid
  /// colliding with outer-query table aliases.
  ///
  /// This is the single derivation of time-spent at the Outcome grain, and
  /// `time_logs` is its only source of truth — nothing stores a total (issue
  /// #604, ADR-0030). A surface that renders one embeds this, calls
  /// [totalMinutesForTask], or watches [watchTotalMinutesByTask].
  static String totalMinutesSubquery(String taskIdRef) =>
      '(SELECT COALESCE(SUM(${_stintMinutesCeilSql('dtl')}), 0) '
      'FROM time_logs dtl WHERE dtl.task_id = $taskIdRef)';

  /// Grouped SQL subquery: ceiling-rounded total minutes per Outcome, in one
  /// pass over `time_logs`.
  ///
  /// The batched shape of [totalMinutesSubquery]: the same arithmetic (both
  /// go through [_stintMinutesCeilSql]) and the same cumulative scope, but
  /// grouped by Outcome instead of correlated to a single row. `time_logs`
  /// carries no index on `task_id`, so a correlated sum scans the log rows
  /// again for every Outcome a surface lists; this reads them once and the
  /// caller joins the result.
  ///
  /// Outcomes with no stints are absent, not zero: read the join as
  /// `COALESCE(total_minutes, 0)`.
  static String totalMinutesByTaskGroupedSubquery() =>
      '(SELECT dtl.task_id AS task_id, '
      'COALESCE(SUM(${_stintMinutesCeilSql('dtl')}), 0) AS total_minutes '
      'FROM time_logs dtl GROUP BY dtl.task_id)';

  /// Correlated SQL subquery: ceiling-rounded total minutes across all
  /// `time_logs` rows whose `action_id` equals [actionIdRef] (a SQL expression,
  /// e.g. `'actions.id'` or a bound `'?'`) — the Action-grain counterpart of
  /// [totalMinutesSubquery], with identical arithmetic.
  ///
  /// Embedded by `ActionDao.watchTerminatedActions` so an Outcome's history
  /// renders what each Action cost in one joined query rather than one lookup
  /// per row (issue #478). Legacy rows with a NULL `action_id` are counted at
  /// the Outcome grain by [totalMinutesSubquery] and belong to no Action, so
  /// they are absent here — the two derivations do not have to agree row-wise.
  ///
  /// The open-row (`ended_at IS NULL`) branch is defensive: every terminal
  /// Action transition closes that Action's open log first (issue #476), so a
  /// terminated Action should have none. The inner alias `dtla` avoids
  /// colliding with [totalMinutesSubquery]'s `dtl` when both appear in one
  /// query.
  static String totalMinutesSubqueryForAction(String actionIdRef) =>
      '(SELECT COALESCE(SUM(${_stintMinutesCeilSql('dtla')}), 0) '
      'FROM time_logs dtla WHERE dtla.action_id = $actionIdRef)';

  /// Ceiling-rounded sum of minutes spent on [taskId] across all log rows.
  ///
  /// See [totalMinutesSubquery] for the derivation semantics.
  Future<int> totalMinutesForTask(String taskId) async {
    final result = await customSelect(
      'SELECT ${totalMinutesSubquery('?')} AS total_minutes',
      variables: [Variable<String>(taskId)],
      readsFrom: {timeLogs},
    ).getSingle();
    return result.read<int>('total_minutes');
  }

  /// Minutes logged per Outcome, keyed by `time_logs.task_id`, re-emitted
  /// whenever a stint is opened, closed or synced in.
  ///
  /// The batched sibling of [totalMinutesForTask], with the same arithmetic (both
  /// go through [_stintMinutesCeilSql]) and the same cumulative scope: every
  /// stint ever logged against the Outcome, not just the open session's. It
  /// exists for the surfaces that render a *list* of totals — the Evening
  /// Shutdown Review steps, which also fold them into a session total — where one
  /// read per row would be a query per card and a sum that settles a frame late.
  ///
  /// **Outcomes with no stints are absent, not zero**: an aggregate over
  /// `time_logs` cannot enumerate them, and inventing a key per Outcome would
  /// need a join the callers do not want. Read it as `map[id] ?? 0`.
  Stream<Map<String, int>> watchTotalMinutesByTask() {
    return customSelect(
      'SELECT task_id, COALESCE(SUM(${_stintMinutesCeilSql('dtl')}), 0) '
      '  AS total_minutes '
      'FROM time_logs dtl GROUP BY task_id',
      readsFrom: {timeLogs},
    ).watch().map((rows) => {
          for (final row in rows)
            row.read<String>('task_id'): row.read<int>('total_minutes'),
        });
  }
}
