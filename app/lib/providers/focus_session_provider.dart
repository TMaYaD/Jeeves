import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_provider.dart';
import 'database_provider.dart';
import 'sprint_timer_provider.dart';

class FocusModeState {
  const FocusModeState({
    this.activeTodoId,
    this.sessionStart,
  });

  final String? activeTodoId;

  /// Wall-clock time when the focus segment started.
  final DateTime? sessionStart;

  bool get isActive => activeTodoId != null;

  /// Net elapsed time since the session started.
  Duration get elapsed {
    if (sessionStart == null) return Duration.zero;
    final raw = DateTime.now().difference(sessionStart!);
    return raw.isNegative ? Duration.zero : raw;
  }

  FocusModeState copyWith({
    String? activeTodoId,
    DateTime? sessionStart,
  }) =>
      FocusModeState(
        activeTodoId: activeTodoId ?? this.activeTodoId,
        sessionStart: sessionStart ?? this.sessionStart,
      );
}

class FocusModeNotifier extends Notifier<FocusModeState> {
  @override
  FocusModeState build() => const FocusModeState();

  /// Starts engaging with [todoId]: opens a TimeLog and starts the focus
  /// timer.
  ///
  /// Engagement is independent of FocusSession (ADR-0005): with an open
  /// session, the engagement routes through the session — the Focus pointer
  /// (`current_task_id`) is set and the TimeLog attributes to the session,
  /// whether or not the task is on the Plan. With no session, the TimeLog
  /// is ad hoc (null session FK).
  ///
  /// Throws [StateError] if a different task is already active.
  Future<void> startFocus(String todoId) async {
    // The activeTodoId guard alone leaves a window: state stays inactive
    // until the DB writes below complete, so two concurrent starts could
    // both pass it and both open TimeLogs. The in-flight transition closes
    // that window — a duplicate start for the same task awaits the first
    // call's transition (observing its completion or error); a start for a
    // different task keeps the StateError contract.
    final inFlight = _startFocusInFlight;
    if (inFlight != null) {
      if (_startingTodoId == todoId) return inFlight;
      throw StateError(
        'Cannot start a new focus session while another task is still active.',
      );
    }
    if (state.activeTodoId != null && state.activeTodoId != todoId) {
      throw StateError(
        'Cannot start a new focus session while another task is still active.',
      );
    }

    _startingTodoId = todoId;
    final transition = _startFocusTransition(todoId);
    _startFocusInFlight = transition;
    try {
      await transition;
    } finally {
      _startingTodoId = null;
      _startFocusInFlight = null;
    }
  }

  /// The DB transition of [startFocus]. Runs unguarded — [startFocus] owns
  /// the in-flight bookkeeping around it.
  Future<void> _startFocusTransition(String todoId) async {
    final db = ref.read(databaseProvider);
    final now = DateTime.now();

    // One thing at a time: a Focus on a Habit does not run beside an Outcome.
    // Closing it and opening the Outcome engagement is one transaction, so a
    // Habit start that overlaps this one either commits first (and is closed
    // here) or commits after (and closes this engagement): never both open.
    await db.capturing(() async {
      await db.habitFocusDao.closeHabitFocus(
        userId: ref.read(currentUserIdProvider),
        now: now,
      );

      final session = await db.focusSessionDao.getActiveSession();
      if (session != null) {
        await db.focusSessionDao.setCurrentTask(
          sessionId: session.id,
          taskId: todoId,
          now: now,
        );
      } else {
        await db.timeLogDao.openLog(
          taskId: todoId,
          userId: ref.read(currentUserIdProvider),
          now: now,
        );
      }
    });
    state = FocusModeState(
      activeTodoId: todoId,
      sessionStart: now,
    );
  }

  /// Task id and transition future of the [startFocus] call currently in
  /// flight, or null.
  String? _startingTodoId;
  Future<void>? _startFocusInFlight;

  /// Restores a focus session for a task that was already focused before the
  /// app restarted. Does not change DB state.
  ///
  /// [startedAt] should be the time-log's [started_at] so the timer reflects
  /// how long the user has been focused on this specific task.
  void resumeFrom(String todoId, DateTime startedAt, {DateTime? now}) {
    state = FocusModeState(
      activeTodoId: todoId,
      sessionStart: startedAt,
    );
  }

  /// Moves Focus straight from the Outcome just completed to [todoId], with
  /// no pass through the list: closes any open TimeLog, opens one on [todoId]
  /// and points the session at it in one write (issue #407).
  ///
  /// The state never reads inactive in between, so the Focus screen is not
  /// sent back to the list. Without an open session the engagement is ad hoc,
  /// as in [startFocus].
  Future<void> advanceTo(String todoId) async {
    final db = ref.read(databaseProvider);
    final now = DateTime.now();
    final session = await db.focusSessionDao.getActiveSession();
    if (session != null) {
      await db.focusSessionDao.setCurrentTask(
        sessionId: session.id,
        taskId: todoId,
        now: now,
      );
    } else {
      final previousTodoId = state.activeTodoId;
      if (previousTodoId != null) {
        await db.timeLogDao.closeLog(taskId: previousTodoId);
      }
      await db.timeLogDao.openLog(
        taskId: todoId,
        userId: ref.read(currentUserIdProvider),
        now: now,
      );
    }
    state = FocusModeState(activeTodoId: todoId, sessionStart: now);
  }

