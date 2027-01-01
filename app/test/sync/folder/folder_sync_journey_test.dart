/// The op-log folder plugin, end to end, with no server.
///
/// Two or three real devices — both stores, real DAOs, real host, real signing —
/// sharing one real temporary directory. One group per acceptance criterion.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_health.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/op_payload.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_health_detail.dart';

import '../harness/reduced_state.dart';
import '../host/host_harness.dart';
import '../host/pre_host_rows.dart';
import 'folder_harness.dart';

const String _userId = 'folder-journey-user';
const String _outcomeA = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
const String _outcomeB = '4a3e2d5f-6b7c-4d9e-8f01-2b3c4d5e6f70';
const String _outcomeC = '5b4f3e60-7c8d-4eaf-9012-3c4d5e6f7081';

Future<List<Map<String, Object?>>> _todoRows(HostDevice device) async {
  final rows = await device.domain
      .customSelect('SELECT id, title, notes, energy_level FROM todos ORDER BY id')
      .get();
  return [for (final row in rows) row.data];
}

Future<List<IntegrityAlarmRow>> _alarms(FolderDevice device) =>
    device.device.sync.select(device.device.sync.integrityAlarms).get();

Future<({Directory directory, FolderDevice a, FolderDevice b})> _pair() async {
  final directory = Directory.systemTemp.createTempSync('folder-sync-');
  addTearDown(() => directory.deleteSync(recursive: true));
  final a = await FolderDevice.open('a', directory);
  addTearDown(a.close);
  final b = await FolderDevice.open('b', directory);
  addTearDown(b.close);
  await a.bind();
  await b.bind();
  await a.pairWith(b);
  await b.pairWith(a);
  await a.attach();
  await b.attach();
  return (directory: directory, a: a, b: b);
}

Future<void> _exchange(FolderDevice a, FolderDevice b) async {
  await propagate(a, b);
  await propagate(b, a);
  await propagate(a, b);
}

const String _stuckCapture = '6c5a4f71-8d9e-4fb0-a123-4d5e6f708192';

/// A Capture typed before #1597: in the domain store and never reported. The
/// DAO reports every insert, so it can no longer make one.
Future<void> _insertStuck(HostDevice device) => device.domain.customInsert(
      'INSERT INTO captures (id, title, user_id, created_at) '
      "VALUES (?, 'Buy milk', ?, '2026-01-01T10:00:00.000Z')",
      variables: [
        const Variable<String>(_stuckCapture),
        const Variable<String>(_userId),
      ],
    );

Future<List<String>> _inboxTitles(FolderDevice device) async => [
      for (final capture in await device.device.domain.captureDao.watchInbox().first)
        capture.title,
    ];

/// The next launch of [device], with folder sync already on: its plugin is
/// detached keeping the cursor, and a new host attaches it again.
Future<void> _relaunch(FolderDevice device) async {
  await device.host.detach(opLogFolderPluginId);
  final host = await device.device.startHost();
  addTearDown(() => host.detach(opLogFolderPluginId));
  await host.attach(device.buildPlugin());
  await host.deliverAll();
}

