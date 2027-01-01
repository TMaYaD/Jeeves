/// Reduced state → domain read model.
///
/// Two stores per device, by design. The [SyncDatabase] stays the
/// collection-generic convergence substrate — it is what "byte-identical" is
/// measured over, and a device that has not shipped a feature still reduces its
/// peers' writes rather than losing them. The [GtdDatabase] stays the domain
/// read model, fed by this projector.
///
/// Projection hangs off the tail of the receive order, after apply: the reducer
/// reports the entities it touched, `SyncClient` accumulates them over a pull
/// batch, and this runs once per batch.
///
/// **Idempotent on reduced state.** Projection may correct the *author's* local
/// rows in exactly two enumerated cases:
///
/// 1. the widened `deleteOutcome` cascade — the junction rows and
///    `time_logs.action_id` the shipped local delete left to the server's
///    `ON DELETE CASCADE`, which the op log does not have; and
/// 2. the **derived-id realignment** — for the two collections whose domain key
///    is not their `id` column (`focus_session_tasks` and `user_preferences`),
///    the projector locates the row by that key and rewrites `id` to the op's
///    entity id. Both DAOs already mint the derivation locally
///    (`focusSessionTaskIdFor(sessionId, taskId)` and
///    `preferenceEntityId(workspace, key)`), as does the initial upload when it
///    authors a row that predates the id policy — so on this build the rewrite
///    is a no-op. It stays because it is what still realigns a row some *other*
///    build created at random, which is how every device converges on one row
///    identity regardless of which one authored the create.
///
/// Nothing else: with the TEXT pass-through rule every other field round-trips
/// to the author's own value (down to the millisecond floor the `dateTime`
/// encoding pins).
///
/// **Dangling references are not enforced.** Out-of-causal-order arrival is
/// routine and a tombstoned parent is permanent, so the projector never checks
/// referential existence — a TimeLog outlives its hard-deleted Outcome and
/// renders as *elsewhere*, it does not vanish and does not raise.
///
/// **The projector materialises; it never decides.** It authors nothing, which is
/// what makes it a pure function of reduced state and therefore order-independent
/// for free. Convergence *decisions* — which of two same-`(name, type)` Tag
/// entities survives, and where a junction on a tombstoned one should point —
/// have to reach peers, so they author ops and live in [DomainReconciler], which
/// runs after this has committed. That separation is also why `tags` carries no
/// `UNIQUE (name, type)`: the fold's own detection query has to be able to *see*
/// the duplicate, so the duplicate has to be representable (ADR-0043, #605).
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../database/gtd_database.dart';
import '../services/user_preferences_conflict.dart'
    show ConflictStrategy, strategyForKey;
import 'collection_codecs.dart';
import 'host/merge_state.dart';

/// How many entities one domain-store transaction projects, so a domain write
/// waits for at most one chunk.
///
/// **Ten, measured.** Over a store of 2 000 Outcomes (15 100 entities in merge
/// state) the upgrade re-projection takes 18.5 s with a chunk of fifty, and a
/// write made during it waits 210 ms at the 95th percentile and 396 ms at
/// worst. With a chunk of ten the same walk takes 21.8 s and those waits fall
/// to 74 ms and 237 ms; with a chunk of five, 59 ms and 283 ms over 25.4 s.
/// The chunk is the unit a write waits for, so it is the unit to make small:
/// the walk gets longer, and the user's edit does not (GitHub #1069).
///
/// The first write of any launch still waits about 200 ms, and that is the
/// host's first drain rather than the walk.
const int projectionChunkEntityCount = 10;

class DomainProjector {
  DomainProjector({
    required this.registry,
    required this.domain,
    this.chunkEntityCount = projectionChunkEntityCount,
  }) {
    // [project] advances by this count: at zero it would open one empty
    // transaction after another and never reach the second entity, and below
    // zero it would ask for a range that does not exist.
    if (chunkEntityCount < 1) {
      throw ArgumentError.value(
        chunkEntityCount,
        'chunkEntityCount',
        'must be at least 1',
      );
    }
  }

  final CollectionRegistry registry;
  final GtdDatabase domain;
  final int chunkEntityCount;

