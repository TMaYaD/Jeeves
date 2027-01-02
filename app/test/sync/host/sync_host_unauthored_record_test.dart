/// The sync store remembers a merged change that still needs an op.
///
/// A write made while the device was signed in carries the member id of that
/// session. The op-log bridge authors it into the log, and until it has, the
/// change lives only in merge state — so a process killed in that window loses
/// it, and the next launch finds no trace of a change that still needs an op.
///
/// The sync store therefore records the change in the transaction that merges
/// it, and the record leaves when the bridge has authored the change or handed
/// it back.
///
/// The bridge is handed the record, not the merge: a change that still needs an
/// op is exactly a change in that table. The host hands it over at the start of
/// the process — for whatever a killed process left behind — and after every
/// drain.
@TestOn('!browser')
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart' show TagsCompanion;
import 'package:jeeves/sync/collection_codecs.dart'
    show todoTagsCollection, todosCollection;
import 'package:jeeves/sync/domain_op_capture.dart' show WorkspaceRoutingOpCapture;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/merge_state.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/ids.dart' show todoTagIdFor;

import 'host_harness.dart';

const String _userId = 'unauthored-user';
const String _outcomeA = '8a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d';
const String _outcomeB = '9b2c3d4e-5f60-4b7c-8d9e-0f1a2b3c4d5e';
const String _outcomeC = 'ac3d4e5f-6f71-4c8d-9e0f-1a2b3c4d5e6f';
const String _tagId = 'bd4e5f60-7082-4d9e-9f1a-2b3c4d5e6f70';

/// A member id no op on this device ever carries — the one a session that is
/// never restored leaves behind.
const String _memberIdHex = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';

/// One row of `unauthored_changes`, as the store holds it.
class UnauthoredRecord {
  const UnauthoredRecord({
    required this.id,
    required this.changeId,
    required this.collection,
    required this.entityId,
    required this.memberIdHex,
    required this.wallMs,
    required this.counter,
    required this.changeJson,
  });

  final int id;
  final String changeId;
  final String collection;
  final String entityId;
  final String memberIdHex;
  final int wallMs;
  final int counter;
  final String changeJson;

  /// The change the row holds.
  Change get change => Change.fromJson(
      (jsonDecode(changeJson) as Map).cast<String, Object?>());
}

/// Every recorded change, oldest first.
Future<List<UnauthoredRecord>> recordsOf(HostDevice device) async {
  final rows = await device.sync
      .customSelect(
        'SELECT id, change_id, collection, entity_id, member_id_hex, wall_ms, '
        'counter, change_json FROM unauthored_changes ORDER BY id',
      )
      .get();
  return [
    for (final row in rows)
      UnauthoredRecord(
        id: row.read<int>('id'),
        changeId: row.read<String>('change_id'),
        collection: row.read<String>('collection'),
        entityId: row.read<String>('entity_id'),
        memberIdHex: row.read<String>('member_id_hex'),
        wallMs: row.read<int>('wall_ms'),
        counter: row.read<int>('counter'),
        changeJson: row.read<String>('change_json'),
      ),
  ];
}

/// A device whose writes carry [memberIdHex], as a device killed while signed
/// in stamps them: the member id is still on the row.
Future<HostDevice> openDeviceSignedInAs(String memberIdHex) async {
  final device = HostDevice.open('unauthored');
  addTearDown(device.close);
  await device.domain.ensureDeviceClockIdentity();
  await device.domain.customStatement(
    'UPDATE device_clock_identity SET enrolled_member_id_hex = ?',
    [memberIdHex],
  );
  await device.startHost();
  return device;
}

/// The changes the host merged, as the op-log bridge sees them.
List<Change> collectMerged(SyncHostService host) {
  final merged = <Change>[];
  host.localChangeListener = (changes) async {
    merged.addAll(changes);
  };
  return merged;
}

