/// A tray icon by the StatusNotifierItem protocol, which KDE Plasma, Ubuntu and
/// other desktops with a tray speak, with its menu by `com.canonical.dbusmenu`.
///
/// Where the desktop has no tray, nothing appears and nothing fails.
library;

import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart'
    show VoidCallback, debugPrint, listEquals, visibleForTesting;

import 'linux_shell.dart';
import 'sprint_indicator.dart';
import 'sprint_indicator_icon.dart';
import 'sprint_indicator_surface.dart';

const _watcherName = 'org.kde.StatusNotifierWatcher';
const _itemInterface = 'org.kde.StatusNotifierItem';
const _menuInterface = 'com.canonical.dbusmenu';
final _watcherPath = DBusObjectPath('/StatusNotifierWatcher');
final _itemPath = DBusObjectPath('/StatusNotifierItem');
final _menuPath = DBusObjectPath('/Menu');

/// The longest the desktop may take to answer.
const _answerTimeLimit = Duration(seconds: 5);

class LinuxSprintIndicatorSurface implements SprintIndicatorSurface {
  /// [busAddress] is the bus to use; without one it is the session bus. A test
  /// passes [connect] to make a call on the connection fail.
  LinuxSprintIndicatorSurface({
    String? busAddress,
    @visibleForTesting DBusClient Function()? connect,
  }) : _connect = connect ??
            (() => busAddress == null
                ? DBusClient.session()
                : DBusClient(DBusAddress(busAddress)));

  final DBusClient Function() _connect;
  VoidCallback _onOpen = () {};
  VoidCallback _onStop = () {};

  DBusClient? _client;
  _Item? _item;
  _Menu? _menu;

  /// Whether the desktop's watcher took the item.
  bool _registered = false;

  /// What the desktop gave with the last click, to raise the window with.
  String? _activationToken;

  /// One per process, which is what the protocol names.
  final _busName = 'org.kde.StatusNotifierItem-$pid-1';

  bool _saidNoBus = false;
  bool _saidNoTray = false;

  /// The sizes a panel picks from, at 100 % and 200 % scaling.
  @override
  List<int> get iconSizesPixels => const [24, 48];

  @override
  void listen({required VoidCallback onOpen, required VoidCallback onStop}) {
    _onOpen = onOpen;
    _onStop = onStop;
  }

  @override
  Future<void> show(
      SprintIndicator indicator, List<SprintIndicatorIcon> icons) async {
    final item = _item;
    final menu = _menu;
    if (item == null || menu == null) {
      await _appear(indicator.summary, icons);
      return;
    }
    try {
      await item.change(indicator.summary, icons);
      await menu.change(indicator.summary);
    } catch (error) {
      // A dropped connection does not come back: the next change starts over.
      debugPrint('Tray icon lost: $error');
      await hide();
      return;
    }
    if (!_registered) await _register(_client!);
  }

  /// Closing the connection takes its name with it, and the desktop drops the
  /// icon.
  @override
  Future<void> hide() async {
    final client = _client;
    _client = null;
    _item = null;
    _menu = null;
    _registered = false;
    try {
      await client?.close();
    } catch (error) {
      debugPrint('Tray connection not closed: $error');
    }
  }

  @override
  Future<void> bringAppForward() async {
    final token = _activationToken;
    _activationToken = null;
    await bringLinuxAppForward(token);
  }

