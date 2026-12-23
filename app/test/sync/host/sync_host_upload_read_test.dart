/// What the signed-out upload reads is every device-stamped change, and a
/// removal is one of them.
///
/// A removal this device made carries a clock of its own, newer than every
/// field it hides, and the upload publishes it at that clock whole: that is a
/// deletion, and it is what the upload is for.
///
/// A removal re-asserted at the clock of the link it removes carries the
/// link's clock whole — the removal and the link are two views of one clock —
/// and the upload publishes that removal at that clock too. A link assigned
/// again after that carries a newer clock, and it wins the merge against the
/// removal it hides. Publishing either at a fresh clock would say "this link is
/// gone and nothing happened after this", and bury an assignment of that link
/// made after it.
@TestOn('!browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';

import 'host_harness.dart';

/// A collection this build has no codec for: the merge reduces it, and the
/// upload read is about the merge alone.
const String _probeCollection = 'host_probe';

void main() {
  test('a removal this device made is still offered to the upload', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();

    // The link, asserted on this device while nobody was signed in, and the
    // removal this device made afterwards: a clock no field of the entity
    // holds.
    final linkClock = Hlc(device.wall.nowMs, 0, host.deviceNodeId);
    final removalClock = Hlc(device.wall.nowMs, 1, host.deviceNodeId);

    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'title': ClockedValue('Ship it', linkClock)},
      ),
    ]);
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        tombstone: removalClock,
      ),
    ]);

    final changes = await host.visibleChangesStampedByDeviceAfter(0);
    expect(changes.length, 1);
    expect(changes.single.entityId, 'probe-1');
    expect(changes.single.tombstone, removalClock,
        reason: 'a removal this device made is a deletion, and the upload '
            'publishes deletions');
  });

  test('a removal re-asserted at the clock of the link it removes is offered '
      'with that clock whole', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();

    // The link, asserted on this device while nobody was signed in, and the
    // removal re-asserted at that link's clock: the removal and the link are
    // one clock.
    final linkClock = Hlc(device.wall.nowMs, 0, host.deviceNodeId);

    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'title': ClockedValue('Ship it', linkClock)},
      ),
    ]);
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        tombstone: linkClock,
      ),
    ]);

    final changes = await host.visibleChangesStampedByDeviceAfter(0);
    expect(changes.length, 1);
    expect(changes.single.entityId, 'probe-1');
    expect(changes.single.tombstone, linkClock,
        reason: 'the removal travels at the clock of the link it removes, '
            'whole — wall time, counter and the device node id');
    expect(changes.single.fields, isEmpty,
        reason: 'the link it hides is not newer than the removal');
  });

  test('a removal re-asserted at a link clock is still offered after a later '
      'assignment', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();

    // The link, asserted on this device while nobody was signed in, and the
    // removal re-asserted at that link's clock: the removal and the link are
    // one clock.
    final linkClock = Hlc(device.wall.nowMs, 0, host.deviceNodeId);

    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'title': ClockedValue('Ship it', linkClock)},
      ),
    ]);
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        tombstone: linkClock,
      ),
    ]);

    // The link is assigned again, later, by a member. The assignment is newer
    // than the removal, so it wins the merge against it — but the removal
    // still belongs on the log, at the clock it carries.
    final laterClock = Hlc(
      device.wall.nowMs + 1000,
      0,
      '0123456789abcdef0123456789abcdef',
    );
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'title': ClockedValue('Ship it again', laterClock)},
      ),
    ]);

    final changes = await host.visibleChangesStampedByDeviceAfter(0);
    expect(changes.length, 1);
    expect(changes.single.tombstone, linkClock,
        reason: 'the removal keeps the clock of the link it removes, so the '
            'assignment made after it wins the merge against it');
    expect(changes.single.fields, isEmpty,
        reason: 'the assignment was made by a member, so it is not this '
            'device\'s to publish');
  });
}
