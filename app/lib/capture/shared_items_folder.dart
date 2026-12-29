/// The folder a Mac's Share extension leaves shared items in, and the call that
/// brings them into the app (issue #1458).
///
/// The extension cannot reach the app's container, so both are given access to
/// one ordinary folder, laid out like the app's own: `share_inbox/<id>.json`
/// and `capture_attachments/<id>.<ext>`. The queue format is the one
/// `drainShareInbox` already reads.
///
/// The move itself is native, in
/// `app/macos/Runner/SharedItemCollector.swift`. It opens each folder and file
/// there without following links and acts on what it opened, takes only well
/// formed items of a limited size, never replaces what the app already holds,
/// and removes what an unfinished share left. Passes run one after another.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const MethodChannel _channel = MethodChannel('jeeves/shared_items');

/// The shared folder, named by the Mac app's native side: inside the sandbox
/// Dart cannot work out the real home folder.
Future<Directory> macSharedItemsFolder() async {
  final path = await _channel.invokeMethod<String>('getFolderPath');
  if (path == null || path.isEmpty) {
    throw StateError('the app did not name its shared items folder');
  }
  return Directory(path);
}

/// Moves the items waiting in the shared folder into [to], the app's own
/// folder. An item that cannot be taken stays where it is and is logged.
Future<void> collectSharedItems({required Directory to}) async {
  final left =
      await _channel.invokeListMethod<String>('collect', {'into': to.path});
  for (final line in left ?? const <String>[]) {
    debugPrint('shared items: $line');
  }
}
