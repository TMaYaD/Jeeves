/// DAO for typed tags (context / project / area / label) and their todo
/// associations. `project` is a Folder's stored value (see `folderTagType`).
library;

import 'package:drift/drift.dart';
import '../../utils/uuid.dart';

import '../../models/organising_outcome.dart';
import '../../sync/collection_codecs.dart';
// A removal can be re-asserted at the clock of the link it removes, so the
// seam needs the clock type in its vocabulary.
import '../../sync/hlc.dart';
// The junction family derives its row ids here, so that a plugin which has to
// name a link — the vault, when a person types a label into a page — reaches
// the same derivation without the DAO layer. Re-exported so the callers that
// already read it from this file keep reading it from here.
import '../../sync/ids.dart' show captureTagIdFor, todoTagIdFor;
import '../../utils/tag_colors.dart';
import '../gtd_database.dart';
import 'focus_session_dao.dart' show FocusSessionDao;
// `habit_tags` is the third junction that references `tags.id`: it holds a
// Habit's Area and Labels. Its derived id lives with the Habit writes, in
// `habit_dao.dart`.
import 'habit_dao.dart' show habitTagIdFor;
import 'id_chunks.dart' show idChunks;

export '../../sync/ids.dart' show todoTagIdFor;

part 'tag_dao.g.dart';

/// The `tags.type` a Sublist carries.
///
/// A Sublist is a Someday/Maybe List ("Books to read", "Trips to take"), and it
/// is stored the way a Folder is: a [Tag] of its own type, linked to an
/// Outcome through `todo_tags`. So a Sublist needs no schema change, and it
/// inherits the Tag machinery — the fold by `(name, type)`, the rehome of a
/// dangling link, rename, merge, delete and the op log — as it is.
///
/// Its link is *exclusive*, like a Folder's: an Outcome is in at most one
/// Sublist.
const String sublistTagType = 'sublist';

/// A [Tag] together with the count of active (not-done) tasks.
class TagWithCount {
  const TagWithCount({required this.tag, required this.count});

  final Tag tag;

  /// Number of active (not done) todos assigned this tag.
  final int count;
}

/// The clocks of one `todo_tags` link: [stored] is the clock merge state holds,
/// which a removal names; [chosen] orders the link against other choices. They
/// differ only for a link a repair moved (`tagLinkChoiceField`).
typedef LinkClock = ({Hlc stored, Hlc chosen});

@DriftAccessor(tables: [Tags, TodoTags, Todos, CaptureTags, Captures, HabitTags])
class TagDao extends DatabaseAccessor<GtdDatabase> with _$TagDaoMixin {
  TagDao(super.db);

  /// The rows [watchByType] streams and [tagsByType] reads.
  static const _tagsOfTypeSql =
      'SELECT tags.* FROM tags WHERE tags.type = ? AND ('
      'tags.removed_at IS NULL OR EXISTS ('
      'SELECT 1 FROM todo_tags tt JOIN todos t ON t.id = tt.todo_id '
      "WHERE tt.tag_id = tags.id AND t.done_at IS NULL AND t.intent != 'trash'"
      ')) ORDER BY tags.name';

  /// Stream of all tags of [type], ordered by name.
  ///
  /// A removed Person is not listed: they are hidden while they are removed
  /// and no open Outcome waits on them (#1184). A wait that comes back — a
  /// done Outcome reopened, or a peer that assigned the Person offline — puts
  /// them back in the list, because the open wait is the truth about whether
  /// they are still wanted.
  Stream<List<Tag>> watchByType(String type) {
    return customSelect(
      _tagsOfTypeSql,
      variables: [Variable(type)],
      readsFrom: {tags, todoTags, todos},
    ).watch().map((rows) => rows.map(_tagFromRow).toList());
  }

  /// The tags of [type], read once.
  ///
  /// The same rows [watchByType] streams, read without a query left running
  /// behind it: a caller that needs them at one moment — the Sublist chooser,
  /// opened by a tap — must not hold a query open for the rest of its life.
  Future<List<Tag>> tagsByType(String type) async {
    final rows = await customSelect(
      _tagsOfTypeSql,
      variables: [Variable(type)],
      readsFrom: {tags, todoTags, todos},
    ).get();
    return rows.map(_tagFromRow).toList();
  }

  /// A [Tag] row as a raw query row carries.
  ///
  /// The removal instant is read from the raw SQLite value: Drift stores a
  /// `dateTime` as a unix timestamp, and a raw row is not converted for us.
  static Tag _tagFromRow(QueryRow row) => Tag(
        id: row.read<String>('id'),
        name: row.read<String>('name'),
        color: row.readNullable<String>('color'),
        type: row.read<String>('type'),
        userId: row.read<String>('user_id'),
        removedAt: row.readNullable<DateTime>('removed_at'),
      );

  /// Stream of all person-typed tags, ordered by name.
  Stream<List<Tag>> watchPersonTags() => watchByType('person');

