/// A Linux desktop's notification server on a real D-Bus, inside the test
/// process (issue #1467). Like GNOME, it sends a notification's signals only to
/// the connection that showed it.
library;

import 'dart:io';

import 'package:dbus/dbus.dart';

const _name = 'org.freedesktop.Notifications';

/// One `Notify` call.
class TestNotification {
  TestNotification({
    required this.id,
    required this.sender,
    required this.appName,
    required this.replacesId,
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    required this.hints,
    required this.expireTimeout,
  });

  final int id;
  final String sender;
  final String appName;
  final int replacesId;
  final String icon;
  final String title;
  final String body;

  /// Key and label, in turn.
  final List<String> actions;
  final Map<String, DBusValue> hints;
  final int expireTimeout;

  /// The buttons beside the click on the notification itself.
  Map<String, String> get buttons => {
        for (var i = 0; i + 1 < actions.length; i += 2)
          if (actions[i] != 'default') actions[i]: actions[i + 1],
      };
}

class TestNotificationServer {
  TestNotificationServer._(this._directory, this._server, this.address);

  final Directory _directory;
  final DBusServer _server;

  /// Where the bus listens.
  final String address;

  late final DBusClient _client;
  late final _Notifications _object;

  /// Every `Notify` received, in order.
  List<TestNotification> get notifications => _object.notifications;

  /// The ids on screen now.
  Set<int> get open => _object.open.keys.toSet();

  /// The notifications on screen now.
  List<TestNotification> get onScreen => _object.open.values.toList();

  /// The ids the app asked to close.
  List<int> get closedByApp => _object.closedByApp;

  /// What `GetCapabilities` answers.
  set capabilities(List<String> value) => _object.capabilities = value;

  /// Holds back the answer to `GetCapabilities`, or to `Notify`, until this
  /// completes: a desktop that stalls.
  set holdCapabilities(Future<void>? value) => _object.holdCapabilities = value;
  set holdNotify(Future<void>? value) => _object.holdNotify = value;

  /// A bus, and on it a notification server unless [withService] is false.
  static Future<TestNotificationServer> start({bool withService = true}) async {
    final directory = Directory.systemTemp.createTempSync('jeeves_bus_');
    final server = DBusServer();
    final address =
        await server.listenAddress(DBusAddress.unix(dir: directory));
    final started = TestNotificationServer._(directory, server, address.value);
    started._client = DBusClient(address);
    started._object = _Notifications();
    if (withService) {
      await started._client.registerObject(started._object);
      await started._client.requestName(_name);
    }
    return started;
  }

  /// A click on the notification [id] itself.
  Future<void> click(int id, {String? token}) =>
      press(id, 'default', token: token);

  /// A press of the button [action] of the notification [id].
  Future<void> press(int id, String action, {String? token}) async {
    final notification = _object.open[id]!;
    if (token != null) {
      await _signal(notification.sender, 'ActivationToken',
          [DBusUint32(id), DBusString(token)]);
    }
    await _signal(notification.sender, 'ActionInvoked',
        [DBusUint32(id), DBusString(action)]);
    await dismiss(id);
  }

  /// The user sends the notification [id] away.
  Future<void> dismiss(int id) async {
    final notification = _object.open.remove(id)!;
    await _signal(notification.sender, 'NotificationClosed',
        [DBusUint32(id), const DBusUint32(2)]);
  }

  Future<void> _signal(
          String destination, String name, List<DBusValue> values) =>
      _client.emitSignal(
        destination: destination,
        path: _object.path,
        interface: _name,
        name: name,
        values: values,
      );

  Future<void> close() async {
    await _client.close();
    await _server.close();
    try {
      _directory.deleteSync(recursive: true);
    } on FileSystemException {
      // best-effort
    }
  }
}

class _Notifications extends DBusObject {
  _Notifications()
      : super(DBusObjectPath('/org/freedesktop/Notifications'));

  final notifications = <TestNotification>[];
  final open = <int, TestNotification>{};
  List<String> capabilities = ['actions', 'body', 'body-markup'];
  var _lastId = 0;
  Future<void>? holdCapabilities;
  Future<void>? holdNotify;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    switch (call.name) {
      case 'GetCapabilities':
        await holdCapabilities;
        return DBusMethodSuccessResponse([DBusArray.string(capabilities)]);
      case 'Notify':
        final values = call.values;
        final replacesId = values[1].asUint32();
        final id = open.containsKey(replacesId) ? replacesId : ++_lastId;
        final notification = TestNotification(
          id: id,
          sender: call.sender!,
          appName: values[0].asString(),
          replacesId: replacesId,
          icon: values[2].asString(),
          title: values[3].asString(),
          body: values[4].asString(),
          actions: values[5].asStringArray().toList(),
          hints: values[6].asStringVariantDict(),
          expireTimeout: values[7].asInt32(),
        );
        notifications.add(notification);
        open[id] = notification;
        await holdNotify;
        return DBusMethodSuccessResponse([DBusUint32(id)]);
      case 'CloseNotification':
        final id = call.values.first.asUint32();
        final closed = open.remove(id);
        closedByApp.add(id);
        if (closed != null) {
          await client!.emitSignal(
            destination: closed.sender,
            path: path,
            interface: _name,
            name: 'NotificationClosed',
            values: [DBusUint32(id), const DBusUint32(3)],
          );
        }
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }

  final closedByApp = <int>[];
}