  /// Clears the focused task and resets the timer, closing the open TimeLog
  /// (through the session when one is open; directly for ad-hoc engagement).
  ///
  /// [expectedTodoId] makes the end conditional: the engagement is closed only
  /// while it still belongs to that Outcome. A Done that is still running can
  /// find that another Outcome has taken the engagement over by then; ending
  /// it then would close the *new* engagement's TimeLog and clear its Focus.
  ///
  /// The owner is checked again after every read: the engagement can move to
  /// another Outcome while a read is pending, so the check that opened the
  /// call says nothing about who owns the engagement by the time it writes.
  ///
  /// The caller is responsible for any prior DB side-effects (e.g. marking
  /// the task done) before calling this.
  Future<void> endFocus({String? expectedTodoId}) async {
    if (expectedTodoId != null && state.activeTodoId != expectedTodoId) {
      // Another Outcome owns the engagement now — leave it alone.
      return;
    }
    // The Outcome whose engagement this call ends. Captured before the first
    // read: the engagement can move on while the reads below are pending, and
    // the writes must then act on this Outcome, not on whatever owns the
    // engagement by then.
    final endingTodoId = expectedTodoId ?? state.activeTodoId;
    final db = ref.read(databaseProvider);
    // One transaction: the engagement is read again inside it, and the write
    // is conditional on it still being this call's to end. A takeover that
    // lands while the read is pending then leaves the new engagement alone.
    await db.capturing(() async {
      final session = await db.focusSessionDao.getActiveSession();
      if (session != null &&
          (expectedTodoId == null || session.currentTaskId == endingTodoId)) {
        // The session's pointer is this engagement's: clearing it closes the
        // stint the session attributes.
        await db.focusSessionDao.setCurrentTask(
          sessionId: session.id,
          taskId: null,
        );
        return;
      }
      if (endingTodoId != null) {
        // No session, or the session's pointer belongs to another Outcome:
        // close this engagement's own stint. The close is scoped to the
        // Outcome, so it cannot close another engagement's stint.
        await db.timeLogDao.closeLog(taskId: endingTodoId);
      }
    });
    // The in-memory Focus follows the write: it is cleared only while this
    // Outcome still owns the engagement.
    if (expectedTodoId != null && state.activeTodoId != expectedTodoId) {
      return;
    }
    state = const FocusModeState();
  }

  /// The task of the open stint — the engagement a restart left behind — or
  /// null when no stint is open.
  ///
  /// The in-memory Focus is gone after a restart; the open TimeLog is what
  /// says an engagement is still live. A stint with no Sprint record leaves
  /// the Sprint timer idle, so the timer alone does not see it.
  Future<String?> activeLogTaskId() async {
    final db = ref.read(databaseProvider);
    final log = await db.timeLogDao.getActiveLog();
    return log?.taskId;
  }

  /// Resumes the engagement a restart left behind: the open stint's task
  /// becomes the focused task, with the timer set to the stint's start.
  ///
  /// The stint itself is not touched — it stays open, and the Sprint timer
  /// reads it from the record. Returns false when no stint is open, so the
  /// caller can keep its normal path.
  Future<bool> resumeFromActiveLog() async {
    final db = ref.read(databaseProvider);
    final log = await db.timeLogDao.getActiveLog();
    if (log == null) return false;
    resumeFrom(log.taskId, DateTime.parse(log.startedAt));
    return true;
  }

  /// Resumes the engagement the open stint left behind, when the stint is
  /// [todoId]'s.
  ///
  /// The in-memory Focus is gone after a restart, so the open TimeLog says
  /// whether an engagement is still live, and which Outcome it belongs to.
  /// Returns false when no stint is open, or when the open stint is another
  /// Outcome's, so the caller keeps its normal path.
  Future<bool> resumeFromActiveLogOn(String todoId) async {
    final db = ref.read(databaseProvider);
    final log = await db.timeLogDao.getActiveLog();
    if (log == null || log.taskId != todoId) return false;
    resumeFrom(todoId, DateTime.parse(log.startedAt));
    return true;
  }

  /// Clears the in-memory engagement only. The store was already settled by
  /// another writer (a Habit Focus start), so nothing is written here: a later
  /// Outcome engagement that committed in the meantime must not be closed.
  void resetState() {
    state = const FocusModeState();
  }
}

final focusModeProvider =
    NotifierProvider<FocusModeNotifier, FocusModeState>(FocusModeNotifier.new);

/// The Outcome in Focus right now, or null: the in-memory Focus, else the
/// open stint a restart left behind (the Sprint timer names the newest open
/// TimeLog's task whenever one is open, Sprint or not). Session-backed and
/// ad-hoc engagements alike.
final liveFocusOutcomeIdProvider = Provider<String?>((ref) {
  final focusedId = ref.watch(focusModeProvider.select((s) => s.activeTodoId));
  if (focusedId != null) return focusedId;
  return ref.watch(sprintTimerProvider.select((s) => s.activeTaskId));
});