void main() {
  group('what was deleted is not uploaded', () {
    test('turning folder sync on writes none of the text of what was deleted', () async {
      final directory = Directory.systemTemp.createTempSync('folder-sync-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final a = await FolderDevice.open('a', directory);
      addTearDown(a.close);
      final dao = a.device.domain;
      await dao.todoDao.insertOutcome(
          id: _outcomeA, title: 'Pawn the heirloom', notes: 'combination 4471', userId: _userId);
      final tagId = await dao.tagDao.findOrCreateTag('secret-errand', 'context', _userId);
      await dao.tagDao.assignTag(_outcomeA, tagId, _userId);
      a.device.wall.advance();
      await dao.todoDao.deleteOutcome(_outcomeA);
      await dao.tagDao.deleteTag(tagId);

      await a.bind();
      await a.attach();
      await a.host.deliverAll();

      final written = snapshotOps(directory).values.map(latin1.decode).join();
      expect(written, contains(_outcomeA), reason: 'the deletion itself is uploaded');
      expect(written, isNot(contains('Pawn the heirloom')));
      expect(written, isNot(contains('combination 4471')));
      expect(written, isNot(contains('secret-errand')));
    });

    test('a deletion still waiting to be merged is merged before the first upload', () async {
      final directory = Directory.systemTemp.createTempSync('folder-sync-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final a = await FolderDevice.open('a', directory);
      addTearDown(a.close);
      final dao = a.device.domain.todoDao;
      await dao.insertOutcome(id: _outcomeA, title: 'Pawn the heirloom', userId: _userId);
      await a.device.sync.customStatement(
          'CREATE TRIGGER merge_refused BEFORE INSERT ON row_tombstones '
          "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
      a.device.wall.advance();
      await dao.deleteOutcome(_outcomeA);
      expect(await a.device.domain.customSelect('SELECT id FROM pending_changes').get(),
          isNotEmpty);
      await a.device.sync.customStatement('DROP TRIGGER merge_refused');

      await a.bind();
      await a.attach();
      await a.host.deliverAll();

      final written = snapshotOps(directory).values.map(latin1.decode).join();
      expect(written, contains(_outcomeA), reason: 'the deletion itself is uploaded');
      expect(written, isNot(contains('Pawn the heirloom')));
    });

    test('an item deleted and then edited uploads none of the values older than the deletion',
        () async {
      final directory = Directory.systemTemp.createTempSync('folder-sync-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final a = await FolderDevice.open('a', directory);
      addTearDown(a.close);
      final dao = a.device.domain.todoDao;
      await dao.insertOutcome(
          id: _outcomeA, title: 'Pawn the heirloom', notes: 'combination 4471', userId: _userId);
      a.device.wall.advance();
      await dao.deleteOutcome(_outcomeA);
      a.device.wall.advance();
      // A screen still showing the deleted Outcome writes another field.
      await dao.updateFields(_outcomeA, energyLevel: 'low');

      await a.bind();
      await a.attach();
      await a.host.deliverAll();

      final written = snapshotOps(directory).values.map(latin1.decode).join();
      expect(written, contains('energy_level'), reason: 'the later edit is uploaded');
      expect(written, isNot(contains('Pawn the heirloom')));
      expect(written, isNot(contains('combination 4471')));
    });

    test('a peer that holds the older values converges for a deletion and a later edit',
        () async {
      final (:directory, :a, :b) = await _pair();
      final dao = a.device.domain.todoDao;
      await dao.insertOutcome(
          id: _outcomeA, title: 'Deleted then edited', notes: 'old notes', userId: _userId);
      await _exchange(a, b);
      expect(await _todoRows(b.device), hasLength(1));

      await a.host.detach(opLogFolderPluginId, forgetCursor: true);
      await a.setup.unbind(a.folderId);
      a.device.wall.advance();
      await dao.deleteOutcome(_outcomeA);
      a.device.wall.advance();
      await dao.updateFields(_outcomeA, energyLevel: 'low');
      await a.bind();
      await a.attach();
      await _exchange(a, b);

      expect(await _todoRows(a.device), isEmpty);
      expect(await _todoRows(b.device), isEmpty);
      expect(await canonicalReducedState(b.device.sync),
          await canonicalReducedState(a.device.sync));
      expect(await _alarms(b), isEmpty);
    });

    test('a peer that already holds them still applies the deletions', () async {
      final (:directory, :a, :b) = await _pair();
      final dao = a.device.domain;
      await dao.todoDao.insertOutcome(id: _outcomeA, title: 'To delete', userId: _userId);
      await dao.todoDao.insertOutcome(id: _outcomeB, title: 'To unlabel', userId: _userId);
      final tagId = await dao.tagDao.findOrCreateTag('errand', 'context', _userId);
      await dao.tagDao.assignTag(_outcomeA, tagId, _userId);
      await dao.tagDao.assignTag(_outcomeB, tagId, _userId);
      await _exchange(a, b);
      Future<List<Object?>> linked() async => [
            for (final row in await b.device.domain
                .customSelect('SELECT todo_id FROM todo_tags ORDER BY todo_id')
                .get())
              row.data['todo_id'],
          ];
      expect(await linked(), [_outcomeA, _outcomeB]);

      // A turns folder sync off, deletes, and turns it on again: what it
      // uploads then is its merged state.
      await a.host.detach(opLogFolderPluginId, forgetCursor: true);
      await a.setup.unbind(a.folderId);
      a.device.wall.advance();
      await dao.todoDao.deleteOutcome(_outcomeA);
      await dao.capturing(() => dao.tagDao.unassignTag(_outcomeB, tagId));
      await a.bind();
      await a.attach();
      await _exchange(a, b);

      expect([for (final row in await _todoRows(b.device)) row['id']], [_outcomeB]);
      expect(await linked(), isEmpty);
      expect(await canonicalReducedState(b.device.sync),
          await canonicalReducedState(a.device.sync));
      expect(await _alarms(b), isEmpty);
    });
  });

  group('criterion 2: two devices converge with no server running', () {
    test('creates, concurrent edits, a deletion and a non-LWW preference', () async {
      final (:directory, :a, :b) = await _pair();

      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await b.device.domain.todoDao
          .insertOutcome(id: _outcomeB, title: 'From B', userId: _userId);
      await _exchange(a, b);
      expect(await _todoRows(b.device), await _todoRows(a.device));
      expect((await _todoRows(a.device)).length, 2);

      a.device.wall.advance();
      await a.device.domain.todoDao.updateFields(_outcomeA, notes: 'notes from A');
      b.device.wall.advance();
      await b.device.domain.todoDao.updateFields(_outcomeA, energyLevel: 'high');
      a.device.wall.advance(2000);
      await a.device.domain.todoDao.updateFields(_outcomeA, title: 'A title');
      b.device.wall.advance(5000);
      await b.device.domain.todoDao.updateFields(_outcomeA, title: 'B title (later)');
      b.device.wall.advance();
      await b.device.domain.todoDao.deleteOutcome(_outcomeB);
      await a.device.domain.userPreferencesDao
          .set(_userId, 'nudge_snoozed_until', jsonEncode('2026-03-01T00:00:00.000Z'));
      await b.device.domain.userPreferencesDao
          .set(_userId, 'nudge_snoozed_until', jsonEncode('2026-02-01T00:00:00.000Z'));
      await _exchange(a, b);

      expect(await canonicalReducedState(b.device.sync),
          await canonicalReducedState(a.device.sync));
      expect(await _todoRows(b.device), await _todoRows(a.device));
      final rows = await _todoRows(a.device);
      expect(rows.single['id'], _outcomeA);
      expect(rows.single['title'], 'B title (later)');
      expect(rows.single['notes'], 'notes from A');
      expect(rows.single['energy_level'], 'high');
      expect(await canonicalReducedState(a.device.sync), contains('2026-03-01'));
      expect(await _alarms(a), isEmpty);
      expect(await _alarms(b), isEmpty);
    });

    test('rows that existed before folder sync was turned on reach the other device',
        () async {
      final directory = Directory.systemTemp.createTempSync('folder-sync-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final deviceA = HostDevice.open('a');
      addTearDown(deviceA.close);
      await writeRowInEveryCollection(deviceA.domain);
      final a = await FolderDevice.open('a', directory, existing: deviceA);
      final b = await FolderDevice.open('b', directory);
      addTearDown(b.close);
      await a.bind();
      await b.bind();
      await a.pairWith(b);
      await b.pairWith(a);
      await a.attach();
      await b.attach();

      await _exchange(a, b);
      expect(await _todoRows(b.device), await _todoRows(a.device));
      expect((await _todoRows(b.device)).single['id'], preHostOutcomeId);
      // Every pre-existing entity whose id the op format can carry (a canonical
      // UUID) reaches B with the same clocks; the fixture's few plain-string ids
      // are refused at the author, as no receiver would apply them.
      final carried = preHostEntityIdByCollection.entries
          .where((entry) => isCanonicalUuid(entry.value))
          .toList();
      expect(carried.length, greaterThan(5));
      for (final entry in carried) {
        final onA = await a.device.sync.customSelect(
            'SELECT field, value_json FROM reduced_fields WHERE collection = ? AND entity_id = ? ORDER BY field',
            variables: [Variable<String>(entry.key), Variable<String>(entry.value)]).get();
        final onB = await b.device.sync.customSelect(
            'SELECT field, value_json FROM reduced_fields WHERE collection = ? AND entity_id = ? ORDER BY field',
            variables: [Variable<String>(entry.key), Variable<String>(entry.value)]).get();
        expect(onA, isNotEmpty, reason: '${entry.key} is seeded on A');
        expect([for (final row in onB) row.data], [for (final row in onA) row.data],
            reason: '${entry.key} converged');
      }
    });

    test('a third device that joins later converges from the files alone', () async {
      final (:directory, :a, :b) = await _pair();
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await b.device.domain.todoDao
          .insertOutcome(id: _outcomeB, title: 'From B', userId: _userId);
      await _exchange(a, b);

      final c = await FolderDevice.open('c', directory);
      addTearDown(c.close);
      await c.bind();
      await a.pairWith(c);
      await b.pairWith(c);
      await c.pairWith(a);
      await c.pairWith(b);
      await c.attach();

      expect(await _todoRows(c.device), await _todoRows(a.device));
      expect(await canonicalReducedState(c.device.sync),
          await canonicalReducedState(a.device.sync));
    });
  });

  group('criterion 1: every file has exactly one writing device', () {
    test('records are signed by the directory they sit in, and a peer never writes '
        "into another's files", () async {
      final (:directory, :a, :b) = await _pair();
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await _exchange(a, b);
      final before = snapshotOps(directory, member: a.memberId);
      expect(before, isNotEmpty);

      b.device.wall.advance();
      await b.device.domain.todoDao.updateFields(_outcomeA, notes: 'from B');
      await _exchange(a, b);

      expect(snapshotOps(directory, member: a.memberId), before,
          reason: "B's activity leaves A's files byte for byte as they were");
      for (final device in [a, b]) {
        final member = MemberFile.parse(File(
                '${directory.path}/ops/${device.memberId}/$memberFileName')
            .readAsBytesSync());
        final envelopes = envelopesOf(directory, device.memberId);
        expect(envelopes, isNotEmpty);
        for (final envelope in envelopes) {
          expect(headerOf(envelope).authorMemberId, device.memberId);
          await verifyEnvelope(envelope, member.signPublicKey);
        }
      }
    });
  });

  group('criterion 3: a segment truncated mid-record', () {
    test('is read up to its last complete record and the rest follows when it arrives',
        () async {
      final (:directory, :a, :b) = await _pair();
      for (var index = 0; index < 3; index++) {
        a.device.wall.advance();
        await a.device.domain.todoDao.insertOutcome(
          id: const [_outcomeA, _outcomeB, _outcomeC][index],
          title: 'Outcome $index',
          userId: _userId,
        );
      }
      await a.host.deliverAll();
      final segment = File('${directory.path}/ops/${a.memberId}/000001.log');
      final whole = segment.readAsBytesSync();
      final records = readRecords(whole);
      expect(records.length, greaterThanOrEqualTo(3));
      final lastStart = records[records.length - 2].endOffset;
      segment.writeAsBytesSync(Uint8List.sublistView(whole, 0, lastStart + 10));

      await b.plugin!.scan();
      await b.host.deliverAll();
      expect((await _todoRows(b.device)).length, lessThan(3));
      expect(await _alarms(b), isEmpty, reason: 'a partial record is not yet arrived');
      final peer = await (b.device.sync.select(b.device.sync.folderPeers)).getSingle();
      expect(peer.cursorOffsetBytes, lastStart);

      segment.writeAsBytesSync(whole);
      await b.plugin!.scan();
      expect(await _todoRows(b.device), await _todoRows(a.device));
      expect(await _alarms(b), isEmpty);
    });
  });

  group('criterion 4: a rolled-back segment raises an integrity alarm', () {
    test('and the alarm resolves when the file is whole again', () async {
      final (:directory, :a, :b) = await _pair();
      for (var index = 0; index < 2; index++) {
        a.device.wall.advance();
        await a.device.domain.todoDao.insertOutcome(
          id: const [_outcomeA, _outcomeB][index],
          title: 'Outcome $index',
          userId: _userId,
        );
      }
      await propagate(a, b);
      final segment = File('${directory.path}/ops/${a.memberId}/000001.log');
      final whole = segment.readAsBytesSync();
      final records = readRecords(whole);
      final stateBefore = await canonicalReducedState(b.device.sync);

      segment.writeAsBytesSync(Uint8List.sublistView(whole, 0, records.first.endOffset));
      await b.plugin!.scan();
      var alarms = await _alarms(b);
      expect(alarms.where((row) => row.resolvedAt == null).map((row) => row.kind),
          ['segment_rolled_back']);
      expect(await canonicalReducedState(b.device.sync), stateBefore,
          reason: 'a rolled-back file loses nothing already merged');

      segment.writeAsBytesSync(whole);
      await b.plugin!.scan();
      alarms = await _alarms(b);
      expect(alarms.single.resolvedAt, isNotNull);
    });
  });

  group('a damaged record\'s alarm', () {
    test('stays while the damage is there and clears once the file is repaired', () async {
      final (:directory, :a, :b) = await _pair();
      for (var index = 0; index < 2; index++) {
        a.device.wall.advance();
        await a.device.domain.todoDao.insertOutcome(
          id: const [_outcomeA, _outcomeB][index],
          title: 'Outcome $index',
          userId: _userId,
        );
      }
      await a.host.deliverAll();
      final segment = File('${directory.path}/ops/${a.memberId}/000001.log');
      final whole = segment.readAsBytesSync();
      final envelopes = [for (final record in readRecords(whole)) record.envelope];
      final damaged = Uint8List.fromList(envelopes.last)..[envelopes.last.length - 1] ^= 1;
      segment.writeAsBytesSync([
        for (final envelope in envelopes.take(envelopes.length - 1)) ...encodeRecord(envelope),
        ...encodeRecord(damaged),
      ]);
      Future<List<String>> openKinds() async =>
          [for (final row in await _alarms(b)) if (row.resolvedAt == null) row.kind];

      await b.plugin!.scan();
      expect(await openKinds(), ['signature_invalid']);
      await b.plugin!.scan();
      expect(await openKinds(), ['signature_invalid']);

      segment.writeAsBytesSync(whole);
      await b.plugin!.scan();
      await b.host.deliverAll();

      expect(await openKinds(), isEmpty);
      final health = folderHealthOf(await readFolderSyncRows(b.device.sync, b.folderId));
      expect(health.unresolvedAlarmCount, 0);
      expect(await _todoRows(b.device), await _todoRows(a.device));
    });
  });

  group('the alarm about bytes this device did not write', () {
    test('stays while they are there and clears once the file is repaired', () async {
      final (:directory, :a, :b) = await _pair();
      Future<void> addOnA(String id) async {
        a.device.wall.advance();
        await a.device.domain.todoDao.insertOutcome(id: id, title: id, userId: _userId);
        await a.host.deliverAll();
      }

      await addOnA(_outcomeA);
      final segment = File('${directory.path}/ops/${a.memberId}/000001.log');
      final good = segment.readAsBytesSync();
      final foreign = Uint8List.fromList([...good, 1, 2, 3]);
      segment.writeAsBytesSync(foreign);
      Future<List<String>> openKinds() async =>
          [for (final row in await _alarms(a)) if (row.resolvedAt == null) row.kind];

      await addOnA(_outcomeB);
      expect(await openKinds(), ['author_chain_rewrite']);
      expect(segment.readAsBytesSync(), foreign);

      await a.plugin!.scan();
      expect(await openKinds(), ['author_chain_rewrite']);
      expect(segment.readAsBytesSync(), foreign);

      segment.writeAsBytesSync(good);
      await a.plugin!.scan();

      expect(await openKinds(), isEmpty);
      final health = folderHealthOf(await readFolderSyncRows(a.device.sync, a.folderId));
      expect(health.unresolvedAlarmCount, 0);
      expect(health.pendingOpCount, 0);
      await _exchange(a, b);
      expect(await _todoRows(b.device), await _todoRows(a.device));
    });
  });

  group('criterion 5: delivering the same changes twice writes one copy', () {
    test('a redelivered batch and a restarted plugin add no records', () async {
      final (:directory, :a, :b) = await _pair();
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await a.host.deliverAll();
      final before = envelopesOf(directory, a.memberId);

      final stored = await a.device.sync
          .customSelect('SELECT last_enqueued_sequence AS s FROM folder_sync_bindings')
          .getSingle();
      final sequence = stored.read<int>('s');
      final replay = [
        SequencedChange(
          sequence,
          Change(
            collection: 'todos',
            entityId: _outcomeA,
            fields: {
              'title': ClockedValue(
                  'From A', a.host.mintClock()),
            },
          ),
        ),
      ];
      expect(await a.plugin!.deliver(replay), sequence);
      expect(await a.plugin!.deliver(replay), sequence);
      await a.host.detach('op-log-folder');
      await a.attach();
      await a.host.deliverAll();

      final after = envelopesOf(directory, a.memberId);
      expect(after.length, before.length);
      final opIds = {for (final envelope in after) headerOf(envelope).opId};
      expect(opIds.length, after.length);
    });

    test('the author chain is unbroken across segments', () async {
      final directory = Directory.systemTemp.createTempSync('folder-sync-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final a = await FolderDevice.open('a', directory);
      addTearDown(a.close);
      final b = await FolderDevice.open('b', directory);
      addTearDown(b.close);
      await a.bind();
      await b.bind();
      await a.pairWith(b);
      await b.pairWith(a);
      await a.attach(rollBytes: 1);
      await b.attach();

      for (var index = 0; index < 3; index++) {
        a.device.wall.advance();
        await a.device.domain.todoDao.insertOutcome(
          id: const [_outcomeA, _outcomeB, _outcomeC][index],
          title: 'Outcome $index',
          userId: _userId,
        );
        await a.host.deliverAll();
      }
      final segments = Directory('${directory.path}/ops/${a.memberId}')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.log'))
          .toList();
      expect(segments.length, greaterThan(1), reason: 'one record per segment at 1 byte');

      await b.plugin!.scan();
      await b.host.deliverAll();
      expect(await _todoRows(b.device), await _todoRows(a.device));
      expect(await _alarms(b), isEmpty);
    });
  });

  group('restarting from the stored cursors', () {
    test('a device that is attached again continues where it stopped, with no duplicate', () async {
      final (:directory, :a, :b) = await _pair();
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await _exchange(a, b);
      final recordsBefore = envelopesOf(directory, a.memberId).length;

      // B is turned off and on again: the host cursor, the author state and the
      // read cursor are all in the database, so nothing is redone.
      // B's own files are compared byte for byte: a duplicate record, or a
      // received snapshot exported again, would change them.
      List<List<int>> bFilesNow() => [
            for (final envelope in envelopesOf(directory, b.memberId)) envelope.toList(),
          ];
      final bFilesBefore = bFilesNow();
      await b.host.detach('op-log-folder');
      await b.attach();
      await _exchange(a, b);
      expect(bFilesNow(), bFilesBefore);

      a.device.wall.advance();
      await a.device.domain.todoDao.updateFields(_outcomeA, notes: 'after the restart');
      await _exchange(a, b);
      expect(await _todoRows(b.device), await _todoRows(a.device));
      expect(envelopesOf(directory, a.memberId).length, recordsBefore + 1);
      expect(await _alarms(b), isEmpty);
    });
  });

  group('the folder holds no secrets', () {
    test('no file carries the signing seed', () async {
      final (:directory, :a, :b) = await _pair();
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await _exchange(a, b);
      for (final device in [a, b]) {
        final seed = (await readFolderKeys(device.keyStore, device.folderId))!.signSeed;
        final encoded = base64Encode(seed);
        final hex = seed.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
        var scanned = 0;
        for (final entity in directory.listSync(recursive: true)) {
          if (entity is! File) continue;
          scanned += 1;
          final bytes = entity.readAsBytesSync();
          final text = String.fromCharCodes(bytes);
          expect(text, isNot(contains(encoded)), reason: entity.path);
          expect(text, isNot(contains(hex)), reason: entity.path);
          expect(_containsSubsequence(bytes, seed), isFalse, reason: entity.path);
        }
        expect(scanned, greaterThanOrEqualTo(4), reason: 'folder.json, two member.json, segments');
      }
    });
  });

  group('a change the merge refuses', () {
    test('is quarantined once, under the reason the merge refused it for, and the '
        'cursor moves only after the row is written', () async {
      final (:directory, :a, :b) = await _pair();

      // No writer in the app can author this change — capture runs the same merge
      // guard — so it goes straight into A's change sequence, as a build that did
      // not check would leave it for the folder to carry.
      const refusedEntityId = '6c5a4f71-8d9e-4fab-a123-4d5e6f708192';
      await a.device.sync.customStatement(
        'INSERT INTO change_sequence (change_id, source, change_json) VALUES (?, ?, ?)',
        [
          'merge-refused',
          'local',
          jsonEncode(Change(
            collection: 'user_preferences',
            entityId: refusedEntityId,
            fields: {
              'value': ClockedValue(
                  jsonEncode('2026-03-01T00:00:00.000Z'), a.host.mintClock()),
            },
          ).toJson()),
        ],
      );
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);

      Future<List<QuarantineRow>> quarantined() =>
          b.device.sync.select(b.device.sync.quarantinedOps).get();
      Future<FolderPeerRow> cursorForA() =>
          b.device.sync.select(b.device.sync.folderPeers).getSingle();

      // The row cannot be written: nothing is recorded, and the cursor stays
      // where it was, so the refusal is read again.
      final before = await cursorForA();
      await b.device.sync.customStatement(
        "CREATE TRIGGER merge_refused BEFORE INSERT ON quarantined_ops "
        "BEGIN SELECT RAISE(ABORT, 'interrupted'); END",
      );
      await propagate(a, b);
      expect(await quarantined(), isEmpty);
      final unmoved = await cursorForA();
      expect(unmoved.cursorSegment, before.cursorSegment);
      expect(unmoved.cursorOffsetBytes, before.cursorOffsetBytes);
      expect(unmoved.headAuthorSeq, before.headAuthorSeq);
      expect(unmoved.headEnvelopeHash, before.headEnvelopeHash);

      // The row can be written: it is recorded under the merge's own reason, with
      // the bytes that carried it, and the cursor moves only after that.
      await b.device.sync.customStatement('DROP TRIGGER merge_refused');
      await b.plugin!.scan();
      final rows = await quarantined();
      expect(rows, hasLength(1));
      final row = rows.single;
      expect(row.reason, 'preference_value_without_key');
      expect(row.detail, isNot('The sync host refused this change.'));
      expect(row.detail, contains(refusedEntityId));
      expect(row.authorMemberId, a.memberId);
      final header = OpHeader.parse(row.envelope);
      expect(row.authorSeq, header.authorSeq);
      final payload = OpPayload.decode(parseBody(splitEnvelope(row.envelope).body));
      expect(payload.collection, 'user_preferences');
      expect(payload.entityId, refusedEntityId);
      expect(payload.fields.keys, ['value']);

      // The rest of the batch applied, and the cursor moved past the refusal.
      expect([for (final todo in await _todoRows(b.device)) todo['id']], [_outcomeA]);
      final moved = await cursorForA();
      expect(moved.cursorOffsetBytes, greaterThan(before.cursorOffsetBytes));
      expect(moved.headAuthorSeq, greaterThan(before.headAuthorSeq));

      // Reading the same records again does not record the refusal twice.
      await (b.device.sync.update(b.device.sync.folderPeers)).write(
        const FolderPeersCompanion(
          cursorOffsetBytes: Value(0),
          headAuthorSeq: Value(0),
          headEnvelopeHash: Value(null),
          cursorFrameHash: Value(null),
        ),
      );
      await b.plugin!.scan();
      expect(await quarantined(), hasLength(1));

      // What the person sees: one refused row, under the reason the merge gave.
      final folderRows = await readFolderSyncRows(b.device.sync, b.folderId);
      final conditions = syncHealthConditionsFor(
        workspaceId: folderRows.folderId,
        alarms: folderRows.alarms,
        refusals: folderRows.refusals,
        offerResolutions: false,
        oversizeSkippedCount: folderRows.oversizeSkippedCount,
      );
      expect(
        [
          for (final condition in conditions)
            if (condition.source == SyncConditionSource.refusedItem) condition.code,
        ],
        ['preference_value_without_key'],
      );
    });
  });

  group('a Capture typed before #1597 and never reported', () {
    test('reaches the other device when folder sync is turned on after the update', () async {
      final directory = Directory.systemTemp.createTempSync('folder-sync-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final device = HostDevice.open('a');
      addTearDown(device.close);
      await (await device.startHost()).ensureMergeStateSeeded();
      await _insertStuck(device);

      final a = await FolderDevice.open('a', directory, existing: device);
      final b = await FolderDevice.open('b', directory);
      addTearDown(b.close);
      await a.bind();
      await b.bind();
      await a.pairWith(b);
      await b.pairWith(a);
      await a.attach();
      await b.attach();
      await _exchange(a, b);

      expect(await _inboxTitles(b), ['Buy milk']);
    });

    test('reaches the other device when folder sync was on before the update', () async {
      final (directory: _, :a, :b) = await _pair();
      await _exchange(a, b);
      await _insertStuck(a.device);

      await _relaunch(a);
      await b.plugin!.scan();
      await b.host.deliverAll();

      expect(await _inboxTitles(b), ['Buy milk']);
    });

    test('keeps a newer title', () async {
      final (directory: _, :a, :b) = await _pair();
      await _exchange(a, b);
      await _insertStuck(a.device);
      a.device.wall.advance();
      await a.device.domain.captureDao.updateFields(_stuckCapture, title: 'Buy oat milk');

      await _relaunch(a);
      await b.plugin!.scan();
      await b.host.deliverAll();

      expect(await _inboxTitles(b), ['Buy oat milk']);
    });
  });

  test('every record is bounded by a checksum the reader enforces', () {
    final record = encodeRecord(Uint8List(minimumEnvelopeBytes));
    final flipped = Uint8List.fromList(record)..[10] ^= 0xff;
    expect(readRecords(record), hasLength(1));
    expect(readRecords(flipped), isEmpty);
  });
}

bool _containsSubsequence(Uint8List haystack, Uint8List needle) {
  for (var start = 0; start + needle.length <= haystack.length; start++) {
    var matches = true;
    for (var i = 0; i < needle.length; i++) {
      if (haystack[start + i] != needle[i]) {
        matches = false;
        break;
      }
    }
    if (matches) return true;
  }
  return false;
}
