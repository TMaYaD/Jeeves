/// A [SegmentFolder] that reports when the storage provider cannot say how long
/// a file is, and when it can again.
///
/// Every length the writer and the reader read goes through this, so one place
/// sees them all and the two keep their own constructors.
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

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

  /// Called once every file seen without a size has read one or gone, and by
  /// [passCompleted]. A size read from one file says nothing about another.
  final Future<void> Function() onSizeKnown;

  /// The files whose size could not be read and has not been read since, and any
  /// whose [onSizeKnown] then failed.
  final Set<String> _sizelessPaths = {};

  @override
  Future<int?> length(String path) async {
    final int? size;
    try {
      size = await _inner.length(path);
    } on FolderSizeUnknown {
      _sizelessPaths.add(path);
      await onSizeUnknown(path);
      rethrow;
    }
    // A file that has gone has no size left to wait for.
    final wasSizeless = _sizelessPaths.remove(path);
    if (wasSizeless && _sizelessPaths.isEmpty) {
      try {
        await onSizeKnown();
      } on Object {
        // Keep it, so a recheck tries again.
        _sizelessPaths.add(path);
        rethrow;
      }
    }
    return size;
  }

  /// A pass read everything it had to. With no file seen without a size, whatever
  /// an earlier launch left standing is over, even where that file has since
  /// gone: the paths are not kept across launches, so no single read can say so.
  Future<void> passCompleted() async {
    if (_sizelessPaths.isEmpty) await onSizeKnown();
  }

  /// Read again every file still without a size. The reader may never come back
  /// to one: a rolled-back segment stops a peer before it gets there.
  Future<void> recheckSizelessPaths(Future<bool> Function() mayProceed) async {
    for (final path in _sizelessPaths.toList()) {
      if (!await mayProceed()) return;
      try {
        await length(path);
      } on Object catch (error) {
        debugPrint('op-log folder: checking the size of $path again failed — $error');
      }
    }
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
