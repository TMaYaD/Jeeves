import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart' show Todo;
import 'database_provider.dart';
import 'outcome_filter_provider.dart';
import 'time_context_provider.dart';

/// The Outcomes "Add to Today's Plan" can offer, in two pools and in two
/// widths.
///
/// The wide pools are every Outcome the screen may offer; the narrow ones
/// are the same Outcomes with the filter sidebar's filters applied. A screen
/// reads them and never a DAO, so the queries live here. The screen's writes
/// go through the session actions, like every other session screen's.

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
/// The query applies [outcomeFilterProvider], so the filters are read once per
/// change and the stream re-subscribes when they change.
final addToPlanFilteredNextPoolProvider =
    StreamProvider.autoDispose<List<Todo>>((ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchNext(filter: filter, followUpDay: followUpDay);
});

/// The off-Next pool, narrowed by the same filters as the Next pool.
final addToPlanFilteredOffNextPoolProvider =
    StreamProvider.autoDispose<List<Todo>>((ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchOffUpNextPlanningCandidates(
        filter: filter,
        followUpDay: followUpDay,
      );
});
