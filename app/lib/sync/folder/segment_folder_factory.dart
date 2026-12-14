/// Which folder a folder-sync binding names, and how to reach it.
///
/// One string: a tree URI on Android, an absolute path elsewhere. A `content://`
/// URI is a document tree the system picker granted; anything else is a
/// directory on this device.
library;

import 'android_segment_folder.dart';
import 'segment_folder.dart';
import 'segment_folder_impl.dart';

SegmentFolder openSegmentFolder(String reference) {
  if (reference.startsWith(androidTreeUriScheme)) {
    return AndroidSegmentFolder(reference);
  }
  return openLocalSegmentFolder(reference);
}
