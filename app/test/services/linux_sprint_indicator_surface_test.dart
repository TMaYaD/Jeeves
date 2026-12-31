/// The Linux tray icon when the bus or the desktop fails (issue #1487): over a
/// real D-Bus, with one call made to fail.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/linux_sprint_indicator_io.dart';
import 'package:jeeves/services/sprint_indicator.dart';
import 'package:jeeves/services/sprint_indicator_icon.dart';

import '../helpers/test_notification_server.dart';
import '../helpers/test_status_notifier_host.dart';

/// Real, but the bus is lost as the menu is put up.
class _FailingClient extends DBusClient {
  _FailingClient(super.address);

  bool closed = false;

  @override
  Future<void> registerObject(DBusObject object) async {
    if (object.path == DBusObjectPath('/Menu')) {
      throw const SocketException('the bus went away');
    }
    await super.registerObject(object);
  }

  @override
  Future<void> close() async {
    closed = true;
    await super.close();
  }
}

/// Real, until the connection drops under it.
class _DroppingClient extends DBusClient {
  _DroppingClient(super.address);

  bool dropped = false;

  @override
  Future<void> emitSignal({
    String? destination,
    required DBusObjectPath path,
    required String interface,
    required String name,
    Iterable<DBusValue> values = const [],
  }) async {
    if (dropped) throw DBusClosedException();
    await super.emitSignal(
        destination: destination,
        path: path,
        interface: interface,
        name: name,
        values: values);
  }
}

void main() {
  const indicator = SprintIndicator(
      isBreak: false, isOvertime: false, minutes: 12,
      shortText: '12 min',
      summary: 'Sprint: 12 min left');
  const later = SprintIndicator(
      isBreak: false, isOvertime: false, minutes: 11,
      shortText: '11 min',
      summary: 'Sprint: 11 min left');
  final icons = [
    SprintIndicatorIcon(sizePixels: 1, rgba: Uint8List(4)),
  ];

  test('a set-up that fails closes its connection and is tried again', () async {
    final server = await TestNotificationServer.start(withService: false);
    final tray =
        await TestStatusNotifierHost.connect(address: server.address);
    final clients = <DBusClient>[];
    final surface = LinuxSprintIndicatorSurface(connect: () {
      final address = DBusAddress(server.address);
      final client =
          clients.isEmpty ? _FailingClient(address) : DBusClient(address);
      clients.add(client);
      return client;
    });
    addTearDown(() async {
      await surface.hide();
      await tray.close();
      await server.close();
    });

    await surface.show(indicator, icons);

    expect((clients.single as _FailingClient).closed, isTrue);
    expect(await tray.hasItem(), isFalse);

    await surface.show(indicator, icons);

    expect(clients, hasLength(2));
    expect(await tray.hasItem(), isTrue);
    expect(await tray.title(), indicator.summary);
  });

  test('a dropped connection is replaced at the next change', () async {
    final server = await TestNotificationServer.start(withService: false);
    final tray =
        await TestStatusNotifierHost.connect(address: server.address);
    final clients = <_DroppingClient>[];
    final surface = LinuxSprintIndicatorSurface(connect: () {
      final client = _DroppingClient(DBusAddress(server.address));
      clients.add(client);
      return client;
    });
    addTearDown(() async {
      await surface.hide();
      await tray.close();
      await server.close();
    });
    await surface.show(indicator, icons);
    clients.single.dropped = true;

    await surface.show(later, icons);
    await surface.show(later, icons);

    expect(clients, hasLength(2));
    expect(await tray.hasItem(), isTrue);
    expect(await tray.title(), later.summary);
  });

  test('a registration the desktop refused is made at the next change',
      () async {
    final server = await TestNotificationServer.start(withService: false);
    final tray =
        await TestStatusNotifierHost.connect(address: server.address);
    final surface = LinuxSprintIndicatorSurface(busAddress: server.address);
    addTearDown(() async {
      await surface.hide();
      await tray.close();
      await server.close();
    });
    tray.refuseNextRegistration();

    await surface.show(indicator, icons);
    expect(await tray.hasItem(), isFalse);

    await surface.show(later, icons);

    expect(await tray.hasItem(), isTrue);
    expect(await tray.title(), later.summary);
  });
}
