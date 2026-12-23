/// The folder writer: enqueue is idempotent, append reconciles the tail before it
/// rolls, and every file it touches is this device's own.
@TestOn('!browser')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_alarms.dart';
import 'package:jeeves/sync/folder/folder_writer.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/sync_database.dart';

const _folderId = '0b8f2c1e-7a44-4d3e-9f10-5a6b7c8d9e0f';
const _member = '7c1d9a52-3e0b-4f6a-8d21-94b0c5e7f1a3';
const _entities = [
  'aaaaaaaa-bbbb-4ccc-8ddd-000000000001',
  'aaaaaaaa-bbbb-4ccc-8ddd-000000000002',
  'aaaaaaaa-bbbb-4ccc-8ddd-000000000003',
];

class _Rig {
  _Rig(this.directory, this.database, this.signer, this.nowMs);

  final Directory directory;
  final SyncDatabase database;
  final EnvelopeSigner signer;
  int Function() nowMs;

  int wall = 1000000;

  FolderWriter writer({int? rollBytes, Duration? rollAge, Future<bool> Function()? mayProceed}) =>
      FolderWriter(
        mayProceed: mayProceed ?? () async => true,
        database: database,
        folder: DirectorySegmentFolder(directory),
        signer: signer,
        folderId: _folderId,
        memberId: _member,
        alarms: FolderAlarms(database: database, folderId: _folderId, nowMs: () => wall),
        mintClock: () => Hlc(wall, 0, memberIdToHex(_member)),
        nowMs: () => wall,
        rollBytes: rollBytes ?? segmentRollBytes,
        rollAge: rollAge ?? segmentRollAge,
      );

  File segment([int number = 1]) =>
      File('${directory.path}/ops/$_member/${segmentFileName(number)}');

  Future<FolderSyncBindingRow> binding() =>
      database.select(database.folderSyncBindings).getSingle();

  Future<int> pendingCount() async =>
      (await database.select(database.folderPendingAppends).get()).length;

  Future<List<IntegrityAlarmRow>> openAlarms() async => [
        for (final row in await database.select(database.integrityAlarms).get())
          if (row.resolvedAt == null) row,
      ];
}

Future<_Rig> _rig() async {
  final directory = Directory.systemTemp.createTempSync('folder-writer-');
  addTearDown(() => directory.deleteSync(recursive: true));
  final database = SyncDatabase(NativeDatabase.memory());
  addTearDown(database.close);
  await database.into(database.folderSyncBindings).insert(
        FolderSyncBindingsCompanion.insert(
          folderId: _folderId,
          folderLocation: directory.path,
          memberId: _member,
          deviceLabel: 'Device',
          isActive: true,
          snapshotEnqueued: false,
          nextAuthorSeq: 1,
          segmentNumber: firstSegmentNumber,
          segmentLengthBytes: 0,
          lastEnqueuedSequence: 0,
        ),
      );
  final signer = await EnvelopeSigner.fromSeed(Uint8List(32)..fillRange(0, 32, 9));
  return _Rig(directory, database, signer, () => 0);
}

SequencedChange _change(_Rig rig, int sequence, {int entity = 0, Object? value}) => SequencedChange(
      sequence,
      Change(
        collection: 'todos',
        entityId: _entities[entity],
        fields: {
          'title': ClockedValue(value ?? 'Title $sequence',
              Hlc(rig.wall + sequence, 0, memberIdToHex(_member))),
        },
      ),
    );

List<OpHeader> _headers(File file) =>
    [for (final record in readRecords(file.readAsBytesSync())) OpHeader.parse(record.envelope)];

