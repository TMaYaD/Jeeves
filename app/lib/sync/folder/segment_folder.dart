/// Where a folder's files live: the seam between the plugin and a file system.
///
/// The plugin reads and writes only through this, using `/`-separated paths
/// relative to the chosen folder. The production implementations are
/// [DirectorySegmentFolder] (`dart:io`), `MacSegmentFolder` over it with the
/// Mac's access to a picked folder, and, on Android, [AndroidSegmentFolder]
/// over the `jeeves/folder` platform channel. All are real implementations of
/// the same contract, so nothing here is a mock.
///
/// Everything read back through it is untrusted input (another app or the file
/// syncer may have put anything there): callers check a name with
/// [requireMemberDirectoryName] before using it as a path component, and
/// implementations refuse a path that escapes the folder.
library;

import 'dart:typed_data';

abstract class SegmentFolder {
  /// Names of the sub-directories of [directory] (the folder root when empty).
  /// Missing directory → empty.
  Future<List<String>> listDirectories(String directory);

  /// Names of the files in [directory]. Missing directory → empty.
  Future<List<String>> listFiles(String directory);

  /// Size of [path] in bytes, or null if it does not exist.
  ///
  /// Throws [FolderSizeUnknown] when the file exists but the storage provider
  /// does not say how large it is. That is not "missing" and not 0 bytes: a
  /// caller must not read it as either.
  Future<int?> length(String path);

  /// Up to [maxBytes] bytes of [path] from [offset]. Missing file → empty.
  Future<Uint8List> read(String path, {required int offset, required int maxBytes});

  /// Append [bytes] to [path], creating it (and its directory) if needed.
  Future<void> append(String path, Uint8List bytes);

  /// Create [path] with [bytes] unless it already exists. Returns whether it was
  /// created. If the write fails, the error is rethrown and the file is removed
  /// on a best-effort basis: a removal that fails leaves the empty or partial
  /// file behind, and the next call then finds it and returns false.
  Future<bool> createIfAbsent(String path, Uint8List bytes);
}

/// The file exists but its storage provider does not report its size.
class FolderSizeUnknown implements Exception {
  const FolderSizeUnknown(this.path);

  /// The path, relative to the folder, whose size is unknown.
  final String path;

  @override
  String toString() => 'FolderSizeUnknown: the size of $path is not reported';
}

/// A relative path made only of safe components, or an [ArgumentError].
String requireSafeRelativePath(String path) {
  if (path.isEmpty) return path;
  for (final part in path.split('/')) {
    if (part.isEmpty ||
        part == '.' ||
        part == '..' ||
        part.contains('\\') ||
        part.contains('\x00')) {
      throw ArgumentError.value(path, 'path', 'is not a safe relative path');
    }
  }
  return path;
}

final RegExp _canonicalUuidPattern =
    RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

/// Whether [name] is a canonical lowercase UUID.
bool isMemberDirectoryName(String name) => _canonicalUuidPattern.hasMatch(name);

/// A member directory name read from the folder, or an [ArgumentError].
///
/// A name under `ops/` came from a place anyone with the folder can write to, so
/// it is used as a path component only once it is a canonical lowercase UUID.
String requireMemberDirectoryName(String name) {
  if (!isMemberDirectoryName(name)) {
    throw ArgumentError.value(name, 'name', 'is not a canonical lowercase UUID');
  }
  return name;
}
