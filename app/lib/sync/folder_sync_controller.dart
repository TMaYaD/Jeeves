/// What the settings screen drives: turn folder sync on or off, pair, and bring an
/// active binding back at launch.
///
/// The decisions live in [FolderSyncSetup] and [OpLogFolderPlugin]; this only
/// composes them with the host and the platform's folder access, one lifecycle
/// operation at a time. It lives beside the plugin, not inside it: it names the
/// host service, which the carrier code must not.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

import 'device_key_store.dart';
import 'folder/folder_metadata.dart';
import 'folder/folder_refusal.dart';
import 'folder/folder_setup.dart';
import 'folder/op_log_folder_plugin.dart';
import 'folder/segment_folder.dart';
import 'host/sync_host_service.dart';
import 'sync_database.dart';

/// Opens a [SegmentFolder] for a stored location (a path, or an Android tree URI).
typedef SegmentFolderOpener = SegmentFolder Function(String location);

/// How often an attached plugin looks for other devices' changes.
const Duration folderScanInterval = Duration(seconds: 30);

/// Whether folder sync is working on this device. Held in memory only.
enum FolderSyncRunState {
  /// Folder sync is off, or nothing has tried to start it yet.
  notRunning,

  /// A plugin is being attached, and the last attempt had not failed.
  starting,

  /// The last pass could write and read the folder.
  running,

  /// Folder sync is on, and its last attempt to use the folder did not work.
  failing,
}

class FolderSyncSummary {
  const FolderSyncSummary({
    required this.folderId,
    required this.folderLocation,
    required this.deviceLabel,
    required this.fingerprint,
    required this.members,
  });

  final String folderId;
  final String folderLocation;
  final String deviceLabel;

  /// This device's key fingerprint, for the person to compare on the other device.
  final String fingerprint;
  final List<FolderMemberCandidate> members;
}

class FolderSyncController {
  FolderSyncController({
    required this.host,
    required this.database,
    required this.keyStore,
    required this.openFolder,
    required this.isEligible,
    required this.nowMs,
    this.ownDeviceName,
    this.onBindingChanged,
  });

  final SyncHostService host;
  final SyncDatabase database;
  final DeviceKeyStore keyStore;
  final SegmentFolderOpener openFolder;
  final FolderEligibility isEligible;
  final int Function() nowMs;

  /// This device's name as the person gave it, if they did.
  final Future<String?> Function()? ownDeviceName;

  /// Told after turning on, resuming or turning off — and whenever the binding
  /// changed even though the operation then failed — so what reads the binding
  /// (the vault, the screens) reads it again.
  final void Function()? onBindingChanged;

  FolderSyncSetup _setupFor(SegmentFolder folder) => FolderSyncSetup(
        database: database,
        folder: folder,
        keyStore: keyStore,
        isEligible: isEligible,
        nowMs: nowMs,
      );

  Future<FolderSyncBindingRow?> activeBinding() => (database.select(database.folderSyncBindings)
        ..where((row) => row.isActive.equals(true))
        ..limit(1))
      .getSingleOrNull();

  /// The name this device goes by in the folder: the name the person gave it, or
  /// `Device` and the first four characters of its node id.
  Future<String> defaultDeviceLabel() async {
    final named = (await ownDeviceName?.call())?.trim();
    if (named != null && named.isNotEmpty && named.length <= maxDeviceLabelLength) return named;
    return 'Device ${host.deviceNodeId.substring(0, 4)}';
  }

  /// Bind this device to the folder at [location] and attach the plugin.
  ///
  /// [acknowledgedUnencrypted] is the person's yes to "Jeeves does not encrypt this
  /// folder"; without it nothing is written.
  Future<void> turnOn({
    required String location,
    String? deviceLabel,
    required bool acknowledgedUnencrypted,
  }) async {
    if (!acknowledgedUnencrypted) {
      throw const FolderSyncRefusal(
          'Confirm that you understand the folder is not encrypted first.');
    }
    final label = deviceLabel ?? await defaultDeviceLabel();
    await _inLifecycle(() async {
      // With no folder on, a cursor still on record must go before this one is
      // bound: attaching would resume from it, and what was written and then
      // deleted while sync was off would be delivered step by step. With a
      // folder on, its cursor stays: changes may still be owed to it.
      if (await activeBinding() == null) {
        await _forgetCursor();
        // A write still waiting to be merged is merged now, while no cursor
        // owes it to the folder. Merged after the cursor is recorded, a text and
        // its deletion would be delivered one after the other. A drain that
        // fails leaves folder sync off.
        await host.drain();
      }
      final folder = openFolder(location);
      final folderId = await _setupFor(folder).bind(
        folderLocation: location,
        deviceNodeIdHex: host.deviceNodeId,
        deviceLabel: label,
      );
      try {
        await _attach(folderId, folder);
        _attachNeedsRetry = false;
      } on Object {
        // The binding is saved and stays on; the next foreground or timer tick
        // attaches it again, with the cursor and queued records kept.
        _attachNeedsRetry = true;
        _setRunState(FolderSyncRunState.failing);
        rethrow;
      } finally {
        onBindingChanged?.call();
      }
    });
  }

