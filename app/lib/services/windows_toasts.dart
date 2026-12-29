/// What Jeeves puts into a Windows toast, and what it has to remember because
/// Windows does not give it back (issue #1474).
library;

import 'dart:convert';
import 'dart:io' show File, Platform;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Jeeves' identity to Windows. **None of it may change once shipped:** toasts
/// already scheduled or shown belong to it, and the installer (#1476) declares
/// the same app id and activation GUID in its manifest.
const kWindowsToastAppName = 'Jeeves';
const kWindowsToastAppUserModelId = 'loonyb.in.jeeves';
const kWindowsToastActivationGuid = '2630b2a3-8c95-4417-bb03-ae57f6d1e3c6';

/// The group of every toast of an app without package identity: without one,
/// Windows cannot remove a toast that has been shown.
const kWindowsToastGroup = 'jeeves';

WindowsInitializationSettings windowsToastSettings() {
  final directory = File(Platform.resolvedExecutable).parent.path;
  return WindowsInitializationSettings(
    appName: kWindowsToastAppName,
    appUserModelId: kWindowsToastAppUserModelId,
    guid: kWindowsToastActivationGuid,
    groupName: kWindowsToastGroup,
    iconPath: '$directory\\data\\flutter_assets\\assets\\brand\\'
        'icon-source-1024.png',
  );
}

const _actionPrefix = 'action:';

/// The text a toast's button hands back when pressed. Windows reports only
/// this text, so it names both the button and what the toast is for.
String windowsToastButtonArguments(String actionId, String payload) =>
    '$_actionPrefix$actionId|$payload';

/// The plugin's report of a press on Windows, as the other platforms report
/// it. There the payload and the action id are both the pressed text: a
/// button's [windowsToastButtonArguments], or the toast's own payload.
NotificationResponse decodeWindowsToastResponse(NotificationResponse response) {
  final text = response.payload ?? '';
  // The first `|` ends the action id; the payload has its own.
  final end = text.startsWith(_actionPrefix) ? text.indexOf('|') : -1;
  final isButton = end >= 0;
  return NotificationResponse(
    notificationResponseType: isButton
        ? NotificationResponseType.selectedNotificationAction
        : NotificationResponseType.selectedNotification,
    id: response.id,
    actionId: isButton ? text.substring(_actionPrefix.length, end) : null,
    payload: isButton ? text.substring(end + 1) : text,
    data: response.data,
  );
}

/// The payload of each toast Jeeves has set, by notification id, kept in this
/// device's preferences. Windows lists scheduled and shown toasts by id alone,
/// and Jeeves recognises its reminders by their payload.
class WindowsToastPayloadRecord {
  static const _preferencesKey = 'windows_toast_payloads';

  final _payloads = <int, String>{};

  Future<void> load() async {
    final preferences = await SharedPreferences.getInstance();
    _payloads.clear();
    // Not `getString`, which throws for a value of another type.
    final stored = preferences.get(_preferencesKey);
    if (stored is! String) return;
    try {
      final entries = jsonDecode(stored) as Map<String, dynamic>;
      _payloads.addAll({
        for (final entry in entries.entries)
          int.parse(entry.key): entry.value as String,
      });
    } on FormatException {
      // Unreadable: nothing is known about any toast.
    } on TypeError {
      // Readable JSON of the wrong shape: the same.
    }
  }

  String? payloadOf(int id) => _payloads[id];

  /// Remembers [payload] for [id]; null forgets it.
  Future<void> put(int id, String? payload) {
    if (payload == null) return remove(id);
    _payloads[id] = payload;
    return _save();
  }

  Future<void> remove(int id) async {
    if (_payloads.remove(id) != null) await _save();
  }

  Future<void> clear() {
    _payloads.clear();
    return _save();
  }

  /// Forgets every toast not in [ids].
  Future<void> keepOnly(Set<int> ids) {
    _payloads.removeWhere((id, _) => !ids.contains(id));
    return _save();
  }

  Future<void> _save() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _preferencesKey,
      jsonEncode({
        for (final entry in _payloads.entries) '${entry.key}': entry.value,
      }),
    );
  }
}
