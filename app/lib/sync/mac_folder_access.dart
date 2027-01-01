/// A folder the person picked on the Mac, and the access to it.
///
/// macOS lets the sandboxed app use a picked folder only until it quits, so
/// the folder is kept as its path together with a security-scoped bookmark
/// (`macos/Runner/FolderAccess.swift`). The reference names the folder for this
/// device only and is not specific to the vault.
library;

import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

/// What a reference to a folder picked on the Mac starts with.
const String macFolderScheme = 'mac-folder:';

const MethodChannel _channel = MethodChannel('jeeves/mac_folder');

/// The one string that names the folder at [path] and gives access to it.
String encodeMacFolderReference(String path, Uint8List bookmark) =>
    '$macFolderScheme'
    '${jsonEncode({'path': path, 'bookmark': base64Encode(bookmark)})}';

/// The path and bookmark a reference holds, or a [FormatException].
({String path, Uint8List bookmark}) decodeMacFolderReference(String reference) {
  if (reference.startsWith(macFolderScheme)) {
    final decoded = jsonDecode(reference.substring(macFolderScheme.length));
    if (decoded case {
      'path': final String path,
      'bookmark': final String bookmark,
    }) {
      return (path: path, bookmark: base64Decode(bookmark));
    }
  }
  throw const FormatException('not a reference to a folder on the Mac');
}

/// Show the folder picker; the reference to the folder, or null if cancelled.
Future<String?> pickMacFolder() async {
  final picked = await FilePicker.pickDirectory();
  if (picked == null) return null;
  final made = await _channel.invokeMapMethod<String, Object?>(
    'createBookmark',
    {'path': picked.toFilePath()},
  );
  return encodeMacFolderReference(
    made!['path']! as String,
    made['bookmark']! as Uint8List,
  );
}

/// Start access to the folder [reference] names; its path.
///
/// Throws when the folder is not at that path any more, or macOS refuses.
Future<String> openMacFolder(String reference) async {
  final folder = decodeMacFolderReference(reference);
  await _channel.invokeMethod<void>('openFolder', {
    'path': folder.path,
    'bookmark': folder.bookmark,
  });
  return folder.path;
}

/// Access to the folder [reference] names, started on first use, as whatever
/// [_openAt] makes of its path.
///
/// A call that fails forgets the opened folder, so the next one opens it again:
/// that is how a reconnected disk recovers without help.
class MacFolderOpener<F> {
  MacFolderOpener(this.reference, this._openAt);

  /// The path and bookmark, as [pickMacFolder] made them.
  final String reference;

  final F Function(String path) _openAt;

  Future<F>? _opened;

  Future<F> _open() async => _openAt(await openMacFolder(reference));

  Future<T> use<T>(Future<T> Function(F folder) call) async {
    final opened = _opened ??= _open();
    try {
      return await call(await opened);
    } on Object {
      if (identical(_opened, opened)) _opened = null;
      rethrow;
    }
  }
}
