/// The desktop's notifications on Linux, over D-Bus (issue #1467). The web
/// build has no `dbus`.
library;

export 'linux_notification_client_stub.dart'
    if (dart.library.io) 'linux_notification_client_io.dart';