  Future<void> _appear(
      String summary, List<SprintIndicatorIcon> icons) async {
    DBusClient? client;
    try {
      client = _connect();
      await client.ping().timeout(_answerTimeLimit);
    } catch (error) {
      if (!_saidNoBus) debugPrint('No tray icon without a session bus: $error');
      _saidNoBus = true;
      // Never used again: the later calls of a client whose first connection
      // failed do not finish.
      try {
        await client?.close();
      } catch (_) {}
      return;
    }
    final item = _Item(
      summary: summary,
      icons: icons,
      onOpen: () => _onOpen(),
      onActivationToken: (token) => _activationToken = token,
    );
    final menu = _Menu(
      summary: summary,
      onOpen: () => _onOpen(),
      onStop: () => _onStop(),
    );
    try {
      // A client stops its own listening as it closes, and asks the bus to stop
      // on the connection it is closing: that fails, unhandled. A second
      // listener to each leaves it nothing to ask. None of these is cancelled,
      // for the same reason; closing the client ends them.
      client.nameAcquired.listen((_) {});
      client.nameLost.listen((_) {});
      client.nameOwnerChanged.listen((_) {});
      await client.requestName(_busName).timeout(_answerTimeLimit);
      await client.registerObject(item);
      await client.registerObject(menu);
    } catch (error) {
      debugPrint('Tray icon not put up: $error');
      // The next change starts over, on a new connection.
      try {
        await client.close();
      } catch (_) {}
      return;
    }
    _client = client;
    _item = item;
    _menu = menu;
    // A desktop restarted, or a tray extension switched on, has forgotten or
    // never heard of the icon.
    client.nameOwnerChanged.listen((change) {
      if (change.name == _watcherName && change.newOwner != null) {
        unawaited(_register(client!));
      }
    });
    await _register(client);
  }

  /// A desktop that does not take the item is asked again at the next change.
  Future<void> _register(DBusClient client) async {
    var taken = false;
    try {
      await client
          .callMethod(
            destination: _watcherName,
            path: _watcherPath,
            interface: _watcherName,
            name: 'RegisterStatusNotifierItem',
            values: [DBusString(_busName)],
            replySignature: DBusSignature(''),
          )
          .timeout(_answerTimeLimit);
      taken = true;
    } catch (error) {
      if (!_saidNoTray) debugPrint('This desktop shows no tray icon: $error');
      _saidNoTray = true;
    }
    if (identical(client, _client)) _registered = taken;
  }
}

/// The icon itself.
class _Item extends DBusObject {
  _Item({
    required String summary,
    required List<SprintIndicatorIcon> icons,
    required this.onOpen,
    required this.onActivationToken,
  })  : _summary = summary,
        _pixmaps = _argb(icons),
        super(_itemPath);

  final VoidCallback onOpen;
  final void Function(String token) onActivationToken;
  String _summary;
  List<({int size, List<int> bytes})> _pixmaps;

  /// A pixmap's bytes are alpha, red, green, blue.
  static List<({int size, List<int> bytes})> _argb(
          List<SprintIndicatorIcon> icons) =>
      [
        for (final icon in icons)
          (
            size: icon.sizePixels,
            bytes: [
              for (var i = 0; i < icon.rgba.length; i += 4) ...[
                icon.rgba[i + 3],
                icon.rgba[i],
                icon.rgba[i + 1],
                icon.rgba[i + 2],
              ],
            ],
          ),
      ];

  Future<void> change(
      String summary, List<SprintIndicatorIcon> icons) async {
    final pixmaps = _argb(icons);
    var iconChanged = pixmaps.length != _pixmaps.length;
    for (var i = 0; !iconChanged && i < pixmaps.length; i++) {
      iconChanged = pixmaps[i].size != _pixmaps[i].size ||
          !listEquals(pixmaps[i].bytes, _pixmaps[i].bytes);
    }
    final summaryChanged = summary != _summary;
    _pixmaps = pixmaps;
    _summary = summary;
    if (iconChanged) await emitSignal(_itemInterface, 'NewIcon');
    if (summaryChanged) {
      await emitSignal(_itemInterface, 'NewTitle');
      await emitSignal(_itemInterface, 'NewToolTip');
    }
  }

  static DBusArray _pixmapArray(List<({int size, List<int> bytes})> pixmaps) =>
      DBusArray(DBusSignature('(iiay)'), [
        for (final pixmap in pixmaps)
          DBusStruct([
            DBusInt32(pixmap.size),
            DBusInt32(pixmap.size),
            DBusArray.byte(pixmap.bytes),
          ]),
      ]);

  Map<String, DBusValue> get _properties => {
        'Category': const DBusString('ApplicationStatus'),
        'Id': const DBusString('jeeves-sprint'),
        'Title': DBusString(_summary),
        'Status': const DBusString('Active'),
        'WindowId': const DBusInt32(0),
        // Empty, because desktops prefer a named icon to the pixmap.
        'IconName': const DBusString(''),
        'IconThemePath': const DBusString(''),
        'IconPixmap': _pixmapArray(_pixmaps),
        'OverlayIconName': const DBusString(''),
        'OverlayIconPixmap': _pixmapArray(const []),
        'AttentionIconName': const DBusString(''),
        'AttentionIconPixmap': _pixmapArray(const []),
        'AttentionMovieName': const DBusString(''),
        'ToolTip': DBusStruct([
          const DBusString(''),
          _pixmapArray(const []),
          DBusString(_summary),
          const DBusString(''),
        ]),
        'ItemIsMenu': const DBusBoolean(false),
        'Menu': _menuPath,
      };

