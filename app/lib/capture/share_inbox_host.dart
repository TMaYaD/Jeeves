import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../providers/auth_provider.dart';
import '../providers/database_provider.dart';
import 'share_inbox.dart';
import 'share_inbox_queue_watch.dart';

/// Drains the share-sheet queue into the Inbox when the app starts, every
/// time it returns to the foreground (a share made while Jeeves sat in the
/// background lands on the next `resumed`), and whenever a file lands in the
/// queue while this widget is mounted.
class ShareInboxHost extends ConsumerStatefulWidget {
  const ShareInboxHost({
    super.key,
    required this.child,
    this.filesDirectoryLoader = getApplicationSupportDirectory,
  });

  final Widget child;

  /// Resolves the directory the native receiver writes into
  /// (`Context.filesDir` == `getApplicationSupportDirectory()` on Android).
  final Future<Directory> Function() filesDirectoryLoader;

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
    _start();
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    _queueWatch.dispose();
    super.dispose();
  }

  /// Watches the queue folder, then drains it once.
  ///
  /// The subscription comes first: a push that lands between the first
  /// listing of the folder and the subscription is not missed.
  Future<void> _start() async {
    try {
      final filesDirectory = await widget.filesDirectoryLoader();
      if (!mounted) return;
      await _queueWatch.start(
        Directory(p.join(filesDirectory.path, shareInboxDirectoryName)),
      );
    } on Object catch (error) {
      debugPrint('share inbox: could not watch the queue: $error');
    }
    await _drain();
  }

  Future<void> _drain() async {
    if (!mounted) return;
    try {
      // **A store written by a newer build is not this build's to write
      // into:** the drain would put the shared item into a read model this
      // build cannot read. The shared item waits in the queue instead — the
      // newer build picks it up.
      final versions = await ref.read(localStoreVersionsProvider.future);
      if (versions.refusal != null) return;
      final filesDirectory = await widget.filesDirectoryLoader();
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

  @override
  Widget build(BuildContext context) => widget.child;
}
