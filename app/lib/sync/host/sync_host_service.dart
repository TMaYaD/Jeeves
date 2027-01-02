/// The app-owned sync host.
///
/// Owns merge state, the merge core, the projector and the reconciler; drains the
/// domain store's `pending_changes` outbox into merge state and a durable change
/// sequence; and hands changes to plugins through [SyncPlugin.deliver], resuming
/// each from a cursor it stores. Built once per device, without a signed-in user.
///
/// **Ordering of a drain.** Per outbox row, one sync-store transaction merges the
/// change and (when any plugin cursor exists) appends it to the sequence; only
/// after that commit is the row deleted. A crash between the two commits replays
/// the row: the merge is idempotent and `change_id` is a unique key on the
/// sequence, so the replay leaves one entry.
///
/// That same transaction records a change merged under a member id in
/// `unauthored_changes`: the record and the merge commit together, so no clock
/// can name a member without either an op or a record. A row leaves that table
/// when the op-log bridge has authored the change or handed it back.
///
/// **The bridge is handed the record, not the merge.** A change that still
/// needs an op is exactly a change in that table, so the record is what the
/// bridge is given — at the start of the process, for whatever a killed process
/// left behind, and after every drain, for what it has just merged.
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../../database/gtd_database.dart';
import '../collection_codecs.dart'
    show
        capturesCollection,
        collectionCodecs,
        tagMergedIntoField,
        tagsCollection,
        todoTagsCollection,
        userPreferencesCollection,
        vaultOnlyCollections;
import '../domain_projector.dart';
import '../domain_reconciler.dart';
import '../hlc.dart';
import '../initial_upload_plan.dart' show encodeLegacyRow;
import '../merge_strategy.dart';
import '../outbox_refusals.dart';
import '../sync_database.dart';
import '../sync_rejection.dart';
import 'change.dart';
import 'hosted_capture.dart';
import 'merge_core.dart';
import 'merge_state_seeder.dart';
import 'merge_state.dart';
import 'sync_host.dart';

/// Called with the changes a drain merged, in order — the interim bridge to the
/// op-log client. Failures are the listener's to contain.
typedef LocalChangeListener = Future<void> Function(List<Change> changes);

/// How many sequence entries one `deliver` call carries.
const int deliveryBatchSize = 200;

/// A Capture no op ever created, with the fields that never left this device.
/// See [SyncHostService.unsentCaptures].
typedef UnsentCapture =
    ({String entityId, int createdAtMs, Map<String, Object?> fields});

class SyncHostService implements SyncHost, OutboxDrainer, HeldClockReader {
  SyncHostService({
    required SyncDatabase sync,
    required GtdDatabase domain,
    required HlcClock clock,
    MergeStrategyRegistry strategies = const MergeStrategyRegistry(),
  })  : _sync = sync,
        _domain = domain,
        _clock = clock,
        _core = MergeCore(sync, strategies: strategies),
        registry = CollectionRegistry(sync) {
    projector = DomainProjector(registry: registry, domain: domain);
    reconciler = DomainReconciler(registry: registry, domain: domain);
  }

  final SyncDatabase _sync;
  final GtdDatabase _domain;
  final HlcClock _clock;
  final MergeCore _core;

  /// One registry over merge state for the whole device.
  final CollectionRegistry registry;
  late final DomainProjector projector;
  late final DomainReconciler reconciler;

  /// The interim op-log bridge (removed by moving the op log behind
  /// [SyncPlugin]).
  LocalChangeListener? localChangeListener;

  String? _deviceNodeId;
  bool _reconcileRetryRequired = false;

  /// Counts failed drain- or seed-triggered repairs. A remote reconcile that
  /// started before one failed must not clear [_reconcileRetryRequired] on
  /// return, or the failure's retry request is lost.
  int _exclusiveRepairFailureCount = 0;
  Future<void> _drainTail = Future<void>.value();
  final Map<String, SyncPlugin> _plugins = <String, SyncPlugin>{};
  final Map<String, Future<void>> _deliveryTails = <String, Future<void>>{};

  /// The highest `unauthored_changes` id this process has already handed to the
  /// bridge.
  ///
  /// A high-water mark, not a cursor: a record stays in the table until the
  /// bridge settles it, so the id is what says "already handed", and the bridge
  /// is never handed the same change twice in one process.
  int _lastHandedUnauthoredId = 0;

  /// Load the device identity, hand the bridge whatever a killed process left
  /// behind, and replay whatever the outbox still holds — the crash replay.
  Future<void> start() async {
    _deviceNodeId = (await readClockIdentity(_domain)).deviceNodeId;
    await _handUnauthoredToBridge();
    await drain();
  }

  /// Hand the bridge every recorded change it has not been handed in this
  /// process, oldest first. At start that is whatever a killed process left.
  ///
  /// The record is the right thing to hand: a change the device made under a
  /// member id still needs an op, and a change it made under its own node id
  /// never will. A failure is the bridge's to contain — the record stays where
  /// it is, and the next launch hands it over again.
  Future<void> _handUnauthoredToBridge() async {
    final listener = localChangeListener;
    if (listener == null) return;
    final rows = await _sync.customSelect(
      'SELECT id, change_json FROM unauthored_changes WHERE id > ? ORDER BY id',
      variables: [Variable<int>(_lastHandedUnauthoredId)],
    ).get();
    if (rows.isEmpty) return;
    _lastHandedUnauthoredId = rows.last.read<int>('id');
    try {
      await listener([
        for (final row in rows)
          Change.fromJson(
            (jsonDecode(row.read<String>('change_json')) as Map)
                .cast<String, Object?>(),
          ),
      ]);
    } on Object catch (error) {
      debugPrint('sync host: op-log bridge failed — $error');
    }
  }

  // --- Seeding ---------------------------------------------------------------

  Future<void>? _seeding;

