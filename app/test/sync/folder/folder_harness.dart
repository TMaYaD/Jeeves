/// A device syncing through a shared folder: a real [HostDevice] (both stores,
/// real DAOs, real host) with the op-log folder plugin attached over a real
/// directory.
///
/// Binding and pairing here write the same rows and files the setup does, so the
/// journeys can run without the screen; the setup has its own tests.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:uuid/uuid.dart';

import '../host/host_harness.dart';

class FolderDevice {
  FolderDevice._(this.device, this.host, this.keyStore, this.files);

  final HostDevice device;
  final SyncHostService host;
  final InMemoryDeviceKeyStore keyStore;
  final DirectorySegmentFolder files;
  late String folderId;
  OpLogFolderPlugin? plugin;

  /// Whether this device may use a folder; a test turns it off to stand in for
  /// "the person signed in".
  bool eligible = true;

  static Future<FolderDevice> open(
    String label,
    Directory folderDirectory, {
    HostDevice? existing,
  }) async {
    final device = existing ?? HostDevice.open(label);
    final host = await device.startHost();
    return FolderDevice._(
      device,
      host,
      InMemoryDeviceKeyStore(),
      DirectorySegmentFolder(folderDirectory),
    );
  }

  String get memberId => memberUuidFromNodeId(host.deviceNodeId);

  /// Set this device up in the folder: `folder.json` (created if absent), its key,
  /// its `member.json`, and the binding row.
  Future<void> bind({String? label}) async {
    final created = FolderFile(folderId: const Uuid().v4());
    await files.createIfAbsent(folderFileName, created.encode());
    folderId = FolderFile.parse(
      await files.read(folderFileName, offset: 0, maxBytes: maxMetadataFileBytes),
    ).folderId;
    final signer = await createFolderSigner(keyStore, folderId, memberId);
    await files.createIfAbsent(
      '$opsDirectoryName/$memberId/$memberFileName',
      MemberFile(
        folderId: folderId,
        memberId: memberId,
        signPublicKey: signer.signPublicKey,
        deviceLabel: label ?? device.label,
      ).encode(),
    );
    await device.sync.into(device.sync.folderSyncBindings).insert(
          FolderSyncBindingsCompanion.insert(
            folderId: folderId,
            folderLocation: 'test',
            memberId: memberId,
            deviceLabel: label ?? device.label,
            isActive: true,
            snapshotEnqueued: false,
            nextAuthorSeq: 1,
            segmentNumber: firstSegmentNumber,
            segmentLengthBytes: 0,
            lastEnqueuedSequence: 0,
          ),
        );
  }

  /// Pin [other]'s key, as pairing does after the person compared fingerprints.
  Future<void> pairWith(FolderDevice other) async {
    final member = MemberFile.parse(await files.read(
      '$opsDirectoryName/${other.memberId}/$memberFileName',
      offset: 0,
      maxBytes: maxMetadataFileBytes,
    ));
    await device.sync.into(device.sync.folderPeers).insert(
          FolderPeersCompanion.insert(
            folderId: folderId,
            memberId: member.memberId,
            signPublicKey: member.signPublicKey,
            deviceLabel: member.deviceLabel,
            pairedAtMs: device.wall.nowMs,
            cursorSegment: firstSegmentNumber,
            cursorOffsetBytes: 0,
            headAuthorSeq: 0,
          ),
        );
  }

  OpLogFolderPlugin buildPlugin({int? rollBytes, Duration? rollAge}) => OpLogFolderPlugin(
        database: device.sync,
        folder: files,
        keyStore: keyStore,
        folderId: folderId,
        isEligible: () async => eligible,
        nowMs: () => device.wall.nowMs,
        rollBytes: rollBytes ?? segmentRollBytes,
        rollAge: rollAge ?? segmentRollAge,
      );

  Future<void> attach({int? rollBytes, Duration? rollAge}) async {
    plugin = buildPlugin(rollBytes: rollBytes, rollAge: rollAge);
    await host.attach(plugin!);
  }

  Future<void> close() => device.close();
}

/// Settle [from]'s outbound changes, then let [to] read them and settle.
Future<void> propagate(FolderDevice from, FolderDevice to) async {
  await from.host.deliverAll();
  await to.plugin!.scan();
  await to.host.deliverAll();
}

/// Everything under `ops/` as `path → bytes`, for byte-for-byte comparison.
Map<String, Uint8List> snapshotOps(Directory root, {String? member}) {
  final result = <String, Uint8List>{};
  final ops = Directory('${root.path}/$opsDirectoryName');
  if (!ops.existsSync()) return result;
  for (final entity in ops.listSync(recursive: true)) {
    if (entity is! File) continue;
    final relative = entity.path.substring(root.path.length + 1);
    if (member != null && !relative.startsWith('$opsDirectoryName/$member/')) continue;
    result[relative] = entity.readAsBytesSync();
  }
  return result;
}

/// Every envelope in a member's segments, in file order.
List<Uint8List> envelopesOf(Directory root, String memberId) {
  final directory = Directory('${root.path}/$opsDirectoryName/$memberId');
  final names = [
    for (final file in directory.listSync().whereType<File>())
      if (parseSegmentFileName(file.uri.pathSegments.last) != null) file.uri.pathSegments.last,
  ]..sort();
  return [
    for (final name in names)
      ...readRecords(File('${directory.path}/$name').readAsBytesSync())
          .map((record) => record.envelope),
  ];
}

OpHeader headerOf(Uint8List envelope) => OpHeader.parse(envelope);