  /// Project every entity in [affected], fire the view notifies for the
  /// collection groups that changed, and return those groups.
  ///
  /// The returned set is what a batch tail hands [DomainReconciler]: the trigger
  /// for a convergence pass is derived from the rows the projection actually
  /// wrote, not guessed at from the batch. It is the same set the notifies fire
  /// for, so a collection whose only entity was *held back* — a required column
  /// has not arrived yet — is absent from both.
  ///
  /// **The domain store's writer is given up every [chunkEntityCount]
  /// entities.** [affected] can be everything merge state holds — the
  /// re-projection after a schema upgrade, a Workspace rebuilt from its log —
  /// and every DAO write waits for the same writer. One transaction for the
  /// whole set would hold each edit the user makes back, silently, until the
  /// last entity was written. Projection is idempotent on reduced state, so a
  /// set interrupted between two chunks is completed by projecting it again;
  /// the groups the committed chunks changed are notified even then.
  ///
  /// **[leaveEntitiesAwaitingMerge] is for a re-projection of the whole store
  /// and nothing else.** With it, an entity whose local change is still in the
  /// outbox is not written ([_entitiesAwaitingMerge]): its domain row is ahead
  /// of merge state, and the outbox drain projects it once that change has
  /// merged. Every other caller projects each entity it names. A change a peer
  /// made reaches the domain store through this call alone, and the convergence
  /// passes run on the groups it returns — an entity held back here would be
  /// written later by the drain, which runs only the exclusive-link pass, so an
  /// Outcome a peer assigned to a second Folder would keep both.
  Future<Set<String>> project(
    Iterable<AffectedEntity> affected, {
    bool leaveEntitiesAwaitingMerge = false,
  }) async {
    final touched = <String>{};
    final entities = affected.toList(growable: false);
    if (entities.isEmpty) return touched;
    try {
      for (var start = 0; start < entities.length; start += chunkEntityCount) {
        final end = start + chunkEntityCount > entities.length
            ? entities.length
            : start + chunkEntityCount;
        touched.addAll(await _projectChunk(
          entities.sublist(start, end),
          leaveEntitiesAwaitingMerge: leaveEntitiesAwaitingMerge,
        ));
      }
    } finally {
      notify(touched);
    }
    return touched;
  }

  /// Project [chunk] in one transaction and return the groups it changed.
  ///
  /// The projector materialises reduced state that is already on the op log, so
  /// it must author nothing — the one sanctioned un-captured domain transaction
  /// (GtdDatabase refuses a bare `transaction` outside a capturing zone).
  Future<Set<String>> _projectChunk(
    List<AffectedEntity> chunk, {
    required bool leaveEntitiesAwaitingMerge,
  }) =>
      domain.uncapturedTransaction(() async {
        final touched = <String>{};
        final awaitingMerge = leaveEntitiesAwaitingMerge
            ? await _entitiesAwaitingMerge()
            : const <AffectedEntity>{};
        for (final entity in chunk) {
          final codec = collectionCodecs[entity.collection];
          // Reduction is collection-generic; projection is not. An op for a
          // collection this build does not know still reduces — it simply has
          // no typed row to become.
          if (codec == null) continue;
          if (awaitingMerge.contains(entity)) continue;
          final view = registry.register(entity.collection);
          final live = await view.readEntity(entity.entityId);
          // A deleted entity whose newer fields cannot build a row is still
          // deleted: a device that holds the old row must drop it (#1584).
          // The columns are checked first, so the extra read is rare.
          final deleted = live == null ||
              live.isEmpty ||
              (!codec.canBuildRowFrom(live.keys) &&
                  await view.hasTombstone(entity.entityId));
          // A retired id neither clears nor removes the row its successor now
          // holds on the same pair.
          if (deleted &&
              await _heldBySuccessor(
                  codec, entity.entityId, view, awaitingMerge)) {
            continue;
          }
          final row = deleted ? await _clearedSnooze(entity, view) : live;
          final changed = row == null
              ? await _delete(codec, entity.entityId, view)
              : await _upsert(codec, entity.entityId, row);
          if (changed) touched.add(entity.collection);
        }
        return touched;
      });

  /// The row a cleared snooze leaves behind — its hidden fields with a null
  /// value — or null when [entity] is not a snooze setting.
  ///
  /// The setting's row stays when its snooze is cleared: a missing row reads as
  /// "never set", which would leave the old snooze showing and give a carry
  /// between users nothing to carry.
  Future<Map<String, Object?>?> _clearedSnooze(
    AffectedEntity entity,
    CollectionView view,
  ) async {
    if (entity.collection != userPreferencesCollection) return null;
    final hidden = await view.readEntityIncludingHidden(entity.entityId);
    final key = hidden['key'];
    if (key is! String ||
        strategyForKey(key) != ConflictStrategy.maxTimestampValue) {
      return null;
    }
    return {...hidden, 'value': null};
  }