  /// Walk the domain rows this device already holds into merge state, once per
  /// device, then seed the Captures merge state never recorded and owe them to
  /// the plugins with a cursor, once per host (see [MergeStateSeeder]).
  /// Concurrent callers share one run; after a failure the next call runs again,
  /// picking up only what is still missing. Never touches the domain store
  /// beyond reading it.
  Future<void> ensureMergeStateSeeded() {
    final existing = _seeding;
    if (existing != null) return existing;
    final seeder = MergeStateSeeder(
      sync: _sync,
      domain: _domain,
      core: _core,
      deviceNodeId: deviceNodeId,
    );
    final shared = seeder.runIfIncomplete().then((report) async {
      // A walk that ran gave older links their first clock: that is when an
      // exclusive-link repair skipped for want of one can be made.
      if (report != null) await _resolveExclusiveLinks();
      await seeder.seedUnreportedCaptures(
        onSeeded: (seeded) => _appendToSequence(
          seeded,
          'seeded-capture:${seeded.entityId}',
          'local',
        ),
      );
    });
    _seeding = shared;
    shared.then((_) {}, onError: (Object _) {
      if (identical(_seeding, shared)) _seeding = null;
    });
    return shared;
  }

  // --- Local writes ----------------------------------------------------------

  /// Merge every outbox row into merge state, in row order, then project the
  /// touched entities, hand the bridge the changes it still owes and trigger
  /// delivery. Serialised.
  @override
  Future<void> drain() {
    final run = _drainTail.then((_) => _drainOnce());
    _drainTail = run.then((_) {}, onError: (Object _) {});
    // The pass runs after the serialised drain, never inside it: its removal
    // writes through the capture, which drains again, and a drain waiting on
    // the tail it is part of would never finish.
    // A drain that projected links and then failed on a later row still owes
    // the pass: the signal is kept in [_exclusiveRepairPending], and the drain
    // error is rethrown unchanged after the repair.
    return run.then<void>((_) => _repairIfPending(), onError: (Object error, StackTrace stack) async {
      await _repairIfPending();
      Error.throwWithStackTrace(error, stack);
    });
  }

  bool _exclusiveRepairPending = false;

  Future<void> _repairIfPending() async {
    if (!_exclusiveRepairPending) return;
    _exclusiveRepairPending = false;
    await _resolveExclusiveLinks();
  }

  bool _exclusivePassRunning = false;
  bool _exclusivePassRequested = false;

  /// Leave each Outcome with one Folder and one Sublist, after a write or a
  /// seeding walk that could have cleared what made the repair skip it: a link
  /// with no clock yet is merged by a drain and given one by seeding, and
  /// neither runs the pass on the remote apply that skipped it.
  ///
  /// One run at a time. The pass's own removal drains, and that drain asks for
  /// a run while this one is in flight: the call returns at once and the
  /// running pass goes round again, so it ends when a round removes nothing.
  /// A failure is contained — the write it follows has committed — and arms a
  /// full reconcile on the next remote apply.
  Future<void> _resolveExclusiveLinks() async {
    if (_exclusivePassRunning) {
      _exclusivePassRequested = true;
      return;
    }
    _exclusivePassRunning = true;
    try {
      do {
        _exclusivePassRequested = false;
        try {
          await reconciler.resolveMultipleExclusiveLinks();
        } on Object catch (error) {
          debugPrint('sync host: exclusive-link repair failed, will retry — $error');
          _reconcileRetryRequired = true;
          _exclusiveRepairFailureCount++;
        }
      } while (_exclusivePassRequested);
    } finally {
      _exclusivePassRunning = false;
    }
  }

  /// Asks for the exclusive-link pass through [_exclusiveRepairPending] when
  /// its projection changed `todo_tags` or `tags`, or may have.
  Future<void> _drainOnce() async {
    final rows = await _domain
        .customSelect('SELECT id, change_id, change_json FROM pending_changes ORDER BY id')
        .get();
    if (rows.isEmpty) return;
    final touched = <AffectedEntity>{};
    final merged = <Change>[];
    Object? storageError;
    for (final row in rows) {
      final id = row.read<int>('id');
      final changeId = row.read<String>('change_id');
      final changeJson = row.read<String>('change_json');
      final Change change;
      try {
        change = Change.fromJson((jsonDecode(changeJson) as Map).cast<String, Object?>());
      } on Object catch (error) {
        debugPrint('sync host: unreadable pending change $changeId — $error');
        try {
          await _refusePending(
              id,
              changeJson,
              SyncRejection(
                  SyncRejectionReason.malformedPayload, 'unreadable pending change: $error'));
        } on Object catch (recordOrDeleteError) {
          storageError = recordOrDeleteError;
          break;
        }
        continue;
      }
      try {
        touched.addAll(await _mergeAndSequence(change, changeId, 'local'));
      } on SyncRejection catch (rejection) {
        debugPrint('sync host: refused pending change $changeId — $rejection');
        try {
          await _refusePending(id, changeJson, rejection);
        } on Object catch (recordOrDeleteError) {
          storageError = recordOrDeleteError;
          break;
        }
        continue;
      } on Object catch (error) {
        // A storage error: leave this row and everything behind it for the next
        // drain, so merge order stays outbox order.
        storageError = error;
        break;
      }
      try {
        await _deletePending(id);
      } on Object catch (error) {
        // Merged but still in the outbox: the next drain replays it as a no-op
        // merge (one sequence entry) and notifies then.
        storageError = error;
        break;
      }
      merged.add(change);
    }
    // Whatever merged and left the outbox is notified and delivered even when
    // the projection or a later row failed — its outbox row is gone, so nothing
    // else would hand it to the bridge.
    if (touched.isNotEmpty) {
      try {
        final groups = await projector.project(touched);
        if (groups.contains(todoTagsCollection) ||
            groups.contains(tagsCollection)) {
          _exclusiveRepairPending = true;
        }
      } on Object catch (error) {
        // The projection commits in chunks and a failure returns no groups, so
        // a link may have landed: ask for the pass, which reads what is there.
        _exclusiveRepairPending = true;
        storageError ??= error;
      }
    }
    // The bridge is handed the recorded changes, not the merged ones: a change
    // the device made under its own node id never needs an op, so it is not
    // recorded and not handed over.
    await _handUnauthoredToBridge();
    if (merged.isNotEmpty) _deliverInBackground();
    if (storageError != null) throw storageError;
  }

