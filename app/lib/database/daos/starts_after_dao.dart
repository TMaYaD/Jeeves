/// DAO for what an Outcome starts after (issue #1334).
///
/// A link is one row of `outcome_starts_after`, and it counts only while both
/// Outcomes are in the same Project. Every write runs inside
/// [GtdDatabase.capturing] and describes its effect to the op log. Saying what
/// starts after what is Organising, so nothing here stamps `last_clarified_at`.
library;

import 'package:drift/drift.dart';

import '../../models/outcome_order.dart';
import '../../sync/collection_codecs.dart';
import '../gtd_database.dart';

part 'starts_after_dao.g.dart';

/// What one change of the links wrote: what Undo takes back and puts back.
class StartsAfterChange {
  const StartsAfterChange({this.added = const [], this.removed = const []});

  final List<StartsAfterLink> added;
  final List<StartsAfterLink> removed;

  bool get isEmpty => added.isEmpty && removed.isEmpty;
}

/// The result of changing what an Outcome starts after.
sealed class LinksResult {
  const LinksResult();
}

/// The change was written.
class LinksChanged extends LinksResult {
  const LinksChanged(this.change);

  final StartsAfterChange change;
}

/// A link could not be added: the Outcomes no longer share a Project, or it
/// would close a loop. Nothing was written.
class LinksRefused extends LinksResult {
  const LinksRefused();
}

