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

  test('stop() landing while the final pre-append answer is pending appends nothing', () async {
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
    // On the delivery path the answers are: 0 the entry check, 1 before enqueue,
    // 2 at the top of the append loop, 3 the last one, right before the append.
    // Only answer 3 is held back, so the old defect (an answer that resolves true
    // after stop() set the flag) is the only thing that could let the append run.
    a.armEligibilityHook((call) async {
      if (call != 3) return;
      reached.complete();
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

  test('stop() landing while the final pre-apply answer is pending applies nothing', () async {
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
        .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
    await a.host.deliverAll();

    final lastSyncedTimes = <DateTime?>[];
    final subscription = b.plugin!.health.listen((health) => lastSyncedTimes.add(health.lastSyncedAt));
    addTearDown(subscription.cancel);
    final cursorBefore = await b.device.sync.select(b.device.sync.folderPeers).get();
    b.device.wall.advance(10000); // a stamped scan would now carry a later time
    final scanTimeMs = b.device.wall.nowMs;

    final held = Completer<void>();
    final reached = Completer<void>();
    // On the scan path the answers are: 0 the entry check, 1 the append loop,
    // 2 before reading the peer, 3 the last one, right before the apply.
    b.armEligibilityHook((call) async {
      if (call != 3) return;
      reached.complete();
      await held.future;
    });
    final scanning = b.plugin!.scan();
    await reached.future;
    final stopping = b.plugin!.stop();
    held.complete();
    await scanning;
    await stopping;

    final titles = await b.device.domain.customSelect('SELECT title FROM todos').get();
    expect(titles.map((row) => row.read<String>('title')), isNot(contains('From A')));
    final cursorAfter = await b.device.sync.select(b.device.sync.folderPeers).get();
    expect(cursorAfter.single.cursorOffsetBytes, cursorBefore.single.cursorOffsetBytes);
    expect(cursorAfter.single.cursorSegment, cursorBefore.single.cursorSegment);
    expect(cursorAfter.single.headAuthorSeq, cursorBefore.single.headAuthorSeq);
    expect(
      lastSyncedTimes.every((time) => time == null || time.millisecondsSinceEpoch < scanTimeMs),
      isTrue,
      reason: 'an interrupted scan does not move the last-synced time',
    );
  });
}
