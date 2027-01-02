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
    show
        tagMergedIntoField,
        tagsCollection,
        todosCollection,
        userPreferencesCollection,
        vaultOutcomePageNamesCollection;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';

import 'host_harness.dart';

/// A collection this build has no codec for: the merge reduces it, and the
/// projector has no typed row to make of it, so the test is about the host's
/// merge alone.
const String _probeCollection = 'host_probe';

/// Runs [afterFirstRead] between the two reads the signed-out upload makes.
class _BetweenReadsHost extends SyncHostService {
  _BetweenReadsHost(HostDevice device)
      : super(sync: device.sync, domain: device.domain, clock: device.clock);

  Future<void> Function()? afterFirstRead;

  @override
  Future<List<Change>> changesStampedBy(String nodeIdHex) async {
    final changes = await super.changesStampedBy(nodeIdHex);
    await afterFirstRead?.call();
    return changes;
  }
}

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

  test('the upload read of a merged Tag names its survivor and nothing else it '
      'held', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final written = host.mintClock();
    final merged = host.mintClock();
    final deletedAgain = host.mintClock();
    Change tag(String id) => Change(
          collection: tagsCollection,
          entityId: id,
          fields: {'name': ClockedValue('Garden', written)},
        );
    Change merge(String id) => Change(
          collection: tagsCollection,
          entityId: id,
          fields: {tagMergedIntoField: ClockedValue('yard', merged)},
          tombstone: merged,
        );

    await host.applyRemote('peer', [
      tag('merged'),
      merge('merged'),
      tag('merged-then-deleted'),
      merge('merged-then-deleted'),
      Change(
        collection: tagsCollection,
        entityId: 'merged-then-deleted',
        tombstone: deletedAgain,
      ),
    ]);

    final upload = {
      for (final change in await host.uploadSnapshot().toList())
        change.entityId: change,
    };

    expect(upload['merged']!.fields.keys, [tagMergedIntoField]);
    expect(upload['merged']!.tombstone, merged);
    expect(upload['merged-then-deleted']!.fields, isEmpty,
        reason: 'a later deletion is not the merge the record belongs to');
  });

  test('a deletion landing during the signed-out upload read takes the merge '
      'record with it', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = _BetweenReadsHost(device);
    await host.start();
    device.capture.attach(host);
    final merged = Hlc(device.wall.nowMs, 0, host.deviceNodeId);
    await host.applyRemote('peer', [
      Change(
        collection: tagsCollection,
        entityId: 'garden',
        fields: {tagMergedIntoField: ClockedValue('yard', merged)},
        tombstone: merged,
      ),
    ]);
    host.afterFirstRead = () => host.applyRemote('peer', [
          Change(
            collection: tagsCollection,
            entityId: 'garden',
            tombstone: Hlc(device.wall.nowMs + 1, 0, 'f' * 32),
          ),
        ]);

    final changes = await host.visibleChangesStampedByDeviceAfter(0);

    expect([for (final change in changes) ...change.fields.keys], isEmpty);
  });

  group('what the device holds now for a set of changes', () {
    Change write(String id, Map<String, (Object?, Hlc)> fields, {Hlc? tombstone}) =>
        Change(
          collection: _probeCollection,
          entityId: id,
          fields: {
            for (final MapEntry(:key, value: (value, clock)) in fields.entries)
              key: ClockedValue(value, clock),
          },
          tombstone: tombstone,
        );

    Future<SyncHostService> open() async {
      final device = HostDevice.open('a');
      addTearDown(device.close);
      return device.startHost();
    }

    Future<Change> current(SyncHost host, Change change) async =>
        (await host.currentValues([change])).single;

    test('a creation whose entity was deleted is the deletion and no field', () async {
      final host = await open();
      final created = host.mintClock();
      final deletion = host.mintClock();
      final creation = write('deleted', {'title': ('Secret', created)});
      await host.applyRemote('peer', [creation]);
      await host.applyRemote('peer', [write('deleted', {}, tombstone: deletion)]);

      final now = await current(host, creation);

      expect(now.fields, isEmpty);
      expect(now.tombstone, deletion);
    });

    test('an overwritten field has the newer value, and no field is added', () async {
      final host = await open();
      final older = host.mintClock();
      final newer = host.mintClock();
      final creation = write('edited', {'title': ('Old', older)});
      await host.applyRemote('peer', [creation]);
      await host.applyRemote('peer', [
        write('edited', {'title': ('New', newer), 'notes': ('Added', newer)}),
      ]);

      final now = await current(host, creation);

      expect(now.fields, {'title': ClockedValue('New', newer)});
      expect(now.tombstone, isNull);
    });

    test('a deleted then edited entity: an old change loses its hidden fields, '
        'and the later edit is unchanged', () async {
      final host = await open();
      final older = host.mintClock();
      final deletion = host.mintClock();
      final newer = host.mintClock();
      final creation = write('revived', {'title': ('Secret', older), 'notes': ('Hidden', older)});
      final edit = write('revived', {'notes': ('Later', newer)});
      await host.applyRemote('peer', [creation]);
      await host.applyRemote('peer', [write('revived', {}, tombstone: deletion)]);
      await host.applyRemote('peer', [edit]);

      final [oldNow, editNow] = await host.currentValues([creation, edit]);

      expect(oldNow.fields, {'notes': ClockedValue('Later', newer)});
      expect(oldNow.tombstone, deletion);
      expect(editNow.fields, edit.fields);
      expect(editNow.tombstone, isNull);
    });

    test('a deletion with identity fields at its own clock is unchanged', () async {
      final host = await open();
      final older = host.mintClock();
      final deletion = host.mintClock();
      await host.applyRemote('peer', [write('link', {'todo_id': ('outcome', older)})]);
      final removal =
          write('link', {'todo_id': ('outcome', deletion)}, tombstone: deletion);
      await host.applyRemote('peer', [removal]);

      final now = await current(host, removal);

      expect(now.fields, removal.fields);
      expect(now.tombstone, deletion);
    });

    test('a preference merged by greatest timestamp keeps the merged value', () async {
      final host = await open();
      Change preference(Hlc clock, {String? value, bool deletes = false}) => Change(
            collection: userPreferencesCollection,
            entityId: 'preference-1',
            fields: {
              'key': ClockedValue('planning_snoozed_until', clock),
              if (value != null) 'value': ClockedValue(value, clock),
            },
            tombstone: deletes ? clock : null,
          );
      final high = preference(host.mintClock(), value: '"2026-01-03T00:00:00Z"');
      await host.applyRemote('peer', [high]);
      await host.applyRemote('peer', [preference(host.mintClock(), deletes: true)]);
      final low = preference(host.mintClock(), value: '"2026-01-02T00:00:00Z"');
      await host.applyRemote('peer', [low]);

      final now = await current(host, low);

      expect(now.fields['value']!.value, '"2026-01-03T00:00:00Z"');
    });

    test('an entity the host does not hold is unchanged', () async {
      final host = await open();
      final change = write('unknown', {'title': ('Only here', host.mintClock())});

      final now = await current(host, change);

      expect(now.fields, change.fields);
      expect(now.tombstone, isNull);
    });

    test('a deletion still waiting to be merged is merged first', () async {
      final device = HostDevice.open('a');
      addTearDown(device.close);
      final host = await device.startHost();
      final dao = device.domain.todoDao;
      const id = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
      await dao.insertOutcome(id: id, title: 'Pawn the heirloom', userId: 'host-user');
      await host.drain();
      final creation = await host.mergedEntity(todosCollection, id);
      await device.sync.customStatement(
          'CREATE TRIGGER merge_refused BEFORE INSERT ON row_tombstones '
          "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
      device.wall.advance();
      await dao.deleteOutcome(id);
      expect(await device.domain.customSelect('SELECT id FROM pending_changes').get(),
          isNotEmpty);
      await expectLater(host.currentValues([creation]), throwsA(anything),
          reason: 'a read that could not merge what is waiting fails');
      await device.sync.customStatement('DROP TRIGGER merge_refused');

      final now = await current(host, creation);

      expect(now.fields, isEmpty);
      expect(now.tombstone, isNotNull);
    });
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