/// The clock merge state holds for one field.
Future<Hlc?> fieldClockOf(
  HostDevice device,
  String collection,
  String entityId,
  String field,
) async {
  final row = await device.sync
      .customSelect(
        'SELECT wall_ms, counter, member_id_hex FROM field_clocks '
        'WHERE collection = ? AND entity_id = ? AND field = ?',
        variables: [
          Variable<String>(collection),
          Variable<String>(entityId),
          Variable<String>(field),
        ],
      )
      .getSingleOrNull();
  if (row == null) return null;
  return Hlc(
    row.read<int>('wall_ms'),
    row.read<int>('counter'),
    row.read<String>('member_id_hex'),
  );
}

/// The clock merge state holds for one entity's deletion.
Future<Hlc?> tombstoneClockOf(
  HostDevice device,
  String collection,
  String entityId,
) async {
  final row = await device.sync
      .customSelect(
        'SELECT wall_ms, counter, member_id_hex FROM row_tombstones '
        'WHERE collection = ? AND entity_id = ?',
        variables: [Variable<String>(collection), Variable<String>(entityId)],
      )
      .getSingleOrNull();
  if (row == null) return null;
  return Hlc(
    row.read<int>('wall_ms'),
    row.read<int>('counter'),
    row.read<String>('member_id_hex'),
  );
}

/// A link the device holds, and the clock it was asserted at.
Future<Hlc> seedLinkedTag(HostDevice device) async {
  await device.domain.todoDao
      .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
  await device.domain.tagDao.upsertTag(TagsCompanion(
    id: const Value(_tagId),
    name: const Value('Folder'),
    type: const Value('project'),
    userId: const Value(_userId),
  ));
  await device.domain.tagDao.assignTag(_outcomeA, _tagId, _userId);
  final clock = await fieldClockOf(
      device, todoTagsCollection, todoTagIdFor(_outcomeA, _tagId), 'todo_id');
  return clock!;
}