  /// Some desktops ask what an item answers before they send a click.
  @override
  List<DBusIntrospectInterface> introspect() => [
        DBusIntrospectInterface(
          _itemInterface,
          methods: [
            for (final (name, signature) in const [
              ('ContextMenu', 'ii'),
              ('Activate', 'ii'),
              ('SecondaryActivate', 'ii'),
              ('Scroll', 'is'),
              ('ProvideXdgActivationToken', 's'),
            ])
              DBusIntrospectMethod(name, args: [
                for (final type in signature.split(''))
                  DBusIntrospectArgument(
                      DBusSignature(type), DBusArgumentDirection.in_),
              ]),
          ],
          signals: [
            for (final name in const [
              'NewTitle',
              'NewIcon',
              'NewToolTip',
              'NewStatus',
            ])
              DBusIntrospectSignal(name),
          ],
          properties: [
            for (final MapEntry(:key, :value) in _properties.entries)
              DBusIntrospectProperty(key, value.signature,
                  access: DBusPropertyAccess.read),
          ],
        ),
      ];

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final value = interface == _itemInterface ? _properties[name] : null;
    return value == null
        ? DBusMethodErrorResponse.unknownProperty()
        : DBusGetPropertyResponse(value);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(
          interface == _itemInterface ? _properties : {});

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    switch (call.name) {
      case 'Activate':
        onOpen();
      case 'ProvideXdgActivationToken'
          when call.signature == DBusSignature('s'):
        onActivationToken(call.values.first.asString());
      case 'ContextMenu' || 'SecondaryActivate' || 'Scroll':
        break;
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
    return DBusMethodSuccessResponse();
  }
}

/// The icon's menu: the summary, a line, Open Focus Mode and Stop.
class _Menu extends DBusObject {
  _Menu({
    required String summary,
    required this.onOpen,
    required this.onStop,
  })  : _summary = summary,
        super(_menuPath);

  static const _rootId = 0;
  static const _summaryId = 1;
  static const _separatorId = 2;
  static const _openId = 3;
  static const _stopId = 4;
  static const _entryIds = [_summaryId, _separatorId, _openId, _stopId];

  /// The entries never change in number, so neither does the layout.
  static const _revision = 1;

  final VoidCallback onOpen;
  final VoidCallback onStop;
  String _summary;

  Future<void> change(String summary) async {
    if (summary == _summary) return;
    _summary = summary;
    await emitSignal(_menuInterface, 'ItemsPropertiesUpdated', [
      DBusArray(DBusSignature('(ia{sv})'), [
        DBusStruct([
          const DBusInt32(_summaryId),
          DBusDict.stringVariant({'label': DBusString(_label(_summary))}),
        ]),
      ]),
      DBusArray(DBusSignature('(ias)'), const []),
    ]);
  }

  /// A single `_` would mark a shortcut.
  static String _label(String text) => text.replaceAll('_', '__');

  Map<String, DBusValue> _entry(int id) => switch (id) {
        _rootId => {'children-display': const DBusString('submenu')},
        _summaryId => {
            'label': DBusString(_label(_summary)),
            'enabled': const DBusBoolean(false),
          },
        _separatorId => {'type': const DBusString('separator')},
        _openId => {'label': const DBusString('Open Focus Mode')},
        _stopId => {'label': const DBusString('Stop')},
        _ => {},
      };

  /// The properties of [id], only [names] of them when any are named.
  DBusDict _entryDict(int id, Iterable<String> names) => DBusDict.stringVariant({
        for (final MapEntry(:key, :value) in _entry(id).entries)
          if (names.isEmpty || names.contains(key)) key: value,
      });

  DBusStruct _layout(int id, int depth, Iterable<String> names) => DBusStruct([
        DBusInt32(id),
        _entryDict(id, names),
        DBusArray.variant([
          if (id == _rootId && depth != 0)
            for (final child in _entryIds) _layout(child, depth - 1, names),
        ]),
      ]);

