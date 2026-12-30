/// The platform's device name, on a platform that has one to ask.
///
/// Android, macOS, Windows and Linux keep a name for the hardware. On Windows
/// and Linux it is the host name, which Dart reads itself. On the others the
/// read goes through a method channel, because the setting lives in the platform
/// and not in Dart.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Handled by `MainActivity.kt` and `MainFlutterWindow.swift`. Named here so a
/// test can script it.
const MethodChannel deviceNameChannel = MethodChannel('jeeves/device_name');

/// The name the platform gives this device, or `null` when it gives none.
///
/// A name is a convenience, not a fact the app depends on: a device that
/// cannot be named still works, it is simply unnamed until the user names it.
/// So every way of not getting one — no plugin, a platform error, a blank
/// answer — is `null` rather than an exception. The caller phrases the
/// missing name itself.
Future<String?> readPlatformDeviceName() async {
  try {
    final String? name = switch (defaultTargetPlatform) {
      TargetPlatform.windows || TargetPlatform.linux => Platform.localHostname,
      _ => await deviceNameChannel.invokeMethod<String>('getDeviceName'),
    };
    final String? trimmed = name?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }
    return trimmed;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  } on SocketException {
    // What `Platform.localHostname` throws when the system cannot say.
    return null;
  }
}
