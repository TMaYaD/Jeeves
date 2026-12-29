/// Jeeves' own D-Bus notification client, over a real bus (issue #1467).
@TestOn('!browser')
library;

import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/linux_notification_client.dart';
import 'package:jeeves/services/running_app_notification_schedule.dart';

import '../helpers/test_notification_server.dart';

typedef _Click = ({int id, String? actionId, String? payload, String? token});

HeldNotification _notification({
  int id = 7,
  String body = 'Due today',
  List<HeldNotificationButton> buttons = const [],
  String? soundName,
}) =>
    HeldNotification(
      id: id,
      title: 'Fix <b>',
      body: body,
      payload: 'due:abc',
      fireAt: DateTime.now(),
      buttons: buttons,
      soundName: soundName,
    );

/// Lets the bus deliver what it holds.
Future<void> _delivered() =>
    Future<void>.delayed(const Duration(milliseconds: 100));

void main() {
  late TestNotificationServer server;
  late LinuxNotificationClient client;
  late List<_Click> clicks;
  late List<HeldNotification> closed;

  Future<void> start() => client.start(
        (id, actionId, payload, token) => clicks.add(
            (id: id, actionId: actionId, payload: payload, token: token)),
        onClosed: closed.add,
      );

  setUp(() async {
    server = await TestNotificationServer.start();
    client = LinuxNotificationClient(address: server.address);
    clicks = [];
    closed = [];
    await start();
  });

  tearDown(() async {
    await client.close();
    await server.close();
  });

  test('a notification is sent with everything it has', () async {
    await client.show(_notification(
      buttons: [(actionId: 'snooze', label: 'Snooze')],
      soundName: 'complete',
    ));

    final sent = server.notifications.single;
    expect(sent.appName, 'Jeeves');
    expect(sent.replacesId, 0);
    expect(sent.icon,
        endsWith('data/flutter_assets/assets/brand/icon-source-1024.png'));
    expect(sent.title, 'Fix <b>', reason: 'a title is never escaped');
    expect(sent.body, 'Due today');
    expect(sent.actions, ['default', 'Open', 'snooze', 'Snooze']);
    expect(sent.hints, {
      'desktop-entry': const DBusString('loonyb.in.jeeves'),
      'urgency': const DBusByte(1),
      'sound-name': const DBusString('complete'),
    });
    expect(sent.expireTimeout, -1);
  });

  test('one without a sound asks for none', () async {
    await client.show(_notification());

    expect(server.notifications.single.hints.keys,
        unorderedEquals(['desktop-entry', 'urgency']));
  });

  test('a click arrives with the payload and the token', () async {
    await client.show(_notification());

    await server.click(server.open.single, token: 'token-1');
    await _delivered();

    expect(clicks,
        [(id: 7, actionId: null, payload: 'due:abc', token: 'token-1')]);
  });

  test('a button arrives with its action', () async {
    await client.show(
        _notification(buttons: [(actionId: 'snooze', label: 'Snooze')]));

    await server.press(server.open.single, 'snooze');
    await _delivered();

    expect(
        clicks, [(id: 7, actionId: 'snooze', payload: 'due:abc', token: null)]);
  });

  test('showing the same id again replaces it', () async {
    await client.show(_notification(body: 'First'));
    await client.show(_notification(body: 'Second'));

    expect(server.onScreen.single.body, 'Second');
    expect(server.notifications.last.replacesId,
        server.notifications.first.id);
  });

  test('withdrawing closes it', () async {
    await client.show(_notification());

    await client.withdraw(7);

    expect(server.open, isEmpty);
    expect(server.closedByApp, hasLength(1));
  });

  test('one the user sent away is not closed again', () async {
    await client.show(_notification());
    await server.dismiss(server.open.single);
    await _delivered();

    await client.withdraw(7);

    expect(server.closedByApp, isEmpty);
  });

  test('markup in the body is escaped only for a desktop that reads it',
      () async {
    await client.show(_notification(body: 'a <b> & c'));
    server.capabilities = ['actions', 'body'];
    await client.show(_notification(id: 8, body: 'a <b> & c'));

    expect(server.notifications.map((sent) => sent.body),
        ['a &lt;b&gt; &amp; c', 'a <b> & c']);
  });

  test('one the desktop closes is reported', () async {
    final notification = _notification();
    await client.show(notification);

    await server.dismiss(server.open.single);
    await _delivered();

    expect(closed, [same(notification)]);
  });

  // A desktop that stalls is given up on, and the reminder cancelled, while
  // the request to show it is still on its way.
  test('one withdrawn before the desktop is asked to show it never is',
      () async {
    final answer = Completer<void>();
    server.holdCapabilities = answer.future;
    final showing = client.show(_notification());
    await _delivered();

    await client.withdraw(7);
    answer.complete();
    await showing;

    expect(server.notifications, isEmpty);
  });

  test('one withdrawn while the desktop takes it is closed afterwards',
      () async {
    final answer = Completer<void>();
    server.holdNotify = answer.future;
    final showing = client.show(_notification());
    await _delivered();

    await client.withdraw(7);
    answer.complete();
    await showing;

    expect(server.open, isEmpty);
  });

  test('with no notification server, only showing fails', () async {
    await client.close();
    await server.close();
    server = await TestNotificationServer.start(withService: false);
    client = LinuxNotificationClient(address: server.address);

    await start();

    await expectLater(client.show(_notification()), throwsA(anything));
  });

  test('with no bus, starting returns and showing fails', () async {
    final unreachable =
        LinuxNotificationClient(address: 'unix:path=/nonexistent/bus');

    await unreachable
        .start((_, _, _, _) {})
        .timeout(const Duration(seconds: 6));

    await expectLater(unreachable.show(_notification()), throwsStateError);
    await unreachable.withdraw(7);
    await unreachable.close();
  });
}