  /// Bring the binding that is still turned on back at launch. A device that may
  /// no longer use a folder — it signed in, enrolled, or started another plugin —
  /// has the binding turned off instead, and its cursor forgotten.
  Future<void> resume() async {
    await _inLifecycle(() async {
      try {
        final binding = await activeBinding();
        if (binding == null) {
          _setRunState(FolderSyncRunState.notRunning);
          await _forgetCursor();
          return;
        }
        if (!await isEligible()) {
          await _turnOffBinding(binding);
          return;
        }
        try {
          await _attach(binding.folderId, openFolder(binding.folderLocation));
          _attachNeedsRetry = false;
        } on Object {
          // The folder was not usable (a card out, a syncer not yet mounted).
          // The binding, the cursor and the queued records are all kept; the
          // next foreground or timer tick tries again.
          _attachNeedsRetry = true;
          rethrow;
        }
      } on Object {
        _setRunState(FolderSyncRunState.failing);
        rethrow;
      }
    });
    onBindingChanged?.call();
  }

  /// Whether the last attempt to attach failed, so the next tick must try again.
  bool _attachNeedsRetry = false;
  bool _retryRunning = false;

  /// Try to attach again after a failed attach, if one is owed. Quiet: a folder
  /// that is still unusable is tried again on the next tick.
  Future<void> retryAttachIfNeeded() async {
    if (!_attachNeedsRetry || _retryRunning) return;
    _retryRunning = true;
    try {
      await resume();
    } on Object catch (error) {
      debugPrint('folder sync: attaching again failed — $error');
    } finally {
      _retryRunning = false;
    }
  }

  /// Look for other devices' changes soon, as the app returns to the foreground;
  /// or, when the plugin never attached, try to attach again.
  void requestScan() {
    final plugin = _plugin;
    if (plugin != null) {
      plugin.requestScan();
    } else {
      retryAttachIfNeeded();
    }
  }

  /// Look for other devices' changes now, and wait for it. A folder that cannot be
  /// read right now is logged, not thrown: the timer reads it again.
  Future<void> scanNow() async {
    try {
      await _plugin?.scan();
    } on Object catch (error) {
      debugPrint('folder sync: the folder was not read — $error');
    }
  }

  OpLogFolderPlugin? _plugin;

  FolderSyncRunState _runState = FolderSyncRunState.notRunning;
  final StreamController<FolderSyncRunState> _runStateChanges =
      StreamController<FolderSyncRunState>.broadcast();

  FolderSyncRunState get runState => _runState;

  /// The current [runState] on listen, then each change.
  Stream<FolderSyncRunState> watchRunState() => Stream.multi((listener) {
        // No await between the two, so no change can fall between them.
        listener.add(_runState);
        final changes = _runStateChanges.stream.listen(listener.add);
        listener.onCancel = changes.cancel;
      });

  void _setRunState(FolderSyncRunState next) {
    if (next == _runState) return;
    _runState = next;
    _runStateChanges.add(next);
  }

  void _applyPass(bool folderUsable) =>
      _setRunState(folderUsable ? FolderSyncRunState.running : FolderSyncRunState.failing);

  /// Turn on, resume and turn off run one at a time. Two attaches at once must not
  /// take each other's registration away, and a turn-off must not slip between a
  /// resume reading the binding and its attach recording a cursor.
  Future<void> _lifecycleTail = Future<void>.value();

