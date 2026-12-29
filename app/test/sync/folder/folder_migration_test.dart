/// The sync store's upgrade path, with the op-log folder plugin's tables in it.
///
/// Folder sync adds three tables to the sync store: its binding with this
/// device's author state, the signed records waiting for the file, and the
/// paired devices with their read cursors. The upgrade must add those tables
/// and touch nothing else — a device that already holds a log keeps every byte
/// of it. Nothing is altered, backfilled, moved or dropped.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart' hide isNull;
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/folder/folder_alarms.dart';
import 'package:jeeves/sync/sync_database.dart';

import '../harness/resolution_columns.dart';

const _folderTables = ['folder_sync_bindings', 'folder_pending_appends', 'folder_peers'];

const _folderId = '0b8f2c1e-7a44-4d3e-9f10-5a6b7c8d9e0f';
const _unboundId = '11111111-2222-4333-8444-555555555555';
const _ownMemberId = 'own-member';
const _peerMemberId = 'peer-member';
const _accountMemberId = 'account-member';

void main() {
  test('an upgrade from v22 keeps every row and adds the three empty tables', () async {
    final directory = await Directory.systemTemp.createTemp('folder-migration');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/sync.sqlite');

    final current = SyncDatabase(NativeDatabase(file));
    var currentClosed = false;
    Future<void> closeCurrent() async {
      if (currentClosed) return;
      currentClosed = true;
      await current.close();
    }

    addTearDown(closeCurrent);
    // A row of every kind the upgrade must not touch.
    await current.customStatement(
      "INSERT INTO reduced_fields (collection, entity_id, field, value_json) "
      "VALUES ('todos', 't1', 'title', '\"Ship it\"')",
    );
    await current.customStatement(
      'INSERT INTO field_clocks (collection, entity_id, field, wall_ms, counter, '
      "member_id_hex) VALUES ('todos', 't1', 'title', 5, 0, '${'a' * 32}')",
    );
    await current.customStatement(
      "INSERT INTO row_tombstones (collection, entity_id, wall_ms, counter, member_id_hex) "
      "VALUES ('todos', 't2', 6, 1, '${'b' * 32}')",
    );
    await current.customStatement(
      "INSERT INTO change_sequence (change_id, source, change_json) "
      "VALUES ('c1', 'local', '{\"collection\":\"todos\"}')",
    );
    await current.customStatement(
      "INSERT INTO plugin_cursors (plugin_id, acknowledged_sequence) VALUES ('vault', 7)",
    );
    await current.customStatement(
      "INSERT INTO vault_page_bases (page_path, page_text) VALUES ('a.md', 'hello')",
    );
    for (final table in _folderTables) {
      await current.customStatement('DROP TABLE $table');
    }
    await dropColumnsAddedAfter(current, 22);
    await current.customStatement('PRAGMA user_version = 22');
    await closeCurrent();

    final upgraded = SyncDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final tables = (await upgraded
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
            .get())
        .map((row) => row.read<String>('name'));
    expect(tables, containsAll(_folderTables));
    for (final table in _folderTables) {
      expect(await upgraded.customSelect('SELECT 1 FROM $table').get(), isEmpty, reason: table);
    }

    final field = await upgraded
        .customSelect('SELECT collection, entity_id, field, value_json FROM reduced_fields')
        .get();
    expect(field.single.read<String>('entity_id'), 't1');
    expect(field.single.read<String>('value_json'), '"Ship it"');
    final clock = await upgraded
        .customSelect('SELECT wall_ms, counter, member_id_hex FROM field_clocks')
        .get();
    expect(clock.single.read<int>('wall_ms'), 5);
    expect(clock.single.read<int>('counter'), 0);
    expect(clock.single.read<String>('member_id_hex'), 'a' * 32);
    final tombstone = await upgraded
        .customSelect('SELECT entity_id, wall_ms, counter FROM row_tombstones')
        .get();
    expect(tombstone.single.read<String>('entity_id'), 't2');
    expect(tombstone.single.read<int>('wall_ms'), 6);
    final change = await upgraded
        .customSelect('SELECT change_id, source, change_json FROM change_sequence')
        .get();
    expect(change.single.read<String>('change_id'), 'c1');
    expect(change.single.read<String>('change_json'), '{"collection":"todos"}');
    final cursor = await upgraded
        .customSelect('SELECT plugin_id, acknowledged_sequence FROM plugin_cursors')
        .get();
    expect(cursor.single.read<String>('plugin_id'), 'vault');
    expect(cursor.single.read<int>('acknowledged_sequence'), 7);
    final base =
        await upgraded.customSelect('SELECT page_path, page_text FROM vault_page_bases').get();
    expect(base.single.read<String>('page_text'), 'hello');

    final version = await upgraded.customSelect('PRAGMA user_version').get();
    expect(version.single.read<int>('user_version'), 24);
    expect(SyncDatabase.supportedSchemaVersion, 24);
  });

  test('an upgrade from v23 moves a folder\'s alarms to the folder\'s key and keeps every row',
      () async {
    final directory = await Directory.systemTemp.createTemp('folder-migration');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/sync.sqlite');
    final at = DateTime.utc(2026, 1, 2);
    const kind = IntegrityAlarmKind.segmentRolledBack;

    final current = SyncDatabase(NativeDatabase(file));
    await current.into(current.folderSyncBindings).insert(FolderSyncBindingsCompanion.insert(
          folderId: _folderId,
          folderLocation: '/folder',
          memberId: _ownMemberId,
          deviceLabel: 'Phone',
          isActive: true,
          snapshotEnqueued: true,
          nextAuthorSeq: 1,
          segmentNumber: 1,
          segmentLengthBytes: 0,
          lastEnqueuedSequence: 0,
        ));
    await current.into(current.folderPeers).insert(FolderPeersCompanion.insert(
          folderId: _folderId,
          memberId: _peerMemberId,
          signPublicKey: Uint8List(32),
          deviceLabel: 'Laptop',
          pairedAtMs: 0,
          cursorSegment: 1,
          cursorOffsetBytes: 0,
          headAuthorSeq: 0,
        ));
    Future<void> alarm(String workspaceId, String? authorMemberId, {DateTime? resolvedAt}) =>
        current.into(current.integrityAlarms).insert(IntegrityAlarmsCompanion.insert(
              workspaceId: workspaceId,
              kind: kind.code,
              authorMemberId: Value(authorMemberId),
              detail: 'from $authorMemberId',
              occurrenceCount: 2,
              firstDetectedAt: at,
              lastDetectedAt: at,
              resolvedAt: Value(resolvedAt),
            ));
    await alarm(_folderId, _ownMemberId);
    await alarm(_folderId, _peerMemberId, resolvedAt: at);
    await alarm(_folderId, _accountMemberId);
    await alarm(_folderId, null);
    await alarm(_unboundId, _peerMemberId);
    Future<void> refusal(String workspaceId, String? authorMemberId, int? seq, int byte) =>
        current.into(current.quarantinedOps).insert(QuarantinedOpsCompanion.insert(
              workspaceId: workspaceId,
              reason: 'bad_signature',
              detail: 'from $authorMemberId',
              envelope: Uint8List.fromList([byte]),
              detectedAt: at,
              authorMemberId: Value(authorMemberId),
              seq: Value(seq),
            ));
    await refusal(_folderId, _peerMemberId, null, 1);
    await refusal(_folderId, _accountMemberId, 8, 2);
    await refusal('this-device', null, null, 3);
    final alarmsBefore = await current.select(current.integrityAlarms).get();
    final refusalsBefore = await current.select(current.quarantinedOps).get();
    await current.customStatement('PRAGMA user_version = 23');
    await current.close();

    final upgraded = SyncDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final folderKey = folderAlarmScopeId(_folderId);
    final alarms = await (upgraded.select(upgraded.integrityAlarms)
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    expect(alarms, [
      alarmsBefore[0].copyWith(workspaceId: folderKey),
      alarmsBefore[1].copyWith(workspaceId: folderKey),
      ...alarmsBefore.skip(2),
    ]);
    final refusals = await (upgraded.select(upgraded.quarantinedOps)
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    expect(refusals, [
      refusalsBefore[0].copyWith(workspaceId: folderKey),
      ...refusalsBefore.skip(1),
    ]);

    // The folder carries on with the moved row rather than raising a second one.
    final folder = FolderAlarms(database: upgraded, folderId: _folderId, nowMs: () => 0);
    await folder.raise(kind, authorMemberId: _ownMemberId, detail: 'again');
    final raised = await upgraded.select(upgraded.integrityAlarms).get();
    expect(raised, hasLength(alarmsBefore.length));
    expect(raised.singleWhere((row) => row.id == alarmsBefore[0].id).occurrenceCount, 3);
    await folder.resolve(kind, _ownMemberId);
    expect(await folder.isRaised(kind, _ownMemberId), isFalse);
  });
}
