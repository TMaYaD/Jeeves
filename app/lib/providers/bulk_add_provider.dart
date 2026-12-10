import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/todo_dao.dart' show BulkAddCandidate;
import '../database/gtd_database.dart' show Tag, Todo;
import 'database_provider.dart';
import 'outcome_filter_provider.dart';
import 'tag_filter_provider.dart';

/// The Tag a bulk add is filling: the Project or the Label the Outcomes will
/// join. Null when the Tag is gone (deleted or merged away).
final bulkAddTargetProvider =
    StreamProvider.autoDispose.family<Tag?, String>((ref, tagId) {
  final db = ref.watch(databaseProvider);
  return db.tagDao.watchTagById(tagId);
});

/// The open Outcomes a bulk add to [targetTagId] can offer.
///
/// The sidebar's Label filter narrows the list in the query (AND semantics),
/// and the energy and time-estimate filters narrow it here, exactly as they
/// narrow every other filtered list.
final bulkAddCandidatesProvider =
    StreamProvider.autoDispose.family<List<BulkAddCandidate>, String>(
        (ref, targetTagId) {
  final db = ref.watch(databaseProvider);
  final labelTagIds = ref.watch(tagFilterProvider);
  // Read in the provider body, never inside the stream callback: the filters
  // are read when the provider is built, and the closure carries them.
  final narrow = watchOutcomeFilter(ref);
  return db.todoDao
      .watchBulkAddCandidates(targetTagId, labelTagIds: labelTagIds)
      .map((candidates) {
    final kept = {
      for (final outcome
          in narrow(candidates.map((c) => c.outcome).toList()))
        outcome.id
    };
    return candidates.where((c) => kept.contains(c.outcome.id)).toList();
  });
});

/// Whether [outcome] matches the search [term]: a case-insensitive substring
/// of its title or its notes. An empty term matches everything.
bool bulkAddMatches(Todo outcome, String term) {
  final needle = term.trim().toLowerCase();
  if (needle.isEmpty) return true;
  if (outcome.title.toLowerCase().contains(needle)) return true;
  final notes = outcome.notes;
  return notes != null && notes.toLowerCase().contains(needle);
}
