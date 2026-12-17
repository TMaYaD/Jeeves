/// Every write the session screens make. Screens call these; they never touch
/// the DAO (a screen holds no persistence, providers are the seam tests drive).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/focus_session_dao.dart';
import '../models/new_outcome_draft.dart';
import '../utils/uuid.dart';
import 'clock_provider.dart';
import 'database_provider.dart';

/// The session screens' writes.
///
/// Each method takes the session id the screen already holds, so the write
/// still targets the session the screen showed, and reads the clock itself,
/// once per write.
class FocusSessionActions {
  FocusSessionActions(this._ref);

  final Ref _ref;

  FocusSessionDao get _dao => _ref.read(databaseProvider).focusSessionDao;
  DateTime get _now => _ref.read(clockProvider)();

  /// Accepts a small-task suggestion: sets each member's start and marks the
  /// batch. The batch id is minted here, so a screen never names one.
  Future<void> acceptBatch(
    String sessionId,
    Map<String, DateTime> startByOutcomeId,
  ) =>
      _dao.acceptBatch(
        sessionId: sessionId,
        batchId: uuid.v4(),
        startByTaskId: startByOutcomeId,
      );

  /// Records "Not today" for a small-task suggestion, at the current time.
  Future<void> declineBatch(String sessionId, List<String> outcomeIds) =>
      _dao.declineBatchSuggestion(
        sessionId: sessionId,
        taskIds: outcomeIds,
        declinedAt: _now,
      );

  /// Sets, or with a null [startAt] clears, the start time the user set for
  /// the Outcome's Plan entry.
  Future<void> setPinnedStart(
    String sessionId,
    String outcomeId,
    DateTime? startAt,
  ) =>
      _dao.setPinnedStart(
        sessionId: sessionId,
        taskId: outcomeId,
        pinnedStartAt: startAt,
      );

  /// Adds the Outcomes to the open session's Plan, in the order given.
  /// Returns how many joined.
  Future<int> addOutcomesToPlan(String sessionId, List<String> outcomeIds) =>
      _dao.addOutcomesToPlan(
        sessionId: sessionId,
        taskIds: outcomeIds,
        now: _now,
      );

  /// Creates [draft] on Next and puts it on the open session [sessionId]'s
  /// Plan, with [tickedOutcomeIds] joining the Plan first.
  ///
  /// Returns the new Outcome's id and the ticked ids that were left off the
  /// Plan because they were done, thrown away or gone by the time the write
  /// ran.
  Future<({String outcomeId, List<String> omittedTaskIds})>
      createOutcomeOnPlan(
    String sessionId,
    NewOutcomeDraft draft,
    List<String> tickedOutcomeIds,
  ) =>
      _dao.createOutcomeOnPlan(
        sessionId: sessionId,
        draft: draft,
        alsoAddTaskIds: tickedOutcomeIds,
        now: _now,
      );
}

final focusSessionActionsProvider =
    Provider<FocusSessionActions>(FocusSessionActions.new);
