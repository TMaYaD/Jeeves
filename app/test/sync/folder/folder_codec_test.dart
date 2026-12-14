import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_codec.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';

const _folderId = '0b8f2c1e-7a44-4d3e-9f10-5a6b7c8d9e0f';
const _member = '7c1d9a52-3e0b-4f6a-8d21-94b0c5e7f1a3';
const _other = '11111111-2222-4333-8444-555555555555';
const _entity = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';

void main() {
  late EnvelopeSigner signer;
  final memberHex = memberIdToHex(_member);
  final otherHex = memberIdToHex(_other);
  Hlc minted() => Hlc(9000, 0, memberHex);

  setUpAll(() async {
    signer = await EnvelopeSigner.fromSeed(Uint8List(32)..fillRange(0, 32, 5));
  });

  Future<Uint8List> encode(Change change, {int seq = 1}) async => (await encodeChange(
        change,
        signer: signer,
        folderId: _folderId,
        memberId: _member,
        opId: '00000000-0000-4000-8000-000000000001',
        authorSeq: seq,
        prevAuthorHash: null,
        mintClock: minted,
      ))!;

  Change decode(Uint8List envelope, {int nowMs = 10000, String folder = _folderId}) =>
      changeOfEnvelope(OpHeader.parse(envelope), envelope, folderId: folder, nowMs: nowMs);

  test('a change stamped by this member is a class-1 op and reads back identical', () async {
    final change = Change(
      collection: 'todos',
      entityId: _entity,
      fields: {
        'title': ClockedValue('Ship it', Hlc(5000, 1, memberHex)),
        'notes': ClockedValue(null, Hlc(5000, 1, memberHex)),
      },
    );
    final envelope = await encode(change);
    expect(OpHeader.parse(envelope).opClass, opClassContent);
    final read = decode(envelope);
    expect(read.collection, 'todos');
    expect(read.entityId, _entity);
    expect(read.fields['title']!.value, 'Ship it');
    expect(read.fields['title']!.hlc, Hlc(5000, 1, memberHex));
    expect(read.fields['notes']!.hlc, Hlc(5000, 1, memberHex));
    expect(read.tombstone, isNull);
  });

  test('a change carrying clocks of other devices is class 4 and keeps every clock', () async {
    final change = Change(
      collection: 'todos',
      entityId: _entity,
      fields: {
        'title': ClockedValue('A', Hlc(5000, 0, otherHex)),
        'status': ClockedValue('open', Hlc(6000, 3, memberHex)),
      },
      tombstone: Hlc(7000, 2, otherHex),
    );
    final envelope = await encode(change);
    expect(OpHeader.parse(envelope).opClass, opClassCompaction);
    final read = decode(envelope);
    expect(read.fields['title']!.hlc, Hlc(5000, 0, otherHex));
    expect(read.fields['status']!.hlc, Hlc(6000, 3, memberHex));
    expect(read.tombstone, Hlc(7000, 2, otherHex));
  });

  test('a deletion by this member is a class-1 tombstone at its clock', () async {
    final change = Change(
      collection: 'todos',
      entityId: _entity,
      tombstone: Hlc(5000, 0, memberHex),
    );
    final read = decode(await encode(change));
    expect(read.tombstone, Hlc(5000, 0, memberHex));
    expect(read.fields, isEmpty);
  });

  test('a change with no clock, or an id that is not a UUID, is not carried', () async {
    expect(
      await encodeChange(
        const Change(collection: 'todos', entityId: _entity),
        signer: signer,
        folderId: _folderId,
        memberId: _member,
        opId: '00000000-0000-4000-8000-000000000001',
        authorSeq: 1,
        prevAuthorHash: null,
        mintClock: minted,
      ),
      isNull,
    );
    expect(
      await encodeChange(
        Change(
          collection: 'todos',
          entityId: 'not-a-uuid',
          fields: {'title': ClockedValue('x', Hlc(5000, 0, memberHex))},
        ),
        signer: signer,
        folderId: _folderId,
        memberId: _member,
        opId: '00000000-0000-4000-8000-000000000001',
        authorSeq: 1,
        prevAuthorHash: null,
        mintClock: minted,
      ),
      isNull,
    );
  });

  group('refusals', () {
    Future<Uint8List> one({Hlc? fieldClock, Hlc? tombstone}) => encode(Change(
          collection: 'todos',
          entityId: _entity,
          fields: {'title': ClockedValue('x', fieldClock ?? Hlc(5000, 0, otherHex))},
          tombstone: tombstone,
        ));

    void expectRefused(Uint8List envelope, SyncRejectionReason reason, {int nowMs = 10000}) {
      expect(
        () => decode(envelope, nowMs: nowMs),
        throwsA(isA<SyncRejection>().having((e) => e.reason, 'reason', reason)),
      );
    }

    test('an op naming another folder', () async {
      final envelope = await one();
      expect(
        () => decode(envelope, folder: _other),
        throwsA(isA<SyncRejection>()
            .having((e) => e.reason, 'reason', SyncRejectionReason.workspaceMismatch)),
      );
    });

    test('an op clock beyond the skew bound', () async {
      final envelope = await encode(Change(
        collection: 'todos',
        entityId: _entity,
        fields: {'title': ClockedValue('x', Hlc(1000000, 0, memberHex))},
      ));
      expectRefused(envelope, SyncRejectionReason.hlcInTheFuture);
    });

    test('a field clock beyond the skew bound', () async {
      final envelope = await one(fieldClock: Hlc(10000 + folderFutureSkewBoundMs + 1, 0, otherHex));
      expectRefused(envelope, SyncRejectionReason.hlcInTheFuture);
      // Exactly at the bound is still accepted.
      expect(decode(await one(fieldClock: Hlc(10000 + folderFutureSkewBoundMs, 0, otherHex))),
          isA<Change>());
    });

    test('a tombstone clock beyond the skew bound', () async {
      final envelope = await one(tombstone: Hlc(10000 + folderFutureSkewBoundMs + 1, 0, otherHex));
      expectRefused(envelope, SyncRejectionReason.hlcInTheFuture);
    });
  });
}