  static bool _known(int id) => id == _rootId || _entryIds.contains(id);

  void _event(int id, String event) {
    if (event != 'clicked') return;
    if (id == _openId) onOpen();
    if (id == _stopId) onStop();
  }

  Map<String, DBusValue> get _properties => {
        'Version': const DBusUint32(3),
        'Status': const DBusString('normal'),
        'TextDirection': const DBusString('ltr'),
        'IconThemePath': DBusArray.string(const []),
      };

  @override
  List<DBusIntrospectInterface> introspect() {
    DBusIntrospectMethod method(String name, String accepts, String returns) =>
        DBusIntrospectMethod(name, args: [
          for (final type in accepts.split(' '))
            DBusIntrospectArgument(
                DBusSignature(type), DBusArgumentDirection.in_),
          for (final type in returns.split(' '))
            if (type.isNotEmpty)
              DBusIntrospectArgument(
                  DBusSignature(type), DBusArgumentDirection.out),
        ]);

    return [
      DBusIntrospectInterface(
        _menuInterface,
        methods: [
          method('GetLayout', 'i i as', 'u (ia{sv}av)'),
          method('GetGroupProperties', 'ai as', 'a(ia{sv})'),
          method('GetProperty', 'i s', 'v'),
          method('Event', 'i s v u', ''),
          method('EventGroup', 'a(isvu)', 'ai'),
          method('AboutToShow', 'i', 'b'),
          method('AboutToShowGroup', 'ai', 'ai ai'),
        ],
        signals: [
          DBusIntrospectSignal('ItemsPropertiesUpdated'),
          DBusIntrospectSignal('LayoutUpdated'),
        ],
        properties: [
          for (final MapEntry(:key, :value) in _properties.entries)
            DBusIntrospectProperty(key, value.signature,
                access: DBusPropertyAccess.read),
        ],
      ),
    ];
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final value = interface == _menuInterface ? _properties[name] : null;
    return value == null
        ? DBusMethodErrorResponse.unknownProperty()
        : DBusGetPropertyResponse(value);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(
          interface == _menuInterface ? _properties : {});

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    final values = call.values;
    switch ((call.name, call.signature.value)) {
      case ('GetLayout', 'iias'):
        final parent = values[0].asInt32();
        if (!_known(parent)) return DBusMethodErrorResponse.invalidArgs();
        return DBusMethodSuccessResponse([
          const DBusUint32(_revision),
          _layout(parent, values[1].asInt32(), values[2].asStringArray()),
        ]);
      case ('GetGroupProperties', 'aias'):
        final asked = values[0].asInt32Array().toList();
        final names = values[1].asStringArray().toList();
        return DBusMethodSuccessResponse([
          DBusArray(DBusSignature('(ia{sv})'), [
            for (final id in asked.isEmpty ? [_rootId, ..._entryIds] : asked)
              if (_known(id))
                DBusStruct([DBusInt32(id), _entryDict(id, names)]),
          ]),
        ]);
      case ('GetProperty', 'is'):
        final value = _entry(values[0].asInt32())[values[1].asString()];
        return value == null
            ? DBusMethodErrorResponse.invalidArgs()
            : DBusMethodSuccessResponse([DBusVariant(value)]);
      case ('Event', 'isvu'):
        _event(values[0].asInt32(), values[1].asString());
        return DBusMethodSuccessResponse();
      case ('EventGroup', 'a(isvu)'):
        final unknown = <int>[];
        for (final event in values[0].asArray()) {
          final parts = event.asStruct();
          final id = parts[0].asInt32();
          if (!_known(id)) unknown.add(id);
          _event(id, parts[1].asString());
        }
        return DBusMethodSuccessResponse([DBusArray.int32(unknown)]);
      case ('AboutToShow', 'i'):
        return DBusMethodSuccessResponse([const DBusBoolean(false)]);
      case ('AboutToShowGroup', 'ai'):
        return DBusMethodSuccessResponse([
          DBusArray.int32(const []),
          DBusArray.int32([
            for (final id in values[0].asInt32Array())
              if (!_known(id)) id,
          ]),
        ]);
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }
}
