/// The `dart:io` half of the folder platform: Android and the Mac have a folder
/// picker.
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../mac_folder_access.dart';
import 'android_segment_folder.dart';
import 'folder_platform.dart';
import 'segment_folder.dart';
import 'segment_folder_factory.dart';

FolderPlatform createFolderPlatform() {
  // `Platform`, not `defaultTargetPlatform`: a widget test reports Android there.
  if (Platform.isAndroid) return const AndroidFolderPlatform();
  // `defaultTargetPlatform`, so a test on any machine can act as a Mac.
  if (defaultTargetPlatform == TargetPlatform.macOS) {
    return const MacFolderPlatform();
  }
  return const UnavailableFolderPlatform();
}

class AndroidFolderPlatform implements FolderPlatform {
  const AndroidFolderPlatform();

  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() => pickAndroidSegmentFolder();

  @override
  SegmentFolder open(String location) => openSegmentFolder(location);
}

class MacFolderPlatform implements FolderPlatform {
  const MacFolderPlatform();

  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() => pickMacFolder();

  @override
  SegmentFolder open(String location) => openSegmentFolder(location);
}
