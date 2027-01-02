/// Writes the share queue from Dart, for a platform whose native side only
/// collects what it was sent (issue #1500).
library;

import 'dart:convert';
import 'dart:io';

import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'share_inbox.dart';

/// Directory, under the app files directory, shared images are kept in.
const String _attachmentsDirectoryName = 'capture_attachments';

/// Queues one version-1 share under [filesDirectory] for `drainShareInbox`.
///
/// The image goes first and the queue file is renamed into place, so the drain
/// never reads a share whose parts are not all there. A failed write leaves
/// neither behind.
Future<void> queueShare({
  required Directory filesDirectory,
  String? text,
  String? subject,
  ({List<int> bytes, String mimeType})? image,
}) async {
  final shareId = const Uuid().v4();
  String? attachmentPath;
  if (image != null) {
    attachmentPath =
        '$_attachmentsDirectoryName/$shareId.${_extensionFor(image.mimeType)}';
  }
  final inbox = p.join(filesDirectory.path, shareInboxDirectoryName);
  final temporary = File(p.join(inbox, '$shareId.json.tmp'));
  final attachment = attachmentPath == null
      ? null
      : File(p.join(filesDirectory.path, attachmentPath));

  try {
    if (attachment != null) {
      await attachment.parent.create(recursive: true);
      await attachment.writeAsBytes(image!.bytes, flush: true);
    }
    await Directory(inbox).create(recursive: true);
    await temporary.writeAsString(
      jsonEncode({
        'version': 1,
        'shareId': shareId,
        'receivedAt': DateTime.now().toUtc().toIso8601String(),
        'text': text,
        'subject': subject,
        'attachment': image == null
            ? null
            : {'relativePath': attachmentPath, 'mimeType': image.mimeType},
      }),
      flush: true,
    );
    await temporary.rename(p.join(inbox, '$shareId.json'));
  } on Object {
    for (final file in [attachment, temporary]) {
      try {
        await file?.delete();
      } on FileSystemException {
        // It was never written.
      }
    }
    rethrow;
  }
}

/// The file extension for [mimeType]: letters and digits only, else `bin`.
String _extensionFor(String mimeType) {
  final extension = extensionFromMime(mimeType);
  if (extension == null || !RegExp(r'^[a-z0-9]+$').hasMatch(extension)) {
    return 'bin';
  }
  return extension == 'jpe' ? 'jpg' : extension;
}
