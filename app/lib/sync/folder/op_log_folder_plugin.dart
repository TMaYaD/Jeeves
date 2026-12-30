/// The op-log folder plugin: sync through per-member segment files in a folder.
///
/// A carrier and nothing more. Each device appends signed ops to its own segment
/// files under `ops/<member id>/` and reads the files of every device it has
/// paired with. The plugin never decides a value: what it reads is handed to
/// [SyncHost.applyRemote] with the author's clocks untouched, and what it writes
/// is what [SyncPlugin.deliver] gave it. It reaches the app only through those
/// two, and the host only through [SyncHost].
///
/// The plugin is composed of a [FolderWriter] and a [FolderReader]; this class
/// owns the lifecycle, the serial order of the two, and the check — before every
/// write and every read — that the device may still use a folder.
///
/// Design: `docs/FOLDER_SYNC.md`.
library;

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../chain_verifier.dart' show IntegrityAlarmKind;
import '../device_key_store.dart';
import '../host/change.dart';
import '../host/sync_host.dart';
import '../sync_database.dart';
import 'folder_alarms.dart';
import 'folder_metadata.dart';
import 'folder_reader.dart';
import 'folder_refusal.dart';
import 'folder_writer.dart';
import 'segment_folder.dart';
import 'segment_format.dart';
import 'size_watched_folder.dart';

const String opLogFolderPluginId = 'op-log-folder';

/// Whether this device may use a folder at all right now: signed out, not
/// enrolled, and not running another plugin. Asked before every write and read.
typedef FolderEligibility = Future<bool> Function();

class OpLogFolderPlugin implements SyncPlugin {
  OpLogFolderPlugin({
    required this.database,
    required this.folder,
    required this.keyStore,
    required this.folderId,
    required this.isEligible,
    required this.nowMs,
    this.rollBytes = segmentRollBytes,
    this.rollAge = segmentRollAge,
    this.scanInterval,
    this.onPassFinished,
  });

  final SyncDatabase database;
  final SegmentFolder folder;
  final DeviceKeyStore keyStore;
  final String folderId;
  final FolderEligibility isEligible;
  final int Function() nowMs;
  final int rollBytes;
  final Duration rollAge;

  /// How often to look for other devices' changes while attached; null for never
  /// (a test drives [scan] itself, and the app's own schedule may too).
  final Duration? scanInterval;

  /// Told after each pass — what was waiting written, then the peers read —
  /// whether the folder could be used for it, and after a delivery that could
  /// not be written. Never told once the plugin is stopped.
  final void Function(bool folderUsable)? onPassFinished;

  @override
  String get id => opLogFolderPluginId;

  late SyncHost _host;
  late SizeWatchedFolder _watchedFolder;
  late FolderWriter _writer;
  late FolderReader _reader;
  Timer? _timer;
  Future<void> _serial = Future<void>.value();
  DateTime? _lastScanAt;

  /// Set when the attachment stops. A delivery the host was already reading when
  /// sync was turned off must not write anything more.
  bool _stopped = false;
  final StreamController<PluginHealth> _health = StreamController<PluginHealth>.broadcast();

  @override
  Stream<PluginHealth> get health => _health.stream;

