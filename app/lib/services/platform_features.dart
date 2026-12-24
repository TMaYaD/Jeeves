/// Whether this platform has a feature, answered in one place.
///
/// Read from [defaultTargetPlatform] rather than `Platform.isMacOS`: under
/// `flutter test` it is Android unless a test overrides it, so a test on Linux
/// can act as a Mac.
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// Whether Jeeves shows notifications here. Not on the web.
bool get localNotificationsSupported => !kIsWeb;

/// Whether Jeeves keeps a notification up for as long as a Focus Session runs.
/// Not on the web, and not on macOS, where nothing can hold one there.
bool get ongoingFocusNotificationSupported =>
    !kIsWeb && defaultTargetPlatform != TargetPlatform.macOS;

/// Whether the permission to notify works as it does on a Mac: asked once the
/// app is on screen, because macOS answers only when the user does.
bool get macNotificationPermissionFlow =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// Whether Jeeves reads the location and looks addresses up here. Not on the
/// web, and not on macOS.
bool get locationSupported =>
    !kIsWeb && defaultTargetPlatform != TargetPlatform.macOS;
