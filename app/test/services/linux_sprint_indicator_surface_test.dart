/// The Linux tray icon when the bus fails part way through putting it up
/// (issue #1487): over a real D-Bus, with one call made to fail.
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

void main() {
  const indicator = SprintIndicator(
      isBreak: false, isOvertime: false, minutes: 12,
      shortText: '12 min',
      summary: 'Sprint: 12 min left');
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
}
