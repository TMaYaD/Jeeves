/// Whether a real Linux notification server shows, clicks and withdraws
/// Jeeves' notifications (issue #1467).
///
/// It does not start the app or touch the store. It drives the server with
/// `dunstctl`, so it needs dunst on the session bus, as
/// `infra/ci/linux-notifications-check.sh` starts it.
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/notification_service.dart';

import 'desktop_app.dart';

const _outcomeId = 'notification-check';
const _ritualNotificationId = 900;

Future<String> _dunstctl(List<String> arguments) async {
  final result = await Process.run('dunstctl', arguments);
  expect(result.exitCode, 0, reason: 'dunstctl: ${result.stderr}');
  return (result.stdout as String).trim();
}

Future<void> _waitForDisplayed(int count) => waitUntil(
      () async => await _dunstctl(['count', 'displayed']) == '$count',
      reason: 'dunst never showed $count notifications',
      timeout: const Duration(seconds: 30),
    );

void main() {
  testOnDesktop('a desktop shows, clicks and withdraws Jeeves notifications',
      (tester) async {
    requireDisposableStore();

    final responses = <NotificationResponse>[];
    await NotificationService.initialize(
        onNotificationResponse: responses.add);
    final service = NotificationService.instance;
    addTearDown(service.cancelAll);

    Future<String> scheduleDueDate() async {
      final dueAt = DateTime.now().add(const Duration(seconds: 5));
      final payload = dueDateNotificationPayload(_outcomeId, fireAt: dueAt);
      await service.scheduleReminder(
        id: dueDateNotificationId(_outcomeId),
        title: 'Notification check',
        body: kDueDateNotificationBody,
        scheduledAt: dueAt,
        payload: payload,
      );
      return payload;
    }

    final duePayload = await scheduleDueDate();
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    await service.scheduleRitualNotification(
      id: _ritualNotificationId,
      ritual: RitualId.dailyPlanning,
      fireAt: tomorrow,
      payload: ritualNotificationPayload(
        RitualId.dailyPlanning,
        edge: tomorrow,
        snoozeMinutes: 10,
        fireAt: tomorrow,
      ),
    );
    final dueId = dueDateNotificationId(_outcomeId);
    expect((await service.dueDateNotificationsOnDevice()).pending, {dueId});
    expect(
      [for (final held in await service.pendingRitualNotifications()) held.id],
      [_ritualNotificationId],
    );

    await _waitForDisplayed(1);
    await _dunstctl(['action']);
    await waitUntil(
      () async => responses.isNotEmpty,
      reason: 'the click never reached the app',
    );
    expect(responses.single.payload, duePayload);
    // A desktop may keep a clicked notification up, as dunst does after an
    // action from `dunstctl`: take it off before the next one.
    await service.cancelReminder(dueId);
    await _waitForDisplayed(0);

    await scheduleDueDate();
    await _waitForDisplayed(1);
    await service.cancelReminder(dueId);
    await _waitForDisplayed(0);

    // The runner answers: the channel is there, and asking the server for the
    // time on X11 returns.
    await const MethodChannel('jeeves/linux_shell')
        .invokeMethod<void>('bringToFront')
        .timeout(const Duration(seconds: 10));
    await service.bringAppToFront();
  });
}
