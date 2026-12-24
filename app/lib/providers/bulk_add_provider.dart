import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/todo_dao.dart' show BulkAddCandidate;
import '../database/gtd_database.dart' show Tag, Todo;
import 'database_provider.dart';
import 'outcome_filter_provider.dart';

/// The Tag a bulk add is filling: the Folder or the Label the Outcomes will
/// join. Null when the Tag is gone (deleted or merged away).
final bulkAddTargetProvider =
    StreamProvider.autoDispose.family<Tag?, String>((ref, tagId) {
  final db = ref.watch(databaseProvider);
  return db.tagDao.watchTagById(tagId);
});

/// The open Outcomes a bulk add to [targetTagId] can offer.
///
/// Automatically filtered by [outcomeFilterProvider], the filter sidebar's
/// selection, exactly as every other filtered list is.
final bulkAddCandidatesProvider =
    StreamProvider.autoDispose.family<List<BulkAddCandidate>, String>(
        (ref, targetTagId) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return db.todoDao.watchBulkAddCandidates(targetTagId, filter: filter);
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
