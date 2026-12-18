/// What the signed-out upload reads is not every device-stamped change.
///
/// A removal this device made carries a clock of its own, and the upload
/// publishes it at a fresh clock: that is a deletion, and it is what the
/// upload is for.
///
/// A removal re-asserted at the clock of the link it removes is not that. Its
/// clock is the link's clock, whole — the removal and the link are two views of
/// one clock — so publishing it at a fresh clock would say "this link is gone
/// and nothing happened after this", and bury an assignment of that link made
/// after it. The upload read leaves it alone: the repair's own op, a class-4 op
/// carrying the link's clock, is what reaches the log, and every device that
/// holds both links makes the same repair and authors its own removal.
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

  test('a removal re-asserted at the clock of the link it removes is not',
      () async {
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

    expect(await host.visibleChangesStampedByDeviceAfter(0), isEmpty,
        reason: 'publishing this removal at a fresh clock would bury an '
            'assignment of the link made after it');
  });
}
