import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';

const _folderId = '0b8f2c1e-7a44-4d3e-9f10-5a6b7c8d9e0f';
const _memberId = '7c1d9a52-3e0b-4f6a-8d21-94b0c5e7f1a3';

Uint8List _json(Map<String, Object?> value) => Uint8List.fromList(utf8.encode(jsonEncode(value)));

void main() {
  late Uint8List publicKey;

  setUpAll(() async {
    publicKey = (await EnvelopeSigner.fromSeed(Uint8List(32)..fillRange(0, 32, 3))).signPublicKey;
  });

  Map<String, Object?> memberJson() => {
        'version': 1,
        'folder_id': _folderId,
        'member_id': _memberId,
        'sign_public_key': base64Encode(publicKey),
        'device_label': 'Phone',
      };

  group('folder.json', () {
    test('round trips', () {
      final bytes = const FolderFile(folderId: _folderId).encode();
      expect(FolderFile.parse(bytes).folderId, _folderId);
    });

    test('an unknown field, a wrong type, an oversize file and an unknown version are refused', () {
      final base = {'format': folderFormatName, 'version': 1, 'folder_id': _folderId};
      expect(() => FolderFile.parse(_json({...base, 'extra': 1})), throwsA(isA<FolderMetadataRefusal>()));
      expect(() => FolderFile.parse(_json({...base, 'folder_id': 7})), throwsA(isA<FolderMetadataRefusal>()));
      expect(() => FolderFile.parse(_json({...base, 'folder_id': 'not-a-uuid'})),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => FolderFile.parse(_json({...base, 'version': 2})), throwsA(isA<FolderMetadataRefusal>()));
      expect(() => FolderFile.parse(_json({...base, 'format': 'other'})),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => FolderFile.parse(Uint8List(maxMetadataFileBytes + 1)),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => FolderFile.parse(Uint8List.fromList([1, 2, 3])),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => FolderFile.parse(_json({'folder_id': _folderId})),
          throwsA(isA<FolderMetadataRefusal>()));
    });
  });

  group('member.json', () {
    test('round trips', () {
      final parsed = MemberFile.parse(MemberFile(
        folderId: _folderId,
        memberId: _memberId,
        signPublicKey: publicKey,
        deviceLabel: 'Phone',
      ).encode());
      expect(parsed.memberId, _memberId);
      expect(parsed.signPublicKey, publicKey);
      expect(parsed.deviceLabel, 'Phone');
    });

    test('the device label is read as one line of plain text', () {
      final parsed = MemberFile.parse(
          _json({...memberJson(), 'device_label': 'Kitchen\n\u{202E}tablet\u{2066}'}));
      expect(parsed.deviceLabel, 'Kitchen tablet');
    });

    test('a device label with no visible name is refused', () {
      expect(
          () => MemberFile.parse(_json({...memberJson(), 'device_label': '\n\u{202E}'})),
          throwsA(isA<FolderMetadataRefusal>()));
    });

    test('every malformed field is refused', () {
      expect(() => MemberFile.parse(_json({...memberJson(), 'extra': true})),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => MemberFile.parse(_json({...memberJson(), 'version': 9})),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => MemberFile.parse(_json({...memberJson(), 'member_id': '../x'})),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => MemberFile.parse(_json({...memberJson(), 'device_label': ''})),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => MemberFile.parse(_json({...memberJson(), 'device_label': 'x' * 65})),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(() => MemberFile.parse(_json({...memberJson(), 'sign_public_key': '!!'})),
          throwsA(isA<FolderMetadataRefusal>()));
      expect(
          () => MemberFile.parse(
              _json({...memberJson(), 'sign_public_key': base64Encode([1, 2, 3])})),
          throwsA(isA<FolderMetadataRefusal>()));
    });
  });

  test('a member id is a node id written as a canonical UUID', () {
    final id = memberUuidFromNodeId('0b8f2c1e7a444d3e9f105a6b7c8d9e0f');
    expect(id, _folderId);
    expect(isCanonicalUuid(id), isTrue);
  });

  test('the fingerprint is the 8-byte key id as hex in groups of four', () {
    final fingerprint = keyFingerprint(publicKey);
    expect(fingerprint, matches(RegExp(r'^[0-9a-f]{4}( [0-9a-f]{4}){3}$')));
    expect(fingerprint.replaceAll(' ', ''),
        deriveKeyId(publicKey).map((b) => b.toRadixString(16).padLeft(2, '0')).join());
  });

  group('the signing key', () {
    test('is created once per folder, read back, and never replaced', () async {
      final store = InMemoryDeviceKeyStore();
      expect(await readFolderSigner(store, _folderId), isNull);
      final created = await createFolderSigner(store, _folderId, _memberId);
      final read = await readFolderSigner(store, _folderId);
      expect(read!.signPublicKey, created.signPublicKey);
      await expectLater(createFolderSigner(store, _folderId, _memberId), throwsStateError);
      expect(await readFolderSigner(store, 'another-folder'), isNull);
    });
  });
}
