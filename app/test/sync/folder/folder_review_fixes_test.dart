/// Behaviour the review of the folder plugin asked for: an interrupted first
/// setup resumes, a rollback of this device's own file is found without another
/// edit, the host's refusals are kept, a held peer is not a successful scan, and
/// a change too large for a record stays visible.
@TestOn('!browser')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/folder_alarms.dart';
import 'package:jeeves/sync/folder/folder_health.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/folder_reader.dart';
import 'package:jeeves/sync/folder/folder_refusal.dart';
import 'package:jeeves/sync/folder/folder_setup.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_rejection.dart';

import 'folder_harness.dart';

const String _userId = 'folder-review-user';
const String _outcomeA = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';

Directory _tempFolder() {
  final directory = Directory.systemTemp.createTempSync('folder-review-');
  addTearDown(() => directory.deleteSync(recursive: true));
  return directory;
}

Future<(FolderDevice, FolderDevice)> _pairedPair(Directory directory) async {
  final a = await FolderDevice.open('a', directory);
  final b = await FolderDevice.open('b', directory);
  addTearDown(a.close);
  addTearDown(b.close);
  await a.bind();
  await b.bind();
  await a.pairWith(b);
  await b.pairWith(a);
  return (a, b);
}

FolderReader _readerOf(FolderDevice device) => FolderReader(
      database: device.device.sync,
      folder: device.files,
      folderId: device.folderId,
      alarms: FolderAlarms(
        database: device.device.sync,
        folderId: device.folderId,
        nowMs: () => device.device.wall.nowMs,
      ),
      nowMs: () => device.device.wall.nowMs,
    );

/// A folder where [name]'s size is reported but its bytes do not come back, as a
/// document provider can do.
class _ReadsNothing implements SegmentFolder {
  _ReadsNothing(this._inner, this.name);

  final SegmentFolder _inner;
  final String name;

  @override
  Future<List<String>> listDirectories(String directory) => _inner.listDirectories(directory);

  @override
  Future<List<String>> listFiles(String directory) => _inner.listFiles(directory);

  @override
  Future<int?> length(String path) => _inner.length(path);

  @override
  Future<Uint8List> read(String path, {required int offset, required int maxBytes}) async =>
      path.endsWith(name)
          ? Uint8List(0)
          : await _inner.read(path, offset: offset, maxBytes: maxBytes);

  @override
  Future<void> append(String path, Uint8List bytes) => _inner.append(path, bytes);

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) =>
      _inner.createIfAbsent(path, bytes);
}

