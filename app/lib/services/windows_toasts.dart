/// What Jeeves puts into a Windows toast, and what it has to remember because
/// Windows does not give it back (issue #1474).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, mapEquals;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'platform_helper.dart'
    if (dart.library.io) 'platform_helper_io.dart';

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
  return WindowsInitializationSettings(
    appName: kWindowsToastAppName,
    appUserModelId: kWindowsToastAppUserModelId,
    guid: kWindowsToastActivationGuid,
    groupName: kWindowsToastGroup,
    iconPath: '$executableDirectory\\data\\flutter_assets\\assets\\brand\\'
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

  /// Remembers [payload] for [id]; null forgets it. A payload that cannot be
  /// saved throws, so that no toast is set on a record that will be lost.
  Future<void> put(int id, String? payload) async {
    if (payload == null) return remove(id);
    if (!await _change((payloads) => payloads[id] = payload)) {
      throw StateError('The Windows toast record was not saved');
    }
  }

  Future<void> remove(int id) => _forget((payloads) => payloads.remove(id));

  /// Forgets every toast not in [ids].
  Future<void> keepOnly(Set<int> ids) => _forget((payloads) =>
      payloads.removeWhere((id, _) => !ids.contains(id)));

  /// A record kept too long does no harm, so a refused save here is not an
  /// error: cancelling a toast must not fail over it.
  Future<void> _forget(void Function(Map<int, String>) change) async {
    if (!await _change(change)) {
      debugPrint('The Windows toast record was not saved');
    }
  }

  /// Saves the record with [change] made to it, and only then holds it: after
  /// a save that is refused or throws, the record is as it was, so a retry
  /// writes again. A refused save answers false.
  Future<bool> _change(void Function(Map<int, String>) change) async {
    final changed = Map.of(_payloads);
    change(changed);
    if (mapEquals(changed, _payloads)) return true;
    final preferences = await SharedPreferences.getInstance();
    var saved = false;
    try {
      saved = await _write(preferences, changed);
    } finally {
      if (!saved) await _undoWrite(preferences);
    }
    if (!saved) return false;
    _payloads
      ..clear()
      ..addAll(changed);
    return true;
  }

  Future<bool> _write(
          SharedPreferences preferences, Map<int, String> payloads) =>
      preferences.setString(
        _preferencesKey,
        jsonEncode({
          for (final entry in payloads.entries) '${entry.key}': entry.value,
        }),
      );

  /// The preferences hold a value in memory before they write it, and the
  /// next write of any preference puts it on disk. So after a failed save the
  /// old record is written back. That may fail too, and the old record is
  /// then the one held in memory; the first failure stays the one reported.
  Future<void> _undoWrite(SharedPreferences preferences) async {
    try {
      await _write(preferences, _payloads);
    } catch (error) {
      debugPrint('The Windows toast record was not written back: $error');
    }
  }
}
