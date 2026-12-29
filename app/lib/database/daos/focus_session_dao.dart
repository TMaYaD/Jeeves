/// DAO for FocusSession lifecycle: open/close sessions, set current task,
/// and query session tasks for display.
library;

import 'package:drift/drift.dart';
import '../../utils/uuid.dart';
import 'package:uuid/enums.dart' show Namespace;

import '../../sync/collection_codecs.dart';
import '../../sync/ids.dart' show focusSessionTaskIdFor;
import '../../models/new_outcome_draft.dart';
import '../../models/routing_kind.dart';
import '../../models/sublist_choice.dart';
import '../../models/time_choice.dart';
import '../../models/time_context.dart';
import '../gtd_database.dart';
import 'action_dao.dart';
import 'sprint_dao.dart' show SprintDao;
import 'time_log_dao.dart' show TimeLogDao;
import 'todo_dao.dart' show TodoDao, localToday, nextPersonArmSql;

part 'focus_session_dao.g.dart';

/// Deterministic `focus_session_dispositions.id` for the (sessionId, taskId)
/// pair.
///
/// The op log names an entity by one id, so the row needs an
/// explicit one; deriving it from the pair makes re-recording a disposition
/// collapse under INSERT OR REPLACE onto the same row instead of accumulating
/// duplicates (todo_tags / capture_outcomes precedent).
String focusSessionDispositionIdFor(String sessionId, String taskId) => uuid.v5(
      Namespace.url.value,
      'jeeves://focus_session_disposition/$sessionId/$taskId',
    );

/// Deterministic `focus_session_planning_bypasses.id` for the (sessionId,
/// taskId) pair — the same derivation scheme as the disposition id above.
String focusSessionPlanningBypassIdFor(String sessionId, String taskId) =>
    uuid.v5(
      Namespace.url.value,
      'jeeves://focus_session_planning_bypass/$sessionId/$taskId',
    );

/// Deterministic `focus_session_reschedules.id` for the (sessionId, taskId)
/// pair, so repeated due-date edits in one session collapse onto one row.
String focusSessionRescheduleIdFor(String sessionId, String taskId) => uuid.v5(
      Namespace.url.value,
      'jeeves://focus_session_reschedule/$sessionId/$taskId',
    );

/// An Outcome that is Bypassed, with how many FocusSessions passed it over
/// since its floor.
class BypassedOutcome {
  const BypassedOutcome({
    required this.outcome,
    required this.passedOverSessionCount,
  });

  final Todo outcome;
  final int passedOverSessionCount;
}

/// How an Outcome **Settled** in a FocusSession — one bucket per Settled
/// Outcome, assigned by the ladder in
/// [FocusSessionDao.watchActiveSessionSettlements].
///
/// This is a **presentation ordering** for the Evening Shutdown summary, not a
/// statement about GTD List membership. Next and Waiting For overlap by design
/// (`TodoDao.watchNext`), so a mutually-exclusive bucket could never equal List
/// membership — and nothing here needs it to. Settling writes nothing, so an
/// Outcome's Lists are exactly what its verdict left them.
enum SessionSettlement { done, next, waitingFor, someday }

/// The FocusSession a close was asked for is no longer open.
///
/// A session closes only by explicit user action (ADR-0020), but that action
/// can happen somewhere else: the user closes the day on another device, or a
/// sync brings that close in, while the Evening Shutdown ritual is still open
/// here. The Dispositions and the off-Plan minutes the user just stated belong
/// to that session, and writing them onto a session that has already ended
/// would put one day's work on another's day.
///
/// The close refuses instead of writing nothing and reporting success, so the
/// ritual can say so and the user keeps what they stated. The refusal is
/// raised inside the close's transaction, so nothing is committed by it.
class SessionAlreadyClosed implements Exception {
  const SessionAlreadyClosed(this.sessionId);

  /// The session the close was asked for.
  final String sessionId;

  @override
  String toString() => 'SessionAlreadyClosed($sessionId)';
}

/// The session's Review surface holds an Outcome that is not completed, and
/// the close has no Disposition to give it.
///
/// Every non-completed Outcome on the Review surface leaves the session with
/// a Disposition (CONTEXT.md § Disposition). A close that has no review to
/// give — the all-done close, where every Outcome was already done — can
/// therefore only close a session whose surface holds nothing unfinished.
///
/// The check runs inside the transaction that closes the session, so an
/// Outcome that joins the surface between the caller's check and the close
/// (a stint that arrived through sync) cannot be left behind without its
/// Disposition. The refusal rolls the close back: the session stays open,
/// nothing is committed, and the caller sends the user to the full ritual,
/// which can dispose of that Outcome.
class UnfinishedSurfaceRefused implements Exception {
  const UnfinishedSurfaceRefused(this.outcomeIds);

  /// The Outcomes on the Review surface that are not completed.
  final Set<String> outcomeIds;

  @override
  String toString() => 'UnfinishedSurfaceRefused($outcomeIds)';
}

/// What a Close Day commit did to the session it was given.
///
/// A Close Day that closes the session and leaves something out says so here,
/// so the user is not left to find out later that their review did not land.
///
/// A commit that closed nothing raises [SessionAlreadyClosed] instead of
/// returning: the session it was given was not open, and the caller has to
/// hear that as a refusal rather than as a review that was saved.
class ReviewCloseResult {
  const ReviewCloseResult({
    this.unsavedDurationOutcomeIds = const {},
  });

  /// The Outcome ids whose typed duration was not written.
  ///
  /// The Outcome is gone, or it was completed on another device before Close
  /// Day, so no Action is left to hold the stint and the minutes the user
  /// typed have nowhere to go.
  final Set<String> unsavedDurationOutcomeIds;
}