@DriftAccessor(tables: [OutcomeStartsAfter, Todos])
class StartsAfterDao extends DatabaseAccessor<GtdDatabase>
    with _$StartsAfterDaoMixin {
  StartsAfterDao(super.db);

  /// Says that [outcomeId] now starts after each of [add] and no longer after
  /// any of [remove], in one write. The two are what the user changed in what
  /// was shown, so a link that arrived meanwhile is left alone.
  ///
  /// A removal is never refused. Each addition must join two Outcomes of one
  /// Project and close no loop with the links that count after the removals.
  Future<LinksResult> changeLinks({
    required String outcomeId,
    Iterable<String> add = const [],
    Iterable<String> remove = const [],
    DateTime? now,
  }) async {
    final linkedAt = encodeInstant((now ?? DateTime.now()).toUtc())!;
    final result = await attachedDatabase.capturing<LinksResult>(() async {
      final removed = [
        for (final earlier in remove.toSet()) ?await _link(outcomeId, earlier),
      ];
      final added = <StartsAfterLink>[
        for (final earlier in add.toSet())
          if (await _link(outcomeId, earlier) == null)
            StartsAfterLink(
              outcomeId: outcomeId,
              startsAfterOutcomeId: earlier,
              linkedAt: linkedAt,
            ),
      ];
      final outcome = await _outcome(outcomeId);
      if (added.isNotEmpty) {
        final projectId = outcome?.projectId;
        if (projectId == null) return const LinksRefused();
        final members = await (select(todos)
              ..where((t) => t.projectId.equals(projectId)))
            .get();
        final memberIds = {for (final member in members) member.id};
        final stored = await (select(outcomeStartsAfter)
              ..where((l) => l.outcomeId.isIn(memberIds)))
            .get();
        final order = OutcomeOrder(
          memberIds: memberIds,
          links: [
            for (final row in stored)
              if (!removed.contains(_fromRow(row))) _fromRow(row),
          ],
        );
        // Every addition has the same later end, so one cannot make another
        // close a loop.
        for (final link in added) {
          final earlier = link.startsAfterOutcomeId;
          if (!memberIds.contains(earlier) ||
              order.closesLoop(outcomeId, earlier)) {
            return const LinksRefused();
          }
        }
      }
      for (final link in removed) {
        await _delete(link);
      }
      for (final link in added) {
        await _insert(link, outcome!.userId);
      }
      return LinksChanged(
          StartsAfterChange(added: added, removed: removed));
    });
    if (result is LinksChanged && !result.change.isEmpty) _notify();
    return result;
  }

  /// Puts back what [change] wrote. A link it added is removed only if it is
  /// still that link, and one it removed comes back by [restoreLinks].
  Future<void> undoChange(StartsAfterChange change) async {
    await attachedDatabase.capturing(() async {
      for (final link in change.added) {
        final stored =
            await _link(link.outcomeId, link.startsAfterOutcomeId);
        if (stored == link) await _delete(link);
      }
      await restoreLinks(change.removed);
    });
    _notify();
  }

  /// Puts [links] back with the times they were made, each only while its two
  /// Outcomes exist and share a Project. It does **not** check for loops:
  /// removing the older link of a loop made the newer one count, and with its
  /// original time back the older one counts again.
  ///
  /// Runs inside the caller's transaction.
  Future<void> restoreLinks(Iterable<StartsAfterLink> links) async {
    for (final link in links) {
      final later = await _outcome(link.outcomeId);
      final earlier = await _outcome(link.startsAfterOutcomeId);
      if (later?.projectId == null || earlier?.projectId != later!.projectId) {
        continue;
      }
      if (await _link(link.outcomeId, link.startsAfterOutcomeId) != null) {
        continue;
      }
      await _insert(link, later.userId);
    }
  }

  /// Removes every link that touches [outcomeId], at either end, and returns
  /// them. Runs inside the caller's transaction, which also notifies.
  Future<List<StartsAfterLink>> cutLinks(String outcomeId) async {
    final rows = await (select(outcomeStartsAfter)
          ..where((l) =>
              l.outcomeId.equals(outcomeId) |
              l.startsAfterOutcomeId.equals(outcomeId))
          ..orderBy([(l) => OrderingTerm(expression: l.linkedAt)]))
        .get();
    final links = [for (final row in rows) _fromRow(row)];
    for (final link in links) {
      await _delete(link);
    }
    return links;
  }

  void _notify() => attachedDatabase.notifyOutcomeStartsAfterViewWrite();

  static StartsAfterLink _fromRow(OutcomeStartsAfterData row) =>
      StartsAfterLink(
        outcomeId: row.outcomeId,
        startsAfterOutcomeId: row.startsAfterOutcomeId,
        linkedAt: row.linkedAt,
      );

  Future<Todo?> _outcome(String id) => attachedDatabase.todoDao.getTodo(id);

  Future<StartsAfterLink?> _link(String outcomeId, String earlierId) async {
    final row = await (select(outcomeStartsAfter)
          ..where((l) =>
              l.outcomeId.equals(outcomeId) &
              l.startsAfterOutcomeId.equals(earlierId)))
        .getSingleOrNull();
    return row == null ? null : _fromRow(row);
  }

  /// Writes a link whole. Every field is asserted, which is what lets a link
  /// that was deleted come back.
  Future<void> _insert(StartsAfterLink link, String userId) async {
    await into(outcomeStartsAfter).insert(OutcomeStartsAfterCompanion(
      id: Value(link.id),
      outcomeId: Value(link.outcomeId),
      startsAfterOutcomeId: Value(link.startsAfterOutcomeId),
      linkedAt: Value(link.linkedAt),
      userId: Value(userId),
    ));
    attachedDatabase.opCapture.write(
      collection: outcomeStartsAfterCollection,
      entityId: link.id,
      fields: {
        'outcome_id': link.outcomeId,
        'starts_after_outcome_id': link.startsAfterOutcomeId,
        'linked_at': link.linkedAt,
        'user_id': userId,
      },
    );
  }

  Future<void> _delete(StartsAfterLink link) async {
    await (delete(outcomeStartsAfter)
          ..where((l) =>
              l.outcomeId.equals(link.outcomeId) &
              l.startsAfterOutcomeId.equals(link.startsAfterOutcomeId)))
        .go();
    attachedDatabase.opCapture.tombstone(
      collection: outcomeStartsAfterCollection,
      entityId: link.id,
    );
  }
}
