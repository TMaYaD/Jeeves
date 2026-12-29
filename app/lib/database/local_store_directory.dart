/// The directory the two local stores live in (issue #1439).
///
/// Imported only by the `_io` openers, so the web build never reaches
/// `dart:io`.
library;

import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:path_provider/path_provider.dart';

/// Application Support on macOS, Windows (`%APPDATA%` there) and Linux (the XDG
/// data folder there), the app documents directory everywhere else.
///
/// The Android path must not move: an installed app's stores are already there,
/// and nothing migrates them.
Future<Directory> localStoreDirectory() => switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux =>
        getApplicationSupportDirectory(),
      _ => getApplicationDocumentsDirectory(),
    };
