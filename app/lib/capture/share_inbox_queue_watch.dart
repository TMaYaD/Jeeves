import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Watches the share queue folder and reports the queued Captures that land
/// in it.
///
/// The watch belongs to the host that owns it: [dispose] cancels it, and a
/// [start] that is still waiting for the folder when the owner goes away
/// never subscribes at all. That is the whole point of the class — a watch
/// that outlives its owner keeps an inotify watch open for the life of the
/// process and keeps calling back into a disposed widget.
class ShareInboxQueueWatch {
  ShareInboxQueueWatch({required this.onQueuedFile});

  /// Called with the path of each queued file that lands in the folder.
  final void Function(String path) onQueuedFile;

  StreamSubscription<FileSystemEvent>? _subscription;

  /// Whether the owner has gone away.
  bool _disposed = false;

  /// Whether the watch is subscribed to the folder right now.
  bool get isWatching => _subscription != null;

  /// Starts watching [inbox], creating the folder if it is not there.
  ///
  /// The subscription is set up before the caller runs its first drain, so a
  /// file that lands between that drain and the subscription is not missed.
  Future<void> start(Directory inbox) async {
    if (!FileSystemEntity.isWatchSupported) {
      debugPrint('share inbox: this platform cannot watch the queue folder');
      return;
    }
    if (!await inbox.exists()) await inbox.create(recursive: true);
    // The owner may have gone while the folder was being checked; a watch
    // subscribed now would outlive it.
    if (_disposed) return;
    final subscription = inbox
        .watch(events: FileSystemEvent.create | FileSystemEvent.move)
        .listen(_onEvent, onError: (Object error) {
      debugPrint('share inbox: queue watch failed: $error');
    });
    if (_disposed) {
      await subscription.cancel();
      return;
    }
    _subscription = subscription;
  }

  /// A file landed in the queue. Only the queued Capture itself counts: the
  /// `.tmp` file the native side writes first, and the files the drain
  /// deletes, are not queued Captures.
  void _onEvent(FileSystemEvent event) {
    if (_disposed) return;
    final path =
        event is FileSystemMoveEvent ? event.destination : event.path;
    if (path == null || !path.endsWith('.json')) return;
    onQueuedFile(path);
  }

  /// Cancels the watch. Safe to call before [start] has finished.
  void dispose() {
    _disposed = true;
    _subscription?.cancel();
    _subscription = null;
  }
}
