/// The folder a Mac's Share extension leaves shared items in, and the move that
/// brings them into the app (issue #1458).
///
/// The extension cannot reach the app's container, so both are given access to
/// one ordinary folder, laid out like the app's own: `share_inbox/<id>.json`
/// and `capture_attachments/<id>.<ext>`. The queue format is the one
/// [drainShareInbox] already reads.
///
/// **The app does not trust that folder:** other programs the user runs can
/// write into it. Only a plain file under one of those two names is taken, no
/// symbolic link is followed, and nothing the app already holds is replaced.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'share_inbox.dart';

const String _attachmentsDirectoryName = 'capture_attachments';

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

/// The pass running for each destination folder, so two never overlap.
final Map<String, Future<void>> _passes = {};

/// Moves the items waiting in [from] into [to], the app's own folder, where
/// [drainShareInbox] turns them into Captures.
///
/// Each image moves before its JSON, each by rename, so an app killed in
/// between finishes the move on the next pass. An item that cannot be taken
/// stays where it is and is logged; it does not stop the others.
///
/// Calls that arrive together run one after another: a second pass alongside
/// the first would find files gone from under it.
Future<void> collectSharedItems({
  required Directory from,
  required Directory to,
}) async {
  final previous = _passes[to.path];
  final done = Completer<void>();
  _passes[to.path] = done.future;
  try {
    if (previous != null) await previous;
    await _collect(from, to);
  } finally {
    done.complete();
    if (identical(_passes[to.path], done.future)) _passes.remove(to.path);
  }
}

Future<void> _collect(Directory from, Directory to) async {
  final inbox = Directory(p.join(from.path, shareInboxDirectoryName));
  if (await _isLink(from.path) || await _isLink(inbox.path)) {
    debugPrint('shared items: ${inbox.path} is behind a link, taking nothing');
    return;
  }
  if (!await inbox.exists()) return;

  final entries = await inbox.list(followLinks: false).toList();
  for (final entry in entries) {
    if (!entry.path.endsWith('.json')) continue;
    try {
      await _collectItem(entry.path, from, to);
    } on Object catch (error) {
      // Only the kind of error: its text can quote what was shared, as a
      // [FormatException] does with the file it could not parse.
      debugPrint('shared items: leaving ${entry.path}: not collected '
          '(${error.runtimeType})');
    }
  }
}

/// Moves one queued item. Throws, leaving its JSON where it is, when it cannot.
Future<void> _collectItem(
  String jsonPath,
  Directory from,
  Directory to,
) async {
  if (await _typeOf(jsonPath) != FileSystemEntityType.file) {
    throw const FormatException('not a plain file');
  }
  final share = PendingShare.fromJson(
    jsonDecode(await File(jsonPath).readAsString()),
  );
  final relativePath = share.attachmentRelativePath;
  if (relativePath != null) {
    await _collectAttachment(relativePath, from, to);
  }
  await _move(
    jsonPath,
    p.join(to.path, shareInboxDirectoryName, p.basename(jsonPath)),
  );
}

/// Moves the image an item names, or finds it already moved.
Future<void> _collectAttachment(
  String relativePath,
  Directory from,
  Directory to,
) async {
  // The only path accepted is the attachments folder plus one plain file name.
  final name = p.posix.basename(relativePath);
  if (relativePath != '$_attachmentsDirectoryName/$name' ||
      name == '.' ||
      name == '..') {
    throw FormatException('attachment path refused: $relativePath');
  }
  final folder = p.join(from.path, _attachmentsDirectoryName);
  if (await _isLink(folder)) {
    throw FileSystemException('the attachments folder is a link', folder);
  }
  final source = p.join(folder, name);
  final destination = p.join(to.path, _attachmentsDirectoryName, name);
  switch (await _typeOf(source)) {
    case FileSystemEntityType.file:
      await _move(source, destination);
    case FileSystemEntityType.notFound:
      // A pass that stopped between the image and the JSON moved it already.
      if (await _typeOf(destination) != FileSystemEntityType.file) {
        throw FileSystemException('the image is missing', source);
      }
    default:
      throw FileSystemException('the image is not a plain file', source);
  }
}

/// Renames [source] to [destination], never over something already there.
Future<void> _move(String source, String destination) async {
  if (await _typeOf(destination) != FileSystemEntityType.notFound) {
    throw FileSystemException('already in the app folder', destination);
  }
  await Directory(p.dirname(destination)).create(recursive: true);
  await File(source).rename(destination);
}

/// What is at [path] itself: a symbolic link is reported as a link.
Future<FileSystemEntityType> _typeOf(String path) =>
    FileSystemEntity.type(path, followLinks: false);

Future<bool> _isLink(String path) async =>
    await _typeOf(path) == FileSystemEntityType.link;
