/// The sync store's upgrade path, with the pending key adoption in it.
///
/// v19 added one table: `pending_key_adoptions`, the record of an enrolment
/// that stopped before it adopted a Workspace's epoch keys (#993). The upgrade
/// must add that table and touch nothing else — a device that already holds a
/// log keeps every byte of it.
///
/// The test upgrades a real store on disk: it is opened at the current version,
/// taken back to the previous one, and opened again. What the upgrade must not
/// lose is checked row by row.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/sync_database.dart';

import 'harness/resolution_columns.dart';

void main() {
  test('an upgrade from the previous version keeps every row and adds the '
      'table', () async {
    final directory = await Directory.systemTemp.createTemp('adoption-migration');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/sync.sqlite');

    // A store at the current version, holding a row of every kind the upgrade
    // must not touch: a cursor, a sequence entry, a reduced field with its
    // clock, and a tombstone.
    final current = SyncDatabase(NativeDatabase(file));
    // The store is closed here, and again by the teardown if an assertion
    // fails before that — but only once: the file is reopened below.
    var currentClosed = false;
    Future<void> closeCurrent() async {
      if (currentClosed) return;
      currentClosed = true;
      await current.close();
    }

    addTearDown(closeCurrent);
    await current.customStatement(
      'INSERT INTO plugin_cursors (plugin_id, acknowledged_sequence) VALUES (?, ?)',
      ['vault', 7],
    );
    await current.customStatement(
      'INSERT INTO change_sequence (change_id, source, change_json) VALUES (?, ?, ?)',
      ['change-1', 'local', '{"collection":"todos"}'],
    );
    await current.customStatement(
      'INSERT INTO reduced_fields (collection, entity_id, field, value_json) '
      'VALUES (?, ?, ?, ?)',
      ['todos', 'outcome-1', 'title', '"Ship it"'],
    );
    await current.customStatement(
      'INSERT INTO field_clocks (collection, entity_id, field, wall_ms, counter, '
      'member_id_hex) VALUES (?, ?, ?, ?, ?, ?)',
      ['todos', 'outcome-1', 'title', 1700000000000, 1, 'aabb'],
    );
    await current.customStatement(
      'INSERT INTO row_tombstones (collection, entity_id, wall_ms, counter, '
      'member_id_hex) VALUES (?, ?, ?, ?, ?)',
      ['todos', 'outcome-2', 1700000000000, 1, 'aabb'],
    );

    // The store as a device that has not upgraded yet: the previous version,
    // without the pending-adoption table and without the columns a later
    // version brought.
    //
    // The version is set back after the store is opened, so the downgrade is
    // never read as an upgrade in progress. The helper is what keeps this
    // fixture honest as the ladder grows: it takes away every column a later
    // version added, so the upgrade below meets a store that never had them.
    await dropColumnsAddedAfter(current, 18);
    await current.customStatement('PRAGMA user_version = 18');
    await closeCurrent();

    final upgraded = SyncDatabase(NativeDatabase(file));
    var upgradedClosed = false;
    Future<void> closeUpgraded() async {
      if (upgradedClosed) return;
      upgradedClosed = true;
      await upgraded.close();
    }

    addTearDown(closeUpgraded);
    // The first query opens the store and runs the upgrade.
    await upgraded.customSelect('SELECT 1').get();

    // The table is there.
    final tables = await upgraded.customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'pending_key_adoptions'",
    ).get();
    expect(tables, hasLength(1), reason: 'the upgrade adds the table');

    // And it is empty: a device that predates the record had no unfinished
    // adoption to record, and the upgrade decides nothing.
    final pending = await upgraded.customSelect(
      'SELECT * FROM pending_key_adoptions',
    ).get();
    expect(pending, isEmpty);

    // Every row is still there, unchanged.
    final cursors = await upgraded.customSelect(
      'SELECT plugin_id, acknowledged_sequence FROM plugin_cursors',
    ).get();
    expect(cursors, hasLength(1));
    expect(cursors.single.read<String>('plugin_id'), 'vault');
    expect(cursors.single.read<int>('acknowledged_sequence'), 7);

    final sequence = await upgraded.customSelect(
      'SELECT change_id, source, change_json FROM change_sequence',
    ).get();
    expect(sequence, hasLength(1));
    expect(sequence.single.read<String>('change_id'), 'change-1');
    expect(sequence.single.read<String>('source'), 'local');
    expect(sequence.single.read<String>('change_json'), '{"collection":"todos"}');

    final fields = await upgraded.customSelect(
      'SELECT collection, entity_id, field, value_json FROM reduced_fields',
    ).get();
    expect(fields, hasLength(1));
    expect(fields.single.read<String>('value_json'), '"Ship it"');

    final clocks = await upgraded.customSelect(
      'SELECT collection, entity_id, field, wall_ms, counter, member_id_hex '
      'FROM field_clocks',
    ).get();
    expect(clocks, hasLength(1));
    expect(clocks.single.read<int>('wall_ms'), 1700000000000);
    expect(clocks.single.read<int>('counter'), 1);
    expect(clocks.single.read<String>('member_id_hex'), 'aabb');

    final tombstones = await upgraded.customSelect(
      'SELECT collection, entity_id FROM row_tombstones',
    ).get();
    expect(tombstones, hasLength(1));
    expect(tombstones.single.read<String>('entity_id'), 'outcome-2');

    // And the store is at the current version now. The version is named by
    // the store itself, so the assertion says "the upgrade ran to the tip
    // this build supports" and stays true as the tip moves on.
    final version = await upgraded.customSelect('PRAGMA user_version').get();
    expect(
      version.single.read<int>('user_version'),
      SyncDatabase.supportedSchemaVersion,
    );

    await closeUpgraded();
  });

  test('an upgrade from the previous version names the device key a pending '
      'adoption belongs to', () async {
    final directory =
        await Directory.systemTemp.createTemp('adoption-migration-v22');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/sync.sqlite');

    // A device whose enrolment stopped before it adopted a Workspace's epoch
    // keys: the record is there, and it names no device key, because the
    // column that says which key did not exist yet.
    final current = SyncDatabase(NativeDatabase(file));
    await current.customStatement(
      'INSERT INTO pending_key_adoptions (workspace_id, user_id) VALUES (?, ?)',
      ['11111111-2222-4333-8444-555555555555', 'a-user'],
    );
    await dropColumnsAddedAfter(current, 21);
    await current.customStatement('PRAGMA user_version = 21');
    await current.close();

    final upgraded = SyncDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    // The first query opens the store and runs the upgrade.
    await upgraded.customSelect('SELECT 1').get();

    // The record is still there, and it still says what it said: the upgrade
    // decides nothing.
    final rows = await upgraded.select(upgraded.pendingKeyAdoptions).get();
    expect(rows, hasLength(1));
    expect(rows.single.workspaceId, '11111111-2222-4333-8444-555555555555');
    expect(rows.single.userId, 'a-user');
    expect(
      rows.single.deviceMemberId,
      isNull,
      reason: 'a record written before the column existed names no device, '
          'and it belongs to the device that owns this store',
    );

    final version = await upgraded.customSelect('PRAGMA user_version').get();
    expect(
      version.single.read<int>('user_version'),
      SyncDatabase.supportedSchemaVersion,
    );
  });
}