  /// The entities with a local change committed to the outbox and not merged
  /// yet. Their domain rows are **ahead** of merge state, so a whole-store walk
  /// that wrote merge state over them would take the user's edit off the screen
  /// until the sync host's drain put it back — which, on the first launch after
  /// an update, can be as far off as the host's own start. The drain projects
  /// every entity it merges.
  ///
  /// Read inside the chunk's transaction, which makes it exact: an outbox row is
  /// written in the same transaction as the domain rows it describes and is
  /// deleted only after its merge committed, and neither can happen while this
  /// transaction holds the writer.
  Future<Set<AffectedEntity>> entitiesAwaitingMerge() => _entitiesAwaitingMerge();

  Future<Set<AffectedEntity>> _entitiesAwaitingMerge() async {
    final rows = await domain
        .customSelect('SELECT change_json FROM pending_changes')
        .get();
    final entities = <AffectedEntity>{};
    for (final row in rows) {
      try {
        final change = jsonDecode(row.read<String>('change_json'));
        if (change
            case {
              'collection': final String collection,
              'entity_id': final String entityId,
            }) {
          entities.add((collection: collection, entityId: entityId));
        }
      } on FormatException {
        // An unreadable row names no entity; the drain drops it.
      }
    }
    return entities;
  }

  /// Fire the self-notify helper for every collection group in [collections].
  ///
  /// these writes go through `customStatement` with no `updates:` set,
  /// so Drift has nothing to invalidate from, and a watcher that reads across a
  /// group only refreshes once the whole group is notified. Since no FTS index
  /// exists (`search_dao` is a read-only query over the live tables), the notify
  /// is the whole requirement for search too.
  void notify(Set<String> collections) {
    if (collections.contains(todosCollection) ||
        collections.contains(todoTagsCollection)) {
      domain.notifyTodosViewWrite(
        includeTodoTags: collections.contains(todoTagsCollection),
      );
    }
    if (collections.contains(actionsCollection)) {
      domain.notifyActionsViewWrite();
    }
    if (collections.contains(timeLogsCollection)) {
      domain.notifyTimeLogsViewWrite();
    }
    if (collections.contains(sprintsCollection)) {
      domain.notifySprintsViewWrite();
    }
    if (collections.contains(tagsCollection)) {
      domain.notifyTagsViewWrite();
    }
    if (collections.contains(capturesCollection) ||
        collections.contains(captureOutcomesCollection) ||
        collections.contains(captureTagsCollection)) {
      domain.notifyCapturesViewWrite();
    }
    if (collections.contains(focusSessionsCollection) ||
        collections.contains(focusSessionTasksCollection) ||
        collections.contains(focusSessionDispositionsCollection) ||
        collections.contains(focusSessionPlanningBypassesCollection) ||
        collections.contains(focusSessionReschedulesCollection) ||
        collections.contains(outcomeBypassDecisionsCollection)) {
      domain.notifyFocusSessionsViewWrite();
    }
    if (collections.contains(userPreferencesCollection)) {
      domain.notifyUserPreferencesViewWrite();
    }
    if (collections.contains(placesCollection)) {
      domain.notifyPlacesViewWrite();
    }
    if (collections.contains(timeWindowsCollection)) {
      domain.notifyTimeWindowsViewWrite();
    }
    if (collections.contains(projectsCollection)) {
      domain.notifyProjectsViewWrite();
    }
    if (collections.contains(outcomeStartsAfterCollection)) {
      domain.notifyOutcomeStartsAfterViewWrite();
    }
  }