  /// Return an existing tag's id for the `(name, type)` pair, or create one.
  ///
  /// **The local half of the `(name, type)` invariant.** All tag-creation paths
  /// funnel through here, so no single device can mint a duplicate pair; the
  /// cross-device half is `DomainReconciler`'s fold, because two devices doing
  /// this offline still fork into two entities (`sync/ids.dart`).
  ///
  /// Assigns a derived color automatically when creating. Under the
  /// single-user-per-local-DB invariant [userId] matches any pre-existing row's
  /// user_id; when it doesn't, the existing row is reused unchanged.
  ///
  /// Runs inside a transaction so the SELECT and INSERT are serialised against
  /// the database connection — without this, two concurrent calls awaiting the
  /// SELECT could interleave and each mint a fresh row for the same
  /// `(name, type)`. `orderBy(id).limit(1)` rather than `getSingleOrNull` on the
  /// bare predicate: a peer's duplicate is a legitimate transient state on disk,
  /// and returning `MIN(id)` is both crash-free and the same choice
  /// [foldDuplicateTags] makes, so a lookup taken before the fold runs agrees
  /// with the survivor it will pick.
  Future<String> findOrCreateTag(String name, String type, String userId) {
    final trimmed = name.trim();
    return attachedDatabase.capturing(() async {
      final existing = await (select(tags)
            ..where((t) => t.name.equals(trimmed) & t.type.equals(type))
            ..orderBy([(t) => OrderingTerm.asc(t.id)])
            ..limit(1))
          .getSingleOrNull();
      if (existing != null) {
        // A removed Person comes back when the same name is typed or picked
        // again — with their record, not as a new Person (#1184).
        if (existing.removedAt != null) {
          await upsertTag(TagsCompanion(
            id: Value(existing.id),
            removedAt: const Value(null),
          ));
        }
        return existing.id;
      }
      final id = uuid.v4();
      final colorHex = tagColorToHex(tagColorForName(trimmed));
      await upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(trimmed),
        type: Value(type),
        color: Value(colorHex),
        userId: Value(userId),
      ));
      return id;
    });
  }

  /// Create a new person-typed tag with the given [name] for [userId].
  ///
  /// Thin wrapper over [findOrCreateTag] preserved for readability at call sites.
  Future<String> createPersonTag(String name, String userId) =>
      findOrCreateTag(name, 'person', userId);

  /// Look up an existing person-typed tag by [name].
  ///
  /// Uses `orderBy(id).limit(1)` so a peer's `(name, 'person')` duplicate sitting
  /// on disk between arrival and the fold does not crash `getSingleOrNull` with
  /// `Bad state: Too many elements`. The result is deterministic across calls and
  /// across devices — `MIN(id)`, the same choice [findOrCreateTag] and
  /// [foldDuplicateTags] make.
  Future<Tag?> findPersonTagByName(String name) {
    return (select(tags)
          ..where((t) => t.name.equals(name) & t.type.equals('person'))
          ..orderBy([(t) => OrderingTerm.asc(t.id)])
          ..limit(1))
        .getSingleOrNull();
  }

  /// The context tags of the open session's Plan Outcomes, keyed by Outcome id,
  /// live (issue #407). Only tags of type `context` are returned, in name order;
  /// an Outcome with none is absent. Reads the same open session as
  /// [FocusSessionDao]'s Plan queries.
  Stream<Map<String, List<({String id, String name})>>>
      watchContextTagsForActiveSessionPlan() {
    return customSelect(
      'SELECT fst.task_id AS task_id, tags.id AS tag_id, tags.name AS tag_name '
      'FROM focus_session_tasks fst '
      'JOIN todo_tags tt ON tt.todo_id = fst.task_id '
      'JOIN tags ON tags.id = tt.tag_id AND tags.type = \'context\' '
      'WHERE fst.focus_session_id = (SELECT id FROM focus_sessions '
      'WHERE ended_at IS NULL '
      '${FocusSessionDao.openSessionWinnerFirstSql} LIMIT 1) '
      'ORDER BY tags.name, tags.id',
      variables: [],
      readsFrom: {attachedDatabase.focusSessionTasks, attachedDatabase.focusSessions, todoTags, tags},
    ).watch().map((rows) {
      final byTask = <String, List<({String id, String name})>>{};
      for (final row in rows) {
        (byTask[row.read<String>('task_id')] ??= []).add((
          id: row.read<String>('tag_id'),
          name: row.read<String>('tag_name'),
        ));
      }
      return byTask;
    });
  }

  /// Stream of the Tag with [tagId], or null when it is gone (deleted or
  /// merged away).
  Stream<Tag?> watchTagById(String tagId) {
    return customSelect(
      'SELECT tags.id, tags.name, tags.color, tags.type, tags.user_id '
      'FROM tags WHERE tags.id = ?',
      variables: [Variable(tagId)],
      readsFrom: {tags},
    ).watchSingleOrNull().map((row) => row == null
        ? null
        : Tag(
            id: row.read<String>('id'),
            name: row.read<String>('name'),
            color: row.readNullable<String>('color'),
            type: row.read<String>('type'),
            userId: row.read<String>('user_id'),
          ));
  }

  /// Stream of tags of [type] paired with their active-task count.
  ///
  /// "Active" means done_at IS NULL (Inbox Captures are not todos).  Tags
  /// with zero active tasks return count = 0 and are still included so the
  /// cloud can show them as demoted/faded rather than vanishing mid-session.
  Stream<List<TagWithCount>> watchTagsWithActiveCount(String type) {
    return customSelect(
      'SELECT tags.id, tags.name, tags.color, tags.type, tags.user_id, '
      'tags.removed_at, '
      'COUNT(t.id) AS active_count '
      'FROM tags '
      'LEFT JOIN todo_tags tt ON tt.tag_id = tags.id '
      'LEFT JOIN todos t ON t.id = tt.todo_id AND t.done_at IS NULL '
      'WHERE tags.type = ? AND ('
      'tags.removed_at IS NULL OR EXISTS ('
      'SELECT 1 FROM todo_tags tt2 JOIN todos t2 ON t2.id = tt2.todo_id '
      "WHERE tt2.tag_id = tags.id AND t2.done_at IS NULL AND t2.intent != 'trash'"
      ')) '
      'GROUP BY tags.id '
      'ORDER BY tags.name',
      variables: [
        Variable(type),
      ],
      readsFrom: {tags, todoTags, todos},
    ).watch().map(
          (rows) => rows
              .map(
                (row) => TagWithCount(
                  tag: Tag(
                    id: row.read<String>('id'),
                    name: row.read<String>('name'),
                    color: row.readNullable<String>('color'),
                    type: row.read<String>('type'),
                    userId: row.read<String>('user_id'),
                    removedAt: row.readNullable<DateTime>('removed_at'),
                  ),
                  count: row.read<int>('active_count'),
                ),
              )
              .toList(),
        );
  }

  /// Insert or replace a tag row (upsert by primary key).
  ///
  /// Uses INSERT OR REPLACE rather than INSERT ... ON CONFLICT DO UPDATE: the
  /// fill-from-stored-row step below is what makes a partial companion safe, and
  /// expressing it as an UPSERT would move that logic into SQL for no gain.
  ///
  /// When updating an existing row, any absent fields in [tag] are filled from
  /// the stored row before replacing, so partial companions never wipe columns
  /// such as [Tags.color] that the caller did not intend to change.  The
  /// SELECT and INSERT run inside a single transaction to prevent two
  /// concurrent partial updates from racing and clobbering each other.
  Future<void> upsertTag(TagsCompanion tag) {
    return attachedDatabase.capturing(() async {
      if (tag.id.present) {
        final existing = await (select(tags)
              ..where((t) => t.id.equals(tag.id.value)))
            .getSingleOrNull();
        if (existing != null) {
          await into(tags).insert(
            TagsCompanion(
              id: tag.id,
              name: tag.name.present ? tag.name : Value(existing.name),
              color: tag.color.present ? tag.color : Value(existing.color),
              type: tag.type.present ? tag.type : Value(existing.type),
              userId: tag.userId.present ? tag.userId : Value(existing.userId),
              // Carried through a partial update: a rename or a recolour must
              // not silently bring a removed Person back (#1184).
              removedAt: tag.removedAt.present
                  ? tag.removedAt
                  : Value(existing.removedAt),
            ),
            mode: InsertMode.insertOrReplace,
          );
          // Only the fields the caller actually set: re-asserting the whole row
          // on a colour change would carry a stale `name` under a fresh clock
          // and clobber a concurrent rename from another device.
          _captureTag(tag.id.value, {
            if (tag.name.present) 'name': tag.name.value,
            if (tag.color.present) 'color': tag.color.value,
            if (tag.type.present) 'type': tag.type.value,
            if (tag.userId.present) 'user_id': tag.userId.value,
            if (tag.removedAt.present)
              'removed_at': encodeInstant(tag.removedAt.value),
          });
          return;
        }
      }
      // The `id` is chosen here when the caller gives none, so there is always
      // a row to report to sync.
      final id = tag.id.present ? tag.id.value : uuid.v4();
      await into(tags).insert(
        tag.copyWith(id: Value(id)),
        mode: InsertMode.insertOrReplace,
      );
      // Creation asserts the full field set, so a peer that has never seen the
      // entity can build the whole row.
      final created =
          await (select(tags)..where((t) => t.id.equals(id))).getSingle();
      _captureTag(created.id, {
        'name': created.name,
        'color': created.color,
        'type': created.type,
        'user_id': created.userId,
        // A new Tag is never removed; the column is asserted so the creation
        // op carries exactly the codec's columns (#1184).
        'removed_at': encodeInstant(created.removedAt),
      });
    });
  }

  void _captureTag(String tagId, Map<String, Object?> fields) {
    if (fields.isEmpty) return;
    attachedDatabase.opCapture.write(
      collection: tagsCollection,
      entityId: tagId,
      fields: fields,
    );
  }

  void _captureTodoTag(
    String todoId,
    String tagId,
    String userId, {
    Hlc? assertedAt,
  }) {
    attachedDatabase.opCapture.write(
      collection: todoTagsCollection,
      entityId: todoTagIdFor(todoId, tagId),
      fields: {
        'todo_id': todoId,
        'tag_id': tagId,
        'user_id': userId,
        if (assertedAt != null)
          tagLinkChoiceField: [assertedAt.counter, assertedAt.memberIdHex],
      },
      assertedAt: assertedAt,
    );
  }

  /// Unassignment is a tombstone op, never row absence — that is what stops a
  /// replayed or reordered assignment from silently re-attaching the tag.
  ///
  /// [reassertAt] names the clock the removal is *about*: the link's own clock,
  /// for a repair that drops a link rather than a user-initiated unassignment.
  /// The removal is then re-asserted at that clock rather than at the clock of
  /// the removal itself, so a later assignment of the same link beats it.
  void _tombstoneTodoTag(String todoId, String tagId, {Hlc? reassertAt}) {
    attachedDatabase.opCapture.tombstone(
      collection: todoTagsCollection,
      entityId: todoTagIdFor(todoId, tagId),
      reassertAt: reassertAt,
    );
  }

  /// Removes the Outcome↔tag link and authors the tombstone a peer needs to
  /// drop it too. The Tag row stays. Runs in the caller's [capturing] scope.
  ///
  /// A link this device never held describes no effect, so the tombstone is
  /// gated on the delete having removed a row: a repeated or stale removal
  /// must not tombstone a pair a peer may have just assigned. Every other
  /// removal path in this DAO — [removeFolderFromTodo], [removeTagFromOutcomes]
  /// and the bulk Person set in `TodoDao.setPersonTagsForTodo` — tombstones
  /// only the links it found.
  ///
  /// [reassertAt] carries the clock of the link being removed, for a repair
  /// that drops a link rather than a user-initiated unassignment. Without it
  /// the removal is stamped with the clock of the removal itself, which is
  /// what an ordinary unassignment wants: the user means it now.
  Future<void> unassignTag(
    String todoId,
    String tagId, {
    Hlc? reassertAt,
  }) async {
    final removed = await (delete(todoTags)
          ..where((jt) => jt.todoId.equals(todoId) & jt.tagId.equals(tagId)))
        .go();
    if (removed > 0) _tombstoneTodoTag(todoId, tagId, reassertAt: reassertAt);
  }

  void _captureCaptureTag(String captureId, String tagId, String userId) {
    attachedDatabase.opCapture.write(
      collection: captureTagsCollection,
      entityId: captureTagIdFor(captureId, tagId),
      fields: {
        'capture_id': captureId,
        'tag_id': tagId,
        'user_id': userId,
      },
    );
  }

  void _tombstoneCaptureTag(String captureId, String tagId) {
    attachedDatabase.opCapture.tombstone(
      collection: captureTagsCollection,
      entityId: captureTagIdFor(captureId, tagId),
    );
  }

  /// Rename a tag in-place, preserving all other fields.
  ///
  /// If another tag already owns the target `(name, type)` pair, this folds
  /// the source into it via [merge] instead of writing a colliding row: a rename
  /// onto an occupied name is the user asking for one Tag, so it merges rather
  /// than leaving a duplicate for [foldDuplicateTags] to discover later.
  /// Silently returns when [tagId] is unknown or the name is unchanged.
  Future<void> rename(String tagId, String newName) {
    final trimmed = newName.trim();
    return attachedDatabase.capturing(() async {
      final current = await (select(tags)..where((t) => t.id.equals(tagId)))
          .getSingleOrNull();
      if (current == null) return;
      if (current.name == trimmed) return;

      final conflict = await (select(tags)
            ..where((t) =>
                t.name.equals(trimmed) &
                t.type.equals(current.type) &
                t.id.equals(tagId).not())
            ..orderBy([(t) => OrderingTerm.asc(t.id)])
            ..limit(1))
          .getSingleOrNull();
      if (conflict != null) {
        await merge(tagId, conflict.id);
        return;
      }

      await upsertTag(TagsCompanion(id: Value(tagId), name: Value(trimmed)));
    });
  }

  /// Rename a tag like [rename], but never merge: when another tag of the same
  /// type already owns [newName], nothing is written and that tag is returned
  /// so the caller can ask the user before merging. Returns null when the
  /// rename was written (or was a no-op for an unknown tag or unchanged name).
  ///
  /// The collision check and the write share one transaction, so a namesake
  /// that arrives after the caller last looked cannot be merged silently.
  Future<Tag?> renameUnlessTaken(String tagId, String newName) {
    final trimmed = newName.trim();
    return attachedDatabase.capturing(() async {
      final current = await (select(tags)..where((t) => t.id.equals(tagId)))
          .getSingleOrNull();
      if (current == null || current.name == trimmed) return null;

      final conflict = await (select(tags)
            ..where((t) =>
                t.name.equals(trimmed) &
                t.type.equals(current.type) &
                t.id.equals(tagId).not())
            ..orderBy([(t) => OrderingTerm.asc(t.id)])
            ..limit(1))
          .getSingleOrNull();
      if (conflict != null) return conflict;

      await upsertTag(TagsCompanion(id: Value(tagId), name: Value(trimmed)));
      return null;
    });
  }

  /// Update the colour of a tag; pass null to clear it.
  Future<void> updateColor(String tagId, String? color) => upsertTag(
        TagsCompanion(id: Value(tagId), color: Value(color)),
      );

  /// One-time migration: derives and persists a color for every tag whose
  /// color is currently NULL.
  ///
  /// Called from [GtdDatabase.onUpgrade] when upgrading to schema v7 — not on
  /// every startup — so intentional NULLs set via [updateColor] after the
  /// migration are never overwritten.
  Future<void> backfillAllMissingColors() {
    return attachedDatabase.capturing(() async {
      final nullColorTags =
          await (select(tags)..where((t) => t.color.isNull())).get();
      for (final tag in nullColorTags) {
        final colorHex = tagColorToHex(tagColorForName(tag.name));
        await upsertTag(TagsCompanion(id: Value(tag.id), color: Value(colorHex)));
      }
    });
  }

  /// Merge [sourceTagId] into [targetTagId] — the *user's* deliberate fold, as
  /// opposed to [foldDuplicateTags]' automatic one.
  ///
  /// Repoints every `todo_tags` row, every `capture_tags` row **and** every
  /// `habit_tags` row that references [sourceTagId] to [targetTagId] (an item
  /// holding both ends up with exactly one link to the target), then deletes
  /// the source tag. Colour and name of the target are kept.
  ///
  /// Throws [ArgumentError] if [sourceTagId] equals [targetTagId] — a
  /// self-merge would silently delete the tag and strip every association — or
  /// if either tag is missing or the two differ in `type`: a folder folded
  /// into a person is never what the user meant.
  Future<void> merge(String sourceTagId, String targetTagId) {
    if (sourceTagId == targetTagId) {
      throw ArgumentError.value(
        targetTagId,
        'targetTagId',
        'Source and target tags must differ',
      );
    }
    return attachedDatabase.capturing(() async {
      final source = await (select(tags)..where((t) => t.id.equals(sourceTagId)))
          .getSingleOrNull();
      final target = await (select(tags)..where((t) => t.id.equals(targetTagId)))
          .getSingleOrNull();
      if (source == null || target == null) {
        throw ArgumentError.value(
          source == null ? sourceTagId : targetTagId,
          source == null ? 'sourceTagId' : 'targetTagId',
          'Tag does not exist',
        );
      }
      if (source.type != target.type) {
        throw ArgumentError.value(
          targetTagId,
          'targetTagId',
          'Source and target tags must have the same type',
        );
      }
      await _repointTagReferences(from: sourceTagId, to: targetTagId);
      // Merging onto a removed Person brings them back: a merge is the user
      // saying "these are the same Person" (#1184). The user's explicit
      // confirmation restores the target whatever the source's own state is —
      // renaming a removed Person onto a removed one is still a decision that
      // this Person is wanted.
      if (target.removedAt != null) {
        await _restorePerson(targetTagId);
      }
      await (delete(tags)..where((t) => t.id.equals(sourceTagId))).go();
      attachedDatabase.opCapture.tombstone(
        collection: tagsCollection,
        entityId: sourceTagId,
        identityFields: {tagMergedIntoField: targetTagId},
      );
      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
      attachedDatabase.notifyCapturesViewWrite();
    });
  }

  /// Delete [tagId] outright — the *user's* deliberate removal of a Tag,
  /// Folder or Person from every Outcome and Capture hint that carried it.
  /// The Outcomes and Captures themselves stay.
  ///
  /// The op log has no foreign-key cascade, so every junction row the tag held
  /// (`todo_tags` and `capture_tags`) is tombstoned explicitly alongside the
  /// tag. Does not stamp `last_clarified_at`: removing an entry from a
  /// management list is not thinking about each Outcome. Returns without
  /// writing when [tagId] is unknown.
  ///
  /// A Habit's `habit_tags` row goes too, and **without a tombstone**: the
  /// habit tables are local until Habits sync, so there is no op to author and
  /// no peer to tell. The row would otherwise sit on as an orphan pointing at
  /// a tag that is gone — invisible to the read, but still a row.
  Future<void> deleteTag(String tagId) {
    return attachedDatabase.capturing(() async {
      final existing = await (select(tags)..where((t) => t.id.equals(tagId)))
          .getSingleOrNull();
      if (existing == null) return;
      final todoJunctions =
          await (select(todoTags)..where((tt) => tt.tagId.equals(tagId))).get();
      final captureJunctions = await (select(captureTags)
            ..where((ct) => ct.tagId.equals(tagId)))
          .get();
      await (delete(todoTags)..where((tt) => tt.tagId.equals(tagId))).go();
      await (delete(captureTags)..where((ct) => ct.tagId.equals(tagId))).go();
      await (delete(habitTags)..where((ht) => ht.tagId.equals(tagId))).go();
      for (final row in todoJunctions) {
        _tombstoneTodoTag(row.todoId, tagId);
      }
      for (final row in captureJunctions) {
        _tombstoneCaptureTag(row.captureId, tagId);
      }
      await (delete(tags)..where((t) => t.id.equals(tagId))).go();
      attachedDatabase.opCapture
          .tombstone(collection: tagsCollection, entityId: tagId);
      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
      attachedDatabase.notifyCapturesViewWrite();
    });
  }

  /// Remove the Person [tagId]: hide them from the lists that offer them and
  /// end the open waits on them, while keeping their record (#1184).
  ///
  /// **The row stays**, with its colour and every link on a done or trashed
  /// Outcome, so those Outcomes still name them. Only the open waits
  /// (`done_at IS NULL AND intent != 'trash'`) end, and their links are
  /// tombstoned so a peer drops them too.
  ///
  /// A hint on a Capture that is not clarified yet goes too: clarify would
  /// otherwise make the removed Person wait again. Hints on clarified Captures
  /// stay. `habit_tags` rows stay.
  ///
  /// Does not stamp `last_clarified_at`: removing a Person from a management
  /// list is not thinking about each Outcome.
  ///
  /// Throws [ArgumentError] when [tagId] is not a `person`-typed Tag. Returns
  /// without writing when the row is gone.
  ///
  /// Removing a Person who is already removed still ends the open waits on
  /// them and drops their hints on unclarified Captures: a Person who shows
  /// again — because an Outcome was reopened, or a peer assigned them
  /// offline — can be removed again. Only the removal flag itself is written
  /// once.
  Future<void> removePerson(String tagId, {DateTime? now}) {
    return attachedDatabase.capturing(() async {
      final existing = await (select(tags)..where((t) => t.id.equals(tagId)))
          .getSingleOrNull();
      if (existing == null) return;
      if (existing.type != 'person') {
        throw ArgumentError.value(tagId, 'tagId', 'is not a person tag');
      }

      if (existing.removedAt == null) {
        await upsertTag(TagsCompanion(
          id: Value(tagId),
          removedAt: Value(now ?? DateTime.now().toUtc()),
        ));
      }

      // The open waits end. The links on done and trashed Outcomes stay, so
      // those Outcomes keep naming them.
      final openLinks = await customSelect(
        'SELECT tt.todo_id AS todo_id FROM todo_tags tt '
        'JOIN todos t ON t.id = tt.todo_id '
        'WHERE tt.tag_id = ? AND t.done_at IS NULL AND t.intent != ?',
        variables: [Variable(tagId), Variable('trash')],
        readsFrom: {todoTags, todos},
      ).get();
      for (final row in openLinks) {
        await unassignTag(row.read<String>('todo_id'), tagId);
      }

      // The hints on Captures that are not clarified yet go: a hint is a
      // proposed wait, and clarify would make the removed Person wait again.
      final hints = await customSelect(
        'SELECT ct.capture_id AS capture_id FROM capture_tags ct '
        'JOIN captures c ON c.id = ct.capture_id '
        'WHERE ct.tag_id = ? AND c.clarified_at IS NULL',
        variables: [Variable(tagId)],
        readsFrom: {captureTags, captures},
      ).get();
      for (final row in hints) {
        final captureId = row.read<String>('capture_id');
        final removed = await (delete(captureTags)
              ..where((ct) =>
                  ct.captureId.equals(captureId) & ct.tagId.equals(tagId)))
            .go();
        if (removed > 0) _tombstoneCaptureTag(captureId, tagId);
      }

      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
      attachedDatabase.notifyCapturesViewWrite();
      attachedDatabase.notifyTagsViewWrite();
    });
  }

  /// Bring a removed Person back: clear the removal flag on [tagId].
  ///
  /// Picking a removed Person for an Outcome says they are wanted again, so
  /// they come back with their record — the same Person, the way naming them
  /// does (#1184). The write goes through [upsertTag], so it travels to a peer
  /// as an op.
  ///
  /// Returns whether it restored anything. A Person who is live and a row that
  /// is gone are left alone; a Tag that is not a Person throws
  /// [ArgumentError].
  Future<bool> restoreRemovedPerson(String tagId) async {
    final existing = await (select(tags)..where((t) => t.id.equals(tagId)))
        .getSingleOrNull();
    if (existing == null) return false;
    if (existing.type != 'person') {
      throw ArgumentError.value(tagId, 'tagId', 'is not a person tag');
    }
    if (existing.removedAt == null) return false;
    await _restorePerson(tagId);
    return true;
  }

  /// Clear the removal flag on [tagId] — a Person who is live again.
  ///
  /// The write goes through [upsertTag], so it travels to a peer as an op.
  Future<void> _restorePerson(String tagId) async {
    await upsertTag(TagsCompanion(
      id: Value(tagId),
      removedAt: const Value(null),
    ));
  }

  /// Associate a tag with a todo (idempotent).
  ///
  /// [userId] is denormalized onto the junction row so it carries its owner
  /// without a JOIN.  It
  /// must match the parent todo's `user_id`; callers typically pass
  /// `ref.read(currentUserIdProvider)`.
  ///
  /// Uses INSERT OR REPLACE for the same reason as [upsertTag].  The `id`
  /// column is derived deterministically from (todoId, tagId) via
  /// [todoTagIdFor] so repeated calls collapse onto one row instead of
  /// accumulating.
  ///
  /// A link names a Tag that exists: a Tag deleted before the write leaves
  /// nothing to link, and nothing is written or sent to peers. This is the
  /// rule [enforceSingleFolder] follows.
  Future<void> assignTag(String todoId, String tagId, String userId) {
    return attachedDatabase.capturing(() async {
      // The Tag is read inside the write's own transaction, so a Tag deleted
      // between the caller's read and this write is refused here rather than
      // linked as a row that points at nothing.
      if (await _tagOfTypeOrNull(tagId) == null) return;
      await into(todoTags).insert(
        TodoTagsCompanion(
          id: Value(todoTagIdFor(todoId, tagId)),
          todoId: Value(todoId),
          tagId: Value(tagId),
          userId: Value(userId),
        ),
        mode: InsertMode.insertOrReplace,
      );
      _captureTodoTag(todoId, tagId, userId);
    });
  }

  /// The Tag rows for [ids], in no particular order.
  ///
  /// Used to name the People already on an Outcome, so a removed Person
  /// stays listed and ticked in the picker (#1184).
  Future<List<Tag>> getTagsByIds(Set<String> ids) async {
    if (ids.isEmpty) return const [];
    return (select(tags)..where((t) => t.id.isIn(ids))).get();
  }

  /// Returns the set of person-typed tag IDs currently assigned to [todoId].
  Future<Set<String>> getPersonTagIdsForTodo(String todoId) async {
    final rows = await customSelect(
      'SELECT tt.tag_id FROM todo_tags tt '
      'JOIN tags tg ON tg.id = tt.tag_id AND tg.type = ? '
      'WHERE tt.todo_id = ?',
      variables: [Variable('person'), Variable(todoId)],
      readsFrom: {todoTags, tags},
    ).get();
    return {for (final r in rows) r.read<String>('tag_id')};
  }

  /// Retype every Tag still carrying the retired `'label'` type to `'context'`.
  ///
  /// Labels used to be stored under two `tags.type` values: `'context'` — the
  /// `@` rows every released build already shows as its Labels — and `'label'`,
  /// what the sync cutover minted surplus Areas as, which no surface showed.
  /// One value backs Labels now, and this is what folds the other into it.
  ///
  /// **The tag id does not change**, so every link to the Tag stays exactly
  /// where it was: an Outcome's assignment (`todo_tags`) and a Capture's tag
  /// hint (`capture_tags`) both reference the tag by id. Only the `type` field
  /// is written.
  ///
  /// **It travels as an op**, so a peer's copy is retyped too: the write goes
  /// through [upsertTag], which describes the field change to the capture seam.
  /// That is what lets two devices converge on one value — and it needs no wire
  /// step, because a peer on an older build reads `'context'` as its Label
  /// surface already (docs/SYNC.md).
  ///
  /// Idempotent: with no retired row it writes nothing and authors no op.
  /// Returns the number of rows retyped.
  Future<int> retypeRetiredLabelTags() {
    return attachedDatabase.capturing(() async {
      final retired = await (select(tags)
            ..where((t) => t.type.equals(retiredLabelTagType))
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();
      if (retired.isEmpty) return 0;
      for (final tag in retired) {
        await upsertTag(TagsCompanion(
          id: Value(tag.id),
          type: const Value(labelTagType),
        ));
      }
      attachedDatabase.notifyTagsViewWrite();
      return retired.length;
    });
  }

  /// Collapse every duplicate `(name, type)` group onto one surviving Tag.
  ///
  /// The fold pass of `DomainReconciler`. `(name, type)` is the user-facing
  /// identity of a Tag but not its op-log one: ids are client-random by protocol
  /// policy (`sync/ids.dart`), so two devices each creating "Alice"/`person`
  /// offline fork into two entities and both land in `tags` — which carries no
  /// uniqueness constraint precisely so the projection can represent them
  /// (ADR-0043).
  ///
  /// **The survivor is `MIN(id)` over the group and nothing else.** Not the most
  /// referenced row: reference counts are per-device, so two devices folding
  /// concurrently would pick different survivors, each repoint onto its own and
  /// tombstone the other's — both tombstones land, **both Tags die**, and every
  /// assignment dangles. Lexicographic `MIN(id)` over entity ids is commutative,
  /// associative and idempotent, so every device reaches the same verdict from any
  /// subset it can see.
  ///
  /// **Runs through the DAO so the decision travels as ops.** A fold that only
  /// fixed the local store would be undone by the next pull, which still carries
  /// the peer's duplicate. References on the losers are repointed by
  /// [repointTagReferences]; the loser itself is tombstoned, never merely deleted.
  ///
  /// With [userId] set, only that account's rows are grouped, so a same-name
  /// row left on the device by another account is never folded into it. The
  /// reconciler and the startup fold pass none: they fold the whole store.
  ///
  /// Idempotent: with no duplicate group it authors nothing and writes nothing.
  Future<void> foldDuplicateTags({String? userId}) {
    return attachedDatabase.capturing(() async {
      final groups = await customSelect(
        'SELECT name, type, MIN(id) AS keep_id FROM tags '
        '${userId == null ? '' : 'WHERE user_id = ? '}'
        'GROUP BY name, type HAVING COUNT(*) > 1',
        variables: [if (userId != null) Variable<String>(userId)],
        readsFrom: {tags},
      ).get();
      if (groups.isEmpty) return;

      for (final group in groups) {
        final keepId = group.read<String>('keep_id');
        final losers = await (select(tags)
              ..where((t) =>
                  t.name.equals(group.read<String>('name')) &
                  t.type.equals(group.read<String>('type')) &
                  (userId == null ? const Constant(true) : t.userId.equals(userId)) &
                  t.id.equals(keepId).not()))
            .get();

        // A fold of a removed and a live "Alice" must not leave the survivor
        // removed: two devices' fork must not come out hidden because the
        // removed copy had the lower id (#1184).
        final survivor = await (select(tags)..where((t) => t.id.equals(keepId)))
            .getSingleOrNull();
        if (survivor != null &&
            survivor.removedAt != null &&
            losers.any((loser) => loser.removedAt == null)) {
          await _restorePerson(keepId);
        }

        for (final loser in losers) {
          await _repointTagReferences(from: loser.id, to: keepId);
          await (delete(tags)..where((t) => t.id.equals(loser.id))).go();
          // Cascade set, enumerated at capture time: the log has no FK cascade,
          // and a tombstone rather than row absence is what stops a replayed or
          // reordered create from resurrecting the loser.
          attachedDatabase.opCapture.tombstone(
            collection: tagsCollection,
            entityId: loser.id,
            identityFields: {tagMergedIntoField: keepId},
          );
        }
      }
      attachedDatabase.notifyTagsViewWrite();
      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
      attachedDatabase.notifyCapturesViewWrite();
    });
  }

  /// Outcomes holding more than one link to a live `folderTagType` Tag, as
  /// `{todo id: [folder tag ids]}`. A link whose Tag has no row is not counted;
  /// the rehome pass owns it.
  Future<Map<String, List<String>>> outcomesWithMultipleFolders() =>
      outcomesWithMultipleLinksOfType(folderTagType);

  /// Outcomes holding more than one link to a live Tag of [type], as
  /// `{todo id: [tag ids]}`. A link whose Tag has no row is not counted; the
  /// rehome pass owns it.
  ///
  /// The exclusive types are `project` (a Folder) and `sublist` (a Sublist):
  /// an Outcome holds at most one of each, and a peer can leave it holding two
  /// while both devices are offline. The convergence pass asks this for the
  /// type it is resolving.
  Future<Map<String, List<String>>> outcomesWithMultipleLinksOfType(
      String type) async {
    final rows = await customSelect(
      'SELECT tt.todo_id AS todo_id, tt.tag_id AS tag_id '
      'FROM todo_tags tt JOIN tags t ON t.id = tt.tag_id '
      'WHERE t.type = ? AND tt.todo_id IN ('
      '  SELECT tt2.todo_id FROM todo_tags tt2 '
      '  JOIN tags t2 ON t2.id = tt2.tag_id '
      '  WHERE t2.type = ? '
      '  GROUP BY tt2.todo_id HAVING COUNT(*) > 1) '
      'ORDER BY tt.todo_id, tt.tag_id',
      variables: [Variable(type), Variable(type)],
      readsFrom: {todoTags, tags},
    ).get();
    final byOutcome = <String, List<String>>{};
    for (final row in rows) {
      byOutcome
          .putIfAbsent(row.read<String>('todo_id'), () => <String>[])
          .add(row.read<String>('tag_id'));
    }
    return byOutcome;
  }

  /// The ids of the live Tags of [type] linked to [todoId].
  ///
  /// The same join [outcomesWithMultipleLinksOfType] uses: a link whose Tag
  /// has no row is not counted, because the rehome pass owns it.
  ///
  /// The convergence pass reads this inside the transaction that removes a
  /// link, to see whether the Outcome still holds the links its ranking was
  /// made of: a local assignment that landed since the ranking has changed
  /// them, and a stale ranking must not remove them.
  Future<List<String>> tagIdsOfTypeForOutcome(
    String todoId,
    String type,
  ) async {
    final rows = await customSelect(
      'SELECT tt.tag_id AS tag_id '
      'FROM todo_tags tt JOIN tags t ON t.id = tt.tag_id '
      'WHERE tt.todo_id = ? AND t.type = ? '
      'ORDER BY tt.tag_id',
      variables: [Variable(todoId), Variable(type)],
      readsFrom: {todoTags, tags},
    ).get();
    return [for (final row in rows) row.read<String>('tag_id')];
  }

  /// Move every reference to [from] onto [to], as its own capturing scope.
  ///
  /// The repair half of both `DomainReconciler` passes: the fold calls the private
  /// form inside its own scope, and the rehome pass — which repoints a junction
  /// whose `tag_id` has no row in `tags` at all — calls this one.
  ///
  /// An Outcome named in [linkClocks] has its link moved as of when it was
  /// chosen, and the old link removed at its own clock, rather than both as of
  /// now.
  Future<void> repointTagReferences({
    required String from,
    required String to,
    Map<String, LinkClock> linkClocks = const {},
  }) =>
      attachedDatabase.capturing(() async {
        // The destination was chosen before this scope began. If it has gone
        // since (merged away or deleted), moving references onto it would
        // strand them again, so they stay where they are.
        final destination = await (select(tags)..where((t) => t.id.equals(to)))
            .getSingleOrNull();
        if (destination == null) return;
        await _repointTagReferences(
            from: from, to: to, linkClocks: linkClocks);
        attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
        attachedDatabase.notifyCapturesViewWrite();
      });

  /// Repoint **every** junction table that references `tags.id`.
  ///
  /// `todo_tags`, `capture_tags` and `habit_tags` — all three, because FK
  /// enforcement is off (#637) so an orphaned junction row is not an error but
  /// a silently invisible Tag assignment, tag hint or Habit Label. Each
  /// junction's identity is its pair, so the row moves by inserting the
  /// derived id for `(parent, to)` and deleting the old one; a `(parent, to)`
  /// row that already existed collapses under the primary key via
  /// `INSERT OR REPLACE`.
  ///
  /// The `habit_tags` rows move **without an op**: the habit tables are local
  /// until Habits sync, so there is nothing to author and no peer to tell.
  Future<void> _repointTagReferences({
    required String from,
    required String to,
    Map<String, LinkClock> linkClocks = const {},
  }) async {
    final todoJunctions =
        await (select(todoTags)..where((tt) => tt.tagId.equals(from))).get();
    for (final row in todoJunctions) {
      final movedId = todoTagIdFor(row.todoId, to);
      await into(todoTags).insert(
        TodoTagsCompanion(
          id: Value(movedId),
          todoId: Value(row.todoId),
          tagId: Value(to),
          userId: Value(row.userId),
        ),
        mode: InsertMode.insertOrReplace,
      );
      final linkClock = linkClocks[row.todoId];
      _captureTodoTag(row.todoId, to, row.userId,
          assertedAt: linkClock?.chosen);
      if (row.id != movedId) {
        await (delete(todoTags)..where((tt) => tt.id.equals(row.id))).go();
      }
      _tombstoneTodoTag(row.todoId, from, reassertAt: linkClock?.stored);
    }

    final captureJunctions =
        await (select(captureTags)..where((ct) => ct.tagId.equals(from))).get();
    for (final row in captureJunctions) {
      final movedId = captureTagIdFor(row.captureId, to);
      await into(captureTags).insert(
        CaptureTagsCompanion(
          id: Value(movedId),
          captureId: Value(row.captureId),
          tagId: Value(to),
          userId: Value(row.userId),
        ),
        mode: InsertMode.insertOrReplace,
      );
      _captureCaptureTag(row.captureId, to, row.userId);
      if (row.id != movedId) {
        await (delete(captureTags)..where((ct) => ct.id.equals(row.id))).go();
      }
      _tombstoneCaptureTag(row.captureId, from);
    }

    // The Habit's Area and Labels. No op is authored: the habit tables are
    // local until Habits sync.
    final habitJunctions =
        await (select(habitTags)..where((ht) => ht.tagId.equals(from))).get();
    for (final row in habitJunctions) {
      final movedId = habitTagIdFor(row.habitId, to);
      await into(habitTags).insert(
        HabitTagsCompanion.insert(
          id: movedId,
          habitId: row.habitId,
          tagId: to,
          userId: row.userId,
        ),
        mode: InsertMode.insertOrReplace,
      );
      if (row.id != movedId) {
        await (delete(habitTags)..where((ht) => ht.id.equals(row.id))).go();
      }
    }
  }

  /// The ids of every Tag of [type].
  Future<List<String>> _tagIdsOfType(String type) =>
      (select(tags)..where((t) => t.type.equals(type))).map((t) => t.id).get();

  /// Replaces the Outcome's link of the exclusive type [type] with
  /// [newTagId].
  ///
  /// The shared half of the exclusive writers — a Folder and a Sublist — so the
  /// two rules cannot drift apart. An Outcome holds at most one link of an
  /// exclusive type: the links it holds are dropped and tombstoned, so a peer
  /// drops them too, and [newTagId] takes their place. A null [newTagId]
  /// clears the link and leaves the Outcome in the default list.
  ///
  /// It never touches `todos`, so it never stamps `last_clarified_at`:
  /// assigning a Folder or a Sublist is Organising.
  ///
  /// [typeTagIds] are the ids of every Tag of [type]. The caller reads them, so
  /// a bulk write reads them once for the whole selection rather than once per
  /// Outcome.
  Future<void> _setExclusiveLink({
    required String todoId,
    required String userId,
    required String type,
    String? newTagId,
    List<String>? typeTagIds,
  }) async {
    final ids = typeTagIds ?? await _tagIdsOfType(type);
    if (ids.isNotEmpty) {
      final displaced = await (select(todoTags)
            ..where((jt) => jt.todoId.equals(todoId) & jt.tagId.isIn(ids)))
          .get();
      await (delete(todoTags)
            ..where((jt) => jt.todoId.equals(todoId) & jt.tagId.isIn(ids)))
          .go();
      for (final row in displaced) {
        // The link that is being kept is not a removal: it is re-asserted
        // below, so it must not be tombstoned on the way.
        if (row.tagId == newTagId) continue;
        _tombstoneTodoTag(todoId, row.tagId);
      }
    }
    if (newTagId != null) {
      await assignTag(todoId, newTagId, userId);
    }
  }

  /// Remove any existing Folder tag from [todoId], then assign [newFolderTagId].
  ///
  /// Enforces the single-Folder-per-todo invariant on the client side.
  ///
  /// Says what it did, and says it from inside the write's own transaction:
  /// [OrganisingOutcome.subjectGone] when [todoId] does not exist,
  /// [OrganisingOutcome.destinationGone] when [newFolderTagId] no longer
  /// does — the Outcome then stays in its Folder rather than leaving it for a
  /// Folder that is gone — and [OrganisingOutcome.organised] otherwise.
  Future<OrganisingOutcome> enforceSingleFolder(
      String todoId, String userId, String newFolderTagId) async {
    return attachedDatabase.capturing(() async {
      // Verify the todo exists before mutating
      final todo = await (select(todos)..where((t) => t.id.equals(todoId)))
          .getSingleOrNull();
      if (todo == null) return OrganisingOutcome.subjectGone;
      if (await _tagOfTypeOrNull(newFolderTagId) == null) {
        return OrganisingOutcome.destinationGone;
      }

      await _setExclusiveLink(
        todoId: todoId,
        userId: userId,
        type: folderTagType,
        newTagId: newFolderTagId,
      );
      return OrganisingOutcome.organised;
    });
  }

  /// Removes the Outcome's Folder link — the link, not the Folder Tag.
  ///
  /// The removal-side counterpart of [enforceSingleFolder]: an Outcome holds
  /// at most one Folder, so clearing it drops the junction row and authors
  /// the tombstone a peer needs to drop it too. Without that tombstone the
  /// removal stays on this device, and the next pull restores the Folder the
  /// user just cleared.
  ///
  /// A junction that was not there to begin with describes no effect, so
  /// clearing an Outcome that holds no Folder authors nothing.
  Future<void> removeFolderFromTodo(String todoId) async {
    await attachedDatabase.capturing(() async {
      await _setExclusiveLink(
        todoId: todoId,
        userId: '',
        type: folderTagType,
      );
    });
  }

  // ── Sublists ───────────────────────────────────────────────────────────────
  //
  // A Sublist is a Someday/Maybe List ("Books to read"), stored as a
  // `Tag(type='sublist')` linked through `todo_tags` — the shape a Folder uses.
  // The link is exclusive: an Outcome is in at most one Sublist. It is dormant
  // while the Outcome is not `maybe`, because nothing removes it on an Intent
  // change, and the lists filter on `intent = 'maybe'`.

  /// Makes [sublistTagId] the Outcome's one Sublist, or clears it.
  ///
  /// A null [sublistTagId] moves the Outcome back to the default list — the
  /// Someday/Maybe list of the `maybe` Outcomes in no Sublist.
  ///
  /// The exclusive rule: the Sublist link the Outcome holds is dropped and
  /// tombstoned, so a peer drops it too.
  ///
  /// Never touches `todos`, so it never stamps `last_clarified_at`: assigning a
  /// Sublist is Organising.
  ///
  /// Says what it did, and says it from inside the write's own transaction:
  /// [OrganisingOutcome.subjectGone] when [todoId] does not exist,
  /// [OrganisingOutcome.destinationGone] when [sublistTagId] names a Sublist
  /// that has gone — the Outcome then stays in the Sublist it had — and
  /// [OrganisingOutcome.organised] otherwise.
  ///
  /// Throws [ArgumentError] if [sublistTagId] names a Tag that exists but is
  /// not a Sublist.
  Future<OrganisingOutcome> setSublistOfOutcome(
      String todoId, String userId, String? sublistTagId) async {
    return attachedDatabase.capturing(() async {
      final todo = await (select(todos)..where((t) => t.id.equals(todoId)))
          .getSingleOrNull();
      if (todo == null) return OrganisingOutcome.subjectGone;
      if (!await isLiveSublistTag(sublistTagId)) {
        return OrganisingOutcome.destinationGone;
      }
      await _setExclusiveLink(
        todoId: todoId,
        userId: userId,
        type: sublistTagType,
        newTagId: sublistTagId,
      );
      return OrganisingOutcome.organised;
    });
  }

  /// Makes [sublistTagId] the one Sublist of every open Outcome in
  /// [outcomeIds], or clears it. Returns the ids written and what the write
  /// did.
  ///
  /// The bulk counterpart of [setSublistOfOutcome], with the same exclusive
  /// rule and the same refusal to stamp: one transaction, so a throw rolls the
  /// whole batch back and authors no op.
  ///
  /// A null [sublistTagId] moves the Outcomes back to the default list. An
  /// Outcome that holds no Sublist is already in the default list, so it is
  /// left alone.
  ///
  /// The outcome is [OrganisingOutcome.destinationGone] when the Sublist has
  /// gone, and [OrganisingOutcome.organised] otherwise — an empty batch of
  /// written ids means every Outcome was already in place, which is silent.
  ///
  /// Throws [ArgumentError] if [sublistTagId] names a Tag that exists but is
  /// not a Sublist.
  Future<({Set<String> written, OrganisingOutcome outcome})>
      setSublistForOutcomes(
          Set<String> outcomeIds, String? sublistTagId, String userId) async {
    final written = <String>{};
    var outcome = OrganisingOutcome.organised;
    await attachedDatabase.capturing(() async {
      if (!await isLiveSublistTag(sublistTagId)) {
        outcome = OrganisingOutcome.destinationGone;
        return;
      }
      final open = await attachedDatabase.todoDao.openOutcomeIds(outcomeIds);
      if (open.isEmpty) return;
      final sublistIds = await _tagIdsOfType(sublistTagType);
      if (sublistIds.isEmpty) {
        // No Sublist exists, so no Outcome can be in one: the default list is
        // where they all are already.
        return;
      }
      final writable = sublistTagId == null
          ? await _outcomeIdsHoldingLinksOfType(open, sublistIds)
          : open.difference(await _outcomeIdsWhoseSoleSublistIs(
              open, sublistTagId, sublistIds));
      if (writable.isEmpty) return;

      for (final id in writable) {
        await _setExclusiveLink(
          todoId: id,
          userId: userId,
          type: sublistTagType,
          newTagId: sublistTagId,
          typeTagIds: sublistIds,
        );
        written.add(id);
      }
    });
    if (written.isNotEmpty) {
      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
    }
    return (written: written, outcome: outcome);
  }

  /// The Sublist of each Outcome in [outcomeIds] that has one, as
  /// `{todo id: sublist tag id}`.
  ///
  /// An Outcome with no Sublist is absent from the map: it is in the default
  /// list, and "no Sublist" and "the default list" are the same thing.
  Future<Map<String, String>> sublistOfOutcomes(Set<String> outcomeIds) async {
    if (outcomeIds.isEmpty) return {};
    final sublistIds = await _tagIdsOfType(sublistTagType);
    if (sublistIds.isEmpty) return {};
    final byOutcome = <String, String>{};
    for (final chunk in idChunks(outcomeIds)) {
      final rows = await (select(todoTags)
            ..where((tt) => tt.todoId.isIn(chunk) & tt.tagId.isIn(sublistIds)))
          .get();
      for (final row in rows) {
        byOutcome[row.todoId] = row.tagId;
      }
    }
    return byOutcome;
  }

  /// Every Sublist each Outcome in [outcomeIds] is in, for the Outcomes in one
  /// at least.
  ///
  /// An Outcome is in one Sublist, except while a sync repair is pending: two
  /// Devices can file it under different ones, and both links stand until the
  /// pass that keeps the later one has run. [sublistOfOutcomes] would report
  /// whichever came last; this reports them all.
  Future<Map<String, List<String>>> sublistsOfOutcomes(
      Set<String> outcomeIds) async {
    if (outcomeIds.isEmpty) return {};
    final sublistIds = await _tagIdsOfType(sublistTagType);
    if (sublistIds.isEmpty) return {};
    final byOutcome = <String, List<String>>{};
    for (final chunk in idChunks(outcomeIds)) {
      final rows = await (select(todoTags)
            ..where((tt) => tt.todoId.isIn(chunk) & tt.tagId.isIn(sublistIds)))
          .get();
      for (final row in rows) {
        byOutcome.putIfAbsent(row.todoId, () => <String>[]).add(row.tagId);
      }
    }
    return byOutcome;
  }

  /// The ids in [outcomeIds] holding a link to one of [tagIds].
  Future<Set<String>> _outcomeIdsHoldingLinksOfType(
      Set<String> outcomeIds, List<String> tagIds) async {
    if (outcomeIds.isEmpty || tagIds.isEmpty) return <String>{};
    final holding = <String>{};
    for (final chunk in idChunks(outcomeIds)) {
      final rows = await (select(todoTags)
            ..where((tt) => tt.todoId.isIn(chunk) & tt.tagId.isIn(tagIds)))
          .map((tt) => tt.todoId)
          .get();
      holding.addAll(rows);
    }
    return holding;
  }

  /// The ids in [outcomeIds] whose one Sublist is [tagId] and no other.
  ///
  /// An Outcome that holds the target alone is already where the user is
  /// putting it, so a bulk write leaves it alone.
  ///
  /// An Outcome that holds the target *and* another Sublist is contested — a
  /// peer can leave it that way — and it is not skipped: the write goes
  /// ahead, so the exclusive link drops the other Sublist and the user's
  /// choice is the one that survives the reconciler.
  ///
  /// Only live Sublists count: a link to a Tag that is gone is not a Sublist
  /// the user can see, and the exclusive link does not touch it either.
  Future<Set<String>> _outcomeIdsWhoseSoleSublistIs(
      Set<String> outcomeIds, String tagId, List<String> sublistIds) async {
    if (outcomeIds.isEmpty || sublistIds.isEmpty) return <String>{};
    final sole = <String>{};
    for (final chunk in idChunks(outcomeIds)) {
      final rows = await (select(todoTags)
            ..where((tt) => tt.todoId.isIn(chunk) & tt.tagId.isIn(sublistIds)))
          .get();
      final links = <String, List<String>>{};
      for (final row in rows) {
        (links[row.todoId] ??= <String>[]).add(row.tagId);
      }
      for (final entry in links.entries) {
        if (entry.value.length == 1 && entry.value.first == tagId) {
          sole.add(entry.key);
        }
      }
    }
    return sole;
  }

  /// Whether [tagId] names a live Sublist.
  ///
  /// A null [tagId] is the default list, and there is nothing to check: it is
  /// a choice like any other.
  ///
  /// False means the Sublist is gone: another Device deleted it and its sync
  /// landed, or a fold by (name, type) removed the loser. That is a race, not
  /// a mistake.
  ///
  /// The two callers answer it differently, and that is the point of asking:
  /// the assignment writers ([setSublistOfOutcome], [setSublistForOutcomes])
  /// skip a write to a Sublist that has gone and leave the Outcome where it
  /// is — the same as the Folder writer skips a Folder that has gone. The
  /// routing path ([TodoDao.applyRouting]) instead falls back to the default
  /// list: the user chose a Sublist that is not there, so the Outcome lands
  /// in the default Someday/Maybe list and its stale membership is cleared.
  ///
  /// Throws [ArgumentError] for a Tag that exists but is not a Sublist: that
  /// is the caller's mistake, not a race.
  Future<bool> isLiveSublistTag(String? tagId) async {
    if (tagId == null) return true;
    final tag = await _tagOfTypeOrNull(tagId);
    if (tag == null) return false;
    if (tag.type != sublistTagType) {
      throw ArgumentError.value(tagId, 'sublistTagId', 'is not a sublist tag');
    }
    return true;
  }

  // ── Bulk Organising (list multi-select) ────────────────────────────────────
  //
  // Each method is ONE `capturing` scope = one transaction: a throw rolls the
  // whole batch back and authors no ops. An id with no `todos` row is skipped
  // inside that transaction (#444 / #446 / #447), so a row deleted underneath
  // an open sheet writes nothing. Both the add writes and the Label removal
  // skip a closed Outcome, and the adds skip one already in the target, inside
  // that same transaction, so a sync landing between the page's read and the
  // write cannot slip one through. None of them touches `todos`: Organising
  // never stamps `last_clarified_at`.

  Future<Tag?> _tagOfTypeOrNull(String tagId) =>
      (select(tags)..where((t) => t.id.equals(tagId))).getSingleOrNull();

  /// The ids in [outcomeIds] a bulk add may write to [tagId]: open (not done,
  /// not trashed — which also means present) and not already carrying it.
  ///
  /// Read inside the write's own capturing scope, so a sync cannot land
  /// between this check and the write: an Outcome the peer completed, trashed
  /// or already put in the target is left alone.
  Future<Set<String>> _outcomeIdsWritableTo(
      Set<String> outcomeIds, String tagId) async {
    final open = await attachedDatabase.todoDao.openOutcomeIds(outcomeIds);
    return open.difference(await outcomeIdsCarryingTag(open, tagId));
  }

  /// Adds the [tagId] Tag (a `context`-typed tag) to every open Outcome in
  /// [outcomeIds] that does not already carry it. Returns the ids written;
  /// empty if the Tag is gone.
  ///
  /// The eligibility check runs inside the write's own transaction, so an
  /// Outcome a sync completed, trashed or already put in the target after the
  /// page read the list is not written.
  ///
  /// Throws [ArgumentError] for a `person` or Folder tag: a person tag is a
  /// PersonBlocker (a Clarification, owned by the status action) and a Folder
  /// tag must go through [setFolderForOutcomes]'s single-Folder rule.
  Future<Set<String>> assignTagToOutcomes(
      Set<String> outcomeIds, String tagId, String userId) async {
    final written = <String>{};
    await attachedDatabase.capturing(() async {
      final tag = await _tagOfTypeOrNull(tagId);
      if (tag == null) return;
      _requireBulkTagType(tag);
      for (final id in await _outcomeIdsWritableTo(outcomeIds, tagId)) {
        await assignTag(id, tagId, userId);
        written.add(id);
      }
    });
    if (written.isNotEmpty) {
      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
    }
    return written;
  }

  /// The ids in [outcomeIds] that already carry the [tagId] Tag.
  ///
  /// A read, not a write: the bulk add asks it which Outcomes to leave alone,
  /// because an Outcome already in the target is not written again. The bulk
  /// writes ask it inside their own transaction.
  ///
  /// The ids go in chunks: SQLite binds one variable per id, so a long list
  /// would otherwise exceed the bound-variable ceiling.
  Future<Set<String>> outcomeIdsCarryingTag(
      Set<String> outcomeIds, String tagId) async {
    if (outcomeIds.isEmpty) return <String>{};
    final carrying = <String>{};
    for (final chunk in idChunks(outcomeIds)) {
      final rows = await (select(todoTags)
            ..where((tt) => tt.tagId.equals(tagId) & tt.todoId.isIn(chunk)))
          .get();
      carrying.addAll({for (final row in rows) row.todoId});
    }
    return carrying;
  }

  /// Removes the [tagId] Tag from every open Outcome in [outcomeIds] that holds it,
  /// authoring a tombstone per removed junction (none for an Outcome that never
  /// held it). Returns the ids it was removed from. Same type guard as
  /// [assignTagToOutcomes].
  Future<Set<String>> removeTagFromOutcomes(
      Set<String> outcomeIds, String tagId) async {
    final removed = <String>{};
    await attachedDatabase.capturing(() async {
      final tag = await _tagOfTypeOrNull(tagId);
      if (tag != null) _requireBulkTagType(tag);
      final open = await attachedDatabase.todoDao.openOutcomeIds(outcomeIds);
      if (open.isEmpty) return;
      final held = await (select(todoTags)
            ..where((tt) => tt.tagId.equals(tagId) & tt.todoId.isIn(open)))
          .get();
      for (final row in held) {
        await (delete(todoTags)..where((tt) => tt.id.equals(row.id))).go();
        _tombstoneTodoTag(row.todoId, tagId);
        removed.add(row.todoId);
      }
    });
    if (removed.isNotEmpty) {
      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
    }
    return removed;
  }

  /// Makes [folderTagId] the one Folder of every open Outcome in
  /// [outcomeIds] that is not already in it. Returns the ids written and what
  /// the write did.
  ///
  /// The single-Folder rule: an Outcome holds at most one Folder, so the
  /// Folder link it had is dropped, and a tombstone tells a peer to drop it
  /// too.
  ///
  /// The eligibility check runs inside the write's own transaction, so an
  /// Outcome a sync completed, trashed or already put in the target after the
  /// page read the list is not written.
  ///
  /// The Folder links of the whole selection are looked up in one query, not
  /// one query per Outcome, and the link changes run in the same capture
  /// scope: a throw rolls the whole batch back and authors no op.
  ///
  /// The outcome is [OrganisingOutcome.destinationGone] when the Folder has
  /// gone, and [OrganisingOutcome.organised] otherwise — an empty batch of
  /// written ids means every Outcome was already in place, which is silent.
  Future<({Set<String> written, OrganisingOutcome outcome})>
      setFolderForOutcomes(
          Set<String> outcomeIds, String folderTagId, String userId) async {
    final written = <String>{};
    var outcome = OrganisingOutcome.organised;
    await attachedDatabase.capturing(() async {
      final tag = await _tagOfTypeOrNull(folderTagId);
      if (tag == null) {
        outcome = OrganisingOutcome.destinationGone;
        return;
      }
      if (tag.type != folderTagType) {
        throw ArgumentError.value(
            folderTagId, 'folderTagId', 'is not a folder tag');
      }
      final writable = await _outcomeIdsWritableTo(outcomeIds, folderTagId);
      if (writable.isEmpty) return;

      // The Folder ids are read once for the whole selection, so the
      // exclusive write below does not read them per Outcome.
      final folderTagIds = await _tagIdsOfType(folderTagType);

      for (final id in writable) {
        await _setExclusiveLink(
          todoId: id,
          userId: userId,
          type: folderTagType,
          newTagId: folderTagId,
          typeTagIds: folderTagIds,
        );
        written.add(id);
      }
    });
    if (written.isNotEmpty) {
      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
    }
    return (written: written, outcome: outcome);
  }

  static void _requireBulkTagType(Tag tag) {
    if (tag.type == 'person' ||
        tag.type == folderTagType ||
        tag.type == sublistTagType) {
      throw ArgumentError.value(tag.id, 'tagId',
          'bulk tag edits do not accept a ${tag.type} tag');
    }
  }
}
