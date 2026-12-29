/// The host reports an entity's **effective** visibility.
///
/// A tombstone is history: the host's own rule — the merge core's, and the
/// SQL in `merge_state.dart` — is that a field whose clock is newer than the
/// tombstone is live and revives the entity. An entity that was deleted and
/// then written again is live again, and the host says so: a plugin that
/// renders merged state must not hide it.
@TestOn('!browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/collection_codecs.dart'
    show todosCollection, vaultOutcomePageNamesCollection;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host.dart';

import 'host_harness.dart';

/// A collection this build has no codec for: the merge reduces it, and the
/// projector has no typed row to make of it, so the test is about the host's
/// merge alone.
const String _probeCollection = 'host_probe';

void main() {
  test('an entity with a tombstone and no newer field is deleted', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final fieldClock = host.mintClock();
    final tombstone = host.mintClock();

    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'title': ClockedValue('Ship it', fieldClock)},
      ),
    ]);
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        tombstone: tombstone,
      ),
    ]);

    final deleted = await host.mergedEntity(_probeCollection, 'probe-1');
    expect(deleted.tombstone, tombstone,
        reason: 'nothing was written after the deletion');
    expect(deleted.fields.keys.toList(), ['title'],
        reason: 'the fields the host holds are still there');
  });

  test('an entity a newer field revived is live again', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final fieldClock = host.mintClock();
    final tombstone = host.mintClock();
    final revival = host.mintClock();

    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'title': ClockedValue('Ship it', fieldClock)},
      ),
    ]);
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        tombstone: tombstone,
      ),
    ]);
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'notes': ClockedValue('and notes', revival)},
      ),
    ]);

    final revived = await host.mergedEntity(_probeCollection, 'probe-1');
    expect(revived.tombstone, isNull,
        reason: 'a field newer than the tombstone revives the entity');
    expect(revived.fields.keys.toSet(), {'title', 'notes'},
        reason: 'every field the host holds is still reported');
  });

  test('the snapshot and the merged entity agree on visibility', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final fieldClock = host.mintClock();
    final tombstone = host.mintClock();
    final revival = host.mintClock();

    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'title': ClockedValue('Ship it', fieldClock)},
      ),
    ]);
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        tombstone: tombstone,
      ),
    ]);
    await host.applyRemote('peer', [
      Change(
        collection: _probeCollection,
        entityId: 'probe-1',
        fields: {'notes': ClockedValue('and notes', revival)},
      ),
    ]);

    final snapshot = await host.snapshot()
        .firstWhere((change) => change.entityId == 'probe-1');
    expect(snapshot.tombstone, isNull,
        reason: 'the snapshot holds the same effective visibility');
    expect(snapshot.fields.keys.toSet(), {'title', 'notes'});
  });

  group('an Outcome written to after its deletion', () {
    const rowColumns = {
      'title': 'Ship it',
      'created_at': '2026-01-01T00:00:00.000Z',
      'user_id': 'host-user',
    };

    /// Create the Outcome, delete it, then write [laterFields] to it.
    Future<SyncHost> deletedThenWritten(Map<String, Object?> laterFields) async {
      final device = HostDevice.open('a');
      addTearDown(device.close);
      final host = await device.startHost();
      Future<void> apply({
        Map<String, Object?> fields = const {},
        Hlc? tombstone,
      }) async {
        final clock = host.mintClock();
        await host.applyRemote('peer', [
          Change(
            collection: todosCollection,
            entityId: 'outcome-1',
            fields: {
              for (final field in fields.entries)
                field.key: ClockedValue(field.value, clock),
            },
            tombstone: tombstone,
          ),
        ]);
      }

      await apply(fields: rowColumns);
      await apply(tombstone: host.mintClock());
      await apply(fields: laterFields);
      return host;
    }

    Future<List<Change>> reads(SyncHost host) async => [
          await host.mergedEntity(todosCollection, 'outcome-1'),
          await host
              .snapshot()
              .firstWhere((change) => change.entityId == 'outcome-1'),
        ];

    test('stays deleted when the later fields cannot build a row', () async {
      final host = await deletedThenWritten({'notes': 'written later'});

      for (final read in await reads(host)) {
        expect(read.tombstone, isNotNull);
        expect(read.fields.keys.toSet(), {...rowColumns.keys, 'notes'},
            reason: 'every field the host holds is still reported');
      }
    });

    test('is live again when the later fields hold every required column',
        () async {
      final host = await deletedThenWritten(rowColumns);

      for (final read in await reads(host)) {
        expect(read.tombstone, isNull);
      }
    });
  });

  test('the upload read holds nothing older than an entity\'s deletion', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final older = host.mintClock();
    final deletion = host.mintClock();
    final newer = host.mintClock();
    Change write(String id, Map<String, Hlc> fields) => Change(
          collection: _probeCollection,
          entityId: id,
          fields: {
            for (final field in fields.entries)
              field.key: ClockedValue('the ${field.key}', field.value),
          },
        );
    Change delete(String id) =>
        Change(collection: _probeCollection, entityId: id, tombstone: deletion);

    await host.applyRemote('peer', [
      write('never-deleted', {'title': older, 'notes': newer}),
      write('deleted', {'title': older, 'notes': older}),
      delete('deleted'),
      write('edited-after', {'title': older, 'notes': older}),
      delete('edited-after'),
      write('edited-after', {'notes': newer, 'at-the-deletion': deletion}),
    ]);

    final upload = {
      for (final change in await host.uploadSnapshot().toList())
        change.entityId: (fields: change.fields.keys.toSet(), tombstone: change.tombstone),
    };

    expect(upload.keys, {'never-deleted', 'deleted', 'edited-after'});
    expect(upload['never-deleted']!.fields, {'title', 'notes'});
    expect(upload['never-deleted']!.tombstone, isNull);
    expect(upload['deleted']!.fields, isEmpty);
    expect(upload['deleted']!.tombstone, deletion);
    expect(upload['edited-after']!.fields, {'notes'},
        reason: 'a field with the same clock as the deletion is hidden by it');
    expect(upload['edited-after']!.tombstone, deletion,
        reason: 'the deletion goes with the newer fields');

    final merged = await host.mergedEntity(_probeCollection, 'edited-after');
    expect(merged.tombstone, isNull, reason: 'the merged entity is unchanged');
    expect(merged.fields.keys.toSet(), {'title', 'notes', 'at-the-deletion'});
  });

  test('a vault page-name record is read by plugins and never uploaded', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();

    await host.applyRemote('vault', [
      Change(
        collection: vaultOutcomePageNamesCollection,
        entityId: 'outcome-1',
        fields: {'file_stem': ClockedValue('call-sam', host.mintClock())},
      ),
    ]);

    expect([for (final c in await host.snapshot().toList()) c.collection],
        contains(vaultOutcomePageNamesCollection));
    expect([for (final c in await host.uploadSnapshot().toList()) c.collection],
        isNot(contains(vaultOutcomePageNamesCollection)));
  });
}