  Future<bool> _upsert(
    CollectionCodec codec,
    String entityId,
    Map<String, Object?> live,
  ) async {
    // Held back, not errored: reduced state converges, so the row lands on a
    // later pass once its remaining fields arrive. Only an entity with no
    // deletion on record gets this far without them.
    if (!codec.canBuildRowFrom(live.keys)) return false;
    final values = <String, Variable<Object>>{'id': Variable<String>(entityId)};
    for (final entry in codec.columns.entries) {
      if (!live.containsKey(entry.key)) continue;
      values[entry.key] = _bind(entry.value, live[entry.key]);
    }
    final identity = _identity(codec, entityId, live);
    if (identity == null) return false;

    final existing = await domain.customSelect(
      'SELECT 1 FROM "${codec.table}" WHERE ${identity.sql} LIMIT 1',
      variables: identity.variables,
    ).getSingleOrNull();

    if (existing == null) {
      final columns = values.keys.map((c) => '"$c"').join(', ');
      final placeholders = List.filled(values.length, '?').join(', ');
      await domain.customInsert(
        'INSERT INTO "${codec.table}" ($columns) VALUES ($placeholders)',
        variables: values.values.toList(),
      );
      return true;
    }
    // The identity columns are already what they are; `id` is set too, which is
    // the derived-id realignment for `focus_session_tasks` and
    // `user_preferences` (and a no-op everywhere else).
    final assignments = <String>[];
    final bound = <Variable<Object>>[];
    for (final entry in values.entries) {
      if (codec.identityColumns.contains(entry.key)) continue;
      assignments.add('"${entry.key}" = ?');
      bound.add(entry.value);
    }
    if (assignments.isEmpty) return true;
    await domain.customUpdate(
      'UPDATE "${codec.table}" SET ${assignments.join(', ')} '
      'WHERE ${identity.sql}',
      variables: [...bound, ...identity.variables],
    );
    return true;
  }

  Future<bool> _delete(
    CollectionCodec codec,
    String entityId,
    CollectionView view,
  ) async {
    // Nothing in the reduced store is deleted by a tombstone, so the entity's
    // last asserted fields are still on record — which is how a junction, whose
    // identity is its pair rather than its id, can still be located.
    final hidden = await view.readEntityIncludingHidden(entityId);
    // ...except after a rebuild from the op log, which *does* clear them: an
    // entity whose every op became refused reduces to nothing, so a junction has
    // no pair left to be found by. Falling back to the sync row identifier is
    // exact rather than a guess — this projector sets `id` to the entity id on
    // every row it writes, including the two collections whose domain key is not
    // their `id` column.
    final identity =
        _identity(codec, entityId, hidden) ?? (hidden.isEmpty ? _byRowId(entityId) : null);
    if (identity == null) return false;
    await domain.customUpdate(
      'DELETE FROM "${codec.table}" WHERE ${identity.sql}',
      variables: identity.variables,
    );
    return true;
  }

  /// Whether the row on [entityId]'s pair is now a different entity's, one that
  /// can still build it or is in [awaitingMerge]: a retired id and its
  /// successor share a pair.
  Future<bool> _heldBySuccessor(
    CollectionCodec codec,
    String entityId,
    CollectionView view,
    Set<AffectedEntity> awaitingMerge,
  ) async {
    if (codec.identifiedById) return false;
    final identity = _identity(
        codec, entityId, await view.readEntityIncludingHidden(entityId));
    if (identity == null) return false;
    final row = await domain.customSelect(
      'SELECT "id" FROM "${codec.table}" WHERE ${identity.sql} LIMIT 1',
      variables: identity.variables,
    ).getSingleOrNull();
    final rowId = row?.readNullable<String>('id');
    if (rowId == null || rowId == entityId) return false;
    if (awaitingMerge.contains(
        (collection: codec.collection, entityId: rowId))) {
      return true;
    }
    final fields = await view.readEntity(rowId);
    return fields != null && codec.canBuildRowFrom(fields.keys);
  }

  static ({String sql, List<Variable<Object>> variables}) _byRowId(String entityId) =>
      (sql: '"id" = ?', variables: [Variable<String>(entityId)]);

  ({String sql, List<Variable<Object>> variables})? _identity(
    CollectionCodec codec,
    String entityId,
    Map<String, Object?> fields,
  ) {
    if (codec.identifiedById) return _byRowId(entityId);
    final clauses = <String>[];
    final variables = <Variable<Object>>[];
    for (final column in codec.identityColumns) {
      final value = fields[column];
      if (value is! String) return null;
      clauses.add('"$column" = ?');
      variables.add(Variable<String>(value));
    }
    // A codec with no identity columns would join to an empty WHERE clause —
    // a syntax error on the SELECT and an unbounded DELETE. Fail closed rather
    // than emit either; the entity is held back like any unlocatable row.
    if (clauses.isEmpty) return null;
    return (sql: clauses.join(' AND '), variables: variables);
  }

  static Variable<Object> _bind(FieldKind kind, Object? value) =>
      switch (kind) {
        FieldKind.text => Variable<String>(value is String ? value : null),
        FieldKind.integer => Variable<int>(value is num ? value.toInt() : null),
        FieldKind.boolean => Variable<int>(
            value == null ? null : (value == true || value == 1 ? 1 : 0),
          ),
        FieldKind.instant => Variable<DateTime>(decodeInstant(value)),
      };
}
