/// Which folder a folder-sync binding names, and how to reach it.
///
/// One string. A `content://` URI is a document tree the Android system picker
/// granted; a `mac-folder:` reference is a folder picked on the Mac, with the
/// bookmark that gives access to it; anything else is the path of a directory on
/// this device.
library;

import '../mac_folder_access.dart';
import 'android_segment_folder.dart';
import 'mac_segment_folder.dart';
import 'segment_folder.dart';
import 'segment_folder_impl.dart';

SegmentFolder openSegmentFolder(String reference) {
  if (reference.startsWith(androidTreeUriScheme)) {
    return AndroidSegmentFolder(reference);
  }
  if (reference.startsWith(macFolderScheme)) {
    return MacSegmentFolder(reference);
  }
  return openLocalSegmentFolder(reference);
}

/// [location] as a person reads it: the path of a folder picked on the Mac,
/// without the bookmark kept with it.
String folderLocationForDisplay(String location) =>
    location.startsWith(macFolderScheme)
    ? decodeMacFolderReference(location).path
    : location;
