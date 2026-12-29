/// The sync host can hand a clock back to the device.
///
/// A write made before the session restore answered is stamped with the member
/// id of a session that never comes back. No op carries that clock, so the
/// op-log bridge hands it back to the host, and the host re-stamps it under the
/// device node id — the identity the rebuild from the op log, the signed-out
/// upload and the enrolment upload all look for.
///
/// The re-stamp matches the **exact** clock: a field written again since keeps
/// its newer clock, and a clock already under the device node id is left alone.
///
/// A removal re-asserted at an earlier clock keeps that clock whole, and a
/// field a tombstone hides at that same clock does not move: the removal and
/// the link it hides are one clock, and the member id is the tie-breaker
/// between them.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/collection_codecs.dart' show todosCollection;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';

import 'host_harness.dart';

const String _userId = 'restamp-user';
const String _outcomeA = '5a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d';
const String _outcomeB = '6b2c3d4e-5f60-4b7c-8d9e-0f1a2b3c4d5e';
const String _outcomeC = '7c3d4e5f-6071-4c8d-9e0f-1a2b3c4d5e6f';

/// A member id no op on this device ever carries — the one a session that is
/// never restored leaves behind.
const String _memberIdHex = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';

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

/// A device whose writes are stamped with [memberIdHex], as a device killed
/// while signed in stamps them: the member id is still on the row.
Future<HostDevice> openDeviceEnrolledAs(String memberIdHex) async {
  final device = HostDevice.open('restamp');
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

void main() {
  test('a member-stamped field clock and a member-stamped tombstone take the '
      'device node id', () async {
    final device = await openDeviceEnrolledAs(_memberIdHex);
    final host = device.host!;
    final merged = collectMerged(host);

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    await device.domain.todoDao
        .insertOutcome(id: _outcomeB, title: 'Second', userId: _userId);
    await device.domain.todoDao.deleteOutcome(_outcomeB);

    final fieldClock =
        merged.firstWhere((c) => c.entityId == _outcomeA).fields['title']!.hlc;
    final tombstoneClock = merged
        .firstWhere((c) => c.entityId == _outcomeB && c.tombstone != null)
        .tombstone!;
    expect(fieldClock.memberIdHex, _memberIdHex);
    expect(tombstoneClock.memberIdHex, _memberIdHex);

    await host.restampUnauthoredClocksAsDevice([
      (
        collection: todosCollection,
        entityId: _outcomeA,
        clock: fieldClock,
        tombstoneClock: null,
      ),
      (
        collection: todosCollection,
        entityId: _outcomeB,
        clock: tombstoneClock,
        tombstoneClock: tombstoneClock,
      ),
    ]);

    expect(
        (await fieldClockOf(device, todosCollection, _outcomeA, 'title'))!
            .memberIdHex,
        host.deviceNodeId);
    expect(
        (await tombstoneClockOf(device, todosCollection, _outcomeB))!.memberIdHex,
        host.deviceNodeId);
  });

  test('a field written again since keeps its newer clock when only the older '
      'clock is handed back', () async {
    final device = await openDeviceEnrolledAs(_memberIdHex);
    final host = device.host!;
    final merged = collectMerged(host);

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    final older = merged.first.fields['title']!.hlc;

    device.wall.advance();
    await device.domain.todoDao.updateFields(_outcomeA, title: 'Second');
    final newer = merged.last.fields['title']!.hlc;
    expect(newer > older, isTrue,
        reason: 'the second write carries a newer clock');

    await host.restampUnauthoredClocksAsDevice([
      (
        collection: todosCollection,
        entityId: _outcomeA,
        clock: older,
        tombstoneClock: null,
      ),
    ]);

    expect(await fieldClockOf(device, todosCollection, _outcomeA, 'title'),
        newer,
        reason: 'the field keeps the clock of the write that is still the '
            'latest one');
  });

  test('a clock already under the device node id, and another entity\'s '
      'member-stamped clock, are unchanged', () async {
    final device = await openDeviceEnrolledAs(_memberIdHex);
    final host = device.host!;
    final merged = collectMerged(host);

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    await device.domain.todoDao
        .insertOutcome(id: _outcomeB, title: 'Second', userId: _userId);
    // The member id is gone: a write from here on is the device's own.
    await device.domain.customStatement(
        'UPDATE device_clock_identity SET enrolled_member_id_hex = NULL '
        'WHERE id = 1');
    await device.domain.todoDao
        .insertOutcome(id: _outcomeC, title: 'Third', userId: _userId);

    final a =
        merged.firstWhere((c) => c.entityId == _outcomeA).fields['title']!.hlc;
    final b =
        merged.firstWhere((c) => c.entityId == _outcomeB).fields['title']!.hlc;
    // The third write is the device's own, so no op will ever carry it: it is
    // not recorded, and the bridge is not handed it. Its clock is read from
    // merge state, where it lives.
    final c =
        (await fieldClockOf(device, todosCollection, _outcomeC, 'title'))!;
    expect(c.memberIdHex, host.deviceNodeId,
        reason: 'a write with no member id on the row is the device\'s own');

    await host.restampUnauthoredClocksAsDevice([
      (
        collection: todosCollection,
        entityId: _outcomeC,
        clock: c,
        tombstoneClock: null,
      ),
      (
        collection: todosCollection,
        entityId: _outcomeA,
        clock: a,
        tombstoneClock: null,
      ),
    ]);

    expect(await fieldClockOf(device, todosCollection, _outcomeC, 'title'), c,
        reason: 'a clock already under the device node id is left alone');
    expect(
        await fieldClockOf(device, todosCollection, _outcomeA, 'title'),
        Hlc(a.wallMs, a.counter, host.deviceNodeId));
    expect(
        await fieldClockOf(device, todosCollection, _outcomeB, 'title'),
        Hlc(b.wallMs, b.counter, _memberIdHex),
        reason: 'another entity is not touched');
  });

  test('a removal re-asserted at an earlier clock keeps that clock whole',
      () async {
    final device = await openDeviceEnrolledAs(_memberIdHex);
    final host = device.host!;

    // A peer removed the entity, and the removal is re-asserted at a clock of
    // its own: the clock of the link it is about, which names the member that
    // made the link.
    final linkClock = Hlc(device.wall.nowMs, 0, 'f' * 32);
    await host.applyRemote('peer', [
      Change(
        collection: todosCollection,
        entityId: _outcomeA,
        tombstone: linkClock,
      ),
    ]);

    // The removal is handed back: the change's own clock is the stamp of when
    // this device made the removal, and the tombstone is the clock the removal
    // is about.
    await host.restampUnauthoredClocksAsDevice([
      (
        collection: todosCollection,
        entityId: _outcomeA,
        clock: Hlc(device.wall.nowMs, 1, _memberIdHex),
        tombstoneClock: linkClock,
      ),
    ]);

    expect(await tombstoneClockOf(device, todosCollection, _outcomeA),
        linkClock,
        reason: 'the removal keeps the clock it is about, whole: the member id '
            'is the tie-breaker between the removal and the link it hides');
  });

  test('a field clock a tombstone hides at the same clock does not move',
      () async {
    final device = await openDeviceEnrolledAs(_memberIdHex);
    final host = device.host!;
    final merged = collectMerged(host);

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    final fieldClock = merged.first.fields['title']!.hlc;

    // A removal at the very clock the field carries: the removal and the field
    // are one clock, and the member id is the tie-breaker between them.
    await host.applyRemote('peer', [
      Change(
        collection: todosCollection,
        entityId: _outcomeA,
        tombstone: fieldClock,
      ),
    ]);

    await host.restampUnauthoredClocksAsDevice([
      (
        collection: todosCollection,
        entityId: _outcomeA,
        clock: fieldClock,
        tombstoneClock: null,
      ),
    ]);

    expect(await fieldClockOf(device, todosCollection, _outcomeA, 'title'),
        fieldClock,
        reason: 'the field keeps its clock: a field moved onto the device node '
            'id could sort above the removal that hides it');
  });

  test('after the re-stamp, the change is stamped by the device node id',
      () async {
    final device = await openDeviceEnrolledAs(_memberIdHex);
    final host = device.host!;
    final merged = collectMerged(host);

    await device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'First', userId: _userId);
    final clock = merged.first.fields['title']!.hlc;

    expect(await host.changesStampedBy(host.deviceNodeId), isEmpty,
        reason: 'nothing the device made is under the device node id yet');

    await host.restampUnauthoredClocksAsDevice([
      (
        collection: todosCollection,
        entityId: _outcomeA,
        clock: clock,
        tombstoneClock: null,
      ),
    ]);

    final changes = await host.changesStampedBy(host.deviceNodeId);
    expect(changes.length, 1);
    expect(changes.single.collection, todosCollection);
    expect(changes.single.entityId, _outcomeA);
    expect(changes.single.fields['title']!.hlc.memberIdHex, host.deviceNodeId);
  });
}
