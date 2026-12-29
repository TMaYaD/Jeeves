/// What a platform gives folder sync. Which one a build gets is chosen in
/// `folder_platform_impl.dart`.
library;

import 'segment_folder.dart';

/// What a platform gives folder sync: a way to choose a folder, and to open the
/// one that was chosen.
abstract class FolderPlatform {
  bool get isAvailable;

  /// Show the folder picker; the stored location, or null if cancelled.
  Future<String?> pickFolder();

  SegmentFolder open(String location);
}

/// Web and any other platform: the entry is not shown.
class UnavailableFolderPlatform implements FolderPlatform {
  const UnavailableFolderPlatform();

  @override
  bool get isAvailable => false;

  @override
  Future<String?> pickFolder() async => null;

  @override
  SegmentFolder open(String location) =>
      throw UnsupportedError('Folder sync is not available on this platform');
}
