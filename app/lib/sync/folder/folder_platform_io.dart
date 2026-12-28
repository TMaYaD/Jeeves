/// The `dart:io` half of the folder platform: Android is the only one with a
/// folder picker.
library;

import 'dart:io' show Platform;

import 'android_segment_folder.dart';
import 'folder_platform.dart';
import 'segment_folder.dart';
import 'segment_folder_factory.dart';

FolderPlatform createFolderPlatform() =>
    // `Platform`, not `defaultTargetPlatform`: a widget test reports Android there.
    Platform.isAndroid ? const AndroidFolderPlatform() : const UnavailableFolderPlatform();

class AndroidFolderPlatform implements FolderPlatform {
  const AndroidFolderPlatform();

  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() => pickAndroidSegmentFolder();

  @override
  SegmentFolder open(String location) => openSegmentFolder(location);
}
