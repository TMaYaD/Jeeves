/// Production wiring for the op-log folder plugin: the platform's folder access,
/// the controller the settings screen drives, and what runs while folder sync is
/// on.
///
/// **One plugin at a time** (#914). Folder sync is offered to, and runs on, a
/// device that is signed out, has never enrolled, and is not running the vault.
/// The controller's eligibility says so from all three sources, and the plugin and the
/// setup refuse on it independently of what any screen shows. The vault in turn
/// does not attach while a folder binding is active.
library;

import 'dart:async' show Timer;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session_gate.dart';
import '../sync/folder/android_segment_folder.dart';
import '../sync/folder/folder_health.dart';
import '../sync/folder/segment_folder.dart';
import '../sync/folder/segment_folder_factory.dart';
import '../sync/folder_sync_controller.dart';
import '../sync/host/hosted_capture.dart';
import '../sync/sync_database.dart';
import '../sync/sync_health.dart';
import 'database_provider.dart';
import 'device_names_provider.dart';
import 'sync_stack_provider.dart';
import 'user_constants.dart';
import 'vault_sync_provider.dart';

/// What a platform gives folder sync: a way to choose a folder, and to open the
/// one that was chosen.
abstract class FolderPlatform {
  bool get isAvailable;

  /// Show the folder picker; the stored location, or null if cancelled.
  Future<String?> pickFolder();

  SegmentFolder open(String location);
}

class AndroidFolderPlatform implements FolderPlatform {
  const AndroidFolderPlatform();

  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() => pickAndroidSegmentFolder();

  @override
  SegmentFolder open(String location) => openSegmentFolder(location);
}

/// Web and any other platform: the entry is not shown.
class UnavailableFolderPlatform implements FolderPlatform {
  const UnavailableFolderPlatform();

  @override
  bool get isAvailable => false;

  @override
  Future<String?> pickFolder() async => null;

  @override
  SegmentFolder open(String location) =>
      throw UnsupportedError('Folder sync is not available on this platform');
}

final Provider<FolderPlatform> folderPlatformProvider = Provider<FolderPlatform>(
  // `Platform`, not `defaultTargetPlatform`: a widget test reports Android there.
  (ref) => !kIsWeb && Platform.isAndroid
      ? const AndroidFolderPlatform()
      : const UnavailableFolderPlatform(),
);

/// Whether this device has a folder binding that is turned on. Read again after
/// any change to it: [FolderSyncController.onBindingChanged] invalidates it.
final FutureProvider<bool> folderBindingActiveProvider = FutureProvider<bool>((ref) async {
  final database = await ref.watch(syncDatabaseProvider.future);
  final row = await (database.select(database.folderSyncBindings)
        ..where((binding) => binding.isActive.equals(true))
        ..limit(1))
      .getSingleOrNull();
  return row != null;
});

/// Whether this device has ever set up sync, for any account, finished or not.
///
/// The pinned Root is the record of it: written as soon as enrolment claims or
/// opens the recovery escrow, and kept through sign-out.
Future<bool> _hasEnrolled(SyncDatabase database) async =>
    await (database.select(database.rootPins)..limit(1)).getSingleOrNull() != null;

/// [_hasEnrolled], for Settings. Read again when the session gate moves: an
/// enrolment only happens signed in.
final FutureProvider<bool> deviceHasEnrolledProvider = FutureProvider<bool>((ref) async {
  ref.watch(sessionGateProvider);
  return _hasEnrolled(await ref.watch(syncDatabaseProvider.future));
});

final FutureProvider<FolderSyncController> folderSyncControllerProvider =
    FutureProvider<FolderSyncController>((ref) async {
  ref.keepAlive();
  final platform = ref.watch(folderPlatformProvider);
  final domain = ref.read(databaseProvider);
  final host = await ref.watch(syncHostProvider.future);
  final database = await ref.watch(syncDatabaseProvider.future);
  return FolderSyncController(
    host: host,
    database: database,
    keyStore: ref.watch(deviceKeyStoreProvider),
    openFolder: platform.open,
    isEligible: () async {
      // Signed out, and the gate has answered.
      if (ref.read(sessionGateProvider) != SessionGate.signedOut) return false;
      // Not running the vault: one plugin at a time.
      if (await ref.read(vaultFolderProvider.future) != null) return false;
      final notEnrolled = (await readClockIdentity(domain)).enrolledMemberIdHex == null &&
          !await _hasEnrolled(database);
      // Signing in can finish during the reads above: look at the gate again.
      return notEnrolled && ref.read(sessionGateProvider) == SessionGate.signedOut;
    },
    nowMs: () => DateTime.now().millisecondsSinceEpoch,
    ownDeviceName: () => ref.read(deviceNamesProvider).nameOf(kLocalUserId, host.deviceNodeId),
    onBindingChanged: () => ref.invalidate(folderBindingActiveProvider),
  );
});

