/// Whether this platform has a feature, answered in one place.
///
/// Read from [defaultTargetPlatform] rather than `Platform.isMacOS`: under
/// `flutter test` it is Android unless a test overrides it, so a test on Linux
/// can act as a Mac.
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

// A feature is on only on the platforms named for it, so a platform added later
// starts with everything off.

/// Whether Jeeves shows notifications here: Android, iOS, macOS and Linux.
bool get localNotificationsSupported =>
    !kIsWeb &&
    const {
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }.contains(defaultTargetPlatform);

/// Whether Jeeves keeps a notification up for as long as a Focus Session runs:
/// Android and iOS. macOS cannot hold one there.
bool get ongoingFocusNotificationSupported =>
    !kIsWeb &&
    const {TargetPlatform.android, TargetPlatform.iOS}
        .contains(defaultTargetPlatform);

/// Whether notifications here are Jeeves' own to hold and show, over D-Bus,
/// because the plugin cannot schedule them: Linux.
bool get linuxDesktopNotifications =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

/// Whether the permission to notify works as it does on a Mac: asked once the
/// app is on screen, because macOS answers only when the user does.
bool get macNotificationPermissionFlow =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// Whether Jeeves reads the location and looks addresses up here: Android and
/// iOS.
bool get locationSupported =>
    !kIsWeb &&
    const {TargetPlatform.android, TargetPlatform.iOS}
        .contains(defaultTargetPlatform);
