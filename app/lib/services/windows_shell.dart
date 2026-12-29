/// What Jeeves asks of Windows that the notification plugin does not answer,
/// through the runner's own channel (`windows/runner/flutter_window.cpp`).
library;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

const _channel = MethodChannel('jeeves/windows_shell');

/// `NotificationSetting.Enabled`; every other value is a way of being off.
const _notificationSettingEnabled = 0;

/// Whether Windows lets the app with [appUserModelId] show toasts. True when
/// that cannot be read: a failed read must not claim notifications are off.
Future<bool> windowsNotificationsAllowed(String appUserModelId) async {
  try {
    final setting = await _channel.invokeMethod<int>(
        'notificationSetting', appUserModelId);
    return setting == null || setting == _notificationSettingEnabled;
  } on PlatformException catch (error) {
    debugPrint('Windows notification setting not read: $error');
  } on MissingPluginException catch (error) {
    debugPrint('Windows notification setting not read: $error');
  }
  return true;
}

/// Brings the app's window in front of the others, restoring it if minimised.
/// A click on a toast does not do that by itself.
Future<void> bringWindowsAppForward() async {
  try {
    await _channel.invokeMethod<void>('bringToFront');
  } on PlatformException catch (error) {
    debugPrint('Jeeves not brought to the front: $error');
  } on MissingPluginException catch (error) {
    debugPrint('Jeeves not brought to the front: $error');
  }
}

/// Opens the Notifications page of Windows Settings.
Future<bool> openWindowsNotificationSettings() =>
    launchUrl(Uri.parse('ms-settings:notifications'));
