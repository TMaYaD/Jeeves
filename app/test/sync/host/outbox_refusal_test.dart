/// A local pending change the merge refuses, or the host cannot read, is
/// recorded before it leaves the outbox.
@TestOn('!browser')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/folder/folder_health.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/merge_strategy.dart';
import 'package:jeeves/sync/outbox_refusals.dart';
import 'package:jeeves/sync/sync_database.dart';

import 'host_harness.dart';

const String _outcomeId = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';

/// A preference value with no key: the one change the merge refuses. Capture
/// runs the same guard, so it is put in the outbox directly.
final String _refusedChangeJson = jsonEncode(
  Change(
    collection: userPreferencesCollection,
    entityId: 'p1',
    fields: {
      preferenceValueField:
          ClockedValue('dark', Hlc(1700000000000, 1, 'b' * 32)),
    },
  ).toJson(),
);

/// Stored forms the host cannot read: not JSON, and JSON of the wrong shape.
const String _notJson = '{"collection":';
const String _wrongShapeJson = '{"collection":7}';

/// A device whose outbox holds [unreadable], by change id, with a good change
/// behind them.
Future<HostDevice> _deviceWithUnreadableChanges(
    Map<String, String> unreadable) async {
  final device = HostDevice.open('a');
  addTearDown(device.close);
  for (final MapEntry(:key, :value) in unreadable.entries) {
    await device.domain.customStatement(
      'INSERT INTO pending_changes (change_id, change_json) VALUES (?, ?)',
      [key, value],
    );
  }
  await device.domain.todoDao
      .insertOutcome(id: _outcomeId, title: 'Behind it', userId: 'u');
  return device;
}

/// A device whose outbox holds the refused change with a good one behind it.
Future<HostDevice> _deviceWithRefusedChange() async {
  final device = HostDevice.open('a');
  addTearDown(device.close);
  await device.domain.customStatement(
    'INSERT INTO pending_changes (change_id, change_json) VALUES (?, ?)',
    ['refused-change', _refusedChangeJson],
  );
  await device.domain.todoDao
      .insertOutcome(id: _outcomeId, title: 'Behind it', userId: 'u');
  return device;
}

SyncHostService _hostOf(HostDevice device) => SyncHostService(
    sync: device.sync, domain: device.domain, clock: device.clock);

Future<List<QuarantineRow>> _refusals(HostDevice device) =>
    device.sync.select(device.sync.quarantinedOps).get();

Future<List<String>> _pendingChangeIds(HostDevice device) async =>
    (await device.domain
            .customSelect('SELECT change_id FROM pending_changes ORDER BY id')
            .get())
        .map((row) => row.read<String>('change_id'))
        .toList();

