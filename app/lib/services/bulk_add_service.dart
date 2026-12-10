import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../providers/database_provider.dart';

/// The write path of a bulk add: the ticked Outcomes join a Project or a
/// Label in one action.
///
/// A screen never talks to a DAO (`docs/ARCHITECTURE.md`): the Bulk add page
/// asks this service, and the service decides which Outcomes are still
/// eligible and which write carries them into the target.
class BulkAddService {
  BulkAddService(this._db);

  final GtdDatabase _db;

  /// Puts the [selectedIds] into the target [targetTagId], which is a
  /// `project` or a `context` Tag.
  ///
  /// An Outcome that is no longer open (a sync completed or trashed it while
  /// the page was open) is skipped: it is not written. An Outcome that
  /// already carries the target is skipped too: it is not written again. An
  /// Outcome that only the search term or a filter hides stays in the
  /// selection and is written, because it is still open.
  ///
  /// Returns the ids that were written.
  Future<Set<String>> addOutcomes({
    required Set<String> selectedIds,
    required String targetTagId,
    required String targetType,
    required String userId,
  }) async {
    if (selectedIds.isEmpty) return <String>{};
    final open = await _db.todoDao.openOutcomeIds(selectedIds);
    final selected = selectedIds.intersection(open);
    final already =
        await _db.tagDao.outcomeIdsCarryingTag(selected, targetTagId);
    final toWrite = selected.difference(already);
    if (toWrite.isEmpty) return <String>{};
    if (targetType == 'project') {
      // The single-Project rule: an Outcome that sat in another Project
      // moves, and its old link is tombstoned.
      return _db.tagDao.setProjectForOutcomes(toWrite, targetTagId, userId);
    }
    return _db.tagDao.assignTagToOutcomes(toWrite, targetTagId, userId);
  }
}

/// The bulk add write path.
final bulkAddServiceProvider = Provider<BulkAddService>(
  (ref) => BulkAddService(ref.watch(databaseProvider)),
);
