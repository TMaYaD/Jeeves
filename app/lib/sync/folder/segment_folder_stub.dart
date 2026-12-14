/// The web half of the segment folder: there is no folder to sync through.
///
/// Folder sync's tile is not shown on the web; this half exists so the code
/// compiles, and fails loudly if anything asks it for a folder anyway. Selected
/// by the conditional export in `segment_folder_impl.dart` when `dart:io` is
/// unavailable.
library;

import 'segment_folder.dart';

/// Always fails: a browser has no directory to sync through.
SegmentFolder openLocalSegmentFolder(String path) =>
    throw UnsupportedError('folder sync needs a folder on this device (path: $path)');