void main() {
  test('the drain records a refused local change, removes it and merges what '
      'waited behind it', () async {
    final device = await _deviceWithRefusedChange();
    final host = await device.startHost();

    final refusal = (await _refusals(device)).single;
    expect(refusal.workspaceId, outboxRefusalScopeId);
    expect(refusal.reason, 'preference_value_without_key');
    expect(refusal.detail, contains('p1'));
    expect(utf8.decode(refusal.envelope), _refusedChangeJson);
    expect(refusal.seq, isNull);
    expect(refusal.authorMemberId, isNull);
    expect(refusal.authorSeq, isNull);
    expect(await _pendingChangeIds(device), isEmpty);
    final outcome = await host.mergedEntity('todos', _outcomeId);
    expect(outcome.fields['title']?.value, 'Behind it');

    await host.drain();
    expect(await _refusals(device), hasLength(1));
  });

  test('a change whose refusal cannot be recorded stays in the outbox with '
      'everything behind it', () async {
    final device = await _deviceWithRefusedChange();
    final waiting = await _pendingChangeIds(device);
    expect(waiting.length, greaterThanOrEqualTo(2));
    await device.sync.customStatement(
      'CREATE TRIGGER fail_refusal BEFORE INSERT ON quarantined_ops '
      'BEGIN SELECT RAISE(ABORT, \'boom\'); END',
    );

    final host = _hostOf(device);
    await expectLater(host.start(), throwsA(anything));
    expect(await _pendingChangeIds(device), waiting);
    expect(await _refusals(device), isEmpty);

    await device.sync.customStatement('DROP TRIGGER fail_refusal');
    await host.drain();
    expect(await _refusals(device), hasLength(1));
    expect(await _pendingChangeIds(device), isEmpty);
  });

  test('a recorded change that could not be removed is not recorded twice',
      () async {
    final device = await _deviceWithRefusedChange();
    await device.domain.customStatement(
      'CREATE TRIGGER fail_delete BEFORE DELETE ON pending_changes '
      'WHEN OLD.change_id = \'refused-change\' '
      'BEGIN SELECT RAISE(ABORT, \'boom\'); END',
    );

    final host = _hostOf(device);
    await expectLater(host.start(), throwsA(anything));
    expect(await _refusals(device), hasLength(1));
    expect(await _pendingChangeIds(device), contains('refused-change'));

    await device.domain.customStatement('DROP TRIGGER fail_delete');
    await host.drain();
    expect(await _refusals(device), hasLength(1));
    expect(await _pendingChangeIds(device), isEmpty);
  });

  test('a local refusal is not one of a folder\'s refusals', () async {
    final device = await _deviceWithRefusedChange();
    await device.startHost();
    expect(await _refusals(device), hasLength(1));

    final folder = await readFolderSyncRows(
        device.sync, '5b1e0c7a-9d3f-4a2b-8c6d-0e1f2a3b4c5d');
    expect(folder.refusals, isEmpty);
  });

  test('an unreadable pending change leaves one refusal row and leaves the '
      'outbox', () async {
    final device = await _deviceWithUnreadableChanges(
        {'unreadable-1': _notJson, 'unreadable-2': _wrongShapeJson});
    final host = await device.startHost();

    final refusals = await _refusals(device);
    expect(refusals.map((row) => utf8.decode(row.envelope)),
        unorderedEquals([_notJson, _wrongShapeJson]));
    for (final refusal in refusals) {
      expect(refusal.workspaceId, outboxRefusalScopeId);
      expect(refusal.reason, 'malformed_payload');
      expect(refusal.authorMemberId, isNull);
    }
    expect(await _pendingChangeIds(device), isEmpty);
    final outcome = await host.mergedEntity('todos', _outcomeId);
    expect(outcome.fields['title']?.value, 'Behind it');

    await host.drain();
    expect(await _refusals(device), hasLength(2));
  });

  test('an unreadable change that cannot be recorded stays in the outbox',
      () async {
    final device =
        await _deviceWithUnreadableChanges({'unreadable-1': _notJson});
    final waiting = await _pendingChangeIds(device);
    expect(waiting.length, greaterThanOrEqualTo(2));
    await device.sync.customStatement(
      'CREATE TRIGGER fail_refusal BEFORE INSERT ON quarantined_ops '
      'BEGIN SELECT RAISE(ABORT, \'boom\'); END',
    );

    final host = _hostOf(device);
    await expectLater(host.start(), throwsA(anything));
    expect(await _pendingChangeIds(device), waiting);
    expect(await _refusals(device), isEmpty);

    await device.sync.customStatement('DROP TRIGGER fail_refusal');
    await host.drain();
    expect(await _refusals(device), hasLength(1));
    expect(await _pendingChangeIds(device), isEmpty);
  });

  test('a crash between recording and deleting an unreadable change leaves one '
      'row', () async {
    final device =
        await _deviceWithUnreadableChanges({'unreadable-1': _notJson});
    await device.domain.customStatement(
      'CREATE TRIGGER fail_delete BEFORE DELETE ON pending_changes '
      'WHEN OLD.change_id = \'unreadable-1\' '
      'BEGIN SELECT RAISE(ABORT, \'boom\'); END',
    );

    final host = _hostOf(device);
    await expectLater(host.start(), throwsA(anything));
    expect(await _refusals(device), hasLength(1));
    expect(await _pendingChangeIds(device), contains('unreadable-1'));

    await device.domain.customStatement('DROP TRIGGER fail_delete');
    await host.drain();
    expect(await _refusals(device), hasLength(1));
    expect(await _pendingChangeIds(device), isEmpty);
  });
}