  Future<T> _inLifecycle<T>(Future<T> Function() operation) {
    final run = _lifecycleTail.then((_) => operation());
    _lifecycleTail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  /// The plugin [_attach] is starting right now, if any. Turn Off stops it at once
  /// instead of letting its first pass run while Turn Off waits its turn. A Turn
  /// Off that arrives before the plugin exists is remembered by
  /// [_turnOffsWaiting].
  OpLogFolderPlugin? _starting;

  /// Turn Offs that were asked for and are still waiting for their turn. While
  /// there is one, [_attach] starts no plugin: the person has turned sync off.
  int _turnOffsWaiting = 0;

  Future<void> _attach(String folderId, SegmentFolder folder) async {
    // A retry after a failure says nothing until it knows: the failure stands.
    if (_runState != FolderSyncRunState.failing) _setRunState(FolderSyncRunState.starting);
    // A plugin still attached from an earlier attempt is stopped first, so the
    // host's registration and `_plugin` always name the same one.
    if (_plugin != null) {
      _plugin = null;
      await host.detach(opLogFolderPluginId);
    }
    // No await between this check and setting [_starting]: a Turn Off then
    // either is seen here or finds the plugin to stop.
    if (_turnOffsWaiting > 0) return;
    // What the plugin reported while starting, applied once it is attached.
    bool? startPassUsable;
    late final OpLogFolderPlugin plugin;
    plugin = OpLogFolderPlugin(
      database: database,
      folder: folder,
      keyStore: keyStore,
      folderId: folderId,
      isEligible: isEligible,
      nowMs: nowMs,
      scanInterval: folderScanInterval,
      onPassFinished: (folderUsable) {
        // A report from a plugin that is no longer current is ignored.
        if (identical(plugin, _plugin)) {
          _applyPass(folderUsable);
        } else if (identical(plugin, _starting)) {
          startPassUsable = folderUsable;
        }
      },
    );
    _starting = plugin;
    try {
      await host.attach(plugin);
    } on Object {
      // The plugin never started, so the host must not keep it. The cursor is
      // kept, though: the changes made while the folder was unreachable are still
      // owed, and the next attach resumes from the same place. Only turning
      // folder sync off forgets the cursor.
      try {
        await host.detach(opLogFolderPluginId);
      } on Object catch (error) {
        debugPrint('folder sync: the failed attachment was not taken off — $error');
      }
      rethrow;
    } finally {
      _starting = null;
    }
    _plugin = plugin;
    final reported = startPassUsable;
    // Nothing was reported if sync was turned off while starting.
    if (reported != null) _applyPass(reported);
  }

  Future<FolderSyncSummary?> summary() async {
    final binding = await activeBinding();
    if (binding == null) return null;
    final setup = _setupFor(openFolder(binding.folderLocation));
    return FolderSyncSummary(
      folderId: binding.folderId,
      folderLocation: binding.folderLocation,
      deviceLabel: binding.deviceLabel,
      fingerprint: await setup.ownFingerprint(binding.folderId),
      members: await setup.candidates(binding.folderId),
    );
  }

  /// Pin [memberId] after the person compared fingerprints, and read it now.
  Future<void> pair(String memberId, Uint8List expectedSignPublicKey) async {
    final binding = await activeBinding();
    if (binding == null) return;
    await _setupFor(openFolder(binding.folderLocation)).pair(
      binding.folderId,
      memberId,
      expectedSignPublicKey: expectedSignPublicKey,
    );
    // Pinned: read what the member has already written. The pairing stands
    // whether or not the folder can be read right now.
    await scanNow();
  }

  /// Turn folder sync off. Files already in the folder stay there.
  Future<void> turnOff() {
    // Before waiting for the queue, because the first pass must not write or read
    // once the person has turned sync off: a plugin that is still starting is
    // stopped, and one that does not exist yet is never made, by the count.
    _turnOffsWaiting++;
    unawaited(_starting?.stop());
    return _inLifecycle(() async {
      _turnOffsWaiting--;
      final binding = await activeBinding();
      if (binding == null) {
        _setRunState(FolderSyncRunState.notRunning);
        await _forgetCursor();
        return;
      }
      await _turnOffBinding(binding);
    });
  }

  /// With no folder on, a cursor still on record is what a turn-off that was cut
  /// short or failed left behind; it would hold the change sequence back from
  /// pruning.
  Future<void> _forgetCursor() => host.detach(opLogFolderPluginId, forgetCursor: true);

  Future<void> _turnOffBinding(FolderSyncBindingRow binding) async {
    _plugin = null;
    _setRunState(FolderSyncRunState.notRunning);
    _attachNeedsRetry = false;
    await host.detach(opLogFolderPluginId);
    // The binding goes off first and the cursor is forgotten second. Stopping
    // between the two leaves a cursor nothing reads; the other order leaves a
    // binding that is on and has lost its place, and what it still owed is
    // skipped.
    try {
      await _setupFor(openFolder(binding.folderLocation)).unbind(binding.folderId);
    } on Object {
      // The folder is still on with its plugin stopped: the next foreground or
      // timer tick attaches it again.
      _attachNeedsRetry = true;
      _setRunState(FolderSyncRunState.failing);
      rethrow;
    }
    try {
      await _forgetCursor();
    } finally {
      onBindingChanged?.call();
    }
  }
}