  void _deliverInBackground() {
    unawaited(_triggerDelivery().catchError((Object error) {
      debugPrint('sync host: delivery failed — $error');
    }));
  }

  /// Record [rejection] for the pending change [id], whose stored JSON is
  /// [changeJson], then delete it. Recorded before it leaves the outbox: on a
  /// storage error this throws and the row stays, with everything behind it,
  /// for the next drain.
  Future<void> _refusePending(int id, String changeJson, SyncRejection rejection) async {
    await recordOutboxRefusal(
      _sync,
      changeJson: changeJson,
      rejection: rejection,
      detectedAtUtc: DateTime.now().toUtc(),
    );
    await _deletePending(id);
  }

  Future<void> _deletePending(int id) =>
      _domain.customStatement('DELETE FROM pending_changes WHERE id = ?', [id]);

  Future<Set<AffectedEntity>> _mergeAndSequence(
    Change change,
    String changeId,
    String source,
  ) =>
      _sync.transaction(() async {
        final affected = await _core.apply(change);
        await _appendToSequence(change, changeId, source);
        await _recordUnauthored(change, changeId, source);
        return affected;
      });

  /// Owe [change] to the plugins that have a cursor. Runs inside the caller's
  /// sync-store transaction.
  Future<void> _appendToSequence(
    Change change,
    String changeId,
    String source,
  ) async {
    if (!await _hasCursors()) return;
    await _sync.customStatement(
      'INSERT OR IGNORE INTO change_sequence (change_id, source, change_json) '
      'VALUES (?, ?, ?)',
      [changeId, source, jsonEncode(change.toJson())],
    );
  }