/// Brings an active folder binding back at launch, and turns it off on a device
/// that has since stopped being eligible. Eagerly watched from `main.dart`.
///
/// Watching this provider is what runs folder sync. It is rebuilt when the
/// session gate settles or changes, so a device that signs in while attached has
/// its binding turned off rather than left refusing every change.
final FutureProvider<void> folderSyncResumeProvider = FutureProvider<void>((ref) async {
  ref.keepAlive();
  if (!ref.watch(folderPlatformProvider).isAvailable) return;
  // Only whether the gate has answered, and whether it says signed out: the
  // other moves between gates change nothing for folder sync.
  final settled =
      ref.watch(sessionGateProvider.select((gate) => gate != SessionGate.checking));
  ref.watch(sessionGateProvider.select((gate) => gate == SessionGate.signedOut));
  if (!settled) return;
  try {
    final controller = await ref.watch(folderSyncControllerProvider.future);
    // The gate can flip while the controller is being built: a disposed
    // provider must not leave an observer and a timer behind.
    if (!ref.mounted) return;
    // Installed before the attach: if the folder is not usable at launch, coming
    // back to the app and the timer try to attach again.
    final observer = _ResumeScanObserver(controller);
    WidgetsBinding.instance.addObserver(observer);
    final retryTimer = Timer.periodic(folderScanInterval, (_) {
      controller.retryAttachIfNeeded();
    });
    ref.onDispose(() {
      WidgetsBinding.instance.removeObserver(observer);
      retryTimer.cancel();
    });
    await controller.resume();
  } on Object catch (error) {
    debugPrint('folder sync: resume failed — $error');
  }
});

/// Looks for other devices' changes as soon as the app comes back to the front,
/// rather than waiting for the next timer tick.
class _ResumeScanObserver with WidgetsBindingObserver {
  _ResumeScanObserver(this._controller);

  final FolderSyncController _controller;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _controller.requestScan();
  }
}

/// Whether folder sync is working, live: [FolderSyncController.watchRunState].
final StreamProvider<FolderSyncRunState> folderSyncRunStateProvider =
    StreamProvider<FolderSyncRunState>((ref) async* {
  final controller = await ref.watch(folderSyncControllerProvider.future);
  if (!ref.mounted) return;
  yield* controller.watchRunState();
});

/// The settings screen's view; invalidate it after any change.
final folderSyncSummaryProvider = FutureProvider.autoDispose<FolderSyncSummary?>((ref) async {
  final controller = await ref.watch(folderSyncControllerProvider.future);
  return controller.summary();
});

/// The active folder's alarms, refusals and queue, live; null while folder sync is
/// off. What the indicator and the sync-health screen read for a signed-out device.
final StreamProvider<FolderSyncRows?> folderSyncRowsProvider =
    StreamProvider<FolderSyncRows?>((ref) async* {
  // Both are watched before either is awaited: a watch made after an await can
  // find the provider already rebuilt, and a provider may not be used then.
  final databaseFuture = ref.watch(syncDatabaseProvider.future);
  // Read again when the binding is turned on or off.
  final activeFuture = ref.watch(folderBindingActiveProvider.future);
  final database = await databaseFuture;
  final active = await activeFuture;
  if (!ref.mounted) return;
  if (!active) {
    yield null;
    return;
  }
  final binding = await (database.select(database.folderSyncBindings)
        ..where((row) => row.isActive.equals(true))
        ..limit(1))
      .getSingleOrNull();
  if (binding == null) {
    yield null;
    return;
  }
  yield* watchFolderSyncRows(database, binding.folderId);
});

/// The active folder's health, for the indicator. Null while folder sync is off.
final Provider<AsyncValue<SyncHealth?>> folderSyncHealthProvider =
    Provider<AsyncValue<SyncHealth?>>((ref) => ref
        .watch(folderSyncRowsProvider)
        .whenData((rows) => rows == null ? null : folderHealthOf(rows)));
