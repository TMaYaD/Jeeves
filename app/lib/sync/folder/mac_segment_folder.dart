/// [SegmentFolder] over a folder picked on the Mac.
library;

import 'dart:typed_data';

import '../mac_folder_access.dart';
import 'segment_folder.dart';
import 'segment_folder_impl.dart';

/// The file work is the plain directory's; [MacFolderOpener] gives the access.
class MacSegmentFolder implements SegmentFolder {
  MacSegmentFolder(this.reference);

  /// The path and bookmark, as [pickMacFolder] made them.
  final String reference;

  late final _opener = MacFolderOpener(reference, openLocalSegmentFolder);

  @override
  Future<List<String>> listDirectories(String directory) =>
      _opener.use((folder) => folder.listDirectories(directory));

  @override
  Future<List<String>> listFiles(String directory) =>
      _opener.use((folder) => folder.listFiles(directory));

  @override
  Future<int?> length(String path) =>
      _opener.use((folder) => folder.length(path));

  @override
  Future<Uint8List> read(
    String path, {
    required int offset,
    required int maxBytes,
  }) => _opener.use(
    (folder) => folder.read(path, offset: offset, maxBytes: maxBytes),
  );

  @override
  Future<void> append(String path, Uint8List bytes) =>
      _opener.use((folder) => folder.append(path, bytes));

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) =>
      _opener.use((folder) => folder.createIfAbsent(path, bytes));
}
