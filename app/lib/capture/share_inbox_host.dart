import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../providers/auth_provider.dart';
import '../providers/database_provider.dart';
import 'linux_share_intake.dart';
import 'share_inbox.dart';
import 'share_inbox_queue_watch.dart';
import 'shared_items_folder.dart';

/// What the platform's app is wrapped in so shared items reach the Inbox.
///
/// Android's share receiver queues straight into the app's own folder, and so
/// does `jeeves.exe` when Windows starts it with a share. A Mac's Share
/// extension cannot, so there the host also collects from the shared folder. On
/// Linux [LinuxShareIntake] queues what the runner was sent, and the host also
/// says how that went. Nothing queues shares anywhere else.
Widget shareInboxHostFor({required Widget child}) {
  if (kIsWeb) return child;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.windows =>
      ShareInboxHost(child: child),
    TargetPlatform.macOS => ShareInboxHost(
        sharedItemsFolderLoader: macSharedItemsFolder,
        child: child,
      ),
    TargetPlatform.linux => ShareInboxHost(
        notice: LinuxShareIntake.instance.notice,
        child: child,
      ),
    _ => child,
  };
}

/// Drains the share-sheet queue into the Inbox when the app starts, every
/// time it returns to the foreground (a share made while Jeeves sat in the
/// background lands on the next `resumed`), and whenever a file lands in the
/// queue while this widget is mounted.
class ShareInboxHost extends ConsumerStatefulWidget {
  const ShareInboxHost({
    super.key,
    required this.child,
    this.filesDirectoryLoader = getApplicationSupportDirectory,
    this.sharedItemsFolderLoader,
    this.notice,
  });

  final Widget child;

  /// Resolves the directory the native receiver writes into
  /// (`Context.filesDir` == `getApplicationSupportDirectory()` on Android).
  final Future<Directory> Function() filesDirectoryLoader;

  /// Resolves the folder a Share extension outside the app's container writes
  /// into, where there is one.
  final Future<Directory> Function()? sharedItemsFolderLoader;

  /// A message to show the user once, then clear.
  final ValueNotifier<String?>? notice;

  @override
  ConsumerState<ShareInboxHost> createState() => _ShareInboxHostState();
}

class _ShareInboxHostState extends ConsumerState<ShareInboxHost> {
  late final AppLifecycleListener _lifecycleListener;

  /// Watches the queue folder, so a Capture pushed while Jeeves is open
  /// shows without waiting for the next `resumed`.
  ///
  /// The watch exists from the start, so disposing the host always has one
  /// to cancel, even if the folder is still being looked at.
  late final ShareInboxQueueWatch _queueWatch;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(onResume: _drain);
    _queueWatch = ShareInboxQueueWatch(onQueuedFile: (_) => _drain());
    _drain();
    widget.notice?.addListener(_showNotice);
    // One may have been set before there was a host to show it.
    _showNotice();
  }

  /// Shows the waiting notice in a snack bar, after the frame that gives it a
  /// screen to appear on.
  void _showNotice() {
    if (widget.notice?.value == null) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final message = widget.notice?.value;
        if (!mounted || message == null) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        widget.notice!.value = null;
        messenger.showSnackBar(SnackBar(content: Text(message)));
      })
      ..ensureVisualUpdate();
  }

  @override
  void dispose() {
    widget.notice?.removeListener(_showNotice);
    _lifecycleListener.dispose();
    _queueWatch.dispose();
    super.dispose();
  }

  /// The watch being set up, so two drains never subscribe twice.
  Future<void>? _watchStart;

  /// Watches the queue folder, if it is not watched already. Every drain asks,
  /// so a folder that could not be looked up at start is watched later.
  Future<void> _watch() => _watchStart ??= _startWatch().whenComplete(() {
        _watchStart = null;
      });

  Future<void> _startWatch() async {
    if (_queueWatch.isWatching) return;
    try {
      final arrivalsDirectory = await (widget.sharedItemsFolderLoader ??
          widget.filesDirectoryLoader)();
      if (!mounted) return;
      await _queueWatch.start(
        Directory(p.join(arrivalsDirectory.path, shareInboxDirectoryName)),
      );
    } on Object catch (error) {
      debugPrint('share inbox: could not watch the queue: $error');
    }
  }

  /// Drains the queue, watching it first: a push that lands between the listing
  /// of the folder and the subscription is not missed.
  Future<void> _drain() async {
    if (!mounted) return;
    await _watch();
    if (!mounted) return;
    try {
      // **A store written by a newer build is not this build's to write
      // into:** the drain would put the shared item into a read model this
      // build cannot read. The shared item waits in the queue instead — the
      // newer build picks it up.
      final versions = await ref.read(localStoreVersionsProvider.future);
      if (versions.refusal != null) return;
      final filesDirectory = await widget.filesDirectoryLoader();
      await _collectSharedItems(filesDirectory);
      if (!mounted) return;
      await drainShareInbox(
        db: ref.read(databaseProvider),
        filesDirectory: filesDirectory,
        userId: ref.read(currentUserIdProvider),
      );
    } on Object catch (error) {
      debugPrint('share inbox: drain failed: $error');
    }
  }

  /// A shared folder that cannot be read must not stop the drain: what has
  /// already been collected still belongs in the Inbox.
  Future<void> _collectSharedItems(Directory filesDirectory) async {
    if (widget.sharedItemsFolderLoader == null) return;
    try {
      await collectSharedItems(to: filesDirectory);
    } on Object catch (error) {
      debugPrint('shared items: could not collect: $error');
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