void main() {
  group('enqueue and append', () {
    test('records land in order in the member\'s own directory only', () async {
      final rig = await _rig();
      final writer = rig.writer();
      final acknowledged = await writer.enqueueDelivered([
        _change(rig, 1),
        _change(rig, 2, entity: 1),
      ]);
      await writer.appendPending();

      expect(acknowledged, 2);
      expect(_headers(rig.segment()).map((h) => h.authorSeq), [1, 2]);
      expect(_headers(rig.segment()).map((h) => h.authorMemberId).toSet(), {_member});
      expect(await rig.pendingCount(), 0);
      expect((await rig.binding()).segmentLengthBytes, rig.segment().lengthSync());
      final files = [
        for (final entity in rig.directory.listSync(recursive: true))
          if (entity is File) entity.path.substring(rig.directory.path.length + 1),
      ];
      expect(files, ['ops/$_member/000001.log']);
    });

    test('delivering the same batch twice, and reopening, leaves one copy of each op', () async {
      final rig = await _rig();
      final batch = [_change(rig, 1), _change(rig, 2, entity: 1)];
      var writer = rig.writer();
      await writer.enqueueDelivered(batch);
      await writer.appendPending();
      final once = rig.segment().readAsBytesSync();

      // The host redelivers (its cursor did not advance before a crash); a fresh
      // writer object is what a restart builds.
      writer = rig.writer();
      expect(await writer.enqueueDelivered(batch), 2);
      await writer.appendPending();

      expect(rig.segment().readAsBytesSync(), once);
      expect(await rig.pendingCount(), 0);
    });

    test('the same batch queued twice before any append queues each op once', () async {
      final rig = await _rig();
      final writer = rig.writer();
      final batch = [_change(rig, 1), _change(rig, 2, entity: 1)];
      await writer.enqueueDelivered(batch);
      await writer.enqueueDelivered(batch);
      expect(await rig.pendingCount(), 2);
    });

    test('the snapshot is enqueued once per binding', () async {
      final rig = await _rig();
      final writer = rig.writer();
      Stream<Change> snapshot() => Stream.fromIterable([
            _change(rig, 1).change,
            _change(rig, 2, entity: 1).change,
          ]);
      await writer.enqueueSnapshotOnce(snapshot);
      await writer.enqueueSnapshotOnce(snapshot);
      await writer.appendPending();
      expect(_headers(rig.segment()), hasLength(2));
      expect((await rig.binding()).snapshotEnqueued, isTrue);
    });

    test('a change that is too large is skipped and counted, and the next one is written',
        () async {
      final rig = await _rig();
      final writer = rig.writer();
      final acknowledged = await writer.enqueueDelivered([
        _change(rig, 1, value: 'x' * (maxEnvelopeBytes + 1)),
        _change(rig, 2, entity: 1),
      ]);
      await writer.appendPending();
      expect(acknowledged, 2);
      expect((await rig.binding()).oversizeSkippedCount, 1);
      // The skipped op took no place in the chain: the next one is author_seq 1.
      expect(_headers(rig.segment()).map((h) => h.authorSeq), [1]);
    });
  });

  group('this device\'s own tail after a crash', () {
    /// A device with two records on disk, then put back where a crash between
    /// "bytes written" and "length recorded" leaves it.
    Future<({_Rig rig, FolderWriter writer, Uint8List whole, int tailStart})> crashed() async {
      final rig = await _rig();
      final writer = rig.writer();
      await writer.enqueueDelivered([_change(rig, 1), _change(rig, 2, entity: 1)]);
      await writer.appendPending();
      final whole = rig.segment().readAsBytesSync();
      final records = readRecords(whole);
      final tailStart = records.first.endOffset;
      await rig.database.into(rig.database.folderPendingAppends).insert(
            FolderPendingAppendsCompanion.insert(
              folderId: _folderId,
              opId: OpHeader.parse(records.last.envelope).opId,
              authorSeq: 2,
              record: Uint8List.sublistView(whole, tailStart),
            ),
          );
      await (rig.database.update(rig.database.folderSyncBindings))
          .write(FolderSyncBindingsCompanion(segmentLengthBytes: Value(tailStart)));
      return (rig: rig, writer: writer, whole: whole, tailStart: tailStart);
    }

    test('a torn write is completed, not duplicated', () async {
      final c = await crashed();
      c.rig.segment().writeAsBytesSync(Uint8List.sublistView(c.whole, 0, c.tailStart + 5));
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), c.whole);
      expect((await c.rig.binding()).segmentLengthBytes, c.whole.length);
      expect(await c.rig.pendingCount(), 0);
      expect(await c.rig.openAlarms(), isEmpty);
    });

    test('a write that fully landed is recorded without a second copy', () async {
      final c = await crashed();
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), c.whole);
      expect((await c.rig.binding()).segmentLengthBytes, c.whole.length);
      expect(await c.rig.pendingCount(), 0);
    });

    test('a record that reached disk is not written again after the segment aged', () async {
      final c = await crashed();
      final writer = c.rig.writer(rollAge: const Duration(hours: 1));
      c.rig.wall += const Duration(hours: 2).inMilliseconds;
      await writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), c.whole);
      expect(c.rig.segment(2).existsSync(), isFalse);
      expect(await c.rig.openAlarms(), isEmpty);
    });

    test('bytes this device did not write raise author_chain_rewrite and nothing is written',
        () async {
      final c = await crashed();
      final tampered = Uint8List.fromList(c.whole)..[c.tailStart + 10] ^= 0xff;
      c.rig.segment().writeAsBytesSync(tampered);
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), tampered);
      expect(await c.rig.pendingCount(), 1);
      expect((await c.rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.authorChainRewrite.code]);
    });

    test('bytes after the pending record raise author_chain_rewrite', () async {
      final c = await crashed();
      final extra = Uint8List.fromList([...c.whole, 1, 2, 3]);
      c.rig.segment().writeAsBytesSync(extra);
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), extra);
      expect((await c.rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.authorChainRewrite.code]);
    });
  });

  group('own segment rolled back', () {
    test('writing stops with an alarm, and resumes when the file is whole again', () async {
      final rig = await _rig();
      final writer = rig.writer();
      await writer.enqueueDelivered([_change(rig, 1), _change(rig, 2, entity: 1)]);
      await writer.appendPending();
      final whole = rig.segment().readAsBytesSync();
      final first = readRecords(whole).first.endOffset;
      rig.segment().writeAsBytesSync(Uint8List.sublistView(whole, 0, first));

      await writer.enqueueDelivered([_change(rig, 3, entity: 2)]);
      await writer.appendPending();

      expect(rig.segment().lengthSync(), first, reason: 'nothing is written to a rolled-back file');
      expect(await rig.pendingCount(), 1);
      expect((await rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.segmentRolledBack.code]);

      rig.segment().writeAsBytesSync(whole);
      await writer.appendPending();
      expect(await rig.pendingCount(), 0);
      expect(await rig.openAlarms(), isEmpty);
      expect(_headers(rig.segment()).map((h) => h.authorSeq), [1, 2, 3]);
    });
  });

  group('rolling', () {
    test('a segment rolls at the size bound, and the chain continues across it', () async {
      final rig = await _rig();
      final writer = rig.writer(rollBytes: 1);
      await writer.enqueueDelivered([
        _change(rig, 1),
        _change(rig, 2, entity: 1),
        _change(rig, 3, entity: 2),
      ]);
      await writer.appendPending();
      expect(_headers(rig.segment(1)).map((h) => h.authorSeq), [1]);
      expect(_headers(rig.segment(2)).map((h) => h.authorSeq), [2]);
      expect(_headers(rig.segment(3)).map((h) => h.authorSeq), [3]);
      expect((await rig.binding()).segmentNumber, 3);
    });

    test('a segment rolls when its first record is older than the age bound', () async {
      final rig = await _rig();
      final writer = rig.writer(rollAge: const Duration(hours: 24));
      await writer.enqueueDelivered([_change(rig, 1)]);
      await writer.appendPending();
      rig.wall += const Duration(hours: 23).inMilliseconds;
      await writer.enqueueDelivered([_change(rig, 2, entity: 1)]);
      await writer.appendPending();
      expect(rig.segment(2).existsSync(), isFalse, reason: 'not old enough yet');
      rig.wall += const Duration(hours: 2).inMilliseconds;
      await writer.enqueueDelivered([_change(rig, 3, entity: 2)]);
      await writer.appendPending();
      expect(_headers(rig.segment(1)).map((h) => h.authorSeq), [1, 2]);
      expect(_headers(rig.segment(2)).map((h) => h.authorSeq), [3]);
    });
  });

  test('a writer that is no longer allowed appends nothing more, between records', () async {
    final rig = await _rig();
    var allowedChecks = 0;
    final writer = rig.writer(mayProceed: () async => ++allowedChecks <= 4);
    await writer.enqueueDelivered([_change(rig, 1), _change(rig, 2, entity: 1), _change(rig, 3, entity: 2)]);
    await writer.appendPending();

    final onDisk = rig.segment().existsSync() ? _headers(rig.segment()).length : 0;
    expect(onDisk, lessThan(3), reason: 'the queue was not drained once not allowed');
    expect(await rig.pendingCount(), 3 - onDisk);
  });

  test('a writer that stops being allowed while the snapshot is collected queues nothing',
      () async {
    final rig = await _rig();
    var allowed = true;
    final writer = rig.writer(mayProceed: () async => allowed);
    await writer.enqueueSnapshotOnce(() async* {
      allowed = false;
      yield _change(rig, 1).change;
    });
    expect(await rig.pendingCount(), 0);
    expect((await rig.binding()).snapshotEnqueued, isFalse);
  });
}
