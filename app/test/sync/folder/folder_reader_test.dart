/// The folder reader: what it applies, what it waits for, what it refuses.
@TestOn('!browser')
library;

import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_reader.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/sync_database.dart';

import 'folder_files_rig.dart';

void main() {
  Future<void> reframe(FilesRig rig, int index, Uint8List Function(Uint8List) edit) async {
    final records = readRecords(rig.segment().readAsBytesSync());
    final out = BytesBuilder();
    for (var i = 0; i < records.length; i++) {
      out.add(encodeRecord(i == index ? edit(records[i].envelope) : records[i].envelope));
    }
    rig.segment().writeAsBytesSync(out.toBytes());
  }

  group('applying', () {
    test('every record is handed to the host with the author\'s clock, once', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1)]);

      expect(await rig.scan(), isTrue);
      expect(rig.appliedChanges, hasLength(2));
      expect(rig.appliedChanges.first.entityId, rigEntities[0]);
      expect(rig.appliedChanges.first.fields['title']!.value, 'Title 1');
      expect(rig.appliedChanges.first.fields['title']!.hlc, rig.change(1).change.fields['title']!.hlc);

      final peer = await rig.peer();
      expect(peer.cursorOffsetBytes, rig.segment().lengthSync());
      expect(peer.headAuthorSeq, 2);

      await rig.scan();
      expect(rig.appliedChanges, hasLength(2), reason: 'a second scan finds nothing new');
    });

    test('a segment that was rolled is read across', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1), rig.change(3, entity: 2)],
          using: rig.writer(rollBytes: 1));
      expect(rig.segment(3).existsSync(), isTrue);

      await rig.scan();
      expect(rig.appliedChanges, hasLength(3));
      final peer = await rig.peer();
      expect(peer.cursorSegment, 3);
      expect(peer.headAuthorSeq, 3);
      expect(await rig.openAlarms(), isEmpty);
    });

    test('changes go to the host in batches, and the cursor moves only after each returns',
        () async {
      final rig = await FilesRig.open();
      final count = folderApplyBatchSize + 5;
      await rig.write([for (var i = 1; i <= count; i++) rig.change(i, entity: i % 4)]);

      var calls = 0;
      final ok = await rig.reader().scanPeers((changes) async {
        calls += 1;
        if (calls == 2) throw StateError('the host failed on the second batch');
        rig.applied.add(changes);
        return const [];
      });

      expect(ok, isFalse);
      expect(rig.applied.single, hasLength(folderApplyBatchSize));
      final peer = await rig.peer();
      expect(peer.headAuthorSeq, folderApplyBatchSize,
          reason: 'the second batch was not applied, so the cursor is behind it');

      await rig.scan();
      expect(rig.appliedChanges, hasLength(count));
      expect((await rig.peer()).headAuthorSeq, count);
    });

    test('only paired members are read, and an unsafe member id is never used as a path',
        () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)]);
      await rig.readerDatabase.into(rig.readerDatabase.folderPeers).insert(
            FolderPeersCompanion.insert(
              folderId: rigFolderId,
              memberId: '../../etc',
              signPublicKey: Uint8List(32),
              deviceLabel: 'Hostile',
              pairedAtMs: 0,
              cursorSegment: 1,
              cursorOffsetBytes: 0,
              headAuthorSeq: 0,
            ),
          );

      final ok = await rig.scan();
      expect(ok, isFalse, reason: 'the unsafe peer could not be read');
      expect(rig.appliedChanges, hasLength(1), reason: 'the genuine peer still was');
    });
  });

  group('waiting', () {
    test('a segment cut mid-record is read to its last whole record, and the rest follows',
        () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1), rig.change(3, entity: 2)]);
      final whole = rig.segment().readAsBytesSync();
      final records = readRecords(whole);
      final cut = records[1].endOffset + 7;
      rig.segment().writeAsBytesSync(Uint8List.sublistView(whole, 0, cut));

      await rig.scan();
      expect(rig.appliedChanges, hasLength(2));
      expect(await rig.openAlarms(), isEmpty);
      expect((await rig.peer()).cursorOffsetBytes, records[1].endOffset);

      rig.segment().writeAsBytesSync(whole);
      await rig.scan();
      expect(rig.appliedChanges, hasLength(3));
      expect(await rig.openAlarms(), isEmpty);
    });

    test('a file that has not arrived yet is not an error', () async {
      final rig = await FilesRig.open();
      expect(await rig.scan(), isTrue);
      expect(rig.applied, isEmpty);
      expect(await rig.openAlarms(), isEmpty);
    });
  });

  group('refusals that stop the author\'s stream', () {
    test('a record whose header cannot be read stops the stream, and the genuine record '
        'restored later is applied', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1)]);
      final original = rig.segment().readAsBytesSync();
      // author_seq beyond the representable bound, reframed with a correct
      // checksum and not re-signed.
      await reframe(rig, 1, (envelope) => Uint8List.fromList(envelope)..[62] = 0xFF);

      await rig.scan();

      expect(rig.appliedChanges, hasLength(1));
      expect((await rig.openAlarms()).map((a) => a.kind), [IntegrityAlarmKind.signatureInvalid.code]);
      final first = readRecords(original).first;
      expect((await rig.peer()).cursorOffsetBytes, first.endOffset, reason: 'cursor unmoved');
      expect(await rig.quarantined(), isEmpty);

      rig.segment().writeAsBytesSync(original);
      await rig.scan();
      expect(rig.appliedChanges, hasLength(2), reason: 'the genuine record is applied');
    });

    test('a device that stops being allowed hands nothing more to the host', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1)]);
      var allowed = true;
      final reader = rig.reader(mayProceed: () async => allowed);
      final ok = await reader.scanPeers((changes) async {
        rig.applied.add(changes);
        return const [];
      });
      expect(ok, isTrue);
      expect(rig.appliedChanges, hasLength(2));

      await rig.write([rig.change(3, entity: 2)]);
      allowed = false; // changes between the read of the file and the hand-over
      final blocked = rig.reader(mayProceed: () async => allowed);
      expect(await rig.scan(blocked), isFalse);
      expect(rig.appliedChanges, hasLength(2));
      expect((await rig.peer()).headAuthorSeq, 2, reason: 'the cursor did not move');
    });

    test('a scan that loses permission after reading bytes is not a success', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1)]);
      var calls = 0;
      // The peer-entry check passes; the check before the hand-over does not.
      final reader = rig.reader(mayProceed: () async => calls++ == 0);
      expect(await rig.scan(reader), isFalse);
      expect(rig.appliedChanges, isEmpty);
      final peer = await rig.peer();
      expect(peer.cursorOffsetBytes, 0, reason: 'the cursor stayed behind');
      expect(peer.headAuthorSeq, isNot(2));
    });

    test('a record whose signature does not verify raises signature_invalid and stops there',
        () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1), rig.change(3, entity: 2)]);
      await reframe(rig, 1, (envelope) => Uint8List.fromList(envelope)..[envelope.length - 1] ^= 1);

      await rig.scan();

      expect(rig.appliedChanges, hasLength(1));
      expect((await rig.openAlarms()).map((a) => a.kind), [IntegrityAlarmKind.signatureInvalid.code]);
      final first = readRecords(rig.segment().readAsBytesSync()).first;
      expect((await rig.peer()).cursorOffsetBytes, first.endOffset, reason: 'cursor unmoved');
    });

    test('a record signed by another key than the one paired is refused', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)]);
      final other = await EnvelopeSigner.fromSeed(Uint8List(32)..fillRange(0, 32, 77));
      await (rig.readerDatabase.update(rig.readerDatabase.folderPeers))
          .write(FolderPeersCompanion(signPublicKey: Value(other.signPublicKey)));

      await rig.scan();
      expect(rig.applied, isEmpty);
      expect((await rig.openAlarms()).map((a) => a.kind), [IntegrityAlarmKind.signatureInvalid.code]);
    });

    test('an alarm names a stored peer as one line of plain text', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)]);
      final other = await EnvelopeSigner.fromSeed(Uint8List(32)..fillRange(0, 32, 77));
      await (rig.readerDatabase.update(rig.readerDatabase.folderPeers)).write(
          FolderPeersCompanion(
              deviceLabel: const Value('Kitchen\n\u{202E}tablet'),
              signPublicKey: Value(other.signPublicKey)));

      await rig.scan();
      final detail = (await rig.openAlarms()).single.detail;
      expect(detail, contains("Kitchen tablet's files"));
      expect(detail, isNot(contains('\n')));
      expect(detail, isNot(contains('\u{202E}')));
      expect((await rig.peer()).deviceLabel, 'Kitchen\n\u{202E}tablet',
          reason: 'cleaned when read, not rewritten');
    });

    test('a record that does not chain from the head raises its chain alarm', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1), rig.change(3, entity: 2)]);
      final records = readRecords(rig.segment().readAsBytesSync());
      // Remove the second record: the third now skips a place in the chain.
      rig.segment().writeAsBytesSync(Uint8List.fromList([
        ...encodeRecord(records[0].envelope),
        ...encodeRecord(records[2].envelope),
      ]));

      await rig.scan();
      expect(rig.appliedChanges, hasLength(1));
      expect((await rig.openAlarms()).map((a) => a.kind), [IntegrityAlarmKind.authorChainGap.code]);
    });
  });

  group('an alarm that stopped the stream', () {
    /// A rig holding records 1 to 3, none of them read yet, and the file's bytes.
    Future<(FilesRig, Uint8List)> threeRecords() async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1), rig.change(3, entity: 2)]);
      return (rig, rig.segment().readAsBytesSync());
    }

    /// Make the segment hold exactly [envelopes], each framed with a valid checksum.
    void hold(FilesRig rig, List<Uint8List> envelopes) => rig.segment().writeAsBytesSync(
        [for (final envelope in envelopes) ...encodeRecord(envelope)]);

    List<Uint8List> envelopesOf(Uint8List bytes) =>
        [for (final record in readRecords(bytes)) record.envelope];

    Future<void> breakSignature(FilesRig rig, int index) => reframe(rig, index,
        (envelope) => Uint8List.fromList(envelope)..[envelope.length - 1] ^= 1);

    Future<List<String>> openKinds(FilesRig rig) async =>
        [for (final alarm in await rig.openAlarms()) alarm.kind];

    final damages = <IntegrityAlarmKind, Future<void> Function(FilesRig, Uint8List)>{
      IntegrityAlarmKind.signatureInvalid: (rig, whole) => breakSignature(rig, 1),
      IntegrityAlarmKind.authorChainRewrite: (rig, whole) async {
        final first = envelopesOf(whole).first;
        hold(rig, [first, first]);
      },
      IntegrityAlarmKind.prevAuthorHashMismatch: (rig, whole) async {
        // The same author and key, but a different first record: the second is
        // signed correctly and links to something this device never read.
        final other = await FilesRig.open();
        await other.write([other.change(1, value: 'Another'), other.change(2, entity: 1)]);
        hold(rig, [
          envelopesOf(whole).first,
          envelopesOf(other.segment().readAsBytesSync())[1],
        ]);
      },
    };

    for (final MapEntry(key: kind, value: damage) in damages.entries) {
      test('${kind.code} clears once the file is repaired', () async {
        final (rig, whole) = await threeRecords();
        await damage(rig, whole);

        await rig.scan();
        expect(await openKinds(rig), [kind.code]);

        rig.segment().writeAsBytesSync(whole);
        expect(await rig.scan(), isTrue);
        expect(await openKinds(rig), isEmpty);
        expect(rig.appliedChanges, hasLength(3));
      });
    }

    test('it stays while the bad record is there', () async {
      final (rig, _) = await threeRecords();
      await breakSignature(rig, 1);

      for (var scan = 0; scan < 3; scan++) {
        await rig.scan();
        expect(await openKinds(rig), [IntegrityAlarmKind.signatureInvalid.code]);
      }
    });

    test('it stays when a scan reads nothing new', () async {
      final (rig, whole) = await threeRecords();
      await breakSignature(rig, 1);
      await rig.scan();

      rig.segment().writeAsBytesSync(
          Uint8List.sublistView(whole, 0, readRecords(whole).first.endOffset));
      await rig.scan();
      expect(await openKinds(rig), [IntegrityAlarmKind.signatureInvalid.code]);

      rig.segment().writeAsBytesSync(whole);
      await rig.scan();
      expect(await openKinds(rig), isEmpty);
    });

    test('a repair followed by a new fault leaves only the new alarm', () async {
      final (rig, whole) = await threeRecords();
      await breakSignature(rig, 1);
      await rig.scan();

      final envelopes = envelopesOf(whole);
      hold(rig, [envelopes[0], envelopes[1], envelopes[0]]);
      await rig.scan();

      expect(await openKinds(rig), [IntegrityAlarmKind.authorChainRewrite.code]);
    });

    test('a filled gap followed by a new fault leaves only the new alarm', () async {
      final (rig, whole) = await threeRecords();
      final envelopes = envelopesOf(whole);
      hold(rig, [envelopes[0], envelopes[2]]);
      await rig.scan();
      expect(await openKinds(rig), [IntegrityAlarmKind.authorChainGap.code]);

      rig.segment().writeAsBytesSync(whole);
      await breakSignature(rig, 2);
      await rig.scan();

      expect(await openKinds(rig), [IntegrityAlarmKind.signatureInvalid.code]);
    });

    test('a scan interrupted after a saved batch has already cleared it', () async {
      final rig = await FilesRig.open();
      final count = folderApplyBatchSize + 1;
      await rig.write([for (var i = 1; i <= count; i++) rig.change(i, entity: i % 4)]);
      final whole = rig.segment().readAsBytesSync();
      await breakSignature(rig, 1);
      await rig.scan();

      rig.segment().writeAsBytesSync(whole);
      var calls = 0;
      // The scan begins and the first batch is saved; then permission is lost.
      final reader = rig.reader(mayProceed: () async => calls++ < 2);
      expect(await rig.scan(reader), isFalse);

      expect((await rig.peer()).headAuthorSeq, count);
      expect(await openKinds(rig), isEmpty);
    });
  });

  group('refusals that skip one record', () {
    test('a chain-valid op with a clock beyond the skew bound is quarantined once, and the '
        'chain moves on', () async {
      final rig = await FilesRig.open();
      await rig.write([
        rig.change(1),
        rig.change(2, entity: 1, clockWallMs: rig.wall + 10 * 60 * 1000),
        rig.change(3, entity: 2),
      ]);

      await rig.scan();
      expect(rig.appliedChanges.map((c) => c.entityId), [rigEntities[0], rigEntities[2]]);
      expect(await rig.openAlarms(), isEmpty);
      final refused = await rig.quarantined();
      expect(refused, hasLength(1));
      expect(refused.single.reason, SyncRejectionReason.hlcInTheFuture.code);
      expect(refused.single.authorSeq, 2);
      expect((await rig.peer()).headAuthorSeq, 3);

      // The cursor is lost (a crash before it was written): the same bytes are
      // read again, and the refusal is not recorded twice.
      await (rig.readerDatabase.update(rig.readerDatabase.folderPeers)).write(
        const FolderPeersCompanion(
          cursorOffsetBytes: Value(0),
          headAuthorSeq: Value(0),
          headEnvelopeHash: Value(null),
          cursorFrameHash: Value(null),
        ),
      );
      await rig.scan();
      expect(await rig.quarantined(), hasLength(1));
    });

    test('a field clock beyond the skew bound is refused even when the op clock is fine',
        () async {
      final rig = await FilesRig.open();
      // A change with a foreign far-future field clock is a class-4 op whose op
      // clock is minted now: the field clock is the one that must be bounded.
      await rig.write([
        rig.change(1),
        rig.change(2,
            entity: 1, clock: Hlc(rig.wall + 3600 * 1000, 0, memberIdToHex(rigReaderId))),
      ]);

      await rig.scan();
      expect(rig.appliedChanges, hasLength(1));
      final refused = await rig.quarantined();
      expect(refused.single.reason, SyncRejectionReason.hlcInTheFuture.code);
    });
  });
}
