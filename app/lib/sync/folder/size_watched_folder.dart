/// A [SegmentFolder] that reports when the storage provider cannot say how long
/// a file is, and when it can again.
///
/// Every length the writer and the reader read goes through this, so one place
/// sees them all and the two keep their own constructors.
library;

import 'dart:typed_data';

import 'segment_folder.dart';

class SizeWatchedFolder implements SegmentFolder {
  SizeWatchedFolder(
    this._inner, {
    required this.onSizeUnknown,
    required this.onSizeKnown,
  });

  final SegmentFolder _inner;

  /// Called with the path before [FolderSizeUnknown] is rethrown.
  final Future<void> Function(String path) onSizeUnknown;

  /// Called after a length was read.
  final Future<void> Function() onSizeKnown;

  @override
  Future<int?> length(String path) async {
    final int? size;
    try {
      size = await _inner.length(path);
    } on FolderSizeUnknown {
      await onSizeUnknown(path);
      rethrow;
    }
    if (size != null) await onSizeKnown();
    return size;
  }

  @override
  Future<List<String>> listDirectories(String directory) => _inner.listDirectories(directory);

  @override
  Future<List<String>> listFiles(String directory) => _inner.listFiles(directory);

  @override
  Future<Uint8List> read(String path, {required int offset, required int maxBytes}) =>
      _inner.read(path, offset: offset, maxBytes: maxBytes);

  @override
  Future<void> append(String path, Uint8List bytes) => _inner.append(path, bytes);

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) =>
      _inner.createIfAbsent(path, bytes);
}
