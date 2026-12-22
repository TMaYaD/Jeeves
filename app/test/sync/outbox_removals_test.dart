/// What this device's own outbox already carries (issue #1427).
///
/// A removal published at the clock it was made at is *equal* to the removal
/// the merge state holds, so the merge state cannot tell a removal this device
/// already published from one it has not: both stay device-stamped, and a
/// second pass finds both. The outbox can tell them apart — it is this
/// device's record of what it authored.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace;
import 'package:jeeves/sync/op_payload.dart';
import 'package:uuid/uuid.dart';

import '../test_helpers.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

/// A collection this Workspace owns: the merge reduces it and the outbox holds
/// the ops about it.
const String _collection = 'harness_docs';

/// An entity id in the canonical shape the op payload demands.
String _entityId(String label) =>
    const Uuid().v5(jeevesWorkspaceNamespace, 'outbox-removals/$label');

void main() {
  setUpAll(configureSqliteForTests);

  late SimWorkspace workspace;

  setUp(() async {
    workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    await workspace.syncAll();
  });

  /// The clock the entity's newest field carries, as merge state holds it.
  Future<Hlc> fieldClock(SimDevice device, String entityId) async {
    final row = await device.syncStore
        .customSelect(
          'SELECT wall_ms, counter, member_id_hex FROM field_clocks '
          'WHERE collection = ? AND entity_id = ? '
          'ORDER BY wall_ms DESC, counter DESC, member_id_hex DESC LIMIT 1',
          variables: [
            Variable<String>(_collection),
            Variable<String>(entityId),
          ],
        )
        .getSingle();
    return Hlc(
      row.read<int>('wall_ms'),
      row.read<int>('counter'),
      row.read<String>('member_id_hex'),
    );
  }

  test('a removal this device published is in its outbox, before and after '
      'the flush', () async {
    final clock =
        Hlc(workspace.clock.nowMs, 0, workspace.b.identity.memberIdHex);
    final entityId = _entityId('published');
    await workspace.b.client.captureReassertedTombstone(
      collection: _collection,
      entityId: entityId,
      tombstoneClock: clock,
    );

    expect(
      await workspace.b.client.removalsCarriedByOutbox(),
      {(_collection, entityId, clock)},
      reason: 'the removal is in the outbox as soon as it is authored',
    );

    await workspace.syncAll();

    expect(
      await workspace.b.client.removalsCarriedByOutbox(),
      {(_collection, entityId, clock)},
      reason: 'a row is kept after the server acknowledges it: the outbox is '
          'this device\'s record of what it authored, and that record is what '
          'tells a published removal from an unpublished one',
    );
  });

  test('a removal published as a class-1 op names no removal of its own',
      () async {
    await workspace.b.client.capture(
      collection: _collection,
      entityId: _entityId('class-1'),
      tombstone: true,
    );

    expect(
      await workspace.b.client.removalsCarriedByOutbox(),
      isEmpty,
      reason: 'a class-1 op has one clock for the whole op, so it carries no '
          'clock of its own for the removal',
    );
  });

  test('a compaction snapshot without a tombstone names no removal', () async {
    workspace.clock.advance(1000);
    final entityId = _entityId('snapshot');
    await workspace.a.client.capture(
      collection: _collection,
      entityId: entityId,
      fields: {'body': 'revision 0'},
    );
    await workspace.syncAll();

    // A snapshot that re-asserts the field at the clock it already carries is
    // absorption rather than a write, so the reduced state does not move.
    await workspace.a.client.captureCompaction(OpPayload(
      collection: _collection,
      entityId: entityId,
      hlc: workspace.a.hlc.send(),
      fields: {
        'body': FieldWrite(
          'revision 0',
          hlc: await fieldClock(workspace.a, entityId),
        ),
      },
    ));

    expect(
      await workspace.a.client.removalsCarriedByOutbox(),
      isEmpty,
      reason: 'a snapshot without a tombstone carries no removal of its own',
    );
  });

  test('another Workspace\'s client carries none of this device\'s removals',
      () async {
    final clock =
        Hlc(workspace.clock.nowMs, 0, workspace.b.identity.memberIdHex);
    await workspace.b.client.captureReassertedTombstone(
      collection: _collection,
      entityId: _entityId('other-workspace'),
      tombstoneClock: clock,
    );

    final preferences = await workspace.b.preferencesClient;
    expect(
      await preferences.removalsCarriedByOutbox(),
      isEmpty,
      reason: 'the outbox is scoped by Workspace: the removal was published '
          'into the other one',
    );
  });
}