  Future<T> _locked<T>(Future<T> Function() body) {
    final run = _serial.then((_) => body());
    _serial = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  // --- Lifecycle -------------------------------------------------------------

  @override
  Future<void> start(SyncHost host) async {
    await _refuseIfIneligible();
    _host = host;
    final binding = await _binding();
    if (!binding.isActive) {
      // Turned off while starting: stop() has already run, so this start ends
      // quietly. Turning off on purpose is not a failure.
      if (_stopped) return;
      throw const FolderSyncRefusal('Folder sync is turned off for this folder.');
    }
    final signer = await readFolderSigner(keyStore, folderId);
    final keys = await readFolderKeys(keyStore, folderId);
    if (signer == null || keys == null || keys.memberId != binding.memberId) {
      throw const FolderSyncRefusal('This device has no key for this folder.');
    }
    final alarms = FolderAlarms(database: database, folderId: folderId, nowMs: nowMs);
    // Every length the writer and the reader read goes through this, so a
    // storage provider that does not report sizes raises one standing condition.
    _watchedFolder = SizeWatchedFolder(
      folder,
      onSizeUnknown: (path) => _raiseSizeUnknown(alarms, binding, path),
      onSizeKnown: () => _resolveSizeUnknown(alarms, binding.memberId),
    );
    _sizeUnknownMayStand = true;
    _writer = FolderWriter(
      database: database,
      folder: _watchedFolder,
      signer: signer,
      folderId: folderId,
      memberId: binding.memberId,
      alarms: alarms,
      mintClock: host.mintClock,
      nowMs: nowMs,
      currentValues: host.currentValues,
      rollBytes: rollBytes,
      rollAge: rollAge,
      mayProceed: _mayProceed,
    );
    _reader = FolderReader(
      database: database,
      folder: _watchedFolder,
      folderId: folderId,
      alarms: alarms,
      nowMs: nowMs,
      mayProceed: _mayProceed,
    );
    await _locked(() async {
      // Turned off before the first pass began: stop() found the lock idle and
      // returned, so nothing may be written or read now.
      if (_stopped) return;
      // The eligibility check again, before the first write: enrolling can finish
      // while this device is starting, and a signed-in device writes nothing.
      await _refuseIfIneligible();
      await _runPass();
    });
    // Turned off during the first pass: stop() had no timer to cancel then, so
    // none is armed now.
    if (_stopped) return;
    final interval = scanInterval;
    if (interval != null) {
      _timer = Timer.periodic(interval, (_) => requestScan());
    }
  }

  /// Whether a `folder_size_unknown` alarm may be standing: true from the start
  /// (a previous launch may have left one) and after each raise, false once the
  /// alarm has been resolved, so later passes cost no update.
  bool _sizeUnknownMayStand = true;

  Future<void> _raiseSizeUnknown(
    FolderAlarms alarms,
    FolderSyncBindingRow binding,
    String path,
  ) async {
    _sizeUnknownMayStand = true;
    await alarms.raise(
      IntegrityAlarmKind.folderSizeUnknown,
      authorMemberId: binding.memberId,
      detail: 'The storage app for ${binding.folderLocation} does not report the '
          'size of $path.',
    );
  }

  Future<void> _resolveSizeUnknown(FolderAlarms alarms, String memberId) async {
    if (!_sizeUnknownMayStand) return;
    await alarms.resolve(IntegrityAlarmKind.folderSizeUnknown, memberId);
    // Only once it is resolved: a failed update is tried again at the next read.
    _sizeUnknownMayStand = false;
  }

  @override
  Future<void> stop() async {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    // A stalled folder check is not worth holding Turn Off for: it only reads.
    final folderCheck = _folderCheck;
    if (folderCheck != null && !folderCheck.isCompleted) folderCheck.complete(false);
    await _serial;
  }

  /// Look for other devices' changes now: at start, on app resume and on a timer.
  Future<void> scan() => _locked(() async {
        if (_stopped) return;
        await _refuseIfIneligible();
        await _runPass();
        await _watchedFolder.recheckSizelessPaths(_mayProceed);
      });

  /// Write what is waiting, then read the peers, and report whether the folder
  /// could be used for both. The snapshot is queued here rather than at start, so
  /// one that had to wait for the file is tried again by the next pass.
  Future<void> _runPass() async {
    var folderUsable = false;
    try {
      await _writer.enqueueSnapshotOnce(_host.uploadSnapshot);
      await _writer.appendPending();
      await _scanPeers();
      // Stopped or no longer eligible: nothing more is asked of the folder.
      folderUsable = !_reader.lastScanFailed && await _mayProceed() && await _folderIsThere();
    } finally {
      if (!_stopped) onPassFinished?.call(folderUsable);
    }
  }

  /// The folder check under way, so that [stop] need not wait for the storage.
  Completer<bool>? _folderCheck;

  /// [_listsOps], answered false as soon as the plugin is stopped.
  Future<bool> _folderIsThere() {
    if (_stopped) return Future.value(false);
    final check = _folderCheck = Completer<bool>();
    unawaited(_listsOps().then((listed) {
      if (!check.isCompleted) check.complete(listed);
    }));
    return check.future;
  }

  /// Whether the folder still holds what setting it up put there. A folder that is
  /// not really there can answer every call with nothing instead of an error.
  Future<bool> _listsOps() async {
    try {
      return (await folder.listDirectories('')).contains(opsDirectoryName);
    } on Object catch (error) {
      debugPrint('op-log folder: listing the folder failed — $error');
      return false;
    }
  }

  bool _scanRunning = false;
  bool _scanWaiting = false;

  /// Ask for a scan without waiting for it: from the timer and when the app comes
  /// back to the front.
  ///
  /// **One scan at a time, and at most one waiting.** A folder that takes longer
  /// to read than a tick has to wait must not queue a scan behind every tick —
  /// the queue would grow without bound and stopping would wait for all of it.
  /// A scan that fails is logged; the next request reads again.
  void requestScan() {
    if (_stopped) return;
    if (_scanRunning) {
      _scanWaiting = true;
      return;
    }
    _scanRunning = true;
    unawaited(_runRequestedScans());
  }

  Future<void> _runRequestedScans() async {
    try {
      do {
        _scanWaiting = false;
        try {
          await scan();
        } on Object catch (error) {
          debugPrint('op-log folder: scan failed — $error');
        }
      } while (_scanWaiting && !_stopped);
    } finally {
      _scanRunning = false;
    }
  }

  /// Whether an operation under way may go on: the plugin is still running and
  /// the device may still use the folder. Checked at the operation boundaries.
  Future<bool> _mayProceed() async {
    if (_stopped) return false;
    final eligible = await isEligible();
    // stop() can land while the eligibility answer is pending: look again.
    return eligible && !_stopped;
  }

  /// A device that has since signed in, been enrolled, or started another plugin
  /// writes nothing more into the folder and reads nothing from it, however it
  /// came to be attached.
  Future<void> _refuseIfIneligible() async {
    if (await isEligible()) return;
    _timer?.cancel();
    _timer = null;
    throw const FolderSyncRefusal(ineligibleRefusalMessage);
  }

  Future<FolderSyncBindingRow> _binding() async =>
      await (database.select(database.folderSyncBindings)
            ..where((row) => row.folderId.equals(folderId)))
          .getSingleOrNull() ??
      (throw const FolderSyncRefusal('This device is not set up in that folder.'));

  // --- Writing ---------------------------------------------------------------

  @override
  Future<int> deliver(List<SequencedChange> changes) async {
    if (changes.isEmpty) return 0;
    var acknowledged = 0;
    await _locked(() async {
      // Sync was turned off while the host was reading this batch: nothing is
      // written, and nothing is acknowledged, so the changes stay owed.
      if (_stopped) return;
      await _refuseIfIneligible();
      acknowledged = await _writer.enqueueDelivered(changes);
      try {
        await _writer.appendPending();
      } on Object catch (error) {
        // The queue is the durable hand-off; the next scan appends it.
        debugPrint('op-log folder: append failed — $error');
        if (!_stopped) onPassFinished?.call(false);
      }
      await _emitHealth();
    });
    return acknowledged;
  }

  // --- Reading ---------------------------------------------------------------

  Future<void> _scanPeers() async {
    final everyPeerRead = await _reader.scanPeers((changes) => _host.applyRemote(id, changes));
    // A scan that could not read a peer is not a success: the last-synced time
    // stays where it was.
    if (everyPeerRead) {
      // Asked again: with no peers to read, a pass cut short still reads as whole.
      if (await _mayProceed()) await _watchedFolder.passCompleted();
      _lastScanAt = DateTime.fromMillisecondsSinceEpoch(nowMs(), isUtc: true);
    }
    await _emitHealth();
  }

  Future<void> _emitHealth() async {
    if (!_health.hasListener) return;
    final pendingCount = database.folderPendingAppends.id.count();
    final pending = await (database.selectOnly(database.folderPendingAppends)
          ..addColumns([pendingCount])
          ..where(database.folderPendingAppends.folderId.equals(folderId)))
        .map((row) => row.read(pendingCount) ?? 0)
        .getSingle();
    _health.add(PluginHealth(pendingChangeCount: pending, lastSyncedAt: _lastScanAt));
  }
}
