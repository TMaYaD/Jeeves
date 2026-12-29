/// What Jeeves asks of its own Linux window (issue #1467).
library;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

const _channel = MethodChannel('jeeves/linux_shell');

/// Brings the window forward. [activationToken] is what the desktop gave with
/// the click that asks for it; Wayland refuses without one.
Future<void> bringLinuxAppForward(String? activationToken) async {
  try {
    await _channel.invokeMethod<void>('bringToFront', activationToken);
  } on MissingPluginException {
    // A test process, with no runner under it.
  } on PlatformException catch (error) {
    debugPrint('The window could not be brought forward: $error');
  }
}
