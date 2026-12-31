/// A Linux desktop's tray on a real D-Bus (issue #1487): it owns the watcher's
/// name, reads the item and its menu, clicks, and notices when the item goes.
library;

import 'package:dbus/dbus.dart';

const _watcherName = 'org.kde.StatusNotifierWatcher';
const _itemInterface = 'org.kde.StatusNotifierItem';
const _menuInterface = 'com.canonical.dbusmenu';

/// One entry of the item's menu.
typedef TestMenuEntry = ({int id, String label, bool enabled, String type});

class TestStatusNotifierHost {
  TestStatusNotifierHost._(this._client);

  final DBusClient _client;
  final _watcher = _Watcher();

  /// The names of the item's signals, in order.
  final signals = <String>[];

  /// Joins the bus at [address], without one the session bus, and watches for
  /// items unless [watching] is false.
  static Future<TestStatusNotifierHost> connect(
      {String? address, bool watching = true}) async {
    final host = TestStatusNotifierHost._(address == null
        ? DBusClient.session()
        : DBusClient(DBusAddress(address)));
    await host._client.ping();
    // See `linux_sprint_indicator_io.dart`: without these, closing the client
    // fails.
    host._client.nameAcquired.listen((_) {});
    host._client.nameLost.listen((_) {});
    host._client.nameOwnerChanged.listen((_) {});
    for (final interface in [_itemInterface, _menuInterface]) {
      DBusSignalStream(host._client, interface: interface)
          .listen((signal) => host.signals.add(signal.name));
    }
    if (watching) await host.startWatching();
    return host;
  }

  /// Becomes the desktop's watcher, as a tray switched on late does.
  Future<void> startWatching() async {
    await _client.registerObject(_watcher);
    await _client.requestName(_watcherName);
  }

  /// Fails the next registration, as a desktop too busy to answer does.
  void refuseNextRegistration() => _watcher.refusals++;

  /// Closing the client ends the signal subscriptions: cancelling them first
  /// would ask the bus to stop from a connection already closed.
  Future<void> close() => _client.close();

  /// Whether an item registered and is still on the bus.
  Future<bool> hasItem() async =>
      _watcher.items.isNotEmpty &&
      await _client.nameHasOwner(_watcher.items.last);

  DBusRemoteObject _object(String path) => DBusRemoteObject(_client,
      name: _watcher.items.last, path: DBusObjectPath(path));

  Future<Map<String, DBusValue>> properties() =>
      _object('/StatusNotifierItem').getAllProperties(_itemInterface);

  Future<String> title() async => (await properties())['Title']!.asString();

  /// The icon's pixmaps: width, height and A, R, G, B bytes.
  Future<List<({int width, int height, List<int> bytes})>> pixmaps() async => [
        for (final value in (await properties())['IconPixmap']!.asArray())
          (
            width: value.asStruct()[0].asInt32(),
            height: value.asStruct()[1].asInt32(),
            bytes: value.asStruct()[2].asByteArray().toList(),
          ),
      ];

  Future<List<TestMenuEntry>> menu() async {
    final reply = await _object('/Menu').callMethod(
      _menuInterface,
      'GetLayout',
      [const DBusInt32(0), const DBusInt32(-1), DBusArray.string(const [])],
      replySignature: DBusSignature('u(ia{sv}av)'),
    );
    final root = reply.returnValues[1].asStruct();
    return [
      for (final child in root[2].asVariantArray())
        _entry(child.asStruct()),
    ];
  }

  static TestMenuEntry _entry(List<DBusValue> parts) {
    final properties = parts[1].asStringVariantDict();
    return (
      id: parts[0].asInt32(),
      label: properties['label']?.asString() ?? '',
      enabled: properties['enabled']?.asBoolean() ?? true,
      type: properties['type']?.asString() ?? 'standard',
    );
  }

  /// A click on the menu's [label].
  Future<void> choose(String label) async {
    final entry = (await menu()).singleWhere((entry) => entry.label == label);
    await _object('/Menu').callMethod(
      _menuInterface,
      'Event',
      [
        DBusInt32(entry.id),
        const DBusString('clicked'),
        const DBusVariant(DBusInt32(0)),
        const DBusUint32(0),
      ],
      replySignature: DBusSignature(''),
    );
  }

  /// A click on the icon itself, with the token a Wayland desktop sends first.
  Future<void> activate({String? token}) async {
    final item = _object('/StatusNotifierItem');
    if (token != null) {
      await item.callMethod(
          _itemInterface, 'ProvideXdgActivationToken', [DBusString(token)],
          replySignature: DBusSignature(''));
    }
    await item.callMethod(
        _itemInterface, 'Activate', [const DBusInt32(0), const DBusInt32(0)],
        replySignature: DBusSignature(''));
  }
}

class _Watcher extends DBusObject {
  _Watcher() : super(DBusObjectPath('/StatusNotifierWatcher'));

  final items = <String>[];
  int refusals = 0;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.name != 'RegisterStatusNotifierItem') {
      return DBusMethodErrorResponse.unknownMethod();
    }
    if (refusals > 0) {
      refusals--;
      return DBusMethodErrorResponse.failed('not now');
    }
    items.add(call.values.first.asString());
    return DBusMethodSuccessResponse();
  }
}
