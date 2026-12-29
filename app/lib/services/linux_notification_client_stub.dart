/// The web's stand-in for the D-Bus client. Nothing calls it there.
library;

import 'running_app_notification_schedule.dart';

typedef LinuxNotificationClick = void Function(
  int id,
  String? actionId,
  String? payload,
  String? activationToken,
);

class LinuxNotificationClient {
  LinuxNotificationClient({String? address});

  Future<void> start(
    LinuxNotificationClick onClick, {
    void Function(HeldNotification)? onClosed,
  }) async {}

  Future<void> show(HeldNotification notification) async =>
      throw UnsupportedError('There is no D-Bus here');

  Future<void> withdraw(int id) async {}

  Future<void> close() async {}
}
