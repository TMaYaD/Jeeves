import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart' show GtdDatabase, Todo;
import '../models/new_outcome_draft.dart';
import 'clock_provider.dart';
import 'database_provider.dart';
import 'outcome_filter_provider.dart';
import 'tag_filter_provider.dart';
import 'time_context_provider.dart';

/// The Outcomes "Add to Today's Plan" can offer, in two pools and in two
/// widths.
///
/// The wide pools are every Outcome the screen may offer; the narrow ones
/// are the same Outcomes with the filter sidebar's filters applied. A screen
/// reads them and never a DAO, so the queries live here.

/// Next Outcomes (everything in the Next list, whatever its time context).
final addToPlanNextPoolProvider = StreamProvider.autoDispose<List<Todo>>((ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchNext(followUpDay: followUpDay);
});

/// Someday/Maybe and Waiting For Outcomes, offered only through search.
final addToPlanOffNextPoolProvider =
    StreamProvider.autoDispose<List<Todo>>((ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchOffUpNextPlanningCandidates(followUpDay: followUpDay);
});

/// The Next pool, narrowed by the filter sidebar: an Outcome shows when it
/// carries **all** the selected Labels, and passes the energy levels and the
/// time-estimate ceiling.
///
/// The narrow is taken in the provider body, so the filters are read once per
/// change and the stream re-subscribes when they change.
final addToPlanFilteredNextPoolProvider =
    StreamProvider.autoDispose<List<Todo>>((ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchNext(tagIds: tagIds, followUpDay: followUpDay)
      .map(narrow);
});

/// The off-Next pool, narrowed by the same filters as the Next pool.
final addToPlanFilteredOffNextPoolProvider =
    StreamProvider.autoDispose<List<Todo>>((ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchOffUpNextPlanningCandidates(tagIds: tagIds, followUpDay: followUpDay)
      .map(narrow);
});

/// The writes "Add to Today's Plan" runs.
///
/// A screen never touches a DAO, so the writes live here as well as the
/// queries: the screen calls the command, the DAO keeps the transaction, and
/// the tests drive the command through the provider.
class AddToPlanCommand {
  const AddToPlanCommand({required this.database, required this.now});

  /// The store the command writes to.
  final GtdDatabase database;

  /// The wall-clock source, so the mark that says when an Outcome joined the
  /// Plan is the same instant everywhere.
  final DateTime Function() now;

  /// Puts [taskIds] on the open session [sessionId]'s Plan, each marked as
  /// added during the day.
  Future<void> addOutcomesToPlan({
    required String sessionId,
    required List<String> taskIds,
  }) async {
    await database.focusSessionDao.addOutcomesToPlan(
      sessionId: sessionId,
      taskIds: taskIds,
      now: now(),
    );
  }

  /// Creates [draft] on Next and puts it on the open session [sessionId]'s
  /// Plan, with [tickedTaskIds] joining the Plan first.
  ///
  /// Returns the new Outcome's id and the ticked ids that were left off the
  /// Plan because they were done, thrown away or gone by the time the write
  /// ran.
  Future<({String outcomeId, List<String> omittedTaskIds})> createOutcomeOnPlan({
    required String sessionId,
    required NewOutcomeDraft draft,
    required List<String> tickedTaskIds,
  }) async {
    return database.focusSessionDao.createOutcomeOnPlan(
      sessionId: sessionId,
      draft: draft,
      alsoAddTaskIds: tickedTaskIds,
      now: now(),
    );
  }
}

/// The command "Add to Today's Plan" runs.
final addToPlanCommandProvider = Provider<AddToPlanCommand>((ref) {
  return AddToPlanCommand(
    database: ref.watch(databaseProvider),
    now: ref.watch(clockProvider),
  );
});
