/// The folder writer: enqueue is idempotent, append reconciles the tail before it
/// rolls, and every file it touches is this device's own.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_alarms.dart';
import 'package:jeeves/sync/folder/folder_codec.dart';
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

  FolderWriter writer({
    int? rollBytes,
    Duration? rollAge,
    Future<bool> Function()? mayProceed,
    Future<List<Change>> Function(List<Change>)? currentValues,
  }) =>
      FolderWriter(
        currentValues: currentValues ?? (changes) async => changes,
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

Future<_Rig> _rig({bool snapshotEnqueued = true}) async {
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
          snapshotEnqueued: snapshotEnqueued,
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

Future<Uint8List> _firstPendingRecord(_Rig rig) async => Uint8List.fromList(
    (await rig.database.select(rig.database.folderPendingAppends).get()).first.record);

List<Uint8List> _envelopes(_Rig rig) =>
    [for (final record in readRecords(rig.segment().readAsBytesSync())) record.envelope];

/// The titles in the file, read out of each record's plaintext body.
List<Object?> _titles(_Rig rig) => [
      for (final envelope in _envelopes(rig))
        changeOfEnvelope(OpHeader.parse(envelope), envelope,
                folderId: _folderId, nowMs: rig.wall)
            .fields['title']!
            .value,
    ];

void _expectUnbrokenChain(_Rig rig) {
  final written = _envelopes(rig);
  final headers = [for (final envelope in written) OpHeader.parse(envelope)];
  expect(headers.map((h) => h.authorSeq), [for (var i = 1; i <= written.length; i++) i]);
  expect(headers.first.prevAuthorHash, Uint8List(32));
  for (var i = 1; i < written.length; i++) {
    expect(headers[i].prevAuthorHash, envelopeHash(written[i - 1]));
  }
}

/// Queue a change per title, as a delivery does, and append nothing.
Future<void> _queue(_Rig rig, FolderWriter writer, List<String> titles, {int after = 0}) =>
    writer.enqueueDelivered([
      for (final (index, title) in titles.indexed)
        _change(rig, after + index + 1, entity: after + index, value: title),
    ]);

/// A device with two records on disk, then put back where a crash between
/// "bytes written" and "length recorded" leaves it.
Future<({_Rig rig, FolderWriter writer, Uint8List whole, int tailStart})> _crashed() async {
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
      final rig = await _rig(snapshotEnqueued: false);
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
    test('a torn write is completed, not duplicated', () async {
      final c = await _crashed();
      c.rig.segment().writeAsBytesSync(Uint8List.sublistView(c.whole, 0, c.tailStart + 5));
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), c.whole);
      expect((await c.rig.binding()).segmentLengthBytes, c.whole.length);
      expect(await c.rig.pendingCount(), 0);
      expect(await c.rig.openAlarms(), isEmpty);
    });

    test('a write that fully landed is recorded without a second copy', () async {
      final c = await _crashed();
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), c.whole);
      expect((await c.rig.binding()).segmentLengthBytes, c.whole.length);
      expect(await c.rig.pendingCount(), 0);
    });

    test('a record that reached disk is not written again after the segment aged', () async {
      final c = await _crashed();
      final writer = c.rig.writer(rollAge: const Duration(hours: 1));
      c.rig.wall += const Duration(hours: 2).inMilliseconds;
      await writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), c.whole);
      expect(c.rig.segment(2).existsSync(), isFalse);
      expect(await c.rig.openAlarms(), isEmpty);
    });

    test('bytes this device did not write raise author_chain_rewrite and nothing is written',
        () async {
      final c = await _crashed();
      final tampered = Uint8List.fromList(c.whole)..[c.tailStart + 10] ^= 0xff;
      c.rig.segment().writeAsBytesSync(tampered);
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), tampered);
      expect(await c.rig.pendingCount(), 1);
      expect((await c.rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.authorChainRewrite.code]);
    });

    test('bytes after the pending record raise author_chain_rewrite', () async {
      final c = await _crashed();
      final extra = Uint8List.fromList([...c.whole, 1, 2, 3]);
      c.rig.segment().writeAsBytesSync(extra);
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), extra);
      expect((await c.rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.authorChainRewrite.code]);
    });
  });

  group('the alarm about bytes this device did not write', () {
    final rewrite = IntegrityAlarmKind.authorChainRewrite.code;
    final rolledBack = IntegrityAlarmKind.segmentRolledBack.code;

    Future<List<String>> openKinds(_Rig rig) async =>
        [for (final alarm in await rig.openAlarms()) alarm.kind];

    /// Two records written and recorded.
    Future<({_Rig rig, FolderWriter writer, Uint8List good})> written() async {
      final rig = await _rig();
      final writer = rig.writer();
      await writer.enqueueDelivered([_change(rig, 1), _change(rig, 2, entity: 1)]);
      await writer.appendPending();
      return (rig: rig, writer: writer, good: rig.segment().readAsBytesSync());
    }

    /// [good] at the same length, with a valid checksum on every record, but
    /// with a first record this device never wrote.
    Uint8List altered(Uint8List good) {
      final envelopes = [for (final record in readRecords(good)) record.envelope];
      final first = Uint8List.fromList(envelopes.first)..[envelopes.first.length - 1] ^= 1;
      return Uint8List.fromList([
        ...encodeRecord(first),
        for (final envelope in envelopes.skip(1)) ...encodeRecord(envelope),
      ]);
    }

    /// Leave a third change queued while [foreign] stands in the file.
    Future<void> writeInto(_Rig rig, FolderWriter writer, Uint8List foreign) async {
      rig.segment().writeAsBytesSync(foreign);
      await writer.enqueueDelivered([_change(rig, 3, entity: 2)]);
      await writer.appendPending();
      expect(await openKinds(rig), [rewrite]);
    }

    test('stays across passes while the bytes are there, and clears with the good file',
        () async {
      final (:rig, :writer, :good) = await written();
      final foreign = Uint8List.fromList([...good, 1, 2, 3]);
      await writeInto(rig, writer, foreign);
      await writer.appendPending();
      expect(await openKinds(rig), [rewrite]);
      expect(rig.segment().readAsBytesSync(), foreign);
      expect(await rig.pendingCount(), 1);

      rig.segment().writeAsBytesSync(good);
      await writer.appendPending();
      expect(await openKinds(rig), isEmpty);
      expect(_headers(rig.segment()).map((h) => h.authorSeq), [1, 2, 3]);
      expect(await rig.pendingCount(), 0);
    });

    test('the right length is not enough: an altered record keeps it standing', () async {
      final (:rig, :writer, :good) = await written();
      await writeInto(rig, writer, Uint8List.fromList([...good, 1, 2, 3]));

      final foreign = altered(good);
      expect(foreign.length, good.length);
      rig.segment().writeAsBytesSync(foreign);
      await writer.appendPending();
      expect(await openKinds(rig), [rewrite]);
      expect(rig.segment().readAsBytesSync(), foreign);
      expect(await rig.pendingCount(), 1);

      rig.segment().writeAsBytesSync(good);
      await writer.appendPending();
      expect(await openKinds(rig), isEmpty);
      expect(_headers(rig.segment()).map((h) => h.authorSeq), [1, 2, 3]);
    });

    test('no new segment is started while the foreign bytes are in the old one', () async {
      final (:rig, :writer, :good) = await written();
      await writeInto(rig, writer, Uint8List.fromList([...good, 1, 2, 3]));
      final rolling = rig.writer(rollBytes: 1);

      rig.segment().writeAsBytesSync(altered(good));
      await rolling.appendPending();
      expect(rig.segment(2).existsSync(), isFalse);
      expect((await rig.binding()).segmentNumber, 1);
      expect(await openKinds(rig), [rewrite]);

      rig.segment().writeAsBytesSync(good);
      await rolling.appendPending();
      expect(await openKinds(rig), isEmpty);
      expect(_headers(rig.segment(2)).map((h) => h.authorSeq), [3]);
    });

    test('with nothing queued it is judged by the content too', () async {
      final (:rig, :writer, :good) = await written();
      await FolderAlarms(database: rig.database, folderId: _folderId, nowMs: () => rig.wall).raise(
        IntegrityAlarmKind.authorChainRewrite,
        authorMemberId: _member,
        detail: 'raised by the test',
      );

      for (final foreign in [
        Uint8List.fromList([...good, 1, 2, 3]),
        altered(good),
      ]) {
        rig.segment().writeAsBytesSync(foreign);
        await writer.appendPending();
        expect(await openKinds(rig), [rewrite]);
        expect(rig.segment().readAsBytesSync(), foreign);
      }

      rig.segment().writeAsBytesSync(good);
      await writer.appendPending();
      expect(await openKinds(rig), isEmpty);
    });

    test('on a segment nothing was written to, it clears only once the file is empty', () async {
      final rig = await _rig();
      final writer = rig.writer();
      await FolderAlarms(database: rig.database, folderId: _folderId, nowMs: () => rig.wall).raise(
        IntegrityAlarmKind.authorChainRewrite,
        authorMemberId: _member,
        detail: 'raised by the test',
      );
      rig.segment()
        ..createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);

      await writer.appendPending();
      expect(await openKinds(rig), [rewrite]);
      expect(rig.segment().readAsBytesSync(), [1, 2, 3]);

      rig.segment().writeAsBytesSync(const []);
      await writer.appendPending();
      expect(await openKinds(rig), isEmpty);
    });

    test('a torn copy of the queued record is completed once and clears it', () async {
      final c = await _crashed();
      c.rig.segment().writeAsBytesSync(Uint8List.fromList([...c.whole, 1, 2, 3]));
      await c.writer.appendPending();
      expect(await openKinds(c.rig), [rewrite]);

      c.rig.segment().writeAsBytesSync(Uint8List.sublistView(c.whole, 0, c.tailStart + 5));
      await c.writer.appendPending();
      expect(c.rig.segment().readAsBytesSync(), c.whole);
      expect(await c.rig.pendingCount(), 0);
      expect(await openKinds(c.rig), isEmpty);
    });

    test('a file then cut short raises the rollback alarm and leaves this one standing',
        () async {
      final (:rig, :writer, :good) = await written();
      await writeInto(rig, writer, Uint8List.fromList([...good, 1, 2, 3]));

      rig.segment().writeAsBytesSync(Uint8List.sublistView(good, 0, 5));
      await writer.appendPending();
      expect(await openKinds(rig), unorderedEquals([rewrite, rolledBack]));

      rig.segment().writeAsBytesSync(good);
      await writer.appendPending();
      expect(await openKinds(rig), isEmpty);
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

  group('the snapshot replaces what was queued before it', () {
    /// What the person still has when the folder is turned on again.
    Stream<Change> snapshot(_Rig rig) => Stream.value(_change(rig, 9, value: 'Kept').change);

    /// The same folder turned on again: the merged state is uploaded once more.
    Future<void> turnOnAgain(_Rig rig, FolderWriter writer) async {
      await rig.database
          .update(rig.database.folderSyncBindings)
          .write(const FolderSyncBindingsCompanion(snapshotEnqueued: Value(false)));
      await writer.enqueueSnapshotOnce(() => snapshot(rig));
      await writer.appendPending();
    }

    test('when nothing was ever written, only the snapshot reaches the file', () async {
      final rig = await _rig();
      final writer = rig.writer();
      await _queue(rig, writer, ['Deleted one', 'Deleted two']);

      await turnOnAgain(rig, writer);

      expect(_titles(rig), ['Kept']);
      _expectUnbrokenChain(rig);
      expect(await rig.pendingCount(), 0);
    });

    test('a record already written stays, and the snapshot chains to it', () async {
      final rig = await _rig();
      final writer = rig.writer();
      await _queue(rig, writer, ['Written']);
      await writer.appendPending();
      final written = rig.segment().readAsBytesSync();
      await _queue(rig, writer, ['Deleted one', 'Deleted two'], after: 1);

      await turnOnAgain(rig, writer);

      expect(rig.segment().readAsBytesSync().sublist(0, written.length), written);
      expect(_titles(rig), ['Written', 'Kept']);
      _expectUnbrokenChain(rig);
    });

    test('a record partly in the file is completed, and the later ones are dropped', () async {
      final rig = await _rig();
      final writer = rig.writer();
      await _queue(rig, writer, ['Partly written', 'Deleted']);
      final record = await _firstPendingRecord(rig);
      rig.segment()
        ..createSync(recursive: true)
        ..writeAsBytesSync(record.sublist(0, 5));

      await turnOnAgain(rig, writer);

      expect(rig.segment().readAsBytesSync().sublist(0, record.length), record);
      expect(_titles(rig), ['Partly written', 'Kept']);
      _expectUnbrokenChain(rig);
      expect(await rig.openAlarms(), isEmpty);
    });

    test('a record wholly in the file but not recorded is there once', () async {
      final rig = await _rig();
      final writer = rig.writer();
      await _queue(rig, writer, ['Unrecorded', 'Deleted']);
      rig.segment()
        ..createSync(recursive: true)
        ..writeAsBytesSync(await _firstPendingRecord(rig));

      await turnOnAgain(rig, writer);

      expect(_titles(rig), ['Unrecorded', 'Kept']);
      _expectUnbrokenChain(rig);
      expect(await rig.openAlarms(), isEmpty);
    });

    test('nothing is changed while the file is shorter than what was written', () async {
      final rig = await _rig();
      final writer = rig.writer();
      await _queue(rig, writer, ['Written']);
      await writer.appendPending();
      final whole = rig.segment().readAsBytesSync();
      await _queue(rig, writer, ['Deleted'], after: 1);
      rig.segment().writeAsBytesSync(Uint8List(0));

      await turnOnAgain(rig, writer);

      expect(rig.segment().lengthSync(), 0);
      expect(await rig.pendingCount(), 1);
      expect((await rig.binding()).snapshotEnqueued, isFalse);
      expect((await rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.segmentRolledBack.code]);

      rig.segment().writeAsBytesSync(whole);
      await writer.enqueueSnapshotOnce(() => snapshot(rig));
      await writer.appendPending();

      expect(_titles(rig), ['Written', 'Kept']);
      _expectUnbrokenChain(rig);
      expect(await rig.openAlarms(), isEmpty);
    });

    test('an unwritten snapshot is replaced by the next one', () async {
      final rig = await _rig(snapshotEnqueued: false);
      final writer = rig.writer();
      await writer.enqueueSnapshotOnce(() => snapshot(rig));
      expect(await rig.pendingCount(), 1);

      await turnOnAgain(rig, writer);

      expect(_titles(rig), ['Kept']);
      _expectUnbrokenChain(rig);
    });
  });

  group('a waiting record is brought up to date before it is written', () {
    /// What the device holds now: nothing but the deletion of every entity in
    /// [deleted], and the title in [retitled] for every entity named there.
    Future<List<Change>> Function(List<Change>) holds(
      _Rig rig, {
      Set<int> deleted = const {},
      Map<int, Object?> retitled = const {},
    }) {
      final deletion = Hlc(rig.wall + 500, 0, memberIdToHex(_member));
      return (changes) async => [
            for (final change in changes)
              if (deleted.contains(_entities.indexOf(change.entityId)))
                Change(
                  collection: change.collection,
                  entityId: change.entityId,
                  tombstone: deletion,
                )
              else if (retitled.containsKey(_entities.indexOf(change.entityId)))
                Change(
                  collection: change.collection,
                  entityId: change.entityId,
                  fields: {
                    'title': ClockedValue(retitled[_entities.indexOf(change.entityId)], deletion),
                  },
                )
              else
                change,
          ];
    }

    Future<List<String>> pendingOpIds(_Rig rig) async => [
          for (final row in await rig.database.select(rig.database.folderPendingAppends).get())
            row.opId,
        ];

    Future<List<Uint8List>> pendingRecords(_Rig rig) async => [
          for (final row in await rig.database.select(rig.database.folderPendingAppends).get())
            Uint8List.fromList(row.record),
        ];

    String text(_Rig rig) => latin1.decode(rig.segment().readAsBytesSync());

    test('the first of three deleted: its title is not written, the rest keep their place',
        () async {
      final rig = await _rig();
      final writer = rig.writer(currentValues: holds(rig, deleted: {0}));
      await _queue(rig, writer, ['Secret', 'Second', 'Third']);
      final opIds = await pendingOpIds(rig);

      await writer.appendPending();

      expect(text(rig), isNot(contains('Secret')));
      expect(_headers(rig.segment()).map((h) => h.opId), opIds);
      _expectUnbrokenChain(rig);
      expect(await rig.pendingCount(), 0);
      expect((await rig.binding()).segmentLengthBytes, rig.segment().lengthSync());
    });

    test('only the second out of date: the first is written as signed', () async {
      final rig = await _rig();
      final writer = rig.writer(currentValues: holds(rig, deleted: {1}));
      await _queue(rig, writer, ['First', 'Secret', 'Third']);
      final first = (await pendingRecords(rig)).first;

      await writer.appendPending();

      expect(rig.segment().readAsBytesSync().sublist(0, first.length), first);
      expect(text(rig), isNot(contains('Secret')));
      expect(text(rig), contains('Third'));
      _expectUnbrokenChain(rig);
    });

    test('records already written stay, and the chain continues from them', () async {
      final rig = await _rig();
      await _queue(rig, rig.writer(), ['Written']);
      await rig.writer().appendPending();
      final written = rig.segment().readAsBytesSync();
      final writer = rig.writer(currentValues: holds(rig, deleted: {0, 1}));
      await _queue(rig, writer, ['Secret'], after: 1);

      await writer.appendPending();

      expect(rig.segment().readAsBytesSync().sublist(0, written.length), written);
      expect(text(rig), isNot(contains('Secret')));
      expect(_headers(rig.segment()), hasLength(2));
      _expectUnbrokenChain(rig);
    });

    test('a record partly in the file is finished as signed, and the next is brought up to date',
        () async {
      final rig = await _rig();
      final writer = rig.writer(currentValues: holds(rig, deleted: {0, 1}));
      await _queue(rig, writer, ['Partly written', 'Secret']);
      final record = await _firstPendingRecord(rig);
      rig.segment()
        ..createSync(recursive: true)
        ..writeAsBytesSync(record.sublist(0, 5));

      await writer.appendPending();

      expect(rig.segment().readAsBytesSync().sublist(0, record.length), record);
      expect(text(rig), isNot(contains('Secret')));
      expect(_headers(rig.segment()), hasLength(2));
      _expectUnbrokenChain(rig);
      expect(await rig.openAlarms(), isEmpty);
    });

    test('a record wholly in the file but not recorded is there once', () async {
      final rig = await _rig();
      final writer = rig.writer(currentValues: holds(rig, deleted: {0, 1}));
      await _queue(rig, writer, ['Unrecorded', 'Secret']);
      final record = await _firstPendingRecord(rig);
      rig.segment()
        ..createSync(recursive: true)
        ..writeAsBytesSync(record);

      await writer.appendPending();

      expect(rig.segment().readAsBytesSync().sublist(0, record.length), record);
      expect(text(rig), isNot(contains('Secret')));
      expect(_headers(rig.segment()), hasLength(2));
      _expectUnbrokenChain(rig);
      expect(await rig.openAlarms(), isEmpty);
    });

    test('nothing out of date: the file is the queued records', () async {
      final rig = await _rig();
      final writer = rig.writer(currentValues: holds(rig));
      await _queue(rig, writer, ['First', 'Second']);
      final records = await pendingRecords(rig);

      await writer.appendPending();

      expect(rig.segment().readAsBytesSync(), [for (final record in records) ...record]);
    });

    test('a list value does not make the writer sign again', () async {
      final rig = await _rig();
      var reads = 0;
      // A fresh decode each time, as the host's read is: the list is equal in
      // content and is not the same object.
      final writer = rig.writer(currentValues: (changes) async {
        if (++reads > 10) throw StateError('the writer is going round');
        return [for (final change in changes) Change.fromJson(
            (jsonDecode(jsonEncode(change.toJson())) as Map).cast<String, Object?>())];
      });
      await writer.enqueueDelivered([
        _change(rig, 1, value: ['a', 'b']),
      ]);
      final records = await pendingRecords(rig);

      await writer.appendPending();

      expect(reads, 1);
      expect(rig.segment().readAsBytesSync(), records.single);
    });

    test('nothing is appended and the queue is unchanged when the read fails', () async {
      final rig = await _rig();
      final writer =
          rig.writer(currentValues: (_) async => throw StateError('the merge failed'));
      await _queue(rig, writer, ['First', 'Second']);
      final records = await pendingRecords(rig);

      await expectLater(writer.appendPending(), throwsStateError);

      expect(rig.segment().existsSync(), isFalse);
      expect(await pendingRecords(rig), records);
    });

    test('the chain signed again is unbroken across segments', () async {
      final rig = await _rig();
      final writer =
          rig.writer(rollBytes: 1, currentValues: holds(rig, retitled: {1: 'Renamed'}));
      await _queue(rig, writer, ['First', 'Secret', 'Third']);

      await writer.appendPending();

      final envelopes = [
        for (final number in [1, 2, 3])
          readRecords(rig.segment(number).readAsBytesSync()).single.envelope,
      ];
      expect(envelopes.map((e) => OpHeader.parse(e).authorSeq), [1, 2, 3]);
      for (var i = 1; i < envelopes.length; i++) {
        expect(OpHeader.parse(envelopes[i]).prevAuthorHash, envelopeHash(envelopes[i - 1]));
      }
      expect(latin1.decode(envelopes[1]), allOf(contains('Renamed'), isNot(contains('Secret'))));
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
    final rig = await _rig(snapshotEnqueued: false);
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
