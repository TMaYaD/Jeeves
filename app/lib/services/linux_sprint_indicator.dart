/// The running Sprint in a Linux desktop's tray, over D-Bus (issue #1487). The
/// web build has no `dbus`.
library;

export 'linux_sprint_indicator_stub.dart'
    if (dart.library.io) 'linux_sprint_indicator_io.dart';
