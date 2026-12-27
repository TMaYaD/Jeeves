/// Turning folder sync off in the middle of a backlog: the read stops with the
/// batch in hand, nothing past it is applied or read, and turning sync on again
/// reads what is left exactly once.
///
/// Two real devices — both stores, real DAOs, real host — sharing one real
/// temporary directory. Device A writes more Outcomes than fit in two batches,
/// one record per segment. Device B's read of A's segment just past the first
/// batch is held, and Turn Off lands there.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/folder_codec.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/folder_reader.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';

import '../host/host_harness.dart';
import 'folder_harness.dart';

const String _userId = 'folder-turn-off-mid-backlog-user';

/// A canonical UUID per index, so the Outcomes sort in the order they were made.
String _outcomeId(int index) =>
    '00000000-0000-4000-8000-${index.toString().padLeft(12, '0')}';

/// The Outcomes [device] holds, as id → title.
Future<Map<String, Object?>> _outcomesOf(HostDevice device) async {
  final rows = await device.domain
      .customSelect('SELECT id, title FROM todos ORDER BY id')
      .get();
  return {for (final row in rows) row.data['id']! as String: row.data['title']};
}

/// The Outcomes [envelopes] carry, as id → title.
Map<String, Object?> _outcomesCarriedBy(
  List<Uint8List> envelopes, {
  required String folderId,
  required int nowMs,
}) {
  final outcomes = <String, Object?>{};
  for (final envelope in envelopes) {
    final change = changeOfEnvelope(
      headerOf(envelope),
      envelope,
      folderId: folderId,
      nowMs: nowMs,
    );
    outcomes[change.entityId] = change.fields['title']!.value;
  }
  return outcomes;
}

/// Every segment number from [first] to [last], in order.
List<int> _segmentNumbers(int first, int last) => [
  for (var number = first; number <= last; number++) number,
];

/// The numbers of [memberId]'s segment files among [reads], in the order read.
List<int> _segmentsReadOf(String memberId, List<String> reads) {
  final prefix = '$opsDirectoryName/$memberId/';
  final numbers = <int>[];
  for (final path in reads) {
    if (!path.startsWith(prefix)) continue;
    final number = parseSegmentFileName(path.substring(prefix.length));
    if (number != null) numbers.add(number);
  }
  return numbers;
}

/// A folder whose read of [gatedPath] reports that it was reached and then waits
/// until the test lets it go on. It does this once only; every other call goes
/// straight to the real folder.
class _GatedFolder implements SegmentFolder {
  _GatedFolder(this._inner, this.gatedPath);

  final SegmentFolder _inner;
  final String gatedPath;
  final Completer<void> reached = Completer<void>();
  final Completer<void> release = Completer<void>();

  /// Every path read through this folder, in order.
  final List<String> reads = <String>[];

  bool _held = false;

  @override
  Future<List<String>> listDirectories(String directory) =>
      _inner.listDirectories(directory);

  @override
  Future<List<String>> listFiles(String directory) =>
      _inner.listFiles(directory);

  @override
  Future<int?> length(String path) => _inner.length(path);

  @override
  Future<Uint8List> read(
    String path, {
    required int offset,
    required int maxBytes,
  }) async {
    reads.add(path);
    if (path == gatedPath && !_held) {
      _held = true;
      reached.complete();
      await release.future;
    }
    return _inner.read(path, offset: offset, maxBytes: maxBytes);
  }

  @override
  Future<void> append(String path, Uint8List bytes) =>
      _inner.append(path, bytes);

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) =>
      _inner.createIfAbsent(path, bytes);
}

void main() {
  test('turning folder sync off in the middle of a backlog stops after the current '
      'batch, and turning it on again reads the rest once', () async {
    final directory = Directory.systemTemp.createTempSync(
      'folder-turn-off-mid-backlog-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final a = await FolderDevice.open('a', directory);
    addTearDown(a.close);
    final b = await FolderDevice.open('b', directory);
    addTearDown(b.close);

    // A: more Outcomes than fit in two batches, each in its own segment.
    await a.bind();
    await a.attach(rollBytes: 1);
    for (var index = 1; index <= 2 * folderApplyBatchSize + 5; index++) {
      await a.device.domain.todoDao.insertOutcome(
        id: _outcomeId(index),
        title: 'Outcome $index',
        userId: _userId,
      );
    }
    await a.host.deliverAll();
    final envelopes = envelopesOf(directory, a.memberId);
    final recordCount = envelopes.length;
    expect(recordCount, greaterThan(2 * folderApplyBatchSize));

    final gated = _GatedFolder(
      b.files,
      '$opsDirectoryName/${a.memberId}/${segmentFileName(folderApplyBatchSize + 2)}',
    );
    final controller = FolderSyncController(
      host: b.host,
      database: b.device.sync,
      keyStore: b.keyStore,
      openFolder: (_) => gated,
      isEligible: () async => true,
      nowMs: () => b.device.wall.nowMs,
    );
    await controller.turnOn(location: 'test', acknowledgedUnencrypted: true);
    addTearDown(controller.turnOff);

    // Pairing reads A's backlog from the start; the read of the segment just
    // past the first batch is held there.
    final summary = await controller.summary();
    final key = summary!.members
        .firstWhere((member) => member.memberId == a.memberId)
        .signPublicKey!;
    final pairing = controller.pair(a.memberId, key);
    await gated.reached.future;
    final turningOff = controller.turnOff();
    await pumpEventQueue();
    gated.release.complete();
    await turningOff;
    await pairing;

    // Only the first batch was applied, and nothing past the batch that was in
    // hand when Turn Off landed was read.
    expect(
      _segmentsReadOf(
        a.memberId,
        gated.reads,
      ).where((number) => number > 2 * folderApplyBatchSize),
      isEmpty,
      reason: 'no segment past the batch in hand was read',
    );
    final stoppedAt = await b.device.sync
        .select(b.device.sync.folderPeers)
        .getSingle();
    expect(stoppedAt.headAuthorSeq, folderApplyBatchSize);
    expect(stoppedAt.cursorSegment, folderApplyBatchSize);
    expect(
      stoppedAt.cursorOffsetBytes,
      File(
        '${directory.path}/$opsDirectoryName/${a.memberId}/'
        '${segmentFileName(folderApplyBatchSize)}',
      ).lengthSync(),
    );
    expect(
      await _outcomesOf(b.device),
      _outcomesCarriedBy(
        envelopes.take(folderApplyBatchSize).toList(),
        folderId: a.folderId,
        nowMs: b.device.wall.nowMs,
      ),
      reason: 'only the first batch was applied',
    );
    expect(
      (await b.device.sync.select(b.device.sync.folderSyncBindings).getSingle())
          .isActive,
      isFalse,
    );
    expect(await controller.activeBinding(), isNull);

    // On again: the rest of the backlog is read once, in order, and B holds
    // everything A wrote.
    gated.reads.clear();
    await controller.turnOn(location: 'test', acknowledgedUnencrypted: true);

    expect(
      _segmentsReadOf(a.memberId, gated.reads),
      _segmentNumbers(folderApplyBatchSize + 1, recordCount),
      reason: 'the rest of the backlog was read once, in order',
    );
    expect(await _outcomesOf(b.device), await _outcomesOf(a.device));
    expect(
      (await b.device.sync.select(b.device.sync.folderPeers).getSingle())
          .headAuthorSeq,
      recordCount,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
