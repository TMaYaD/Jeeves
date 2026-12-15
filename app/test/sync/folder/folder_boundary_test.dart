/// The plugin is a carrier: a source scan, and a device that stops being eligible
/// while attached stops writing and reading.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/folder_refusal.dart';

import 'folder_harness.dart';

const String _userId = 'folder-boundary-user';
const String _outcomeA = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';

Directory _tempFolder() {
  final directory = Directory.systemTemp.createTempSync('folder-boundary-');
  addTearDown(() => directory.deleteSync(recursive: true));
  return directory;
}

void main() {
  test('nothing under sync/folder names merge state, the merge core or the host service', () {
    const forbidden = [
      'reduced_fields',
      'field_clocks',
      'row_tombstones',
      'change_sequence',
      'plugin_cursors',
      'reducedFields',
      'fieldClocks',
      'rowTombstones',
      'changeSequence',
      'pluginCursors',
      'MergeCore',
      'MergeState',
      'SyncHostService',
      'DomainProjector',
      'DomainReconciler',
      'Reducer',
      'GtdDatabase',
    ];
    final offenders = <String>[];
    var scanned = 0;
    for (final entity in Directory('lib/sync/folder').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      scanned += 1;
      final text = entity.readAsStringSync();
      for (final word in forbidden) {
        if (text.contains(word)) offenders.add('${entity.path} names $word');
      }
      for (final match
          in RegExp(r'''^import\s+['"]([^'"]+)['"]''', multiLine: true).allMatches(text)) {
        final import = match.group(1)!;
        if (import.contains('host/sync_host_service') ||
            import.contains('host/merge_') ||
            import.contains('reducer.dart') ||
            import.contains('domain_')) {
          offenders.add('${entity.path} imports $import');
        }
      }
    }
    expect(scanned, greaterThan(8), reason: 'the scan found the plugin\'s files');
    expect(offenders, isEmpty);
  });

  test('a device that becomes ineligible while attached writes nothing more and reads nothing',
      () async {
    final directory = _tempFolder();
    final a = await FolderDevice.open('a', directory);
    final b = await FolderDevice.open('b', directory);
    addTearDown(a.close);
    addTearDown(b.close);
    await a.bind();
    await b.bind();
    await a.pairWith(b);
    await b.pairWith(a);
    await a.attach();
    await b.attach();
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'Before sign-in', userId: _userId);
    await a.host.deliverAll();
    final before = snapshotOps(directory);
    expect(before, isNotEmpty);

    a.eligible = false; // the person signs in; nothing re-attaches the plugin
    a.device.wall.advance();
    await a.device.domain.todoDao.insertOutcome(
        id: '4a3e2d5f-6b7c-4d9e-8f01-2b3c4d5e6f70', title: 'After sign-in', userId: 'real-user');
    await a.host.deliverAll();
    final after = snapshotOps(directory);
    expect(after.keys, unorderedEquals(before.keys));
    for (final entry in before.entries) {
      expect(after[entry.key], entry.value, reason: '${entry.key} is byte-identical');
    }

    await b.device.domain.todoDao
        .insertOutcome(id: '5b4f3e60-7c8d-4eaf-9012-3c4d5e6f7081', title: 'From B', userId: _userId);
    await b.host.deliverAll();
    await expectLater(a.plugin!.scan(), throwsA(isA<FolderSyncRefusal>()));
    final titles = await a.device.domain.customSelect('SELECT title FROM todos').get();
    expect(titles.map((row) => row.read<String>('title')), isNot(contains('From B')));
  });

  test('a device that is not eligible cannot start the plugin', () async {
    final directory = _tempFolder();
    final a = await FolderDevice.open('a', directory);
    addTearDown(a.close);
    await a.bind();
    a.eligible = false;
    await expectLater(a.attach(), throwsA(isA<FolderSyncRefusal>()));
    // Only the setup's own files exist: no segment was written.
    expect(
      [for (final path in snapshotOps(directory).keys) if (path.endsWith('.log')) path],
      isEmpty,
    );
  });

  test('stop() landing while the eligibility answer is pending writes nothing more', () async {
    final directory = _tempFolder();
    final a = await FolderDevice.open('a', directory);
    addTearDown(a.close);
    await a.bind();
    await a.attach();
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeA, title: 'Before stop', userId: _userId);
    await a.host.deliverAll();
    final before = snapshotOps(directory);

    final held = Completer<void>();
    final reached = Completer<void>();
    // Answer 0 is the delivery's own entry check; every later one is held back.
    a.armEligibilityHook((call) async {
      if (call == 0) return;
      if (!reached.isCompleted) reached.complete();
      await held.future;
    });
    a.device.wall.advance();
    await a.device.domain.todoDao.insertOutcome(
        id: '4a3e2d5f-6b7c-4d9e-8f01-2b3c4d5e6f70', title: 'During stop', userId: _userId);
    final delivering = a.host.deliverAll();
    await reached.future;
    final stopping = a.plugin!.stop(); // not awaited: it waits for the delivery
    held.complete(); // eligibility then resolves true
    await delivering;
    await stopping;

    final after = snapshotOps(directory);
    expect(after.keys, unorderedEquals(before.keys));
    for (final entry in before.entries) {
      expect(after[entry.key], entry.value, reason: '${entry.key} is byte-identical');
    }
  });
}
