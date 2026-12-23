/// Whether this platform has a feature, answered in one place.
///
/// Read from [defaultTargetPlatform] rather than `Platform.isMacOS`: under
/// `flutter test` it is Android unless a test overrides it, so a test on Linux
/// can act as a Mac.
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// Whether Jeeves shows notifications here. Not on the web, and not on macOS,
/// where the plugin has no settings of ours to start with (issue #1441).
bool get localNotificationsSupported =>
    !kIsWeb && defaultTargetPlatform != TargetPlatform.macOS;

/// Whether Jeeves reads the location and looks addresses up here. Not on the
/// web, and not on macOS.
bool get locationSupported =>
    !kIsWeb && defaultTargetPlatform != TargetPlatform.macOS;