@DriftAccessor(tables: [
  FocusSessions,
  FocusSessionTasks,
  FocusSessionDispositions,
  FocusSessionPlanningBypasses,
  FocusSessionReschedules,
  OutcomeBypassDecisions,
  TimeLogs,
  Todos,
  Actions,
  TodoTags,
  Tags,
])
class FocusSessionDao extends DatabaseAccessor<GtdDatabase>
    with _$FocusSessionDaoMixin {
  FocusSessionDao(super.db);

  /// Which open session is *the* open one when more than one exists: greatest
  /// `started_at`, tie-break smallest `id`. The most recently begun session wins,
  /// mirroring [ActionDao.winnerFirstOrderSql]'s rule for a multi-`current` set
  /// — the newer intent is the live one.
  ///
  /// The single-open-session invariant is enforced solely by [openSession]'s
  /// throw (ADR-0020), so a cross-device race can leave two open rows here. Every
  /// read therefore has to answer, and answer the *same* row: a reader that
  /// raised would take the Focus surface down over a state the writer's own
  /// documentation calls reachable, and readers disagreeing would render one
  /// session's Plan under another session's identity.
  ///
  /// Repair is not a read's job — the ordering resolves the conflict for display
  /// and leaves the losing row for Evening Shutdown to close, matching
  /// `ActionDao`'s split (writers converge, reads only order). One home so the
  /// rule cannot drift between the Dart readers and the SQL subselects below.
  static const openSessionWinnerFirstSql = 'ORDER BY started_at DESC, id ASC';

  /// [openSessionWinnerFirstSql] as Drift ordering terms.
  static List<OrderClauseGenerator<$FocusSessionsTable>>
      get _openSessionWinnerFirst => [
            (s) => OrderingTerm(
                expression: s.startedAt, mode: OrderingMode.desc),
            (s) => OrderingTerm(expression: s.id),
          ];

  /// Scalar subquery for the active session's id, for the list queries that
  /// join through it. Same winner rule as [getActiveSession], so the Plan and
  /// Review surfaces can never render one session's rows while the Focus surface
  /// names another.
  static const _activeSessionIdSql =
      '(SELECT id FROM focus_sessions WHERE ended_at IS NULL '
      '$openSessionWinnerFirstSql LIMIT 1)';

  /// Opens a new planning session for [userId] with [taskIds] as the day's
  /// task list.
  ///
  /// A FocusSession changes lifecycle state only by explicit user action:
  /// there is no implicit close of a still-open prior session (issue #460,
  /// ADR-0020). If a session is already open, this throws [StateError] — the
  /// caller must have the user close it via Evening Shutdown first. This throw
  /// is the **sole** enforcement of the single-open-session invariant: reduced
  /// state converges without consulting a local constraint, so two devices can
  /// each open a session offline and a schema-level guard would only fail the
  /// projection rather than prevent the conflict.
  ///
  /// Returns the new session's id. Runs atomically in a transaction.
  ///
  /// The session also records which Outcomes its Daily Planning **passed over**
  /// without planning them — a Bypassed signal, CONTEXT.md § Engagement.
  /// [skippedTaskIds] are the ones the user tapped Skip on. They land in the
  /// Plan's own scope, so a Planning performance that is abandoned records
  /// nothing.
  ///
  /// [pinnedStartByTaskId] carries the start times the user set during planning
  /// (`pinned_start_at`), written with the Plan row. Entries for Outcomes not in
  /// [taskIds] are ignored.
  ///
  /// [now] is injectable for deterministic testing; defaults to [DateTime.now].
  ///
  /// [id] lets a caller know the session's id before the write commits;
  /// defaults to a fresh v4.
  Future<String> openSession({
    required String userId,
    required List<String> taskIds,
    Set<String> skippedTaskIds = const {},
    Map<String, DateTime> pinnedStartByTaskId = const {},
    DateTime? now,
    String? id,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc().toIso8601String();
    final newId = id ?? uuid.v4();

    await attachedDatabase.capturing(() async {
      // Single-open-session invariant (ADR-0020): never auto-close a prior
      // session — that would silently destroy it without recording Review
      // dispositions. Refuse to open a second session; the UI gates on this by
      // routing the user through Evening Shutdown first.
      //
      // Fetch at most one open row rather than `getSingleOrNull()`: no
      // constraint prevents it (see above), so a sync conflict can leave more
      // than one session open, and
      // `getSingleOrNull()` would then throw Drift's opaque "Too many elements"
      // error instead of the ADR-specific guidance below. Ordered by the
      // winner rule so the id the guidance names is the session the readers
      // call active — the one Evening Shutdown will actually close.
      final openRows = await (select(focusSessions)
            ..where((s) => s.endedAt.isNull())
            ..orderBy(_openSessionWinnerFirst)
            ..limit(1))
          .get();
      final existing = openRows.isEmpty ? null : openRows.first;
      if (existing != null) {
        throw StateError(
          'A FocusSession (${existing.id}) is already open. Close it via '
          'Evening Shutdown before opening a new one — sessions never '
          'auto-close (ADR-0020).',
        );
      }

      // Insert the new open session.
      await into(focusSessions).insert(FocusSessionsCompanion(
        id: Value(newId),
        userId: Value(userId),
        startedAt: Value(ts),
        endedAt: const Value(null),
        currentTaskId: const Value(null),
      ));
      attachedDatabase.opCapture.write(
        collection: focusSessionsCollection,
        entityId: newId,
        fields: {
          'user_id': userId,
          'started_at': ts,
          'ended_at': null,
          'current_task_id': null,
        },
      );

      // Insert task rows. The row id is the pair derivation the log carries, so
      // the local row and the op address one entity from the start rather than
      // relying on the projector to realign a random id afterwards.
      for (var i = 0; i < taskIds.length; i++) {
        final planEntityId = focusSessionTaskIdFor(newId, taskIds[i]);
        final pinnedStart = pinnedStartByTaskId[taskIds[i]]?.toUtc();
        await into(focusSessionTasks).insert(FocusSessionTasksCompanion(
          id: Value(planEntityId),
          focusSessionId: Value(newId),
          taskId: Value(taskIds[i]),
          position: Value(i),
          pinnedStartAt: Value(pinnedStart),
          userId: Value(userId),
        ));
        attachedDatabase.opCapture.write(
          collection: focusSessionTasksCollection,
          entityId: planEntityId,
          fields: {
            'focus_session_id': newId,
            'task_id': taskIds[i],
            'position': i,
            'disposition': null,
            'pinned_start_at': encodeInstant(pinnedStart),
            'added_during_execution_at': null,
            'batch_id': null,
            'batch_suggestion_declined_at': null,
            'user_id': userId,
          },
        );
      }

      // A Bypassed signal: Outcomes the user skipped in this Planning and did
      // not plan after all.
      final skippedCandidates = skippedTaskIds.difference(taskIds.toSet());
      // An Outcome deleted since it was skipped leaves neither row nor op.
      final stillPresent = skippedCandidates.isEmpty
          ? <String>{}
          : (await (select(todos)
                    ..where((t) => t.id.isIn(skippedCandidates)))
                  .get())
              .map((t) => t.id)
              .toSet();
      final skipped = skippedCandidates.intersection(stillPresent);
      final recordedAt = DateTime.parse(ts).toUtc();
      for (final taskId in skipped) {
        final bypassId = focusSessionPlanningBypassIdFor(newId, taskId);
        await into(focusSessionPlanningBypasses).insert(
          FocusSessionPlanningBypassesCompanion(
            id: Value(bypassId),
            focusSessionId: Value(newId),
            taskId: Value(taskId),
            recordedAt: Value(recordedAt),
            userId: Value(userId),
          ),
          mode: InsertMode.insertOrReplace,
        );
        attachedDatabase.opCapture.write(
          collection: focusSessionPlanningBypassesCollection,
          entityId: bypassId,
          fields: {
            'focus_session_id': newId,
            'task_id': taskId,
            'recorded_at': encodeInstant(recordedAt),
            'user_id': userId,
          },
        );
      }
    });

    return newId;
  }

  /// Adds [taskId] to the Plan of the open session [sessionId] during
  /// Execution (issue #700), recording [now] as when it joined.
  ///
  /// The one write path that grows an already-open Plan, and only on the
  /// user's explicit act — engaging off-Plan never calls it. Capacity is
  /// advisory and lives in the UI; this never consults it.
  ///
  /// Returns false and changes nothing when the Outcome is already a Plan
  /// member, so a morning entry is never re-labelled as added late. Throws
  /// [StateError] when the session does not exist or is closed.
  Future<bool> addOutcomeToPlan({
    required String sessionId,
    required String taskId,
    DateTime? now,
  }) async {
    final addedAt = (now ?? DateTime.now()).toUtc();
    return attachedDatabase.capturing(() async {
      final session = await _requireOpenSession(sessionId);

      final planEntityId = focusSessionTaskIdFor(sessionId, taskId);
      final existing = await (select(focusSessionTasks)
            ..where((t) =>
                t.focusSessionId.equals(sessionId) & t.taskId.equals(taskId)))
          .getSingleOrNull();
      if (existing != null) return false;

      final maxPosition = focusSessionTasks.position.max();
      final lastPosition = await (selectOnly(focusSessionTasks)
            ..addColumns([maxPosition])
            ..where(focusSessionTasks.focusSessionId.equals(sessionId)))
          .map((row) => row.read(maxPosition))
          .getSingle();
      final position = lastPosition == null ? 0 : lastPosition + 1;

      await into(focusSessionTasks).insert(FocusSessionTasksCompanion(
        id: Value(planEntityId),
        focusSessionId: Value(sessionId),
        taskId: Value(taskId),
        position: Value(position),
        userId: Value(session.userId),
        addedDuringExecutionAt: Value(addedAt),
      ));
      attachedDatabase.opCapture.write(
        collection: focusSessionTasksCollection,
        entityId: planEntityId,
        fields: {
          'focus_session_id': sessionId,
          'task_id': taskId,
          'position': position,
          'disposition': null,
          'pinned_start_at': null,
          'added_during_execution_at': encodeInstant(addedAt),
          'batch_id': null,
          'batch_suggestion_declined_at': null,
          'user_id': session.userId,
        },
      );
      return true;
    });
  }

  /// The open session [sessionId], or a [StateError] when it does not exist or
  /// is closed.
  ///
  /// The one place the rule lives, so the single add and the batch cannot
  /// disagree about it.
  Future<FocusSession> _requireOpenSession(String sessionId) async {
    final session = await (select(focusSessions)
          ..where((s) => s.id.equals(sessionId)))
        .getSingleOrNull();
    if (session == null || session.endedAt != null) {
      throw StateError(
        'FocusSession $sessionId is not open; an Outcome can only be added '
        'to the Plan of an open session.',
      );
    }
    return session;
  }

  /// Adds [taskIds] to the open session [sessionId]'s Plan in one transaction,
  /// in the order given, each marked as added during Execution at [now].
  /// Members are skipped, as in [addOutcomeToPlan]. Returns how many joined.
  /// Throws [StateError], writing nothing, when the session is not open — for
  /// an empty request too, because the session is checked before the loop.
  Future<int> addOutcomesToPlan({
    required String sessionId,
    required List<String> taskIds,
    DateTime? now,
  }) async {
    final addedAt = now ?? DateTime.now();
    return attachedDatabase.capturing(() async {
      await _requireOpenSession(sessionId);
      var added = 0;
      for (final taskId in taskIds) {
        if (await addOutcomeToPlan(
          sessionId: sessionId,
          taskId: taskId,
          now: addedAt,
        )) {
          added++;
        }
      }
      return added;
    });
  }

  /// Creates a new Outcome from [draft] and puts it on the open session
  /// [sessionId]'s Plan, in one transaction (issue #1358).
  ///
  /// The write path behind the `Create "<term>"` row on "Add to Today's Plan":
  /// the Outcome is created on Next, with no Capture and no provenance link,
  /// and joins the Plan marked as added during the day at [now]. The write is
  /// offline-first like any other: it authors ops, so it syncs normally.
  ///
  /// [alsoAddTaskIds] are the Outcomes the user had ticked. They join the
  /// Plan first, in the order given, so the new Outcome lands last and the
  /// ticks are not silently dropped. Each tick is re-read here, inside the
  /// transaction: the user ticked it before the create screen was open, and
  /// an Outcome that is done or thrown away by now does not belong on the
  /// Plan. Such a tick is named in [omittedTaskIds], so the caller can say
  /// what did not join rather than lose it quietly.
  ///
  /// Throws [ArgumentError] for a blank title and [StateError] for a session
  /// that is not open, writing nothing in either case.
  ///
  /// Returns the new Outcome's id and the ticked ids left off the Plan.
  Future<({String outcomeId, List<String> omittedTaskIds})> createOutcomeOnPlan({
    required String sessionId,
    required NewOutcomeDraft draft,
    List<String> alsoAddTaskIds = const [],
    String? outcomeId,
    DateTime? now,
  }) async {
    final title = draft.title.trim();
    if (title.isEmpty) {
      throw ArgumentError.value(
        draft.title,
        'title',
        'An Outcome needs a title before it can be created',
      );
    }
    final notes = draft.notes?.trim();
    final addedAt = (now ?? DateTime.now()).toUtc();
    final id = outcomeId ?? uuid.v4();
    return attachedDatabase.capturing(() async {
      final session = await _requireOpenSession(sessionId);
      // The effort values land on the Outcome columns first, so the Action
      // the routing mints reads them from the Outcome.
      await attachedDatabase.todoDao.insertOutcome(
        id: id,
        title: title,
        userId: session.userId,
        notes: notes == null || notes.isEmpty ? null : notes,
        energyLevel: draft.energyLevel,
        timeEstimate: draft.timeEstimateMinutes,
        dueDate: draft.dueDate,
        priority: draft.priority,
        now: addedAt,
      );
      // The Outcome lands on Next, and its current Action mirrors the title
      // (the title-as-action fallback), so Now has a next move to show.
      await attachedDatabase.todoDao.applyRouting(
        id,
        to: RoutingKind.nextAction,
        actionTextIfActionless: title,
        now: addedAt,
      );
      final omittedTaskIds = <String>[];
      for (final taskId in alsoAddTaskIds) {
        final ticked = await (select(todos)
              ..where((t) => t.id.equals(taskId)))
            .getSingleOrNull();
        if (ticked == null ||
            ticked.doneAt != null ||
            ticked.intent == 'trash') {
          // The tick has gone stale: the Outcome is done, thrown away, or
          // gone. The Plan does not take such an Outcome, so it is left off
          // and named.
          omittedTaskIds.add(taskId);
          continue;
        }
        await addOutcomeToPlan(
          sessionId: sessionId,
          taskId: taskId,
          now: addedAt,
        );
      }
      await addOutcomeToPlan(sessionId: sessionId, taskId: id, now: addedAt);
      return (outcomeId: id, omittedTaskIds: omittedTaskIds);
    });
  }

  /// Ids of the Plan entries of the open session that were added during
  /// Execution rather than chosen in Planning. Empty when no session is open.
  Stream<Set<String>> watchActiveSessionAddedDuringExecutionTaskIds() {
    return customSelect(
      'SELECT fst.task_id AS task_id FROM focus_session_tasks fst '
      'WHERE fst.focus_session_id = $_activeSessionIdSql '
      'AND fst.added_during_execution_at IS NOT NULL',
      variables: [],
      readsFrom: {focusSessionTasks, focusSessions},
    ).watch().map(
          (rows) => rows.map((r) => r.read<String>('task_id')).toSet(),
        );
  }

  /// The Plan entries of [sessionId] that were added during Execution rather
  /// than chosen in Planning, pinned to that session.
  ///
  /// The sibling of [watchActiveSessionAddedDuringExecutionTaskIds] for a
  /// reader that already holds the id of the session it means: the tag marks
  /// work added to *that* session's Plan, so it has to follow the session the
  /// ritual reviews.
  Stream<Set<String>> watchAddedDuringExecutionTaskIdsForSession(
    String sessionId,
  ) {
    return customSelect(
      'SELECT fst.task_id AS task_id FROM focus_session_tasks fst '
      'WHERE fst.focus_session_id = ?1 '
      'AND fst.added_during_execution_at IS NOT NULL',
      variables: [Variable<String>(sessionId)],
      readsFrom: {focusSessionTasks, focusSessions},
    ).watch().map(
          (rows) => rows.map((r) => r.read<String>('task_id')).toSet(),
        );
  }

  /// Closes [sessionId], setting its [ended_at] and clearing
  /// [current_task_id]. Also closes any open time log for the session.
  ///
  /// [now] is injectable for deterministic testing.
  Future<void> closeSession({required String sessionId, DateTime? now}) async {
    final ts = (now ?? DateTime.now()).toUtc().toIso8601String();

    await attachedDatabase.capturing(() async {
      final session = await (select(focusSessions)
            ..where((s) => s.id.equals(sessionId) & s.endedAt.isNull()))
          .getSingleOrNull();
      if (session == null) return;

      // Close only the open time log that belongs to this session.
      await _closeSessionLogs(sessionId, ts);

      await (update(focusSessions)..where((s) => s.id.equals(sessionId)))
          .write(FocusSessionsCompanion(
        endedAt: Value(ts),
        currentTaskId: const Value(null),
      ));
      attachedDatabase.opCapture.write(
        collection: focusSessionsCollection,
        entityId: sessionId,
        fields: {'ended_at': ts, 'current_task_id': null},
      );
    });
  }

  /// Closes [sessionId] only when nothing on its Review surface lacks a
  /// Completion, deciding from the store at call time rather than from any list
  /// a screen holds. Returns false when something on the surface is unfinished
  /// (a refusal writes nothing), true when nothing is left to dispose. An empty
  /// surface counts as nothing to dispose. The result follows the surface, not
  /// the session's open state: closing an already closed session is a no-op
  /// write, so a closed session whose surface still holds an unfinished Outcome
  /// also returns false.
  Future<bool> closeSessionIfNothingToDispose({
    required String sessionId,
    DateTime? now,
  }) async {
    return attachedDatabase.capturing(() async {
      final surface = await getReviewSurface(sessionId);
      if (surface.any((todo) => todo.doneAt == null)) return false;
      await closeSession(sessionId: sessionId, now: now);
      return true;
    });
  }

  /// Close every open log attributed to [sessionId], capturing an `ended_at`
  /// field write per row. Shared by [closeSession] and [reviewAndCloseSession].
  Future<void> _closeSessionLogs(String sessionId, String tsIso) async {
    final open = await (select(timeLogs)
          ..where((t) =>
              t.endedAt.isNull() & t.focusSessionId.equals(sessionId)))
        .get();
    await (update(timeLogs)
          ..where((t) =>
              t.endedAt.isNull() & t.focusSessionId.equals(sessionId)))
        .write(TimeLogsCompanion(endedAt: Value(tsIso)));
    for (final row in open) {
      attachedDatabase.opCapture.write(
        collection: timeLogsCollection,
        entityId: row.id,
        fields: {'ended_at': tsIso},
      );
    }
    // A Sprint never outlives its TimeLog (issue #910).
    await SprintDao.closeRunningSprintsOfLogs(
        attachedDatabase, DateTime.parse(tsIso), open);
  }

  /// Atomically closes any open time log for the session, optionally opens a
  /// new one for [taskId], and updates [current_task_id] on the session row.
  ///
  /// [taskId] need not be a Plan member: the Focus may point to any Outcome
  /// being engaged, whether or not it is on the Plan (CONTEXT.md
  /// § Engagement; ADR-0005). Off-Plan engagement still attributes the
  /// TimeLog to the session and surfaces in Review via the TimeLog union —
  /// the Plan itself never grows automatically (ADR-0002).
  ///
  /// Pass [taskId] = null to clear the focused task without starting a new log.
  ///
  /// [now] is injectable for deterministic testing.
  Future<void> setCurrentTask({
    required String sessionId,
    String? taskId,
    DateTime? now,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc().toIso8601String();
    var wroteAction = false;

    await attachedDatabase.capturing(() async {
      final session = await (select(focusSessions)
            ..where((s) => s.id.equals(sessionId) & s.endedAt.isNull()))
          .getSingleOrNull();
      if (session == null) return;

      // Close any open time log. The single-open-log invariant is global,
      // so we close defensively rather than scoping to this session — a stray
      // open log from elsewhere would otherwise coexist with the new one.
      final stillOpen =
          await (select(timeLogs)..where((t) => t.endedAt.isNull())).get();
      await (update(timeLogs)..where((t) => t.endedAt.isNull()))
          .write(TimeLogsCompanion(endedAt: Value(ts)));
      for (final row in stillOpen) {
        TimeLogDao.captureLogClosedOn(
          attachedDatabase,
          row.id,
          DateTime.parse(ts),
        );
      }
      // A Sprint never outlives its TimeLog (issue #910).
      await SprintDao.closeRunningSprintsOfLogs(
          attachedDatabase, DateTime.parse(ts), stillOpen);

      // Open a new time log if a task is being focused, attributing it to the
      // Outcome's current Action resolved inside this transaction (issue #476).
      // A planned/terminated row can never be attributed — the resolver filters
      // `role = 'current'`. An Actionless Outcome is given its title as the
      // current Action first (#711), so the log is never action-less.
      if (taskId != null) {
        // An Actionless Outcome first gets its title as the current Action, so
        // the sprint can settle the row (#711).
        final resolved = await ActionDao.ensureCurrentActionIdFor(
            attachedDatabase, taskId, DateTime.parse(ts));
        final actionId = resolved.actionId;
        wroteAction = resolved.wroteAction;
        final logId = uuid.v4();
        await into(timeLogs).insert(TimeLogsCompanion(
          id: Value(logId),
          userId: Value(session.userId),
          taskId: Value(taskId),
          actionId: Value(actionId),
          startedAt: Value(ts),
          endedAt: const Value(null),
          focusSessionId: Value(sessionId),
        ));
        TimeLogDao.captureLogOpened(
          attachedDatabase,
          id: logId,
          userId: session.userId,
          taskId: taskId,
          actionId: actionId,
          startedAtIso: ts,
          focusSessionId: sessionId,
        );
      }

      // Update the session pointer.
      await (update(focusSessions)..where((s) => s.id.equals(sessionId)))
          .write(FocusSessionsCompanion(currentTaskId: Value(taskId)));
      attachedDatabase.opCapture.write(
        collection: focusSessionsCollection,
        entityId: sessionId,
        fields: {'current_task_id': taskId},
      );
    });
    if (wroteAction) {
      attachedDatabase.notifyActionsViewWrite();
      attachedDatabase.notifyTodosViewWrite();
    }
  }

  /// Stream that emits the currently open session, or null.
  ///
  /// Resolves a two-open-session conflict by [openSessionWinnerFirstSql] rather
  /// than raising on it — see that constant for why a reader must answer.
  Stream<FocusSession?> watchActiveSession() => (select(focusSessions)
        ..where((s) => s.endedAt.isNull())
        ..orderBy(_openSessionWinnerFirst)
        ..limit(1))
      .watchSingleOrNull();

  /// One-shot query for the currently open session. Same winner rule as
  /// [watchActiveSession].
  Future<FocusSession?> getActiveSession() => (select(focusSessions)
        ..where((s) => s.endedAt.isNull())
        ..orderBy(_openSessionWinnerFirst)
        ..limit(1))
      .getSingleOrNull();

  /// One-shot query for the session with [sessionId], open or closed.
  ///
  /// A session that is no longer open is still a session: the Evening Shutdown
  /// reads the one its performance was started on, and another device may
  /// have closed it in the meantime. The row is the record of what the
  /// session was, so it is read whether it is open or not.
  Future<FocusSession?> getSessionById(String sessionId) =>
      (select(focusSessions)..where((s) => s.id.equals(sessionId)))
          .getSingleOrNull();

  /// Stream of whether any session, open or closed, started at or after
  /// [since]. The Daily Planning nudge passes the start of the current calendar
  /// day: a session counts as that day's plan only if it started that day.
  /// `ended_at` plays no part.
  ///
  /// UTC-ISO string comparison, consistent with the other DAO queries: stored
  /// `started_at` values are UTC ISO-8601, which sort chronologically as text.
  Stream<bool> watchQualifyingSessionExists(DateTime since) {
    final sinceIso = since.toUtc().toIso8601String();
    return customSelect(
      'SELECT EXISTS('
      '  SELECT 1 FROM focus_sessions WHERE started_at >= ?'
      ') AS qualifying',
      variables: [Variable<String>(sinceIso)],
      readsFrom: {focusSessions},
    ).watch().map((rows) => rows.first.read<int>('qualifying') == 1);
  }

  /// Latest start across open and closed sessions, for evaluating qualification
  /// against a future Evening Shutdown anchor. Empty storage emits null.
  Stream<DateTime?> watchLatestSessionStartedAt() => customSelect(
        'SELECT MAX(started_at) AS latest_started_at FROM focus_sessions',
        readsFrom: {focusSessions},
      ).watchSingle().map((row) {
        final startedAt = row.readNullable<String>('latest_started_at');
        return startedAt == null ? null : DateTime.parse(startedAt);
      });

  /// One-shot sibling of [watchQualifyingSessionExists].
  Future<bool> qualifyingSessionExists(DateTime since) async {
    final anchorIso = since.toUtc().toIso8601String();
    final row = await customSelect(
      'SELECT EXISTS('
      '  SELECT 1 FROM focus_sessions WHERE started_at >= ?'
      ') AS qualifying',
      variables: [Variable<String>(anchorIso)],
      readsFrom: {focusSessions},
    ).getSingle();
    return row.read<int>('qualifying') == 1;
  }

  /// Stream of [Todo] rows that are members of [sessionId], ordered by position.
  Stream<List<Todo>> watchSessionTasks(String sessionId) {
    return customSelect(
      'SELECT $_todoColumnsSql FROM todos t '
      'JOIN focus_session_tasks fst ON fst.task_id = t.id '
      'WHERE fst.focus_session_id = ? '
      'ORDER BY fst.position',
      variables: [Variable<String>(sessionId)],
      readsFrom: {focusSessionTasks, todos, attachedDatabase.actions},
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// Writes [disposition] to a single [focus_session_tasks] row.
  ///
  /// Throws [StateError] if [taskId] is not a member of [sessionId].
  /// Idempotent — calling twice with the same value is a no-op.
  ///
  /// [disposition] must be one of: 'rollover' | 'leave' | 'maybe'.
  Future<void> setTaskDisposition({
    required String sessionId,
    required String taskId,
    required String disposition,
  }) async {
    final membership = await (select(focusSessionTasks)
          ..where((fst) =>
              fst.focusSessionId.equals(sessionId) &
              fst.taskId.equals(taskId)))
        .getSingleOrNull();
    if (membership == null) {
      throw StateError('Task $taskId is not part of session $sessionId');
    }
    await attachedDatabase.capturing(() async {
      await (update(focusSessionTasks)
            ..where((fst) =>
                fst.focusSessionId.equals(sessionId) &
                fst.taskId.equals(taskId)))
          .write(FocusSessionTasksCompanion(disposition: Value(disposition)));
      attachedDatabase.opCapture.write(
        collection: focusSessionTasksCollection,
        entityId: focusSessionTaskIdFor(sessionId, taskId),
        fields: {'disposition': disposition},
      );
    });
  }

  /// Sets, or with a null [pinnedStartAt] clears, the start time the user set
  /// for [taskId]'s Plan entry in [sessionId] ("Let Jeeves move it").
  ///
  /// Throws [StateError] if the Outcome is not in that session's Plan, like
  /// [setTaskDisposition]. One field op, so it merges last-write-wins against a
  /// concurrent edit of any other field of the entry.
  Future<void> setPinnedStart({
    required String sessionId,
    required String taskId,
    required DateTime? pinnedStartAt,
  }) async {
    final pinnedUtc = pinnedStartAt?.toUtc();
    await attachedDatabase.capturing(() async {
      // Read the membership inside the transaction that moves the entry, so a
      // batch accepted in between cannot be missed (issue #407).
      final membership = await (select(focusSessionTasks)
            ..where((fst) =>
                fst.focusSessionId.equals(sessionId) &
                fst.taskId.equals(taskId)))
          .getSingleOrNull();
      if (membership == null) {
        throw StateError('Task $taskId is not part of session $sessionId');
      }
      // Moving or freeing one member takes it out of its batch.
      final leavesBatch = membership.batchId != null;
      await (update(focusSessionTasks)
            ..where((fst) =>
                fst.focusSessionId.equals(sessionId) &
                fst.taskId.equals(taskId)))
          .write(FocusSessionTasksCompanion(
        pinnedStartAt: Value(pinnedUtc),
        batchId: leavesBatch ? const Value(null) : const Value.absent(),
      ));
      attachedDatabase.opCapture.write(
        collection: focusSessionTasksCollection,
        entityId: focusSessionTaskIdFor(sessionId, taskId),
        fields: {
          'pinned_start_at': encodeInstant(pinnedUtc),
          if (leavesBatch) 'batch_id': null,
        },
      );
    });
  }

  /// Accepts a small-task suggestion (issue #407): in one transaction, sets
  /// each member's start time and marks every member with [batchId]. One field
  /// op per entry. [startByTaskId] holds the members; each must be in
  /// [sessionId]'s Plan, otherwise a [StateError] is thrown and nothing is
  /// written.
  Future<void> acceptBatch({
    required String sessionId,
    required String batchId,
    required Map<String, DateTime> startByTaskId,
  }) async {
    await attachedDatabase.capturing(() async {
      for (final entry in startByTaskId.entries) {
        final membership = await (select(focusSessionTasks)
              ..where((fst) =>
                  fst.focusSessionId.equals(sessionId) &
                  fst.taskId.equals(entry.key)))
            .getSingleOrNull();
        if (membership == null) {
          throw StateError(
              'Task ${entry.key} is not part of session $sessionId');
        }
      }
      for (final entry in startByTaskId.entries) {
        final startUtc = entry.value.toUtc();
        await (update(focusSessionTasks)
              ..where((fst) =>
                  fst.focusSessionId.equals(sessionId) &
                  fst.taskId.equals(entry.key)))
            .write(FocusSessionTasksCompanion(
          pinnedStartAt: Value(startUtc),
          batchId: Value(batchId),
        ));
        attachedDatabase.opCapture.write(
          collection: focusSessionTasksCollection,
          entityId: focusSessionTaskIdFor(sessionId, entry.key),
          fields: {
            'pinned_start_at': encodeInstant(startUtc),
            'batch_id': batchId,
          },
        );
      }
    });
  }

  /// Records "Not today" for a small-task suggestion (issue #407): stamps
  /// [declinedAt] on each of [taskIds]'s Plan entries so they are not offered
  /// again this session. Throws [StateError] for an Outcome not in the Plan,
  /// writing nothing.
  Future<void> declineBatchSuggestion({
    required String sessionId,
    required Iterable<String> taskIds,
    required DateTime declinedAt,
  }) async {
    final declinedUtc = declinedAt.toUtc();
    await attachedDatabase.capturing(() async {
      for (final taskId in taskIds) {
        final membership = await (select(focusSessionTasks)
              ..where((fst) =>
                  fst.focusSessionId.equals(sessionId) &
                  fst.taskId.equals(taskId)))
            .getSingleOrNull();
        if (membership == null) {
          throw StateError('Task $taskId is not part of session $sessionId');
        }
      }
      for (final taskId in taskIds) {
        await (update(focusSessionTasks)
              ..where((fst) =>
                  fst.focusSessionId.equals(sessionId) &
                  fst.taskId.equals(taskId)))
            .write(FocusSessionTasksCompanion(
                batchSuggestionDeclinedAt: Value(declinedUtc)));
        attachedDatabase.opCapture.write(
          collection: focusSessionTasksCollection,
          entityId: focusSessionTaskIdFor(sessionId, taskId),
          fields: {'batch_suggestion_declined_at': encodeInstant(declinedUtc)},
        );
      }
    });
  }

  /// Atomically records per-task dispositions and closes [sessionId].
  ///
  /// [dispositions] holds the user's own choices: task IDs to
  /// 'rollover' | 'leave' | 'maybe'. They are written as given, over a value
  /// already on the row. An entry for an Outcome completed at commit time is
  /// ignored, together with its Intent change, Sublist and deferred time.
  ///
  /// [impliedDispositions] maps task IDs to the values the caller derived from
  /// Settlements. One is used only for an Outcome on the Review surface that is
  /// not completed and has no Disposition once the user's choices are written,
  /// so it never replaces a value already on the row.
  ///
  /// [deferredTimes] maps task IDs to a time chosen for that Outcome's
  /// current Action, held in memory until now (issue #1235). The time is
  /// written here, in the same transaction as the Disposition it belongs to.
  ///
  /// [loggedMinutes] maps task IDs to a duration typed by hand with that
  /// Disposition, held in memory until now (issue #1348). The duration is
  /// written here too, in the same transaction as the Disposition it belongs
  /// to: one closed TimeLog of that many minutes, on the Outcome's current
  /// Action, attributed to [sessionId].
  ///
  /// [offPlanLoggedMinutes] maps Outcome IDs to the minutes the user stated
  /// they spent on an Outcome that is not on the Plan (issue #1349). Each
  /// entry becomes one closed stint on that Outcome's current Action,
  /// attributed to this session. The Outcome was never planned and stays off
  /// the Plan. Its Disposition is the one already decided for it, else the
  /// implied one, else 'leave'.
  ///
  /// A stint that cannot be written throws [ManualTimeLogRefused]: the
  /// Outcome has no Action and none can be minted for it, so the minutes the
  /// user stated have nowhere to go. The whole close rolls back with it — the
  /// session stays open and nothing is committed — so the caller can say so
  /// and the user can fix the Outcome.
  ///
  /// [requireCompletedSurface] asks for a close that has no review to give:
  /// it refuses with [UnfinishedSurfaceRefused] while the session's Review
  /// surface holds an Outcome that is not completed, because such an Outcome
  /// needs a Disposition and only the full ritual gives it one. The check
  /// runs inside this transaction, so an Outcome that joins the surface while
  /// the close is being made is caught too. The refusal rolls the close back
  /// with it: the session stays open and nothing is committed.
  ///
  /// A session that is no longer open throws [SessionAlreadyClosed]: the
  /// Dispositions and the stints belong to that session, and nothing may be
  /// written onto a session that has already ended. The refusal rolls the
  /// close back with it, so the caller can say so and the user keeps what
  /// they stated.
  ///
  /// Side effects:
  /// - Each 'maybe' task has its intent updated to 'maybe' on [todos].
  /// - A 'maybe' task with an entry in [sublistChoices] is filed under that
  ///   Sublist, with `applyRouting`'s rules: the default list clears the link,
  ///   and a Sublist that has gone lands it in the default list. A choice
  ///   needs [userId].
  /// - Disposition values are persisted by membership class: Plan members to
  ///   [focus_session_tasks], off-Plan engaged Outcomes to
  ///   [focus_session_dispositions]. The Plan never auto-grows from
  ///   an off-Plan disposition (ADR-0002).
  /// - A non-completed Outcome on the Review surface with no Disposition —
  ///   neither chosen by the user nor already on its row, for example one that
  ///   arrived through sync while the ritual was open — leaves with its implied
  ///   Disposition, or 'leave' when none is implied, written in the same
  ///   transaction: on its own Plan row for a Plan member, in
  ///   [focus_session_dispositions] otherwise.
  /// - An Outcome deferred to a time ends on Next: one that was on
  ///   Someday/Maybe has its intent updated to 'next' on [todos].
  /// - A deferred time is written on the Outcome's current Action, when the
  ///   Disposition is a 'leave' and that Action is still the current one.
  /// - A duration typed with the Disposition is written as one closed TimeLog
  ///   on the Outcome's current Action, attributed to this session.
  /// - The session is closed (ended_at set, current_task_id cleared).
  /// - Any open time log for the session is closed.
  ///
  /// [now] is injectable for deterministic testing.
  ///
  /// Returns what the commit did. A commit that closed nothing raises
  /// [SessionAlreadyClosed] instead of returning: the session it was given
  /// was not open, and the caller must not treat it as a review that was
  /// saved.
  /// [ReviewCloseResult.unsavedDurationOutcomeIds] holds the Outcomes whose
  /// typed duration had nowhere to go: the Outcome is gone, or it was
  /// completed on another device, or it carries no Action and none can be
  /// minted for it (its name is blank), or it is not on the Review surface of
  /// the session being closed, or it carries no Disposition in the review
  /// being written. Those minutes are not written, and the caller is told
  /// which Outcome they were for — the review is saved, but it is not saved
  /// whole.
  Future<ReviewCloseResult> reviewAndCloseSession({
    required String sessionId,
    required Map<String, String> dispositions,
    Map<String, String> impliedDispositions = const {},
    Map<String, DeferredActionTime> deferredTimes = const {},
    Map<String, int> loggedMinutes = const {},
    Map<String, int> offPlanLoggedMinutes = const {},
    Map<String, SublistChoice> sublistChoices = const {},
    String? userId,
    bool requireCompletedSurface = false,
    DateTime? now,
  }) async {
    if (sublistChoices.isNotEmpty && userId == null) {
      throw ArgumentError('a Sublist write needs the user id');
    }
    final tsInstant = (now ?? DateTime.now()).toUtc();
    final ts = tsInstant.toIso8601String();
    // `todos.updated_at` and `last_clarified_at` are `FieldKind.instant`, so their wire form is the millisecond-truncated
    // encoding. Writing the raw microsecond ISO string to the column instead
    // would leave the local row differing from the op until the projector
    // rewrote it. The TEXT timestamp columns below (`focus_sessions.ended_at`,
    // the time logs) pass through opaque and keep [ts].
    final tsCanonical = encodeInstant(tsInstant)!;

    // Whether a deferred time was written, so the views that read the Actions
    // are notified once the transaction has committed.
    var wroteDeferredTime = false;
    // Whether a duration typed by hand was written, so the views that read
    // the time logs are notified once the transaction has committed.
    var wroteLoggedTime = false;
    // Whether the title-as-action fallback had to mint an Action to hold a
    // duration.
    var wroteAction = false;
    // Whether an Outcome deferred to a time moved back to Next, so the views
    // that read the Outcomes are notified too.
    var changedIntent = false;
    // Whether a stint was written for an Outcome that was not on the Plan, so
    // the views that read the time logs are notified once the transaction has
    // committed.
    var wroteOffPlanTime = false;
    // Whether the title-as-action fallback had to mint an Action to hold such
    // a stint, so the views that read the Actions are notified too.
    var wroteOffPlanAction = false;
    // The Outcomes whose typed duration had nowhere to go: the Outcome is
    // gone or already done, so no Action is left to hold the stint; or it is
    // not on this session's Review surface, or carries no Disposition in the
    // review being written, so the stint has no home and no choice to go
    // with.
    final unsavedDurationOutcomeIds = <String>{};

    await attachedDatabase.capturing(() async {
      final session = await (select(focusSessions)
            ..where((s) => s.id.equals(sessionId) & s.endedAt.isNull()))
          .getSingleOrNull();
      if (session == null) {
        // The session this close is for has ended — closed on another device,
        // or closed by a sync that brought the close in while the ritual was
        // open here. Returning quietly would report a close that never
        // happened and drop the minutes the user stated on the floor, so the
        // close refuses and rolls back: the ritual can say so, and the entries
        // stay held.
        throw SessionAlreadyClosed(sessionId);
      }

      // Partition dispositions by Plan membership: a Plan member has a
      // focus_session_tasks row for this session, an off-Plan engaged Outcome
      // does not (ADR-0002).
      final planRows = await (select(focusSessionTasks)
            ..where((fst) => fst.focusSessionId.equals(sessionId)))
          .get();
      final planTaskIds = planRows.map((r) => r.taskId).toSet();

      // Off-Plan engaged Outcomes are those with a TimeLog for this session.
      // The Review surface is Plan ∪ engaged (CONTEXT.md § Engagement); a
      // disposition key outside that union is stale caller state — skip it
      // rather than mint a phantom disposition row (or flip an unrelated
      // Outcome's Intent) for an Outcome that was neither planned nor worked on.
      final engagedRows = await customSelect(
        'SELECT DISTINCT task_id FROM time_logs WHERE focus_session_id = ?',
        variables: [Variable<String>(sessionId)],
        readsFrom: {timeLogs},
      ).get();
      final engagedTaskIds =
          engagedRows.map((r) => r.read<String>('task_id')).toSet();
      final surfaceTaskIds = {...planTaskIds, ...engagedTaskIds};

      // A close that has no review to give can only close a session whose
      // Review surface holds nothing unfinished: an unfinished Outcome needs
      // a Disposition, and only the full ritual gives it one (CONTEXT.md
      // § Disposition).
      //
      // The check is here, inside the transaction that closes the session,
      // and not in the caller: an Outcome that joins the surface between the
      // caller's check and this close — a stint that arrived through sync —
      // would otherwise leave the session closed over an Outcome that never
      // got its Disposition. The refusal rolls the close back, so the session
      // stays open, nothing is committed, and the caller sends the user to
      // the full ritual.
      if (requireCompletedSurface) {
        final surface = await getReviewSurface(sessionId);
        final unfinished = surface
            .where((outcome) => outcome.doneAt == null)
            .map((outcome) => outcome.id)
            .toSet();
        if (unfinished.isNotEmpty) {
          throw UnfinishedSurfaceRefused(unfinished);
        }
      }

      // A completed Outcome needs no Disposition (CONTEXT.md § Disposition), so
      // the choice held for it is dropped, with the Intent change, Sublist and
      // time that are part of it. Read here and not in the caller: a
      // completion can sync in after the user answered.
      final completedRows = await (select(todos)
            ..where((t) =>
                t.id.isIn(dispositions.keys.toList()) & t.doneAt.isNotNull()))
          .get();
      final completedIds = completedRows.map((t) => t.id).toSet();
      final unfinishedDispositions = {
        for (final entry in dispositions.entries)
          if (!completedIds.contains(entry.key)) entry.key: entry.value,
      };

      // Persist dispositions to the correct home (Review-surface members only).
      for (final entry in unfinishedDispositions.entries) {
        if (!surfaceTaskIds.contains(entry.key)) continue;
        if (planTaskIds.contains(entry.key)) {
          await _writePlanDisposition(
            sessionId: sessionId,
            taskId: entry.key,
            disposition: entry.value,
          );
        } else {
          // Off-Plan engaged Outcome — no Plan row exists, so its Disposition
          // goes to the separate store. Deterministic id + INSERT OR REPLACE so
          // a re-recorded disposition collapses onto the same row.
          await _writeOffPlanDisposition(
            session: session,
            sessionId: sessionId,
            taskId: entry.key,
            disposition: entry.value,
          );
        }
      }

      // Update intent to 'maybe' for each 'maybe' disposition task.
      //
      // Sending an Outcome to Someday/Maybe is an Intent edit — a clarifying
      // micro-act per CONTEXT.md — so last_clarified_at is stamped alongside.
      for (final entry in unfinishedDispositions.entries) {
        if (entry.value == 'maybe' && surfaceTaskIds.contains(entry.key)) {
          await customUpdate(
            'UPDATE todos SET intent = ?, updated_at = ?, '
            'last_clarified_at = ? WHERE id = ?',
            variables: [
              Variable('maybe'),
              Variable(tsCanonical),
              Variable(tsCanonical),
              Variable(entry.key),
            ],
            updates: {todos},
            updateKind: UpdateKind.update,
          );
          attachedDatabase.opCapture.write(
            collection: todosCollection,
            entityId: entry.key,
            fields: {
              'intent': 'maybe',
              'updated_at': encodeInstant(tsInstant),
              'last_clarified_at': encodeInstant(tsInstant),
            },
          );
          final sublist = sublistChoices[entry.key];
          if (sublist != null) {
            final chosen = sublist.sublistTagId;
            final live =
                await attachedDatabase.tagDao.isLiveSublistTag(chosen);
            await attachedDatabase.tagDao.setSublistOfOutcome(
              entry.key,
              userId!,
              live ? chosen : null,
            );
          }
        }
      }

      // A time chosen with a Disposition is written here, in the same
      // transaction as the Disposition it belongs to (issue #1235): the
      // Outcome leaves the session with the time the user gave it, or with
      // none.
      //
      // The Outcome ends on Next. A time is a commitment to a moment, and
      // Next is the List a time gates: an Outcome the user left on
      // Someday/Maybe and then put on the Plan by hand comes back to Next,
      // the same stance the re-clarify prompt's Defer takes. Left on
      // Someday/Maybe it would never come back at all, because a time hides
      // an Outcome on Next and no other List.
      //
      // The time itself is written only when all three hold: the Outcome is
      // on the Review surface, its Disposition is a 'leave' — a time is what
      // a 'leave' means here — and the Action the user chose is still the
      // Outcome's current one. A replaced Action, an Outcome that has lost
      // its current Action, or a named window that has been deleted all
      // leave the Outcome plainly 'leave': on Next, held back by no time.
      // The session still closes; the user is never held up.
      for (final entry in deferredTimes.entries) {
        if (!surfaceTaskIds.contains(entry.key)) continue;
        if (unfinishedDispositions[entry.key] != 'leave') continue;
        final moved = await _setIntentNext(entry.key, tsInstant, tsCanonical);
        if (moved) changedIntent = true;
        final current =
            await attachedDatabase.actionDao.getCurrentAction(entry.key);
        if (current == null || current.id != entry.value.actionId) continue;
        final draft = entry.value.time;
        final wrote = switch (draft) {
          OneTimeDraft(:final value) => await attachedDatabase.actionDao
              .applySetTimeContext(current.id, value, ts: tsInstant),
          TimeWindowDraft(:final windowId) => await attachedDatabase.actionDao
              .applySetTimeWindow(current.id, windowId, ts: tsInstant),
        };
        if (wrote) wroteDeferredTime = true;
      }

      // A duration typed with the Disposition is written here, in the same
      // transaction as the Disposition it belongs to (issue #1348): the
      // Outcome leaves the session with the time the user gave it, or with
      // none.
      //
      // It is written only when all three hold: the Outcome is on the Review
      // surface, it carries a Disposition in the map being written, and it is
      // not done. The last one covers an Outcome completed on another device
      // before Close Day — the Disposition held in memory is stale by then,
      // and without the guard the title-as-action fallback would mint an
      // Action on a completed Outcome.
      //
      // A duration that cannot be written is named, so the caller can tell
      // the user which Outcome it was for: the review is saved, but not
      // whole.
      //
      // The log is attributed to [sessionId], the session under review, and
      // not to "whatever is active": two open sessions is a reachable state
      // (ADR-0020). It lands before the session's open TimeLog is closed, so
      // it ends at or before that log's start and never overlaps it.
      for (final entry in loggedMinutes.entries) {
        if (entry.value <= 0) continue;
        if (!surfaceTaskIds.contains(entry.key)) {
          // The Outcome is not on the Review surface of the session being
          // closed — the card the duration was typed on is not this
          // session's — so there is no stint to land in. The minutes the
          // user typed are not written, and the caller is told which Outcome
          // they were for.
          unsavedDurationOutcomeIds.add(entry.key);
          continue;
        }
        if (dispositions[entry.key] == null) {
          // The Outcome carries no Disposition in the review being written:
          // the duration was typed with a choice this review does not hold,
          // so it has no choice to go with. The minutes the user typed are
          // not written, and the caller is told which Outcome they were for.
          unsavedDurationOutcomeIds.add(entry.key);
          continue;
        }
        final outcome = await (select(todos)
              ..where((t) => t.id.equals(entry.key)))
            .getSingleOrNull();
        if (outcome == null || outcome.doneAt != null) {
          // The Outcome is gone, or it was completed on another device before
          // Close Day: the Disposition held in memory is stale by then, and
          // there is no Action left to hold the stint. The minutes the user
          // typed are not written, and the caller is told which Outcome they
          // were for.
          unsavedDurationOutcomeIds.add(entry.key);
          continue;
        }
        final manual = await attachedDatabase.timeLogDao.applyManualTimeLog(
          outcomeId: entry.key,
          minutes: entry.value,
          ts: tsInstant,
          focusSessionId: sessionId,
        );
        if (manual.logId == null) {
          // Nothing can hold the stint: the Outcome carries no Action and none
          // can be minted for it (its name is blank). The review is still
          // saved — the rest of it is the user's — but these minutes are not,
          // and the caller is told which Outcome they were for.
          unsavedDurationOutcomeIds.add(entry.key);
          continue;
        }
        wroteLoggedTime = true;
        if (manual.wroteAction) wroteAction = true;
      }

      // The time the user spent on an Outcome that is not on the Plan is
      // written here, in the same transaction as the Disposition it belongs to
      // (issue #1349). Each entry becomes one closed stint on that Outcome's
      // current Action, attributed to this session.
      //
      // Every non-completed Outcome on the Review surface leaves the session
      // with a Disposition (CONTEXT.md § Disposition), and the Plan is never
      // grown from an off-Plan stint (ADR-0002).
      for (final entry in offPlanLoggedMinutes.entries) {
        if (entry.value <= 0) continue;
        if (planTaskIds.contains(entry.key)) {
          // The Outcome is on the Plan: the review decides what becomes of
          // it, and an off-Plan stint would be a second, rival account of
          // the same work. The minutes are named rather than written, so the
          // user is not left to find out that they were dropped.
          unsavedDurationOutcomeIds.add(entry.key);
          continue;
        }
        final outcome = await (select(todos)
              ..where((t) => t.id.equals(entry.key)))
            .getSingleOrNull();
        if (outcome == null || outcome.doneAt != null) {
          // The Outcome is gone, or it was completed on another device before
          // Close Day, so there is no Action left to hold the stint. The
          // minutes the user stated are not written, and the caller is told
          // which Outcome they were for.
          unsavedDurationOutcomeIds.add(entry.key);
          continue;
        }
        // A trashed Outcome was thrown away, so it is not worked on: the
        // picker leaves it out, and a stint on it would be time on an
        // Outcome the user threw away.
        if (outcome.intent == 'trash') {
          unsavedDurationOutcomeIds.add(entry.key);
          continue;
        }
        final manual = await attachedDatabase.timeLogDao.applyManualTimeLog(
          outcomeId: entry.key,
          minutes: entry.value,
          ts: tsInstant,
          focusSessionId: sessionId,
        );
        if (manual.logId == null) {
          // The user stated these minutes and nothing can hold them: the
          // Outcome has no Action and none can be minted for it. The close
          // rolls back with the refusal — the session stays open, the
          // Dispositions stay uncommitted and the entries stay held — so the
          // minutes are not lost without a word. The same refusal the Done
          // card gives, and the same exception.
          throw const ManualTimeLogRefused.nothingToWrite();
        }
        wroteOffPlanTime = true;
        if (manual.wroteAction) wroteOffPlanAction = true;
        // A choice for an Outcome that was not on the surface was not written
        // above; the stint has just put it there, so the choice is written
        // now. Every other case is left to the sweep below, which reads the
        // surface with this stint on it.
        final chosen = dispositions[entry.key];
        if (chosen != null && !surfaceTaskIds.contains(entry.key)) {
          await _writeOffPlanDisposition(
            session: session,
            sessionId: sessionId,
            taskId: entry.key,
            disposition: chosen,
          );
        }
      }

      // Every non-completed Outcome on the Review surface leaves the session
      // with a Disposition (CONTEXT.md § Disposition). The loops above write
      // the user's choices; every Outcome still undecided gets the value
      // implied for it, or 'leave'. That includes one that joined the surface
      // while the ritual was open — a Plan entry another device added (issue
      // #1417), or a stint that arrived through sync. An off-Plan Outcome stays
      // off the Plan (ADR-0002).
      //
      // Which Outcomes are undecided is read from the rows themselves, not from
      // the map: a Disposition the review just wrote, and one another device
      // wrote earlier, are both on the row, and neither is swept.
      final undecidedPlanRows = await (select(focusSessionTasks)
            ..where((fst) =>
                fst.focusSessionId.equals(sessionId) &
                fst.disposition.isNull()))
          .get();
      final undecidedPlanTaskIds =
          undecidedPlanRows.map((r) => r.taskId).toSet();
      final decidedOffPlanRows = await (select(focusSessionDispositions)
            ..where((d) =>
                d.focusSessionId.equals(sessionId) &
                d.disposition.isNotNull()))
          .get();
      final decidedOffPlanTaskIds =
          decidedOffPlanRows.map((r) => r.taskId).toSet();

      final closingSurface = await getReviewSurface(sessionId);
      for (final outcome in closingSurface) {
        // A completed Outcome needs no Disposition (CONTEXT.md § Disposition).
        if (outcome.doneAt != null) continue;
        final disposition = impliedDispositions[outcome.id] ?? 'leave';
        if (planTaskIds.contains(outcome.id)) {
          if (undecidedPlanTaskIds.contains(outcome.id)) {
            await _writePlanDisposition(
              sessionId: sessionId,
              taskId: outcome.id,
              disposition: disposition,
            );
          }
          continue;
        }
        if (decidedOffPlanTaskIds.contains(outcome.id)) continue;
        await _writeOffPlanDisposition(
          session: session,
          sessionId: sessionId,
          taskId: outcome.id,
          disposition: disposition,
        );
      }

      // Close any open time log for this session.
      await _closeSessionLogs(sessionId, ts);

      // Close the session.
      await (update(focusSessions)..where((s) => s.id.equals(sessionId)))
          .write(FocusSessionsCompanion(
        endedAt: Value(ts),
        currentTaskId: const Value(null),
      ));
      attachedDatabase.opCapture.write(
        collection: focusSessionsCollection,
        entityId: sessionId,
        fields: {'ended_at': ts, 'current_task_id': null},
      );
    });
    if (wroteDeferredTime) {
      attachedDatabase.notifyActionsViewWrite();
      attachedDatabase.notifyTodosViewWrite();
    }
    if (wroteLoggedTime) attachedDatabase.notifyTimeLogsViewWrite();
    if (wroteAction) {
      attachedDatabase.notifyActionsViewWrite();
      attachedDatabase.notifyTodosViewWrite();
    }
    if (changedIntent) attachedDatabase.notifyTodosViewWrite();
    if (wroteOffPlanTime) attachedDatabase.notifyTimeLogsViewWrite();
    if (wroteOffPlanAction) {
      attachedDatabase.notifyActionsViewWrite();
      attachedDatabase.notifyTodosViewWrite();
    }
    return ReviewCloseResult(
      unsavedDurationOutcomeIds: unsavedDurationOutcomeIds,
    );
  }

  /// Records the Disposition of a Plan member on its own Plan row.
  ///
  /// A Plan member's Disposition lives on [focusSessionTasks]: the row is the
  /// record of the (session, Outcome) pair (CONTEXT.md § Disposition). The
  /// row id is the derived pair id, so the op addresses the same entity on
  /// every device (ADR-0025).
  ///
  /// Called inside the caller's transaction: the Disposition and the write it
  /// belongs to land together, or not at all.
  Future<void> _writePlanDisposition({
    required String sessionId,
    required String taskId,
    required String disposition,
  }) async {
    await (update(focusSessionTasks)
          ..where((fst) =>
              fst.focusSessionId.equals(sessionId) &
              fst.taskId.equals(taskId)))
        .write(FocusSessionTasksCompanion(disposition: Value(disposition)));
    attachedDatabase.opCapture.write(
      collection: focusSessionTasksCollection,
      entityId: focusSessionTaskIdFor(sessionId, taskId),
      fields: {'disposition': disposition},
    );
  }

  /// Records the Disposition of an Outcome that is not on the Plan.
  ///
  /// No Plan row exists for such an Outcome (ADR-0002), so its Disposition
  /// goes to the separate store. Deterministic id + INSERT OR REPLACE so a
  /// re-recorded Disposition collapses onto the same row.
  ///
  /// Called inside the caller's transaction: the Disposition and the write it
  /// belongs to land together, or not at all.
  Future<void> _writeOffPlanDisposition({
    required FocusSession session,
    required String sessionId,
    required String taskId,
    required String disposition,
  }) async {
    final id = focusSessionDispositionIdFor(sessionId, taskId);
    await into(focusSessionDispositions).insert(
      FocusSessionDispositionsCompanion(
        id: Value(id),
        focusSessionId: Value(sessionId),
        taskId: Value(taskId),
        disposition: Value(disposition),
        userId: Value(session.userId),
      ),
      mode: InsertMode.insertOrReplace,
    );
    attachedDatabase.opCapture.write(
      collection: focusSessionDispositionsCollection,
      entityId: id,
      fields: {
        'focus_session_id': sessionId,
        'task_id': taskId,
        'disposition': disposition,
        'user_id': session.userId,
      },
    );
  }

  /// Puts the Outcome [todoId] on Next, and says whether it moved.
  ///
  /// An Outcome deferred to a time ends on Next, so one that was on
  /// Someday/Maybe comes back: a time hides an Outcome on Next and no other
  /// List, so left there it would never come back at the hour the user
  /// chose. This is the stance the re-clarify prompt's Defer takes too
  /// (`RoutingKind.nextAction` sets Intent 'next').
  ///
  /// An Intent edit is a clarifying micro-act per CONTEXT.md, so
  /// `last_clarified_at` is stamped alongside — the same the 'maybe'
  /// Disposition does on the way to Someday/Maybe.
  ///
  /// Called inside the caller's transaction: the write and the Disposition
  /// it belongs to land together, or not at all.
  Future<bool> _setIntentNext(
    String todoId,
    DateTime tsInstant,
    String tsCanonical,
  ) async {
    final todo =
        await (select(todos)..where((t) => t.id.equals(todoId))).getSingleOrNull();
    if (todo == null || todo.intent != 'maybe') return false;
    await customUpdate(
      'UPDATE todos SET intent = ?, updated_at = ?, last_clarified_at = ? '
      'WHERE id = ?',
      variables: [
        Variable('next'),
        Variable(tsCanonical),
        Variable(tsCanonical),
        Variable(todoId),
      ],
      updates: {todos},
      updateKind: UpdateKind.update,
    );
    attachedDatabase.opCapture.write(
      collection: todosCollection,
      entityId: todoId,
      fields: {
        'intent': 'next',
        'updated_at': encodeInstant(tsInstant),
        'last_clarified_at': encodeInstant(tsInstant),
      },
    );
    return true;
  }

  /// Returns the task IDs with [disposition] = 'rollover' from the most
  /// recently closed session, across both Disposition homes: Plan members in
  /// [focus_session_tasks] and off-Plan engaged Outcomes in
  /// [focus_session_dispositions]. The UNION de-duplicates.
  ///
  /// Returns an empty list when no closed session exists or none has rollover
  /// tasks.
  /// SQL selecting the rollover task ids of the most recently closed session
  /// across both Disposition homes: planned Outcomes carried over in
  /// [focus_session_tasks] and off-Plan engaged Outcomes in
  /// [focus_session_dispositions]. The UNION de-duplicates. Takes two positional
  /// parameters, both the `'rollover'` disposition literal. Shared by
  /// [getLastClosedSessionRolloverTaskIds] and
  /// [watchLastClosedSessionRolloverTasks] so the disposition-homes rule lives
  /// in one place.
  static const String _lastClosedRolloverTaskIdsSql =
      'SELECT fst.task_id FROM focus_session_tasks fst '
      'JOIN focus_sessions fs ON fs.id = fst.focus_session_id '
      'WHERE fs.ended_at IS NOT NULL AND fst.disposition = ? '
      'AND fs.ended_at = ('
      '  SELECT MAX(ended_at) FROM focus_sessions WHERE ended_at IS NOT NULL) '
      'UNION '
      'SELECT fsd.task_id FROM focus_session_dispositions fsd '
      'JOIN focus_sessions fs ON fs.id = fsd.focus_session_id '
      'WHERE fs.ended_at IS NOT NULL AND fsd.disposition = ? '
      'AND fs.ended_at = ('
      '  SELECT MAX(ended_at) FROM focus_sessions WHERE ended_at IS NOT NULL)';

  /// Only Outcomes still on Next: a Bypassed decision (or any later Someday/Maybe or
  /// Trash routing) moves an Outcome off Next, and its stored `rollover`
  /// Disposition must not put it back on a draft Plan after a restart.
  ///
  /// A completed Outcome is off Next too, so it is left out — the same rule
  /// [watchLastClosedSessionRolloverTasks] applies, so the one-shot read and
  /// its reactive twin name the same Outcomes.
  ///
  /// A wait — a PersonBlocked Outcome — is on Next only once its
  /// **Follow-up** is due ([nextPersonArmSql]), so a wait carried over from
  /// the last session is pre-selected in a draft Plan only from that date.
  ///
  /// The day binds one variable, after the two `'rollover'` disposition
  /// literals; without it the arm applies against the local day.
  Future<List<String>> getLastClosedSessionRolloverTaskIds({
    DateTime? followUpDay,
  }) async {
    final day = followUpDay ?? localToday();
    final rows = await customSelect(
      'SELECT t.id AS task_id FROM todos t WHERE t.intent = \'next\' '
      'AND t.done_at IS NULL '
      'AND t.id IN ($_lastClosedRolloverTaskIdsSql) '
      'AND ${nextPersonArmSql('t')}',
      variables: [
        Variable('rollover'),
        Variable('rollover'),
        Variable<String>(TimeContext.dateKey(day)),
      ],
      readsFrom: {
        todos,
        focusSessions,
        focusSessionTasks,
        focusSessionDispositions,
      },
    ).get();
    return rows.map((r) => r.read<String>('task_id')).toList();
  }

  /// Reactive stream of the [Todo] rows carried over ('rollover' disposition)
  /// from the most recently closed session — the Todo-row counterpart of
  /// [getLastClosedSessionRolloverTaskIds], across both Disposition homes.
  ///
  /// Drives the Now screen's "Carried over from last session" section, which
  /// shows only while no session is open. Re-emits when a session closes.
  /// Only Outcomes still on Next are listed: one Trashed, moved to
  /// Someday/Maybe, or completed since the rollover drops out.
  ///
  /// When [followUpDay] is given the query also applies Next's PersonBlocker
  /// arm ([nextPersonArmSql]): a wait is carried over only once its
  /// **Follow-up** is due. The day binds one variable, after the two
  /// `'rollover'` disposition literals. Without [followUpDay] the arm still
  /// applies, against the local day.
  Stream<List<Todo>> watchLastClosedSessionRolloverTasks({
    DateTime? followUpDay,
  }) {
    final day = followUpDay ?? localToday();
    return customSelect(
      'SELECT $_todoColumnsSql FROM todos t WHERE t.id IN '
      '($_lastClosedRolloverTaskIdsSql) '
      "AND t.intent = 'next' "
      "AND t.done_at IS NULL"
      ' AND ${nextPersonArmSql('t')}',
      variables: [
        Variable('rollover'),
        Variable('rollover'),
        Variable<String>(TimeContext.dateKey(day)),
      ],
      readsFrom: {
        focusSessions,
        focusSessionTasks,
        focusSessionDispositions,
        todos,
        attachedDatabase.actions,
        attachedDatabase.todoTags,
        attachedDatabase.tags,
      },
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// The Bypassed query. For each live Next Outcome, counts the distinct
  /// FocusSessions that passed it over **after its floor** and keeps those at or
  /// above the threshold (the single `?`). CONTEXT.md § Engagement, Bypassed.
  ///
  /// A session passes an Outcome over when (b) the Outcome was on its Plan, the
  /// session is closed and the Outcome was not engaged in it, or when a row
  /// exists for it in `focus_session_planning_bypasses` (the Planning skip) or
  /// `focus_session_reschedules` (the reschedule). The floor is the latest of any
  /// TimeLog of the Outcome, any completed Action, and its latest Bypassed
  /// decision; for (b) a session counts by its `started_at`, for the stored
  /// signals by `recorded_at`. Timestamps are ISO-8601 UTC text, so they order
  /// lexicographically. The empty string is "no floor".
  ///
  /// A TimeLog counts by the moment the engagement **ended** — its `ended_at`,
  /// or its `started_at` while it is still open. That is the reading the other
  /// two arms take (a completed Action counts by its `done_at`, a Bypassed
  /// decision by its `decided_at`), and it is what "since the user last
  /// engaged with it" means: a stint that ran from 17:00 to 17:50 was
  /// engagement until 17:50, so a session that passed the Outcome over at
  /// 17:40 did not pass it over. A stint typed by hand (issue #1347) ends when
  /// it is written — or earlier, when an open stint had already started,
  /// because a hand-written stint waits for an open stint rather than
  /// overlapping it. Logging time by hand therefore moves the floor to that
  /// moment at the latest.
  ///
  /// Next's own membership rule is the PersonBlocker arm
  /// ([nextPersonArmSql]): a wait counts as Bypassed only once its
  /// **Follow-up** is due, and an Outcome that waits on no Person always
  /// counts.
  ///
  /// A pass-over dated inside one of the caller's excluded spans (start
  /// included, end excluded) is not counted; floors are unaffected.
  ///
  /// A span compares to the millisecond, the first 23 characters: a stored
  /// instant may carry microseconds, and as text `.000001Z` sorts before a
  /// bound's `.000Z`.
  ///
  /// Variables bind in this order: the Follow-up day, the start and end of each
  /// of the [excludedSpanCount] spans, the threshold.
  static String _bypassedOutcomeIdsSql(int excludedSpanCount) => '''
SELECT f.task_id AS id, COUNT(DISTINCT p.session_id) AS pass_count
FROM (
  SELECT t.id AS task_id,
    MAX(
      COALESCE((SELECT MAX(COALESCE(tl.ended_at, tl.started_at)) FROM time_logs tl
                WHERE tl.task_id = t.id), ''),
      COALESCE((SELECT MAX(a.done_at) FROM actions a
                WHERE a.outcome_id = t.id AND a.role = 'done'
                  AND a.done_at IS NOT NULL), ''),
      COALESCE((SELECT MAX(d.decided_at) FROM outcome_bypass_decisions d
                WHERE d.task_id = t.id), '')
    ) AS floor_at
  FROM todos t
  WHERE t.intent = 'next' AND t.done_at IS NULL
    -- Next's own membership rule: a wait is on Next only while its
    -- Follow-up is due, and Bypassed never claims a wait that is not.
    AND ${nextPersonArmSql('t')}
) f
JOIN (
  SELECT fst.task_id AS task_id, fs.id AS session_id, fs.started_at AS passed_at
  FROM focus_session_tasks fst
  JOIN focus_sessions fs ON fs.id = fst.focus_session_id
  WHERE fs.ended_at IS NOT NULL
    AND (fst.disposition IS NULL OR fst.disposition IN ('rollover', 'leave'))
    AND NOT EXISTS (
      SELECT 1 FROM time_logs tl
      WHERE tl.focus_session_id = fs.id AND tl.task_id = fst.task_id)
  UNION ALL
  SELECT b.task_id, b.focus_session_id, b.recorded_at
  FROM focus_session_planning_bypasses b
  UNION ALL
  SELECT r.task_id, r.focus_session_id, r.recorded_at
  FROM focus_session_reschedules r
) p ON p.task_id = f.task_id AND p.passed_at > f.floor_at${' AND NOT (substr(p.passed_at, 1, 23) >= substr(?, 1, 23)'
        ' AND substr(p.passed_at, 1, 23) < substr(?, 1, 23))' * excludedSpanCount}
GROUP BY f.task_id
HAVING COUNT(DISTINCT p.session_id) >= ?''';


  Set<ResultSetImplementation<dynamic, dynamic>> get _bypassTables => {
        todos,
        attachedDatabase.actions,
        attachedDatabase.timeLogs,
        attachedDatabase.todoTags,
        attachedDatabase.tags,
        focusSessions,
        focusSessionTasks,
        focusSessionPlanningBypasses,
        focusSessionReschedules,
        outcomeBypassDecisions,
      };

  String _bypassedOutcomesSql(int excludedSpanCount) =>
      'SELECT $_todoColumnsSql, c.pass_count AS pass_count FROM todos t '
      'JOIN (${_bypassedOutcomeIdsSql(excludedSpanCount)}) c ON c.id = t.id '
      'ORDER BY c.pass_count DESC, t.created_at';

  List<Variable<Object>> _bypassedVariables(
    int threshold,
    DateTime? followUpDay,
    List<({DateTime start, DateTime end})> excludedSpans,
  ) =>
      [
        Variable<String>(TimeContext.dateKey(followUpDay ?? localToday())),
        for (final span in excludedSpans) ...[
          Variable<String>(encodeInstant(span.start)),
          Variable<String>(encodeInstant(span.end)),
        ],
        Variable<int>(threshold),
      ];

  BypassedOutcome _bypassedOutcomeFromRow(QueryRow r) => BypassedOutcome(
        outcome: todos.map(r.data),
        passedOverSessionCount: r.read<int>('pass_count'),
      );

  /// One-shot read of the Bypassed Outcomes at [threshold] (see
  /// [_bypassedOutcomeIdsSql]), most-passed-over first. The Weekly Review reads
  /// this once and re-reads after each Bypassed decision.
  ///
  /// The **Follow-up** day decides which waits count ([followUpDay]); without
  /// it the local day is used.
  Future<List<BypassedOutcome>> getBypassedOutcomes(
    int threshold, {
    DateTime? followUpDay,
    List<({DateTime start, DateTime end})> excludedSpans = const [],
  }) async {
    final rows = await customSelect(
      _bypassedOutcomesSql(excludedSpans.length),
      variables: _bypassedVariables(threshold, followUpDay, excludedSpans),
      readsFrom: _bypassTables,
    ).get();
    return rows.map(_bypassedOutcomeFromRow).toList();
  }

  /// Reactive form of [getBypassedOutcomes]; re-emits when any table it reads
  /// changes. Backs the Bypassed count that System Trust reads.
  Stream<List<BypassedOutcome>> watchBypassedOutcomes(
    int threshold, {
    DateTime? followUpDay,
    List<({DateTime start, DateTime end})> excludedSpans = const [],
  }) {
    return customSelect(
      _bypassedOutcomesSql(excludedSpans.length),
      variables: _bypassedVariables(threshold, followUpDay, excludedSpans),
      readsFrom: _bypassTables,
    ).watch().map((rows) => rows.map(_bypassedOutcomeFromRow).toList());
  }

  /// The Bypassed decision log, newest first.
  Stream<List<OutcomeBypassDecision>> watchBypassDecisions() =>
      (select(outcomeBypassDecisions)
            ..orderBy([(d) => OrderingTerm.desc(d.decidedAt)]))
          .watch();

  /// Stream of [Todo] rows in the currently open session.
  ///
  /// Joins through [focus_sessions] so no session-ID plumbing is needed at
  /// call sites. Returns an empty list when no session is open.
  Stream<List<Todo>> watchActiveSessionTasks() {
    return customSelect(
      'SELECT $_todoColumnsSql FROM todos t '
      'JOIN focus_session_tasks fst ON fst.task_id = t.id '
      'WHERE fst.focus_session_id = $_activeSessionIdSql '
      'ORDER BY fst.position',
      variables: [],
      readsFrom: {
        focusSessionTasks,
        focusSessions,
        todos,
        attachedDatabase.actions,
      },
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// One-shot sibling of [watchActiveSessionTasks], sharing its SQL.
  ///
  /// For a reader that is not on a screen watching the stream: awaiting a
  /// provider's first value from such a path never resolves, because the
  /// stream stays paused until something listens (docs/TESTING.md § Frontend).
  Future<List<Todo>> getActiveSessionTasks() async {
    final rows = await customSelect(
      'SELECT $_todoColumnsSql FROM todos t '
      'JOIN focus_session_tasks fst ON fst.task_id = t.id '
      'WHERE fst.focus_session_id = $_activeSessionIdSql '
      'ORDER BY fst.position',
      variables: [],
      readsFrom: {
        focusSessionTasks,
        focusSessions,
        todos,
        attachedDatabase.actions,
      },
    ).get();
    return rows.map((r) => todos.map(r.data)).toList();
  }

  /// The start times the user set on the open session's Plan entries
  /// ("Set by you"), keyed by Outcome id. Entries Jeeves places are absent.
  Stream<Map<String, DateTime>> watchActiveSessionPinnedStarts() {
    return customSelect(
      'SELECT fst.* FROM focus_session_tasks fst '
      'WHERE fst.focus_session_id = $_activeSessionIdSql '
      'AND fst.pinned_start_at IS NOT NULL',
      variables: [],
      readsFrom: {focusSessionTasks, focusSessions},
    ).watch().map((rows) {
      final pinned = <String, DateTime>{};
      for (final row in rows) {
        final entry = focusSessionTasks.map(row.data);
        final startAt = entry.pinnedStartAt;
        if (startAt != null) pinned[entry.taskId] = startAt;
      }
      return pinned;
    });
  }

  /// The small-task suggestion state of the open session's Plan entries
  /// (issue #407), keyed by Outcome id: the accepted batch an entry belongs to,
  /// and whether the user declined a suggestion that included it. Entries with
  /// neither are absent.
  Stream<Map<String, ({String? batchId, bool declined})>>
      watchActiveSessionBatchState() {
    return customSelect(
      'SELECT fst.* FROM focus_session_tasks fst '
      'WHERE fst.focus_session_id = $_activeSessionIdSql '
      'AND (fst.batch_id IS NOT NULL '
      'OR fst.batch_suggestion_declined_at IS NOT NULL)',
      variables: [],
      readsFrom: {focusSessionTasks, focusSessions},
    ).watch().map((rows) {
      final state = <String, ({String? batchId, bool declined})>{};
      for (final row in rows) {
        final entry = focusSessionTasks.map(row.data);
        state[entry.taskId] = (
          batchId: entry.batchId,
          declined: entry.batchSuggestionDeclinedAt != null,
        );
      }
      return state;
    });
  }

  /// Outcomes with a TimeLog attributed to the open session: engaged ones. The
  /// day timeline never re-flows an engaged entry.
  Stream<Set<String>> watchActiveSessionEngagedTaskIds() {
    return customSelect(
      'SELECT DISTINCT tl.task_id AS task_id FROM time_logs tl '
      'WHERE tl.focus_session_id = $_activeSessionIdSql',
      variables: [],
      readsFrom: {attachedDatabase.timeLogs, focusSessions},
    ).watch().map(
          (rows) => {for (final row in rows) row.read<String>('task_id')},
        );
  }

  /// Explicit `todos` projection (alias `t`) shared by every Review-surface
  /// query. `energy_level` / `time_estimate` resolve to the current Action
  /// (ADR-0001 story 7, D2); the raw columns are write-mirror compatibility only.
  /// The single source of truth is [TodoDao.todoProjectionSql].
  static final String _todoColumnsSql = TodoDao.todoProjectionSql('t');

  /// The Review-surface query body, with the session binding left open.
  ///
  /// One body, two bindings: [_activeSessionIdSql] for "whatever is open right
  /// now", and a bound parameter for the reader that already holds the id of
  /// the session it means. The predicate must not fork.
  static String _reviewSurfaceSql(String sessionIdSql) => '''
SELECT $_todoColumnsSql, 0 AS surface_order, fst.position AS sort_key
FROM todos t
JOIN focus_session_tasks fst ON fst.task_id = t.id
WHERE fst.focus_session_id = $sessionIdSql
UNION ALL
SELECT $_todoColumnsSql, 1 AS surface_order,
       CAST(strftime('%s', MIN(tl.started_at)) AS INTEGER) AS sort_key
FROM todos t
JOIN time_logs tl ON tl.task_id = t.id
WHERE tl.focus_session_id = $sessionIdSql
  AND NOT EXISTS (
    SELECT 1 FROM focus_session_tasks fst2
    WHERE fst2.focus_session_id = $sessionIdSql
      AND fst2.task_id = t.id
  )
GROUP BY t.id
ORDER BY surface_order, sort_key''';

  /// Reactive Review surface for the currently open session — the union of
  ///
  /// 1. Outcomes on the session's Plan (rows in [focus_session_tasks]), and
  /// 2. Outcomes engaged with during the session (rows in [time_logs] whose
  ///    [focus_session_id] = the open session).
  ///
  /// The reactive counterpart of [getReviewSurface], scoped to the active
  /// session (`ended_at IS NULL`) so no session-ID plumbing is needed at call
  /// sites — this is what the Evening Shutdown providers watch so off-Plan
  /// engaged Outcomes surface for disposition (CONTEXT.md § Engagement).
  ///
  /// Plan members are ordered by their [focus_session_tasks.position]; off-Plan
  /// engaged Outcomes follow, ordered by the start time of their earliest
  /// TimeLog for the session. Returns an empty list when no session is open.
  ///
  /// The surfaced rows carry no time-spent total — nothing does. A Review step
  /// that renders one watches [TimeLogDao.watchTotalMinutesByTask] alongside this
  /// stream (issue #604).
  Stream<List<Todo>> watchActiveSessionReviewSurface() {
    return customSelect(
      _reviewSurfaceSql(_activeSessionIdSql),
      variables: [],
      readsFrom: {
        focusSessionTasks,
        timeLogs,
        focusSessions,
        todos,
        attachedDatabase.actions,
      },
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// Reactive Review surface pinned to [sessionId], rather than to whichever
  /// session happens to be open when the query runs.
  ///
  /// Same body, same union, same ordering as
  /// [watchActiveSessionReviewSurface] — only the session binding differs. This
  /// is the form for a reader that has already settled which session it means:
  /// two open sessions is a reachable sync state (see [openSessionWinnerFirstSql])
  /// and the winner can change between two reads, so a reader that re-resolves
  /// "the open session" can show one session's Plan under another's identity.
  Stream<List<Todo>> watchReviewSurface(String sessionId) {
    return customSelect(
      _reviewSurfaceSql('?1'),
      variables: [Variable<String>(sessionId)],
      readsFrom: {
        focusSessionTasks,
        timeLogs,
        focusSessions,
        todos,
        attachedDatabase.actions,
      },
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// One-shot query of the Review surface for [sessionId] — the union of
  ///
  /// 1. Outcomes on the session's Plan (rows in [focus_session_tasks]), and
  /// 2. Outcomes engaged with during the session (rows in [time_logs] whose
  ///    [focus_session_id] = [sessionId]).
  ///
  /// Per CONTEXT.md (Engagement context, line ~259): "The Review phase
  /// surfaces every Outcome that was either on the Plan or engaged with
  /// during the session (the union), so neither off-Plan work nor
  /// planned-but-untouched Outcomes slip past disposition."
  ///
  /// Plan members are ordered by their [focus_session_tasks.position];
  /// off-Plan engaged Outcomes follow, ordered by the start time of their
  /// earliest TimeLog for the session. The list contains no duplicates, and
  /// carries no time-spent total (see [watchActiveSessionReviewSurface]).
  Future<List<Todo>> getReviewSurface(String sessionId) async {
    final rows = await customSelect(
      // Plan members first (ordered by position), then off-Plan engaged
      // Outcomes (ordered by earliest TimeLog start for the session).  The
      // GROUP BY on the engaged side de-duplicates Todos that have multiple
      // TimeLogs for the session.  The NOT EXISTS clause keeps Plan members
      // from appearing a second time in the engaged half of the UNION.
      _reviewSurfaceSql('?1'),
      variables: [Variable<String>(sessionId)],
      readsFrom: {focusSessionTasks, timeLogs, todos, attachedDatabase.actions},
    ).get();
    return rows.map((r) => todos.map(r.data)).toList();
  }

  // ---------------------------------------------------------------------------
  // Settlement (issue #693) — derived, never stored
  // ---------------------------------------------------------------------------

  /// The per-row **settlement anchor**: the latest completion of one of this
  /// Outcome's Actions *within the FocusSession named by [sessionIdSql]*,
  /// evidenced by a TimeLog attributed to that session.
  ///
  /// Attribution is by session id, never a wall-clock window: sessions are
  /// calendar-independent and may span days (ADR-0020), so a
  /// `started_at`-to-now range would be the wrong test.
  static String _settlementAnchorSql(String sessionIdSql) => '''
(SELECT MAX(anchor_a.done_at)
   FROM actions anchor_a
   JOIN time_logs anchor_tl ON anchor_tl.action_id = anchor_a.id
  WHERE anchor_a.outcome_id = t.id
    AND anchor_a.role = 'done'
    AND anchor_tl.focus_session_id = $sessionIdSql)''';

  /// Outcome id → its [SessionSettlement] bucket, over the Review surface of
  /// the session named by [sessionIdSql]. Absent from the result == **not
  /// Settled**.
  ///
  /// One body, two bindings: [_activeSessionIdSql] for the "whatever is open
  /// right now" readers, and a bound parameter for the reader that already
  /// holds the id of the session it means. The predicate must not fork.
  ///
  /// **Settled** — an Outcome on that FocusSession's Review surface whose
  /// engagement in the session has reached a verdict. Either
  ///
  /// * **(a)** its Completion is recorded (`todos.done_at IS NOT NULL`), or
  /// * **(b)** an Action of the Outcome was completed **within this
  ///   FocusSession** ([_settlementAnchorSql]) and the Outcome has been
  ///   re-clarified at or after that completion.
  ///
  /// (b) is the session-scoped negation of **Stale** (CONTEXT.md § GTD Core),
  /// matching `TodoDao._needsReviewWhere`'s Action-termination arm — so a row
  /// that is Settled is by construction not Stale, and the two predicates can
  /// never disagree about the same Outcome on the same morning. The looser
  /// reading ("the Action was completed") would settle a row the user never
  /// answered for.
  ///
  /// The bucket ladder, in order: Completion → `done`; `intent = 'maybe'` →
  /// `someday`; a person-typed Tag exists → `waitingFor`; a current Action
  /// exists → `next`; otherwise `next`. The PersonBlocker rung sits ahead of
  /// the current-Action rung: every PersonBlocked Outcome is on Waiting For,
  /// and only some of them are also on Next, so the Waiting For heading is
  /// always true. The ladder is one heading per Outcome, not a claim about
  /// List membership — a due **Follow-up** is on both Next and Waiting For,
  /// and the ladder files it under Waiting For. See [SessionSettlement] for
  /// why the ladder is not a claim about List membership.
  ///
  /// A **dismissed** re-clarify sheet deliberately never settles: it writes
  /// nothing, so the Outcome still owes a re-clarification and belongs in
  /// Evening Shutdown's disposition step. An **Actionless** Outcome does settle
  /// under (b), because starting a sprint on it first writes its title as the
  /// `current` Action (`ActionDao.ensureCurrentActionIdFor`), so the log has
  /// a real Action to complete. Only a legacy log with `action_id = NULL` has
  /// no anchor.
  ///
  /// Both timestamps are TEXT: `storeDateTimeAsText: true` on [GtdDatabase]
  /// makes every `DateTimeColumn` a TEXT column, so `actions.done_at` and
  /// `todos.last_clarified_at` share a storage class however they were written
  /// — a Drift `DateTime` companion or one of the raw `encodeInstant` binds —
  /// and SQLite's INTEGER-before-TEXT ordering never applies. What is *not*
  /// uniform is precision: a companion write keeps microseconds, while the raw
  /// binds and every sync round-trip are millisecond-truncated, so two values
  /// inside the same millisecond can compare inverted in either direction
  /// (`'…789Z' > '…789012Z'`). Unreachable through the sheet, which is the
  /// whole of the guarantee: the completion and the verdict are seconds apart,
  /// so the sub-millisecond ordering never decides a verdict.
  static String _settlementsSql(String sessionIdSql) => '''
SELECT t.id AS todo_id,
       CASE
         WHEN t.done_at IS NOT NULL THEN 'done'
         WHEN t.intent = 'maybe' THEN 'someday'
         WHEN EXISTS (SELECT 1 FROM todo_tags ptt
                        JOIN tags ptg ON ptg.id = ptt.tag_id
                       WHERE ptt.todo_id = t.id
                         AND ptg.type = 'person') THEN 'waiting_for'
         WHEN EXISTS (SELECT 1 FROM actions cur_a
                       WHERE cur_a.outcome_id = t.id
                         AND cur_a.role = 'current') THEN 'next'
         ELSE 'next'
       END AS settlement
  FROM todos t
 WHERE t.id IN (
         SELECT fst.task_id FROM focus_session_tasks fst
          WHERE fst.focus_session_id = $sessionIdSql
          UNION
         SELECT tl.task_id FROM time_logs tl
          WHERE tl.focus_session_id = $sessionIdSql
       )
   AND (
         t.done_at IS NOT NULL
         OR (${_settlementAnchorSql(sessionIdSql)} IS NOT NULL
             AND t.last_clarified_at IS NOT NULL
             AND t.last_clarified_at >= ${_settlementAnchorSql(sessionIdSql)})
       )''';

  /// [_settlementsSql] bound to whichever session is open at read time.
  static final String _activeSessionSettlementsSql =
      _settlementsSql(_activeSessionIdSql);

  /// [_settlementsSql] bound to a caller-supplied session id. `?1` is repeated
  /// throughout the body, so the statement still takes exactly one variable.
  static final String _sessionSettlementsSql = _settlementsSql('?1');

  /// The tables every Settlement read observes. `focusSessions` is in the set
  /// for the active-session bindings; the session-scoped one names no session
  /// row, so for it this is a harmless superset (only `watch()` consults it).
  Set<ResultSetImplementation<dynamic, dynamic>> get _settlementReadsFrom => {
        focusSessions,
        focusSessionTasks,
        timeLogs,
        todos,
        actions,
        todoTags,
        tags,
      };

  /// Reactive Settlement map for the currently open session. Emits an empty map
  /// when no session is open.
  ///
  /// Person-tag writes fire `notifyTodosViewWrite(includeTodoTags: true)`, so
  /// the `waitingFor` rung re-emits.
  Stream<Map<String, SessionSettlement>> watchActiveSessionSettlements() {
    return customSelect(
      _activeSessionSettlementsSql,
      variables: [],
      readsFrom: _settlementReadsFrom,
    ).watch().map(_settlementsFromRows);
  }

  /// Reactive Settlement map pinned to [sessionId], rather than to whichever
  /// session happens to be open when the query runs.
  ///
  /// The reactive sibling of [getSettlementsForSession]: same predicate, same
  /// buckets, same tables observed — only the session binding differs. A
  /// reader that has already settled which session it means uses this, so the
  /// active-session winner cannot change under it between two reads.
  Stream<Map<String, SessionSettlement>> watchSettlementsForSession(
    String sessionId,
  ) {
    return customSelect(
      _sessionSettlementsSql,
      variables: [Variable<String>(sessionId)],
      readsFrom: _settlementReadsFrom,
    ).watch().map(_settlementsFromRows);
  }

  /// One-shot sibling of [watchActiveSessionSettlements], sharing its SQL.
  ///
  /// Not redundant: awaiting a live Drift `watch().first` from a widget-driven
  /// path never delivers its first event and blocks the isolate outright
  /// (docs/TESTING.md § Frontend), and `EveningShutdownNotifier` reads
  /// Settlements from exactly such a path.
  ///
  /// Re-resolves "the active session" at call time, so it belongs only to
  /// readers whose *whole* answer is about whatever is open now. A caller that
  /// already holds a session id — one that is about to write against it — wants
  /// [getSettlementsForSession] instead: two open sessions is a reachable sync
  /// state (see [openSessionWinnerFirstSql]) and the winner can change between
  /// two awaits.
  Future<Map<String, SessionSettlement>> getActiveSessionSettlements() async {
    final rows = await customSelect(
      _activeSessionSettlementsSql,
      variables: [],
      readsFrom: _settlementReadsFrom,
    ).get();
    return _settlementsFromRows(rows);
  }

  /// [getActiveSessionSettlements] pinned to [sessionId] instead of to
  /// whichever session happens to be open when the query runs.
  ///
  /// Same predicate, same buckets — only the session binding differs. This is
  /// the form for a caller that reads Settlements and then *writes* against a
  /// session it selected earlier: the active-session winner can change between
  /// the two awaits, and committing one session's implied Dispositions against
  /// another session's id would drop a required `rollover` and mint a
  /// Disposition for work the closing session never saw.
  Future<Map<String, SessionSettlement>> getSettlementsForSession(
    String sessionId,
  ) async {
    final rows = await customSelect(
      _sessionSettlementsSql,
      variables: [Variable<String>(sessionId)],
      readsFrom: _settlementReadsFrom,
    ).get();
    return _settlementsFromRows(rows);
  }

  static Map<String, SessionSettlement> _settlementsFromRows(
    List<QueryRow> rows,
  ) {
    final settlements = <String, SessionSettlement>{};
    for (final row in rows) {
      settlements[row.read<String>('todo_id')] =
          switch (row.read<String>('settlement')) {
        'done' => SessionSettlement.done,
        'someday' => SessionSettlement.someday,
        'waiting_for' => SessionSettlement.waitingFor,
        _ => SessionSettlement.next,
      };
    }
    return settlements;
  }
}
