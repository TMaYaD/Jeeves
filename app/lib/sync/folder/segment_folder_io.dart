/// [SegmentFolder] over a plain directory, through `dart:io`.
///
/// Real files in a real directory, the way a person's syncer carries them.
/// Selected by the conditional export in `segment_folder_impl.dart`.
library;

import 'dart:io';
import 'dart:typed_data';

import 'segment_folder.dart';

class DirectorySegmentFolder implements SegmentFolder {
  DirectorySegmentFolder(this.root);

  final Directory root;

  String _absolute(String path) => path.isEmpty ? root.path : '${root.path}/$path';

  Future<String> _resolvedRoot() async {
    try {
      return await root.resolveSymbolicLinks();
    } on FileSystemException {
      return root.absolute.path;
    }
  }

  bool _inside(String resolved, String rootPath) =>
      resolved == rootPath || resolved.startsWith('$rootPath${Platform.pathSeparator}');

  /// The absolute path for [path], once it is safe and — through every symbolic
  /// link on the way, the target's own included — still inside the folder.
  Future<String> _contained(String path) async {
    requireSafeRelativePath(path);
    // A folder that is gone is not searched for above itself: the sandbox
    // gives no access there.
    if (!await root.exists()) {
      throw FileSystemException('The folder is not there', root.path);
    }
    final absolute = _absolute(path);
    // The nearest part of the path that exists is the part a link could redirect.
    var probe = absolute;
    while (FileSystemEntity.typeSync(probe, followLinks: false) ==
        FileSystemEntityType.notFound) {
      final parent = Directory(probe).parent.path;
      if (parent == probe) break;
      probe = parent;
    }
    final String resolved;
    try {
      resolved = await Directory(probe).resolveSymbolicLinks();
    } on FileSystemException {
      throw ArgumentError.value(path, 'path', 'cannot be resolved inside the folder');
    }
    if (!_inside(resolved, await _resolvedRoot())) {
      throw ArgumentError.value(path, 'path', 'resolves outside the folder');
    }
    return absolute;
  }

  @override
  Future<List<String>> listDirectories(String directory) async {
    final dir = Directory(await _contained(directory));
    if (!await dir.exists()) return const [];
    return [
      await for (final entity in dir.list(followLinks: false))
        if (entity is Directory) entity.uri.pathSegments.where((s) => s.isNotEmpty).last,
    ]..sort();
  }

  @override
  Future<List<String>> listFiles(String directory) async {
    final dir = Directory(await _contained(directory));
    if (!await dir.exists()) return const [];
    return [
      await for (final entity in dir.list(followLinks: false))
        if (entity is File) entity.uri.pathSegments.last,
    ]..sort();
  }

  @override
  Future<int?> length(String path) async {
    final file = File(await _contained(path));
    if (!await file.exists()) return null;
    return file.length();
  }

  @override
  Future<Uint8List> read(String path, {required int offset, required int maxBytes}) async {
    final file = File(await _contained(path));
    if (!await file.exists()) return Uint8List(0);
    final handle = await file.open();
    try {
      final size = await handle.length();
      if (offset >= size) return Uint8List(0);
      await handle.setPosition(offset);
      final wanted = size - offset < maxBytes ? size - offset : maxBytes;
      return await handle.read(wanted);
    } finally {
      await handle.close();
    }
  }

  @override
  Future<void> append(String path, Uint8List bytes) async {
    final file = File(await _contained(path));
    await file.parent.create(recursive: true);
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.writeFrom(bytes);
      await handle.flush();
    } finally {
      await handle.close();
    }
  }

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) async {
    final file = File(await _contained(path));
    await file.parent.create(recursive: true);
    try {
      await file.create(exclusive: true);
    } on PathExistsException {
      return false;
    }
    try {
      await file.writeAsBytes(bytes, flush: true);
    } on Object {
      // Leave nothing half-made behind: an empty or partial file would stop the
      // same write from ever being retried.
      try {
        await file.delete();
      } on Object {
        // The original failure is the one to report.
      }
      rethrow;
    }
    return true;
  }
}

/// The folder at an absolute [path] on this device.
SegmentFolder openLocalSegmentFolder(String path) => DirectorySegmentFolder(Directory(path));