  /// Record a merged change that still needs an op.
  ///
  /// A local write made while the device was signed in carries the member id of
  /// that session. The op-log bridge authors it into the log, and until it has,
  /// the change lives only in merge state — so a process killed in that window
  /// loses it, and the next launch finds no trace of a change that still needs
  /// an op. The record is written in the merge's own transaction, so the two
  /// commit together: no clock can name a member without either an op or a
  /// record.
  ///
  /// A change this device made under its own node id is left out: no op will
  /// ever carry it, and every path that reads such a change looks for the
  /// device node id.
  ///
  /// The record is keyed on the change's **author clock**, not on its highest
  /// clock. A removal re-asserted at the clock of the link it removes carries
  /// the link's clock as its tombstone, and that clock names the device that
  /// made the *link* — so keying on it would record the change under another
  /// author's member id, and a link made before this device enrolled would be
  /// skipped as "node-stamped" and never authored at all. The same holds for a
  /// moved link, whose fields keep the clock the link was chosen at.
  Future<void> _recordUnauthored(
    Change change,
    String changeId,
    String source,
  ) async {
    if (source != 'local') return;
    final clock = change.authorClock;
    if (clock == null) return;
    final node = _deviceNodeId ?? (await readClockIdentity(_domain)).deviceNodeId;
    if (clock.memberIdHex == node) return;
    await _sync.customStatement(
      'INSERT OR IGNORE INTO unauthored_changes '
      '(change_id, collection, entity_id, member_id_hex, wall_ms, counter, change_json) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        changeId,
        change.collection,
        change.entityId,
        clock.memberIdHex,
        clock.wallMs,
        clock.counter,
        jsonEncode(change.toJson()),
      ],
    );
  }

  Future<bool> _hasCursors() async =>
      (await _sync.customSelect('SELECT 1 FROM plugin_cursors LIMIT 1').get())
          .isNotEmpty;

  // --- SyncHost --------------------------------------------------------------

  @override
  Future<List<RefusedChange>> applyRemote(
      String sourcePluginId, List<Change> changes) async {
    final refused = <RefusedChange>[];
    final touched = <AffectedEntity>{};
    Object? storageError;
    for (final change in changes) {
      try {
        touched.addAll(await _mergeAndSequence(
          change,
          // A remote change has no outbox identity: derive a stable id from its
          // content so redelivery of the same change is one sequence entry.
          'remote:$sourcePluginId:'
          '${crypto.sha256.convert(utf8.encode(jsonEncode(change.toJson())))}',
          sourcePluginId,
        ));
      } on SyncRejection catch (rejection) {
        // One bad change must not stall the batch or leave what merged
        // unprojected; a redelivery would refuse it again. It is reported to
        // the caller, so a plugin can tell that its content was not taken.
        debugPrint('sync host: refused remote change from $sourcePluginId — $rejection');
        refused.add((change: change, rejection: rejection));
        continue;
      } on Object catch (error) {
        storageError = error;
        break;
      }
      final highest = change.highestClock;
      if (highest != null) _clock.receive(highest);
    }
    // An armed retry runs on any apply, even one that merged nothing.
    if (touched.isNotEmpty || _reconcileRetryRequired) {
      try {
        final groups = await projector.project(touched);
        await _reconcileProjected(groups);
      } on Object catch (error) {
        storageError ??= error;
      }
      if (touched.isNotEmpty) _deliverInBackground();
    }
    if (storageError != null) throw storageError;
    return refused;
  }

  /// Run the convergence passes over what a projection changed, containing any
  /// failure and re-arming — the passes detect from durable state, so a retry is
  /// safe (the rule `SyncClient._reconcileProjected` follows).
  Future<void> _reconcileProjected(Set<String> groups) async {
    final failureCountBefore = _exclusiveRepairFailureCount;
    try {
      await reconciler.reconcile(groups, force: _reconcileRetryRequired);
      if (_exclusiveRepairFailureCount == failureCountBefore) {
        _reconcileRetryRequired = false;
      }
    } on Object {
      _reconcileRetryRequired = true;
    }
  }

  @override
  Stream<Change> snapshot() async* {
    for (final entity in await _entitiesInSnapshotOrder()) {
      yield await mergedEntity(entity.collection, entity.entityId);
    }
  }

  /// Whether a field is the record a merged Tag's deletion wrote: it names the
  /// surviving Tag, and without it a receiver cannot move its links.
  ///
  /// The only hidden field of a deleted Tag that may leave the device.
  static bool _isMergeRecord(
    String collection,
    String field,
    Hlc clock,
    Hlc? tombstone,
  ) =>
      collection == tagsCollection &&
      field == tagMergedIntoField &&
      clock == tombstone;

  @override
  Stream<Change> uploadSnapshot() async* {
    // A local write still waiting to be merged is part of what this device
    // holds. Left waiting, a deleted text would be read here as live.
    await drain();
    for (final entity in await _entitiesInSnapshotOrder()) {
      if (vaultOnlyCollections.contains(entity.collection)) continue;
      final state = await _readState(entity.collection, entity.entityId);
      final tombstone = state.tombstone;
      yield Change(
        collection: entity.collection,
        entityId: entity.entityId,
        // The merge core's rule: a field is live only if its clock is newer than
        // the deletion's. A merge record is the one hidden field that goes too.
        fields: {
          for (final field in state.fields.entries)
            if (tombstone == null ||
                field.value.hlc > tombstone ||
                _isMergeRecord(
                    entity.collection, field.key, field.value.hlc, tombstone))
              field.key: field.value,
        },
        tombstone: tombstone,
      );
    }
  }

  @override
  Future<Map<String, Hlc>> heldClocks(
      String collection, String entityId) async {
    // As for [currentValues]: a write still waiting to be merged counts.
    await drain();
    final state = await _readState(collection, entityId);
    return {
      for (final field in state.fields.entries) field.key: field.value.hlc,
    };
  }

  @override
  Future<List<Change>> currentValues(List<Change> changes) async {
    // As for the upload read: a deletion still waiting to be merged counts.
    await drain();
    return [for (final change in changes) await _currentValuesOf(change)];
  }

  Future<Change> _currentValuesOf(Change change) async {
    final state = await _readState(change.collection, change.entityId);
    final tombstone = state.tombstone;
    final fields = <String, ClockedValue>{};
    var leftOut = false;
    for (final MapEntry(key: name, value: asGiven) in change.fields.entries) {
      final held = state.fields[name];
      if (held == null) {
        fields[name] = asGiven;
      } else if (tombstone != null && tombstone > held.hlc) {
        leftOut = true;
      } else {
        fields[name] = held;
      }
    }
    return Change(
      collection: change.collection,
      entityId: change.entityId,
      fields: fields,
      tombstone: change.tombstone != null || leftOut ? tombstone ?? change.tombstone : null,
      stampedAt: change.stampedAt,
    );
  }

  Future<List<AffectedEntity>> _entitiesInSnapshotOrder() async =>
      (await reducedEntities(_sync)).toList()
        ..sort((a, b) {
          final byCollection = a.collection.compareTo(b.collection);
          return byCollection != 0 ? byCollection : a.entityId.compareTo(b.entityId);
        });

  @override
  Future<Change> mergedEntity(String collection, String entityId) async {
    final state = await _readState(collection, entityId);
    return _effectiveChange(collection, entityId, state);
  }

  /// The entity's merged state, with its **stored** tombstone.
  ///
  /// This is the entity's history, not its visibility: a tombstone stays on
  /// record, and an entity a newer field revived still carries the tombstone
  /// that deleted it. The op log reads the tombstone this way.
  Future<Change> _readChange(String collection, String entityId) async {
    final state = await _readState(collection, entityId);
    return Change(
      collection: collection,
      entityId: entityId,
      fields: state.fields,
      tombstone: state.tombstone,
    );
  }

  /// The entity's merged state, with the tombstone the host's own rule makes
  /// **effective**.
  ///
  /// A field whose clock is newer than the tombstone is live, but the entity
  /// comes back only when those fields can build a whole row
  /// ([CollectionCodec.requiredColumns]), as the projector reads it. A
  /// collection with no codec has no row, so any newer field revives it. A
  /// revived entity's tombstone is history rather than visibility.
  ///
  /// The fields are every field the host holds, live or not: a deleted
  /// entity's hidden values are what a plugin needs to preserve what the
  /// entity held.
  Change _effectiveChange(
    String collection,
    String entityId,
    ({Map<String, ClockedValue> fields, Hlc? tombstone}) state,
  ) {
    final tombstone = state.tombstone;
    final newerFields = [
      for (final field in state.fields.entries)
        if (tombstone != null && field.value.hlc > tombstone) field.key,
    ];
    final revived = newerFields.isNotEmpty &&
        (collectionCodecs[collection]?.canBuildRowFrom(newerFields) ?? true);
    return Change(
      collection: collection,
      entityId: entityId,
      fields: state.fields,
      tombstone: revived ? null : tombstone,
    );
  }

  /// One entity's fields and its tombstone, read in **one statement**, so that
  /// both come from the same snapshot of merge state.
  ///
  /// A merge commits a change's fields and its tombstone together, so a read
  /// that took the fields and the tombstone separately could see one commit's
  /// fields and another's tombstone: a state the store never held. One
  /// statement cannot straddle a commit.
  ///
  /// The tombstone is the entity's **stored** deletion. Whether the entity is
  /// live is decided at read time, against it.
  ///
  /// An entity the store holds nothing about yields no row at all, and an
  /// entity whose only trace is its tombstone yields that tombstone: the two
  /// are different, and the second is not the first.
  Future<({Map<String, ClockedValue> fields, Hlc? tombstone})> _readState(
    String collection,
    String entityId,
  ) async {
    final rows = await _sync.customSelect(
      'SELECT f.field AS field, f.value_json AS value_json, '
      'c.wall_ms AS wall_ms, c.counter AS counter, c.member_id_hex AS member_id_hex, '
      't.wall_ms AS tombstone_wall_ms, t.counter AS tombstone_counter, '
      't.member_id_hex AS tombstone_member_id_hex '
      'FROM reduced_fields f JOIN field_clocks c '
      'ON c.collection = f.collection AND c.entity_id = f.entity_id '
      'AND c.field = f.field '
      'LEFT JOIN row_tombstones t '
      'ON t.collection = f.collection AND t.entity_id = f.entity_id '
      'WHERE f.collection = ? AND f.entity_id = ? '
      'UNION ALL '
      'SELECT NULL, NULL, NULL, NULL, NULL, '
      't.wall_ms, t.counter, t.member_id_hex '
      'FROM row_tombstones t '
      'WHERE t.collection = ? AND t.entity_id = ? '
      'AND NOT EXISTS (SELECT 1 FROM reduced_fields f '
      'WHERE f.collection = t.collection AND f.entity_id = t.entity_id) '
      'ORDER BY field',
      variables: [
        Variable<String>(collection),
        Variable<String>(entityId),
        Variable<String>(collection),
        Variable<String>(entityId),
      ],
    ).get();
    final fields = <String, ClockedValue>{};
    Hlc? tombstone;
    for (final row in rows) {
      final field = row.readNullable<String>('field');
      if (field != null) {
        fields[field] = ClockedValue(
          jsonDecode(row.read<String>('value_json')),
          Hlc(
            row.read<int>('wall_ms'),
            row.read<int>('counter'),
            row.read<String>('member_id_hex'),
          ),
        );
      }
      final tombstoneWallMs = row.readNullable<int>('tombstone_wall_ms');
      if (tombstoneWallMs != null) {
        tombstone = Hlc(
          tombstoneWallMs,
          row.read<int>('tombstone_counter'),
          row.read<String>('tombstone_member_id_hex'),
        );
      }
    }
    return (fields: fields, tombstone: tombstone);
  }

  @override
  Hlc mintClock() {
    final node = _deviceNodeId;
    if (node == null) {
      throw StateError('SyncHostService.start must complete before mintClock');
    }
    return _clock.send(nodeIdHex: node);
  }

  // --- Things the op-log bridge needs ----------------------------------------

  /// Merge state whose winning clock names [nodeIdHex] — the changes this device
  /// made under its own node id, which no op ever carried.
  Future<List<Change>> changesStampedBy(String nodeIdHex) async {
    final fieldEntities = await _sync.customSelect(
      'SELECT DISTINCT collection, entity_id FROM field_clocks WHERE member_id_hex = ? '
      'UNION SELECT collection, entity_id FROM row_tombstones WHERE member_id_hex = ?',
      variables: [Variable<String>(nodeIdHex), Variable<String>(nodeIdHex)],
    ).get();
    final changes = <Change>[];
    for (final row in fieldEntities) {
      final whole = await _readChange(
          row.read<String>('collection'), row.read<String>('entity_id'));
      changes.add(Change(
        collection: whole.collection,
        entityId: whole.entityId,
        fields: {
          for (final field in whole.fields.entries)
            if (field.value.hlc.memberIdHex == nodeIdHex) field.key: field.value,
        },
        tombstone:
            whole.tombstone?.memberIdHex == nodeIdHex ? whole.tombstone : null,
      ));
    }
    return changes;
  }

  /// Everything merge state holds, each value and removal at its own clock.
  ///
  /// The removal is the **stored** one, unlike [mergedEntity]'s: a rebuild puts
  /// back what it wiped, and visibility is decided when it is read.
  Future<List<Change>> allMergeState() async {
    AffectedEntity entityOf(QueryRow row) => (
          collection: row.read<String>('collection'),
          entityId: row.read<String>('entity_id'),
        );
    Hlc clockOf(QueryRow row) => Hlc(row.read<int>('wall_ms'),
        row.read<int>('counter'), row.read<String>('member_id_hex'));

    final fields = <AffectedEntity, Map<String, ClockedValue>>{};
    for (final row in await _sync.customSelect(
      'SELECT f.collection, f.entity_id, f.field, f.value_json, '
      'c.wall_ms, c.counter, c.member_id_hex '
      'FROM reduced_fields f JOIN field_clocks c '
      'ON c.collection = f.collection AND c.entity_id = f.entity_id '
      'AND c.field = f.field',
    ).get()) {
      (fields[entityOf(row)] ??= {})[row.read<String>('field')] = ClockedValue(
          jsonDecode(row.read<String>('value_json')), clockOf(row));
    }
    final tombstones = <AffectedEntity, Hlc>{
      for (final row in await _sync
          .customSelect('SELECT collection, entity_id, wall_ms, counter, '
              'member_id_hex FROM row_tombstones')
          .get())
        entityOf(row): clockOf(row),
    };
    return [
      for (final entity in {...fields.keys, ...tombstones.keys})
        Change(
          collection: entity.collection,
          entityId: entity.entityId,
          fields: fields[entity] ?? const {},
          tombstone: tombstones[entity],
        ),
    ];
  }

  /// Forget a change the op-log bridge has settled.
  ///
  /// The change has been authored into the op log, or refused for good, so the
  /// record that said it still needed an op has nothing left to say. The match
  /// is on the **exact** clock — wall time, counter and member id — so a
  /// change written again since keeps its own record.
  Future<void> forgetUnauthored(UnauthoredClock settled) async {
    await _sync.customStatement(
      'DELETE FROM unauthored_changes WHERE collection = ? AND entity_id = ? '
      'AND wall_ms = ? AND counter = ? AND member_id_hex = ?',
      [
        settled.collection,
        settled.entityId,
        settled.clock.wallMs,
        settled.clock.counter,
        settled.clock.memberIdHex,
      ],
    );
  }

  /// Re-stamp [unauthored] clocks under this device's own node id.
  ///
  /// A change the op-log bridge will never author — the write made before the
  /// session restore answered "signed out" — is left in merge state with a clock
  /// that names a member no op carried. The bridge hands that clock back here,
  /// and it becomes the device's own: the signed-out upload and the enrolment
  /// upload both look for the device node id.
  ///
  /// The match is on the **exact** clock — wall time, counter and member id —
  /// so a field written again since, or a change an account has already claimed,
  /// is left alone. The value, the wall time and the counter do not change, so
  /// nothing is projected.
  ///
  /// A moved link's fields keep the clock the link was chosen at: the clock
  /// handed back is the change's stamp, which no field carries, so only the
  /// record goes.
  ///
  /// A removal re-asserted at an earlier clock keeps that clock whole. The
  /// removal and the link it removes are two views of one clock, and the
  /// member id is the tie-breaker between them: the link's own field clocks
  /// carry the member that made the link, and the removal carries the same
  /// clock. Moving the removal onto the device node id would leave a link
  /// written by a member whose id sorts above the node id newer than the
  /// removal — the link would be live again, and two links of a kind that only
  /// one of them may have. So the removal stays where it is, and only the
  /// record goes: every Device that holds both links makes the same repair and
  /// authors its own removal. No op of this device's carries that removal, so
  /// the op log holds no op for it — and a rebuild from the op log carries the
  /// removal across, so the link stays hidden there too.
  ///
  /// For the same reason a field clock that a tombstone at that same clock
  /// hides does not move either: the removal and the fields it hides are one
  /// clock, and a field moved off it onto the device node id could sort above
  /// the removal that keeps it down.
  ///
  /// Called from inside a drain: it opens its own sync-store transaction and
  /// never goes through [drain].
  Future<void> restampUnauthoredClocksAsDevice(
      List<UnauthoredClock> unauthored) async {
    final node = _deviceNodeId ?? (await readClockIdentity(_domain)).deviceNodeId;
    final foreign = [
      for (final entry in unauthored)
        if (entry.clock.memberIdHex != node) entry,
    ];
    if (foreign.isEmpty) return;
    await _sync.transaction(() async {
      for (final entry in foreign) {
        // The tombstone of a plain removal is the change's own clock: it moves
        // with the change, and the removal becomes the device's own state. A
        // removal re-asserted at the clock of the link it removes carries the
        // link's clock instead, which is not its own: that clock names the
        // member that made the link, and the removal keeps it whole.
        final tombstone = entry.tombstoneClock;
        if (tombstone != null && tombstone == entry.clock) {
          await _sync.customStatement(
            'UPDATE row_tombstones SET member_id_hex = ? WHERE collection = ? AND entity_id = ? '
            'AND wall_ms = ? AND counter = ? AND member_id_hex = ?',
            [node, entry.collection, entry.entityId, tombstone.wallMs,
                tombstone.counter, tombstone.memberIdHex],
          );
        }
        // The fields the change wrote move to the device node id, unless a
        // tombstone at that same clock hides them: the removal and the fields
        // it hides are one clock, and the member id is the tie-breaker between
        // them. The tombstone above moves first, so the fields of a plain
        // removal move with it.
        await _sync.customStatement(
          'UPDATE field_clocks SET member_id_hex = ? WHERE collection = ? AND entity_id = ? '
          'AND wall_ms = ? AND counter = ? AND member_id_hex = ? '
          'AND NOT EXISTS (SELECT 1 FROM row_tombstones t '
          'WHERE t.collection = field_clocks.collection '
          'AND t.entity_id = field_clocks.entity_id '
          'AND t.wall_ms = field_clocks.wall_ms '
          'AND t.counter = field_clocks.counter '
          'AND t.member_id_hex = field_clocks.member_id_hex)',
          [node, entry.collection, entry.entityId, entry.clock.wallMs,
              entry.clock.counter, entry.clock.memberIdHex],
        );
        // The change is the device's own now, so it no longer needs an op to be
        // authored: its record leaves with the re-stamp, in the same
        // transaction.
        await _sync.customStatement(
          'DELETE FROM unauthored_changes WHERE collection = ? AND entity_id = ? '
          'AND wall_ms = ? AND counter = ? AND member_id_hex = ?',
          [entry.collection, entry.entityId, entry.clock.wallMs,
              entry.clock.counter, entry.clock.memberIdHex],
        );
      }
    });
  }

  /// What the device wrote under its own node id after [afterWallMs] that is still
  /// visible, per entity, for upload once an account is back.
  ///
  /// A tombstone qualifies when it names the device; a field qualifies when it
  /// names the device **and** is live — no tombstone on the entity, or the field's
  /// clock newer than it, whoever stamped that tombstone. A hidden field is left
  /// out so an entity another device deleted is never revived by a stale
  /// signed-out edit. Clocks at or before [afterWallMs] are left out: they predate
  /// the account's upload, which deliberately left them off the log.
  /// [excludedCollections] are skipped altogether.
  ///
  /// **A removal is offered at the clock it was made at.** The upload publishes a
  /// removal as an op that carries that clock whole, so a write made after the
  /// removal still wins the merge by last-write-wins: the removal hides the
  /// fields older than it and the later write stands. A removal re-asserted at
  /// the clock of the link it removes is offered with that clock whole too — the
  /// removal and the link are two views of one clock — and a link assigned again
  /// after that carries a newer clock, which wins against the removal it hides.
  ///
  /// A preference removal is offered with the fields that carry its clock: they
  /// are hidden, but they are what says whose setting was cleared. A merged
  /// Tag's removal is offered with the field that names its survivor.
  Future<List<Change>> visibleChangesStampedByDeviceAfter(
    int afterWallMs, {
    Set<String> excludedCollections = const {},
  }) async {
    final node = _deviceNodeId ?? (await readClockIdentity(_domain)).deviceNodeId;
    final changes = <Change>[];
    for (final change in await changesStampedBy(node)) {
      if (excludedCollections.contains(change.collection)) continue;
      final deviceTombstone = change.tombstone;
      final tombstone = deviceTombstone != null &&
              deviceTombstone.wallMs > afterWallMs
          ? deviceTombstone
          : null;
      final winningTombstone =
          (await _readChange(change.collection, change.entityId)).tombstone;
      final fields = {
        for (final field in change.fields.entries)
          if ((change.collection == userPreferencesCollection &&
                  field.value.hlc == tombstone) ||
              (tombstone == winningTombstone &&
                  _isMergeRecord(change.collection, field.key, field.value.hlc,
                      tombstone)) ||
              (field.value.hlc.wallMs > afterWallMs &&
                  (winningTombstone == null ||
                      field.value.hlc > winningTombstone)))
            field.key: field.value,
      };
      if (tombstone == null && fields.isEmpty) continue;
      changes.add(Change(
        collection: change.collection,
        entityId: change.entityId,
        fields: fields,
        tombstone: tombstone,
      ));
    }
    return changes;
  }

  /// The Captures whose creation was never sent — [userId]'s and the signed-out
  /// placeholder's — each with only the fields that never left, and [userId] as
  /// owner.
  ///
  /// `created_at` is the test, because only a create writes it: a Capture whose
  /// `created_at` has no real clock, none at all or the seeder's floor clock, was
  /// never created anywhere else. A field a later act did send has a real clock
  /// and is left out. A Capture with a deletion in merge state is left out whole.
  /// Reads only, apart from the drain.
  ///
  /// Only this device's floor clock counts. One under another node id came in
  /// with a vault or folder sync page: that Capture was not typed here, and it
  /// is not this pass's to put into the account.
  Future<List<UnsentCapture>> unsentCaptures({required String userId}) async {
    // The order of these reads matters: merge what is waiting, read the rows,
    // then what is waiting again, then the clocks. A Capture typed during the
    // read is then either not among the rows, or seen as waiting or as clocked,
    // and is never taken for a stuck one.
    await drain();
    final rows = await _domain.customSelect(
      "SELECT * FROM captures WHERE user_id IN (?, 'local') "
      'ORDER BY created_at, id',
      variables: [Variable<String>(userId)],
    ).get();
    if (rows.isEmpty) return const [];
    final awaitingMerge = await projector.entitiesAwaitingMerge();
    // A wall time of zero is the seeder's floor clock, which no op carries. A
    // field with any other clock, or with another device's floor, is not sent.
    final node = _deviceNodeId ?? (await readClockIdentity(_domain)).deviceNodeId;
    final clockRows = await _sync.customSelect(
      'SELECT entity_id, field FROM field_clocks '
      'WHERE collection = ? AND (wall_ms > 0 OR member_id_hex <> ?)',
      variables: [
        Variable<String>(capturesCollection),
        Variable<String>(node),
      ],
    ).get();
    final excludedFields = <String, Set<String>>{};
    for (final row in clockRows) {
      (excludedFields[row.read<String>('entity_id')] ??= <String>{})
          .add(row.read<String>('field'));
    }
    final deleted = {
      for (final row in await _sync.customSelect(
        'SELECT entity_id FROM row_tombstones WHERE collection = ?',
        variables: [Variable<String>(capturesCollection)],
      ).get())
        row.read<String>('entity_id'),
    };

    final unsent = <UnsentCapture>[];
    for (final row in rows) {
      final entityId = row.read<String>('id');
      if (awaitingMerge.contains(
          (collection: capturesCollection, entityId: entityId))) {
        continue;
      }
      final excluded = excludedFields[entityId] ?? const <String>{};
      if (deleted.contains(entityId) || excluded.contains('created_at')) {
        continue;
      }
      final encoded = encodeLegacyRow(
        collection: capturesCollection,
        row: row.data,
        userId: userId,
      );
      if (encoded.unprojectable) continue;
      unsent.add((
        entityId: entityId,
        createdAtMs: DateTime.parse(encoded.fields['created_at']! as String)
            .millisecondsSinceEpoch,
        fields: {
          for (final field in encoded.fields.entries)
            if (!excluded.contains(field.key)) field.key: field.value,
        },
      ));
    }
    return unsent;
  }

  /// A view of the device's one clock that stamps [memberIdHex] by default — what
  /// the op-log stack mints its own clocks (certificates, uploads, compaction) from.
  HlcClock clockForMember(String memberIdHex) => _clock.viewFor(memberIdHex);

  /// Entity ids in [collection] with at least one field or tombstone clock that
  /// names this device's own node id.
  Future<Set<String>> entityIdsStampedByDevice(String collection) async {
    final node = _deviceNodeId ?? (await readClockIdentity(_domain)).deviceNodeId;
    final rows = await _sync.customSelect(
      'SELECT entity_id FROM field_clocks WHERE collection = ? AND member_id_hex = ? '
      'UNION SELECT entity_id FROM row_tombstones WHERE collection = ? AND member_id_hex = ?',
      variables: [
        Variable<String>(collection),
        Variable<String>(node),
        Variable<String>(collection),
        Variable<String>(node),
      ],
    ).get();
    return {for (final row in rows) row.read<String>('entity_id')};
  }

  /// This device's node id (after [start]).
  String get deviceNodeId {
    final node = _deviceNodeId;
    if (node == null) {
      throw StateError('SyncHostService.start must complete first');
    }
    return node;
  }

  /// Record which member id, if any, local writes are stamped with.
  Future<void> setEnrolledMember(String? memberIdHex) async {
    await readClockIdentity(_domain);
    await _domain.customStatement(
      'UPDATE device_clock_identity SET enrolled_member_id_hex = ? WHERE id = 1',
      [memberIdHex],
    );
  }

  /// Clear the stored member id only if it still equals [memberIdHex].
  ///
  /// For an abandoned activation undoing its own write: the compare and the
  /// clear are one statement, so a newer account's id is never wiped.
  Future<void> clearEnrolledMemberIfEquals(String memberIdHex) async {
    await readClockIdentity(_domain);
    await _domain.customStatement(
      'UPDATE device_clock_identity SET enrolled_member_id_hex = NULL '
      'WHERE id = 1 AND enrolled_member_id_hex = ?',
      [memberIdHex],
    );
  }

  /// Merge changes saved from before a wipe back in. The caller projects them.
  Future<void> restore(List<Change> changes) async {
    for (final change in changes) {
      await _core.restore(change);
    }
  }

  // --- Plugins and delivery --------------------------------------------------

  /// Attach [plugin]: record its cursor at the current head if it has none, start
  /// it, and deliver whatever it is owed. Earlier state reaches a new plugin
  /// through [snapshot].
  ///
  /// Waits for the seeding pass first, so the [snapshot] a plugin reads holds the
  /// whole local dataset. If the pass fails, attaching fails and no cursor is
  /// recorded.
  ///
  /// Callers run attach and detach for one plugin id one at a time. A detach that
  /// arrives while this attach is still waiting for seeding finds nothing to stop,
  /// and the cursor this attach then records outlives it, holding back pruning.
  /// `FolderSyncController` and the vault's attachment each queue their lifecycle
  /// for this reason.
  Future<void> attach(SyncPlugin plugin) async {
    await ensureMergeStateSeeded();
    _plugins[plugin.id] = plugin;
    await _sync.customStatement(
      'INSERT OR IGNORE INTO plugin_cursors (plugin_id, acknowledged_sequence) '
      'VALUES (?, COALESCE((SELECT MAX(sequence) FROM change_sequence), 0))',
      [plugin.id],
    );
    await plugin.start(this);
    _deliverInBackground();
  }

  /// Stop [pluginId]. Its cursor is kept unless [forgetCursor], so a later attach
  /// resumes where it left off.
  Future<void> detach(String pluginId, {bool forgetCursor = false}) async {
    final plugin = _plugins.remove(pluginId);
    await plugin?.stop();
    if (forgetCursor) {
      await _sync
          .customStatement('DELETE FROM plugin_cursors WHERE plugin_id = ?', [pluginId]);
      await _prune();
    }
  }

  /// The highest sequence number [pluginId] has acknowledged.
  Future<int?> cursorOf(String pluginId) async {
    final row = await _sync.customSelect(
      'SELECT acknowledged_sequence FROM plugin_cursors WHERE plugin_id = ?',
      variables: [Variable<String>(pluginId)],
    ).getSingleOrNull();
    return row?.read<int>('acknowledged_sequence');
  }

  /// Run delivery to every attached plugin and wait until each has nothing
  /// further to take.
  Future<void> deliverAll() => _triggerDelivery();

  Future<void> _triggerDelivery() async {
    final runs = <Future<void>>[];
    for (final plugin in _plugins.values.toList()) {
      final previous = _deliveryTails[plugin.id] ?? Future<void>.value();
      final run = previous.then((_) => _deliverTo(plugin));
      _deliveryTails[plugin.id] = run.then((_) {}, onError: (Object _) {});
      runs.add(run);
    }
    // Awaited, not returned: `Future.wait` is a future of a list, which an error
    // handler returning nothing cannot complete.
    await Future.wait(runs);
  }

  Future<void> _deliverTo(SyncPlugin plugin) async {
    while (true) {
      final cursor = await cursorOf(plugin.id);
      if (cursor == null) return;
      final rows = await _sync.customSelect(
        'SELECT sequence, source, change_json FROM change_sequence '
        'WHERE sequence > ? ORDER BY sequence LIMIT ?',
        variables: [Variable<int>(cursor), Variable<int>(deliveryBatchSize)],
      ).get();
      if (rows.isEmpty) return;
      final lastSequence = rows.last.read<int>('sequence');
      final owed = <SequencedChange>[
        for (final row in rows)
          if (row.read<String>('source') != plugin.id)
            SequencedChange(
              row.read<int>('sequence'),
              Change.fromJson((jsonDecode(row.read<String>('change_json')) as Map)
                  .cast<String, Object?>()),
            ),
      ];
      int acknowledged;
      if (owed.isEmpty) {
        // Nothing this plugin is owed: pass its own entries without a call.
        acknowledged = lastSequence;
      } else {
        try {
          acknowledged = await plugin.deliver(owed);
        } on Object catch (error) {
          debugPrint('sync host: plugin ${plugin.id} failed to take changes — $error');
          return;
        }
        // Never believe an acknowledgement beyond what was delivered.
        final highestDelivered = owed.last.sequence;
        if (acknowledged > highestDelivered) acknowledged = highestDelivered;
        // An acknowledgement short of the last owed entry still moves the cursor
        // only as far as it says. Skipped own-source entries ahead of the first
        // owed entry are covered by an acknowledgement that reaches it.
      }
      if (acknowledged <= cursor) return;
      await _sync.customStatement(
        'UPDATE plugin_cursors SET acknowledged_sequence = ? WHERE plugin_id = ?',
        [acknowledged, plugin.id],
      );
      await _prune();
    }
  }

  Future<void> _prune() => _sync.customStatement(
        'DELETE FROM change_sequence WHERE sequence <= '
        '(SELECT COALESCE(MIN(acknowledged_sequence), 0) FROM plugin_cursors)',
      );

  /// Stop every attached plugin. The host stays usable.
  Future<void> stopPlugins() async {
    for (final plugin in _plugins.values.toList()) {
      await plugin.stop();
    }
    _plugins.clear();
  }
}