void main() {
  group('an interrupted first setup', () {
    test('resumes with the saved key when member.json was created empty', () async {
      final directory = _tempFolder();
      final first = await FolderDevice.open('first', directory);
      final second = await FolderDevice.open('second', directory);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.bind();

      // What a failed first write leaves: the key saved, an empty member file,
      // and no binding.
      final signer = await createFolderSigner(second.keyStore, first.folderId, second.memberId);
      Directory('${directory.path}/ops/${second.memberId}').createSync(recursive: true);
      File('${directory.path}/ops/${second.memberId}/member.json').writeAsBytesSync(const []);

      await second.bind();

      final member = MemberFile.parse(
          File('${directory.path}/ops/${second.memberId}/member.json').readAsBytesSync());
      expect(member.signPublicKey, signer.signPublicKey);
      final bindings =
          await second.device.sync.select(second.device.sync.folderSyncBindings).get();
      expect(bindings.single.isActive, isTrue);
    });

    test('resumes with the saved key when no member file was written', () async {
      final directory = _tempFolder();
      final first = await FolderDevice.open('first', directory);
      final second = await FolderDevice.open('second', directory);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.bind();
      await createFolderSigner(second.keyStore, first.folderId, second.memberId);

      await second.bind();

      expect(
          File('${directory.path}/ops/${second.memberId}/member.json').existsSync(), isTrue);
    });

    test('finishes a member.json that was cut off part way through', () async {
      final directory = _tempFolder();
      final first = await FolderDevice.open('first', directory);
      final second = await FolderDevice.open('second', directory);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.bind();
      final signer = await createFolderSigner(second.keyStore, first.folderId, second.memberId);
      final expected = MemberFile(
        folderId: first.folderId,
        memberId: second.memberId,
        signPublicKey: signer.signPublicKey,
        deviceLabel: 'second',
      ).encode();
      Directory('${directory.path}/ops/${second.memberId}').createSync(recursive: true);
      final file = File('${directory.path}/ops/${second.memberId}/member.json')
        ..writeAsBytesSync(expected.sublist(0, expected.length ~/ 2));

      await second.bind();

      expect(file.readAsBytesSync(), expected);
      final bindings =
          await second.device.sync.select(second.device.sync.folderSyncBindings).get();
      expect(bindings.single.isActive, isTrue);
    });

    test('resumes with the saved key when member.json was complete but the binding was not recorded',
        () async {
      final directory = _tempFolder();
      final first = await FolderDevice.open('first', directory);
      final second = await FolderDevice.open('second', directory);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.bind();
      // What a setup cut off after its member file leaves: the key saved, the
      // whole member file, and no binding.
      final signer = await createFolderSigner(second.keyStore, first.folderId, second.memberId);
      final expected = MemberFile(
        folderId: first.folderId,
        memberId: second.memberId,
        signPublicKey: signer.signPublicKey,
        deviceLabel: 'second',
      ).encode();
      Directory('${directory.path}/ops/${second.memberId}').createSync(recursive: true);
      final file = File('${directory.path}/ops/${second.memberId}/member.json')
        ..writeAsBytesSync(expected);

      await second.bind();

      expect(file.readAsBytesSync(), expected);
      final bindings =
          await second.device.sync.select(second.device.sync.folderSyncBindings).get();
      expect(bindings.single.isActive, isTrue);
      expect(bindings.single.memberId, second.memberId);
      expect(bindings.single.nextAuthorSeq, 1);
      final stored = await readFolderSigner(second.keyStore, first.folderId);
      expect(stored!.signPublicKey, signer.signPublicKey);
    });

    test('refuses a cut-off member.json that is not the start of its own', () async {
      final directory = _tempFolder();
      final first = await FolderDevice.open('first', directory);
      final second = await FolderDevice.open('second', directory);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.bind();
      await createFolderSigner(second.keyStore, first.folderId, second.memberId);
      final other = MemberFile(
        folderId: first.folderId,
        memberId: second.memberId,
        signPublicKey: Uint8List(32),
        deviceLabel: 'second',
      ).encode();
      Directory('${directory.path}/ops/${second.memberId}').createSync(recursive: true);
      final cut = other.sublist(0, other.length - 5);
      final file = File('${directory.path}/ops/${second.memberId}/member.json')
        ..writeAsBytesSync(cut);

      await expectLater(second.bind(), throwsA(isA<FolderSyncRefusal>()));

      expect(file.readAsBytesSync(), cut);
    });

    test('refuses a member.json that reports a size but reads back short', () async {
      final directory = _tempFolder();
      final first = await FolderDevice.open('first', directory);
      final second = await FolderDevice.open('second', directory);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.bind();
      final signer = await createFolderSigner(second.keyStore, first.folderId, second.memberId);
      final expected = MemberFile(
        folderId: first.folderId,
        memberId: second.memberId,
        signPublicKey: signer.signPublicKey,
        deviceLabel: 'second',
      ).encode();
      Directory('${directory.path}/ops/${second.memberId}').createSync(recursive: true);
      final cut = expected.sublist(0, expected.length ~/ 2);
      final file = File('${directory.path}/ops/${second.memberId}/member.json')
        ..writeAsBytesSync(cut);
      final setup = FolderSyncSetup(
        database: second.device.sync,
        folder: _ReadsNothing(second.files, 'member.json'),
        keyStore: second.keyStore,
        isEligible: () async => true,
        nowMs: () => second.device.wall.nowMs,
      );

      await expectLater(
        setup.bind(
          folderLocation: 'test',
          deviceNodeIdHex: second.host.deviceNodeId,
          deviceLabel: 'second',
        ),
        throwsA(isA<FolderSyncRefusal>()),
      );

      expect(file.readAsBytesSync(), cut);
    });

    test('still refuses a member directory that holds segments', () async {
      final directory = _tempFolder();
      final first = await FolderDevice.open('first', directory);
      final second = await FolderDevice.open('second', directory);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.bind();
      Directory('${directory.path}/ops/${second.memberId}').createSync(recursive: true);
      File('${directory.path}/ops/${second.memberId}/000001.log').writeAsBytesSync([1, 2, 3]);

      expect(second.bind(), throwsA(isA<FolderSyncRefusal>()));
    });
  });

  group('this device\'s own file', () {
    test('a rollback is found by a scan, without another edit', () async {
      final directory = _tempFolder();
      final (a, b) = await _pairedPair(directory);
      await a.attach();
      await b.attach();
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await propagate(a, b);

      final segment = File('${directory.path}/ops/${a.memberId}/000001.log');
      final whole = segment.readAsBytesSync();
      segment.writeAsBytesSync(Uint8List.sublistView(whole, 0, whole.length - 1));
      await a.plugin!.scan();

      final alarms = await a.device.sync.select(a.device.sync.integrityAlarms).get();
      expect(
          alarms.where((row) => row.resolvedAt == null).map((row) => row.kind),
          ['segment_rolled_back']);
    });
  });

  group('the reader', () {
    test('keeps what the host refuses, and moves past it', () async {
      final directory = _tempFolder();
      final (a, b) = await _pairedPair(directory);
      await a.attach();
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await a.host.deliverAll();

      // The host refuses with a reason of its own, and the row says which.
      const hostRefusal =
          SyncRejection(SyncRejectionReason.preferenceValueWithoutKey, 'refused by the host');
      Future<List<RefusedChange>> refuseEveryOne(List<Change> changes) async {
        final refused = <RefusedChange>[];
        for (final change in changes) {
          refused.add((change: change, rejection: hostRefusal));
        }
        return refused;
      }

      final everyPeerRead = await _readerOf(b).scanPeers(refuseEveryOne);

      expect(everyPeerRead, isTrue);
      final refusals = await b.device.sync.select(b.device.sync.quarantinedOps).get();
      expect(refusals, isNotEmpty);
      expect(refusals.first.reason, SyncRejectionReason.preferenceValueWithoutKey.code);
      expect(refusals.first.detail, 'refused by the host');
      final peer = await b.device.sync.select(b.device.sync.folderPeers).getSingle();
      expect(peer.cursorOffsetBytes, greaterThan(0), reason: 'the cursor moves past it');

      // Read again: the same bytes are not recorded twice.
      await _readerOf(b).scanPeers(refuseEveryOne);
      expect(await b.device.sync.select(b.device.sync.quarantinedOps).get(),
          hasLength(refusals.length));
    });

    test('a peer held by a rollback alarm is not a successful scan', () async {
      final directory = _tempFolder();
      final (a, b) = await _pairedPair(directory);
      await a.attach();
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
      await a.host.deliverAll();
      expect(await _readerOf(b).scanPeers((changes) async => const []), isTrue);

      final segment = File('${directory.path}/ops/${a.memberId}/000001.log');
      final whole = segment.readAsBytesSync();
      segment.writeAsBytesSync(Uint8List.sublistView(whole, 0, whole.length - 1));

      expect(await _readerOf(b).scanPeers((changes) async => const []), isFalse);
    });
  });

  test('a change too large for a record is counted as a refusal', () {
    final rows = FolderSyncRows(
      folderId: 'f',
      alarms: const <IntegrityAlarmRow>[],
      refusals: const <QuarantineRow>[],
      pendingRecordCount: 0,
      oversizeSkippedCount: 2,
    );

    final health = folderHealthOf(rows);

    expect(health.quarantineCount, 2);
    expect(health.reportableQuarantineCount, 2);
  });
}
