/// Takes what the Linux runner holds from other apps into the share queue
/// (issue #1500). The drain that every platform shares does the rest.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'linux_shared_items.dart';

const MethodChannel _channel = MethodChannel('jeeves/linux_share');

/// Asks the runner for the items it holds, at start and every time it says
/// more are waiting.
///
/// Dart pulls: an item the runner pushed before anyone was listening would be
/// lost.
class LinuxShareIntake {
  LinuxShareIntake({
    this.filesDirectoryLoader = getApplicationSupportDirectory,
  });

  /// The app's intake, started before the first frame.
  static LinuxShareIntake instance = LinuxShareIntake();

  final Future<Directory> Function() filesDirectoryLoader;

  /// What the last pass has to say to the user, until it has been said.
  final ValueNotifier<String?> notice = ValueNotifier(null);

  Future<void> _passes = Future.value();

  /// Completes when the passes asked for so far are over.
  @visibleForTesting
  Future<void> get idle => _passes;

  /// Listens for the runner, then takes what it already holds.
  Future<void> start() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'waiting') unawaited(_take());
    });
    return _take();
  }

  /// One pass after another, never two at once.
  Future<void> _take() => _passes = _passes.then((_) => _pass());

  Future<void> _pass() async {
    try {
      final items =
          await _channel.invokeListMethod<Object?>('take') ?? const [];
      if (items.isEmpty) return;
      final filesDirectory = await filesDirectoryLoader();
      var added = 0;
      var refused = 0;
      for (final item in items.cast<Map<Object?, Object?>>()) {
        final result = await queueLinuxItem(item, filesDirectory);
        added += result.added;
        refused += result.refused;
      }
      notice.value = _noticeFor(added: added, refused: refused);
    } on MissingPluginException {
      // A runner that holds nothing: a test, or `flutter run` on an old build.
    } on Object catch (error) {
      debugPrint('linux share: could not take items (${error.runtimeType})');
      notice.value = _noticeFor(added: 0, refused: 1);
    }
  }
}

String _noticeFor({required int added, required int refused}) {
  if (refused == 0) return 'Added to Inbox';
  if (added == 0) return "Couldn't add to Inbox";
  return 'Added $added of ${added + refused} items to Inbox';
}
