/// A device syncing through a shared folder: a real [HostDevice] (both stores,
/// real DAOs, real host) with the op-log folder plugin attached over a real
/// directory.
///
/// Binding and pairing here write the same rows and files the setup does, so the
/// journeys can run without the screen; the setup has its own tests.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/folder_setup.dart';
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';

import '../host/host_harness.dart';

class FolderDevice {
  FolderDevice._(this.device, this.host, this.keyStore, this.files) {
    setup = FolderSyncSetup(
      database: device.sync,
      folder: files,
      keyStore: keyStore,
      isEligible: () async => eligible,
      nowMs: () => device.wall.nowMs,
    );
  }

  final HostDevice device;
  final SyncHostService host;
  final InMemoryDeviceKeyStore keyStore;
  final DirectorySegmentFolder files;
  late final FolderSyncSetup setup;
  late String folderId;
  OpLogFolderPlugin? plugin;

  /// Whether this device may use a folder; a test turns it off to stand in for
  /// "the person signed in".
  bool eligible = true;

  /// When set, the plugin's eligibility answers go through it: it is called with
  /// the number of the answer asked for since [armEligibilityHook], and a test
  /// can hold an answer back to interleave `stop()` with it.
  Future<void> Function(int call)? eligibilityHook;
  int _eligibilityCalls = 0;

  void armEligibilityHook(Future<void> Function(int call) hook) {
    _eligibilityCalls = 0;
    eligibilityHook = hook;
  }

  Future<bool> _pluginEligibility() async {
    final hook = eligibilityHook;
    if (hook != null) await hook(_eligibilityCalls++);
    return eligible;
  }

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

  /// Set this device up in the folder, as the screen does: `folder.json` (created
  /// if absent), its key, its `member.json`, and the binding row.
  Future<void> bind({String? label}) async {
    folderId = await setup.bind(
      folderLocation: 'test',
      deviceNodeIdHex: host.deviceNodeId,
      deviceLabel: label ?? device.label,
    );
  }

  /// Pair with [other] as the screen does: pins the key from the candidate list
  /// the person saw, unless [shownKey] says otherwise.
  Future<void> pairWith(FolderDevice other, {Uint8List? shownKey}) async {
    final key = shownKey ??
        (await setup.candidates(folderId))
            .firstWhere((candidate) => candidate.memberId == other.memberId)
            .signPublicKey ??
        Uint8List(32); // a member with a problem has no key; setup refuses it itself
    await setup.pair(folderId, other.memberId, expectedSignPublicKey: key);
  }

  OpLogFolderPlugin buildPlugin({int? rollBytes, Duration? rollAge}) => OpLogFolderPlugin(
        database: device.sync,
        folder: files,
        keyStore: keyStore,
        folderId: folderId,
        isEligible: _pluginEligibility,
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

/// Runs [body] and collects the real periodic timers it starts at the folder scan
/// interval, so a test can tell whether the plugin's scan timer is still alive.
Future<T> recordingScanTimers<T>(List<Timer> into, Future<T> Function() body) {
  return runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createPeriodicTimer: (self, parent, zone, period, callback) {
        final timer = parent.createPeriodicTimer(zone, period, callback);
        if (period == folderScanInterval) into.add(timer);
        return timer;
      },
    ),
  );
}
