/// What the Jeeves Inbox takes from an item another Linux app sent
/// (issue #1500).
///
/// The runner (`app/linux/runner/shared_items.cc`) only collects: an item is a
/// map with any of `uris` (a list of strings), `mozUrl` (bytes), `image`
/// (bytes) and `text`. The rules live here, where the tests run.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:mime/mime.dart';

import 'share_queue_writer.dart';

/// The largest file taken in as text.
const int linuxSharedTextFileMaxBytes = 1024 * 1024;

/// Enough of a file's start to recognise an image by its content.
const int _headerBytes = 64;

/// Queues what [item] carries under [filesDirectory], and says how many shares
/// were added and how many refused.
///
/// Files are taken one each, with any links sent beside them. Without a file,
/// the first of these that is there wins: image bytes, links, a Firefox link,
/// text. Nothing that was shared, and no file name, is ever logged.
Future<({int added, int refused})> queueLinuxItem(
  Map<Object?, Object?> item,
  Directory filesDirectory,
) async {
  var added = 0;
  var refused = 0;

  Future<void> take(Future<void> Function() queue) async {
    try {
      await queue();
      added++;
    } on Object catch (error) {
      debugPrint('linux share: refused an item (${error.runtimeType})');
      refused++;
    }
  }

  final addresses = [
    for (final value in item['uris'] as List<Object?>? ?? const [])
      if (value is String && value.trim().isNotEmpty) value.trim(),
  ];
  bool isFile(String address) => address.toLowerCase().startsWith('file:');
  final files = addresses.where(isFile).toList();
  final links = addresses.where((address) => !isFile(address)).toList();
  final mozUrl = _mozUrlFrom(item['mozUrl']);

  Future<void> takeLinks() async {
    // The same link offered both ways keeps the page title.
    final titled = links.length == 1 && links.single == mozUrl?.address;
    for (final link in links) {
      await take(() => queueShare(
            filesDirectory: filesDirectory,
            text: link,
            subject: titled ? mozUrl?.title : null,
          ));
    }
  }

  final image = item['image'];
  final imageType = image is Uint8List
      ? lookupMimeType('', headerBytes: image)
      : null;
  final text = item['text'];

  if (files.isNotEmpty) {
    for (final file in files) {
      await take(() => _queueFile(Uri.parse(file), filesDirectory));
    }
    await takeLinks();
  } else if (imageType != null && imageType.startsWith('image/')) {
    await take(() => queueShare(
          filesDirectory: filesDirectory,
          image: (bytes: image as Uint8List, mimeType: imageType),
        ));
  } else if (links.isNotEmpty) {
    await takeLinks();
  } else if (mozUrl != null) {
    await take(() => queueShare(
          filesDirectory: filesDirectory,
          text: mozUrl.address,
          subject: mozUrl.title,
        ));
  } else if (text is String && text.trim().isNotEmpty) {
    await take(
        () => queueShare(filesDirectory: filesDirectory, text: text));
  } else {
    refused++;
  }
  return (added: added, refused: refused);
}

/// Reads `text/x-moz-url`: UTF-16, little-endian, the address, a new line and
/// the page title. Null without an address.
({String address, String? title})? _mozUrlFrom(Object? value) {
  if (value is! Uint8List) return null;
  final decoded = String.fromCharCodes([
    for (var i = 0; i + 1 < value.length; i += 2)
      value[i] | (value[i + 1] << 8),
  ]).replaceAll(RegExp('[\u0000\uFEFF]'), '');
  final lines = decoded.split('\n').map((line) => line.trim()).toList();
  final address = lines.first;
  if (address.isEmpty) return null;
  final title = lines.length > 1 ? lines[1] : '';
  return (
    address: address,
    title: title.isEmpty || title == address ? null : title,
  );
}

/// Queues the file at [address]: an image is copied, a small UTF-8 text file
/// becomes text. Anything else throws.
Future<void> _queueFile(Uri address, Directory filesDirectory) async {
  final file = File.fromUri(
      address.host == 'localhost' ? address.replace(host: '') : address);
  // Follows a symbolic link. Only a regular file is opened, so a pipe or a
  // device cannot hang the app.
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file) {
    throw const FormatException('not a regular file');
  }
  final header = await _readStart(file, _headerBytes);
  final type = lookupMimeType(file.path, headerBytes: header);
  if (type != null && type.startsWith('image/')) {
    await queueShare(
      filesDirectory: filesDirectory,
      image: (bytes: await file.readAsBytes(), mimeType: type),
    );
    return;
  }
  if (stat.size > linuxSharedTextFileMaxBytes) {
    throw const FormatException('text file too large');
  }
  final bytes = await _readStart(file, linuxSharedTextFileMaxBytes + 1);
  if (bytes.length > linuxSharedTextFileMaxBytes || bytes.contains(0)) {
    throw const FormatException('not a text file');
  }
  final text = utf8.decode(bytes);
  if (text.trim().isEmpty) throw const FormatException('empty text file');
  await queueShare(filesDirectory: filesDirectory, text: text);
}

Future<Uint8List> _readStart(File file, int length) async {
  final bytes = BytesBuilder(copy: false);
  await file.openRead(0, length).forEach(bytes.add);
  return bytes.takeBytes();
}