void main() {
  test('a member-stamped local write leaves one record holding its clock and '
      'its change', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final merged = collectMerged(device.host!);

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);

    final records = await recordsOf(device);
    expect(records.length, 1, reason: 'the change still needs an op');
    final record = records.single;
    final clock = merged.single.fields['title']!.hlc;
    expect(record.collection, todosCollection);
    expect(record.entityId, _outcomeA);
    expect(record.memberIdHex, _memberIdHex,
        reason: 'the clock names the session, not the device');
    expect(record.wallMs, clock.wallMs);
    expect(record.counter, clock.counter);
    expect(record.change.fields['title']!.hlc, clock,
        reason: 'the record holds the clock the change was merged at');
    expect(record.change.fields['title']!.value, 'First');
  });

  test('a device-stamped local write leaves no record', () async {
    final device = HostDevice.open('unauthored');
    addTearDown(device.close);
    await device.startHost();

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);

    expect(await recordsOf(device), isEmpty,
        reason: 'no op will ever carry a change this device made, so it never '
            'needed one');
  });

  test('a removal re-asserted at a clock is recorded under the stamp that '
      'made it, not under the clock of the link it removes', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final merged = collectMerged(device.host!);

    final linkClock = await seedLinkedTag(device);

    device.wall.advance();
    await device.domain.capturing(() async {
      await device.domain.tagDao
          .unassignTag(_outcomeA, _tagId, reassertAt: linkClock);
    });

    final change = merged.last;
    expect(change.tombstone, linkClock,
        reason: 'the removal is about the link, so it carries the link\'s clock');
    final stamp = change.stampedAt;
    expect(stamp, isNotNull,
        reason: 'the change carries a stamp of its own, beside the tombstone');
    expect(stamp!.wallMs, greaterThan(linkClock.wallMs));

    final record = (await recordsOf(device))
        .lastWhere((r) => r.change.tombstone != null);
    expect(record.collection, todoTagsCollection);
    expect(record.entityId, todoTagIdFor(_outcomeA, _tagId));
    expect(record.memberIdHex, _memberIdHex);
    expect(record.wallMs, stamp.wallMs,
        reason: 'the record is keyed on the stamp that made the removal');
    expect(record.counter, stamp.counter);
    expect(record.change.tombstone, linkClock);

    expect(
      await tombstoneClockOf(
          device, todoTagsCollection, todoTagIdFor(_outcomeA, _tagId)),
      linkClock,
      reason: 'merge state holds the removal at the link\'s own clock',
    );
  });

  test('a pending change written before the stamp existed still drains',
      () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final merged = collectMerged(device.host!);

    // A row written by a build that had no `stamped_at`.
    await device.domain.customStatement(
      'INSERT INTO pending_changes (change_id, change_json) VALUES (?, ?)',
      [
        'legacy-change',
        jsonEncode({
          'collection': todosCollection,
          'entity_id': _outcomeA,
          'fields': {
            'title': {
              'value': 'Legacy',
              'hlc': [1700000000000, 0, _memberIdHex],
            }
          },
          'tombstone': null,
        })
      ],
    );

    await device.host!.drain();

    expect(merged.single.entityId, _outcomeA);
    expect(merged.single.stampedAt, isNull,
        reason: 'a change that carries no stamp of its own has none');
    expect(merged.single.fields['title']!.value, 'Legacy');
    expect((await recordsOf(device)).length, 1,
        reason: 'the change still needs an op');
  });

  test('a bridge that cannot author drops the record, and merge state keeps '
      'the tombstone at the link\'s clock', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final host = device.host!;

    // The bridge is signed out: it will never author, so it hands the change
    // back to the host rather than keeping it.
    final bridge = WorkspaceRoutingOpCapture()
      ..onChangesLeftUnauthored = host.restampUnauthoredClocksAsDevice
      ..onChangeAuthoredOrRefused = host.forgetUnauthored;
    bridge.unbind();
    host.localChangeListener = bridge.onLocalChanges;

    final linkClock = await seedLinkedTag(device);
    device.wall.advance();
    await device.domain.capturing(() async {
      await device.domain.tagDao
          .unassignTag(_outcomeA, _tagId, reassertAt: linkClock);
    });

    expect(await recordsOf(device), isEmpty,
        reason: 'the change will never be authored, so it needs no record');
    expect(
      await tombstoneClockOf(
          device, todoTagsCollection, todoTagIdFor(_outcomeA, _tagId)),
      linkClock,
      reason: 'the removal keeps the clock it is about, whole: it stays where '
          'it is, and a later assignment has to beat that clock',
    );
  });

  test('a removal handed back is the device\'s own state, at the clock it is '
      'about', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final host = device.host!;

    final bridge = WorkspaceRoutingOpCapture()
      ..onChangesLeftUnauthored = host.restampUnauthoredClocksAsDevice
      ..onChangeAuthoredOrRefused = host.forgetUnauthored;
    bridge.unbind();
    host.localChangeListener = bridge.onLocalChanges;

    final linkClock = await seedLinkedTag(device);
    expect(linkClock.memberIdHex, host.deviceNodeId,
        reason: 'the link is the device\'s own: the assignment was handed back '
            'and re-stamped under the device node id');
    device.wall.advance();
    await device.domain.capturing(() async {
      await device.domain.tagDao
          .unassignTag(_outcomeA, _tagId, reassertAt: linkClock);
    });

    final changes = await host.changesStampedBy(host.deviceNodeId);
    final removals =
        changes.where((change) => change.tombstone != null).toList();
    expect(removals, hasLength(1),
        reason: 'the removal is about the link, and the link is the device\'s '
            'own state: the upload looks for the device node id');
    final tombstone = removals.single.tombstone!;
    expect(tombstone.wallMs, linkClock.wallMs);
    expect(tombstone.counter, linkClock.counter);
    expect(tombstone.memberIdHex, host.deviceNodeId);
  });

  test('a removal handed back keeps hiding a link another member wrote',
      () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final host = device.host!;

    final bridge = WorkspaceRoutingOpCapture()
      ..onChangesLeftUnauthored = host.restampUnauthoredClocksAsDevice
      ..onChangeAuthoredOrRefused = host.forgetUnauthored;
    bridge.unbind();
    host.localChangeListener = bridge.onLocalChanges;

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    await device.domain.tagDao.upsertTag(TagsCompanion(
      id: const Value(_tagId),
      name: const Value('Folder'),
      type: const Value('project'),
      userId: const Value(_userId),
    ));

    // A peer filed the link. Its member id sorts above the device\'s own node
    // id, so a removal moved onto the node id would fall below the link it
    // hides, and the link would be live again.
    final linkClock = Hlc(device.wall.nowMs, 2, 'f' * 32);
    await host.applyRemote('peer', [
      Change(
        collection: todoTagsCollection,
        entityId: todoTagIdFor(_outcomeA, _tagId),
        fields: {
          'todo_id': ClockedValue(_outcomeA, linkClock),
          'tag_id': ClockedValue(_tagId, linkClock),
          'user_id': ClockedValue(_userId, linkClock),
        },
      ),
    ]);

    // The device removes the link, re-asserted at the clock of the link it
    // removes, and the bridge cannot author it.
    device.wall.advance();
    await device.domain.capturing(() async {
      await device.domain.tagDao
          .unassignTag(_outcomeA, _tagId, reassertAt: linkClock);
    });

    expect(await recordsOf(device), isEmpty,
        reason: 'the change will never be authored, so it needs no record');
    expect(
      await tombstoneClockOf(
          device, todoTagsCollection, todoTagIdFor(_outcomeA, _tagId)),
      linkClock,
      reason: 'the removal keeps the clock it is about, whole: the link\'s own',
    );

    final view = CollectionRegistry(device.sync).register(todoTagsCollection);
    expect(await view.readEntity(todoTagIdFor(_outcomeA, _tagId)), isNull,
        reason: 'the link stays hidden: the removal is at the link\'s own '
            'clock, so no member id lifts the link over it');
  });

  test('a removal handed back for a link another member wrote is held for '
      'a rebuild', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final host = device.host!;

    final bridge = WorkspaceRoutingOpCapture()
      ..onChangesLeftUnauthored = host.restampUnauthoredClocksAsDevice
      ..onChangeAuthoredOrRefused = host.forgetUnauthored;
    bridge.unbind();
    host.localChangeListener = bridge.onLocalChanges;

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    await device.domain.tagDao.upsertTag(TagsCompanion(
      id: const Value(_tagId),
      name: const Value('Folder'),
      type: const Value('project'),
      userId: const Value(_userId),
    ));

    // A peer filed the link, so its clock names that peer.
    final linkClock = Hlc(device.wall.nowMs, 2, 'f' * 32);
    await host.applyRemote('peer', [
      Change(
        collection: todoTagsCollection,
        entityId: todoTagIdFor(_outcomeA, _tagId),
        fields: {
          'todo_id': ClockedValue(_outcomeA, linkClock),
          'tag_id': ClockedValue(_tagId, linkClock),
          'user_id': ClockedValue(_userId, linkClock),
        },
      ),
    ]);

    // The device removes the link, re-asserted at the clock of the link it
    // removes, and the bridge cannot author it.
    device.wall.advance();
    await device.domain.capturing(() async {
      await device.domain.tagDao
          .unassignTag(_outcomeA, _tagId, reassertAt: linkClock);
    });

    expect(
      await tombstoneClockOf(
          device, todoTagsCollection, todoTagIdFor(_outcomeA, _tagId)),
      linkClock,
      reason: 'the removal keeps the clock it is about, whole',
    );

    final carried = await host.changesStampedBy(host.deviceNodeId);
    expect(
      carried
          .where((change) => change.entityId == todoTagIdFor(_outcomeA, _tagId)),
      isEmpty,
      reason: 'the removal is stamped with the clock it is about: the link\'s '
          'own, which names the member that wrote the link — not this '
          'device\'s own node id',
    );

    final held = await host.allMergeState();
    expect(
      [
        for (final change in held)
          if (change.entityId == todoTagIdFor(_outcomeA, _tagId))
            change.tombstone
      ],
      [linkClock],
      reason: 'no op carries this removal, so a rebuild keeps it only from '
          'what merge state held',
    );
  });

  test('a moved link handed back keeps the clock it was chosen at', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final host = device.host!;

    final bridge = WorkspaceRoutingOpCapture()
      ..onChangesLeftUnauthored = host.restampUnauthoredClocksAsDevice
      ..onChangeAuthoredOrRefused = host.forgetUnauthored;
    bridge.unbind();
    host.localChangeListener = bridge.onLocalChanges;

    final linkClock = await seedLinkedTag(device);
    const otherTagId = '0190a7c2-0000-7000-8000-0000000000f2';
    await device.domain.tagDao.upsertTag(const TagsCompanion(
      id: Value(otherTagId),
      name: Value('Other Folder'),
      type: Value('project'),
      userId: Value(_userId),
    ));

    device.wall.advance();
    await device.domain.tagDao.repointTagReferences(
      from: _tagId,
      to: otherTagId,
      linkClocks: {_outcomeA: linkClock},
    );
    await bridge.unauthoredHandedBack;

    expect(await recordsOf(device), isEmpty,
        reason: 'the change will never be authored, so it needs no record');
    expect(
      await fieldClockOf(device, todoTagsCollection,
          todoTagIdFor(_outcomeA, otherTagId), 'todo_id'),
      linkClock,
      reason: 'the moved link sorts as the choice it carries, not as a write '
          'of this device\'s own',
    );
  });

  test('a change from applyRemote leaves no record', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final host = device.host!;

    await host.applyRemote('relay', [
      Change(
        collection: todosCollection,
        entityId: _outcomeA,
        fields: {
          'title': ClockedValue(
              'From the relay', Hlc(1700000000000, 0, 'b' * 32)),
        },
      ),
    ]);

    expect(await recordsOf(device), isEmpty,
        reason: 'a change that arrived from elsewhere was never this '
            'device\'s to author');
  });

  test('an outbox row replayed after its merge committed leaves one record',
      () async {
    final device = HostDevice.open('unauthored');
    addTearDown(device.close);
    await device.domain.ensureDeviceClockIdentity();
    await device.domain.customStatement(
      'UPDATE device_clock_identity SET enrolled_member_id_hex = ?',
      [_memberIdHex],
    );
    // No host attached yet: the write waits in the outbox.
    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    await device.domain.customStatement(
      'CREATE TRIGGER fail_delete BEFORE DELETE ON pending_changes '
      'BEGIN SELECT RAISE(ABORT, \'boom\'); END',
    );

    final host = SyncHostService(
        sync: device.sync, domain: device.domain, clock: device.clock);
    await expectLater(host.start(), throwsA(anything));

    expect((await recordsOf(device)).length, 1,
        reason: 'the merge committed; only the outbox delete failed');

    await device.domain.customStatement('DROP TRIGGER fail_delete');
    await host.drain();

    expect((await recordsOf(device)).length, 1,
        reason: 'the replay is the same change, so it is still one record');
    expect(
        await device.domain.customSelect('SELECT 1 FROM pending_changes').get(),
        isEmpty);
  });

  test('forgetUnauthored removes that record and no other', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final merged = collectMerged(device.host!);

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    device.wall.advance();
    await device.domain.todoDao
        .insertOutcome(id: _outcomeB, title: 'Second', userId: _userId);

    expect((await recordsOf(device)).length, 2);
    final a = merged.firstWhere((c) => c.entityId == _outcomeA).fields['title']!.hlc;
    final b = merged.firstWhere((c) => c.entityId == _outcomeB).fields['title']!.hlc;

    await device.host!.forgetUnauthored((
      collection: todosCollection,
      entityId: _outcomeA,
      clock: a,
      tombstoneClock: null,
    ));

    final left = await recordsOf(device);
    expect(left.length, 1, reason: 'the other change still needs its op');
    expect(left.single.entityId, _outcomeB);
    expect(left.single.memberIdHex, _memberIdHex);
    expect(left.single.wallMs, b.wallMs);
    expect(left.single.counter, b.counter);
  });

  test('restampUnauthoredClocksAsDevice removes the record of each clock it is '
      'given', () async {
    final device = await openDeviceSignedInAs(_memberIdHex);
    final merged = collectMerged(device.host!);

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    device.wall.advance();
    await device.domain.todoDao
        .insertOutcome(id: _outcomeB, title: 'Second', userId: _userId);

    expect((await recordsOf(device)).length, 2);
    final a = merged.firstWhere((c) => c.entityId == _outcomeA).fields['title']!.hlc;
    final b = merged.firstWhere((c) => c.entityId == _outcomeB).fields['title']!.hlc;

    await device.host!.restampUnauthoredClocksAsDevice([
      (
        collection: todosCollection,
        entityId: _outcomeA,
        clock: a,
        tombstoneClock: null,
      ),
      (
        collection: todosCollection,
        entityId: _outcomeB,
        clock: b,
        tombstoneClock: null,
      ),
    ]);

    expect(await recordsOf(device), isEmpty,
        reason: 'the change is the device\'s own now, so it needs no op');
  });

  group('the bridge is handed the record', () {
    test('a record left by a previous host is handed at start, before a change '
        'still in the outbox', () async {
      final device = HostDevice.open('unauthored');
      addTearDown(device.close);
      await device.domain.ensureDeviceClockIdentity();
      await device.domain.customStatement(
        'UPDATE device_clock_identity SET enrolled_member_id_hex = ?',
        [_memberIdHex],
      );
      // The previous host: it merges the write, so the change is recorded, and
      // it has no bridge to hand it to.
      await device.startHost();
      await device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
      expect((await recordsOf(device)).length, 1,
          reason: 'the merge recorded the change');

      // The process is killed: the next write never reaches a drain.
      device.capture.detach();
      await device.domain.todoDao
          .insertOutcome(id: _outcomeB, title: 'Second', userId: _userId);
      expect(
          await device.domain.customSelect('SELECT 1 FROM pending_changes').get(),
          hasLength(1),
          reason: 'the write is still in the outbox');

      // The next launch: a fresh host over the same stores, with a bridge.
      final handed = <Change>[];
      final fresh = SyncHostService(
          sync: device.sync, domain: device.domain, clock: device.clock)
        ..localChangeListener = (changes) async => handed.addAll(changes);
      await fresh.start();

      expect(handed.map((c) => c.entityId), orderedEquals([_outcomeA, _outcomeB]),
          reason: 'the record is handed first, then the change still in the '
              'outbox');
    });

    test('a record is handed once per host: a second drain does not hand it '
        'again', () async {
      final device = await openDeviceSignedInAs(_memberIdHex);
      final handed = <Change>[];
      device.host!.localChangeListener = (changes) async => handed.addAll(changes);

      await device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
      expect(handed.map((c) => c.entityId), orderedEquals([_outcomeA]));

      await device.domain.todoDao
          .insertOutcome(id: _outcomeB, title: 'Second', userId: _userId);
      expect(handed.map((c) => c.entityId), orderedEquals([_outcomeA, _outcomeB]));

      // A third write waits in the outbox, so the next drain has work to do.
      device.capture.detach();
      await device.domain.todoDao
          .insertOutcome(id: _outcomeC, title: 'Third', userId: _userId);
      device.capture.attach(device.host!);
      await device.host!.drain();

      expect(handed.map((c) => c.entityId),
          orderedEquals([_outcomeA, _outcomeB, _outcomeC]),
          reason: 'the records already handed are not handed again');
    });

    test('a listener that throws leaves the record in place', () async {
      final device = await openDeviceSignedInAs(_memberIdHex);
      device.host!.localChangeListener = (changes) async =>
          throw StateError('the bridge is gone');

      await device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);

      expect(await recordsOf(device), hasLength(1),
          reason: 'a bridge that failed did not settle the change');
    });
  });
}
