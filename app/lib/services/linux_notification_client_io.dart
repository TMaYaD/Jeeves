/// Shows Jeeves' notifications through `org.freedesktop.Notifications` and
/// hears their clicks.
///
/// Jeeves talks to the desktop itself because current desktops send a click,
/// with the token that allows raising the window, only to the connection that
/// showed the notification.
library;

import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import 'running_app_notification_schedule.dart';

/// A click on a notification. [actionId] is null for a click on the
/// notification itself; [activationToken] is what the desktop gave with it.
typedef LinuxNotificationClick = void Function(
  int id,
  String? actionId,
  String? payload,
  String? activationToken,
);

const _serviceName = 'org.freedesktop.Notifications';
final _servicePath = DBusObjectPath('/org/freedesktop/Notifications');

/// The longest the first answer of the session bus may take.
const _connectTimeLimit = Duration(seconds: 5);

/// The action key a desktop uses for a click on the notification itself.
const _defaultActionKey = 'default';

class LinuxNotificationClient {
  /// [address] is the bus to use; without one it is the session bus.
  LinuxNotificationClient({String? address}) : _address = address;

  final String? _address;
  DBusClient? _client;
  StreamSubscription<DBusSignal>? _signals;

  /// The notifications on the desktop, by Jeeves' id.
  final _showing = <int, ({int desktopId, HeldNotification notification})>{};

  /// The last one asked to be shown for an id, and not withdrawn since.
  final _wanted = <int, HeldNotification>{};

  /// The token last received for a desktop id.
  final _activationTokens = <int, String>{};

  /// Connects and starts to hear clicks, and which notifications the desktop
  /// closes by itself or for the user. Where there is no session bus it returns
  /// normally, and [show] fails.
  Future<void> start(
    LinuxNotificationClick onClick, {
    void Function(HeldNotification)? onClosed,
  }) async {
    DBusClient? client;
    try {
      final address = _address;
      client = address == null
          ? DBusClient.session()
          : DBusClient(DBusAddress(address));
      await client.ping().timeout(_connectTimeLimit);
    } catch (error) {
      debugPrint('Desktop notifications are unavailable: $error');
      // Never used again: the later calls of a client whose first connection
      // failed do not finish.
      try {
        await client?.close();
      } catch (_) {}
      return;
    }
    _client = client;
    _signals = DBusSignalStream(
      client,
      sender: _serviceName,
      interface: _serviceName,
      path: _servicePath,
    ).listen((signal) => _receive(signal, onClick, onClosed));
  }

  /// Shows [notification], in place of the one with its id if that is still on
  /// the desktop.
  Future<void> show(HeldNotification notification) async {
    final client = _client;
    if (client == null) throw StateError('There is no session bus');
    _wanted[notification.id] = notification;
    // A slow desktop answers after the caller gave up and withdrew it.
    bool wanted() => identical(_wanted[notification.id], notification);

    var body = notification.body;
    // A desktop that reads markup would take "<b>" in a title for a tag.
    final capabilities = await _call(client, 'GetCapabilities', const [], 'as');
    if (capabilities.first.asStringArray().contains('body-markup')) {
      body = body
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;');
    }

    if (!wanted()) return;

    final sound = notification.soundName;
    final reply = await _call(
      client,
      'Notify',
      [
        const DBusString('Jeeves'),
        DBusUint32(_showing[notification.id]?.desktopId ?? 0),
        DBusString(_iconPath()),
        DBusString(notification.title),
        DBusString(body),
        DBusArray.string([
          _defaultActionKey,
          'Open',
          for (final button in notification.buttons) ...[
            button.actionId,
            button.label,
          ],
        ]),
        DBusDict.stringVariant({
          'desktop-entry': const DBusString('loonyb.in.jeeves'),
          'urgency': const DBusByte(1),
          if (sound != null) 'sound-name': DBusString(sound),
        }),
        // The desktop decides how long it stays.
        const DBusInt32(-1),
      ],
      'u',
    );
    final desktopId = reply.first.asUint32();
    if (wanted()) {
      _showing[notification.id] =
          (desktopId: desktopId, notification: notification);
    } else if (_showing[notification.id]?.desktopId != desktopId) {
      await _close(client, desktopId);
    }
  }

  /// Takes the notification [id] off the desktop, if it is still there.
  Future<void> withdraw(int id) async {
    _wanted.remove(id);
    final client = _client;
    final shown = _showing.remove(id);
    if (client == null || shown == null) return;
    await _close(client, shown.desktopId);
  }

  Future<void> close() async {
    await _signals?.cancel();
    await _client?.close();
    _client = null;
  }

  Future<void> _close(DBusClient client, int desktopId) =>
      _call(client, 'CloseNotification', [DBusUint32(desktopId)], '');

  Future<List<DBusValue>> _call(
    DBusClient client,
    String method,
    List<DBusValue> values,
    String replySignature,
  ) async {
    final response = await client.callMethod(
      destination: _serviceName,
      path: _servicePath,
      interface: _serviceName,
      name: method,
      values: values,
      replySignature: DBusSignature(replySignature),
    );
    return response.returnValues;
  }

  void _receive(
    DBusSignal signal,
    LinuxNotificationClick onClick,
    void Function(HeldNotification)? onClosed,
  ) {
    if (signal.values.length != 2 || signal.values.first is! DBusUint32) return;
    final desktopId = signal.values.first.asUint32();
    final second = signal.values[1];
    switch (signal.name) {
      case 'ActivationToken' when second is DBusString:
        _activationTokens[desktopId] = second.value;
      case 'ActionInvoked' when second is DBusString:
        final token = _activationTokens.remove(desktopId);
        for (final MapEntry(key: id, value: shown) in _showing.entries) {
          if (shown.desktopId != desktopId) continue;
          final key = second.value;
          onClick(id, key == _defaultActionKey ? null : key,
              shown.notification.payload, token);
          return;
        }
      case 'NotificationClosed':
        _activationTokens.remove(desktopId);
        _showing.removeWhere((_, shown) {
          if (shown.desktopId != desktopId) return false;
          onClosed?.call(shown.notification);
          return true;
        });
    }
  }

  static String _iconPath() =>
      '${File(Platform.resolvedExecutable).parent.path}'
      '/data/flutter_assets/assets/brand/icon-source-1024.png';
}
