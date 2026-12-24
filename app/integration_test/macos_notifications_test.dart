/// Whether macOS accepts, holds, delivers and withdraws Jeeves' notifications
/// (issue #1441).
///
/// It does not start the app or touch the store. It asks for the provisional
/// permission, which macOS gives without a prompt, and clears Notification
/// Center of Jeeves' notifications, so it too refuses to run unless the
/// machine's Jeeves data is named as disposable.
library;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/notification_service.dart';

import 'mac_app.dart';

const _outcomeId = 'notification-check';
const _ritualNotificationId = 900;

/// Waits until [condition] holds: macOS takes and drops notifications in its
/// own time.
Future<void> _waitUntil(
  Future<bool> Function() condition, {
  required String reason,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'macOS holds, delivers and withdraws Jeeves notifications',
    (tester) async {
      requireDisposableStore();

      await NotificationService.initialize();
      final service = NotificationService.instance;
      addTearDown(service.cancelAll);

      // Provisional permission is not "enabled" to the plugin, so the
      // request's own answer is what is checked.
      final macOS = FlutterLocalNotificationsPlugin()
          .resolvePlatformSpecificImplementation<
              MacOSFlutterLocalNotificationsPlugin>()!;
      final granted = await macOS.requestPermissions(
        alert: true,
        sound: true,
        provisional: true,
      );
      expect(granted, isTrue,
          reason: 'macOS refused the provisional permission request; its log '
              'says why');

      final dueAt = DateTime.now().add(const Duration(seconds: 10));
      final dueId = dueDateNotificationId(_outcomeId);
      final duePayload = dueDateNotificationPayload(_outcomeId, fireAt: dueAt);
      await service.scheduleReminder(
        id: dueId,
        title: 'Notification check',
        body: kDueDateNotificationBody,
        scheduledAt: dueAt,
        payload: duePayload,
      );
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      final ritualPayload = ritualNotificationPayload(
        RitualId.dailyPlanning,
        edge: tomorrow,
        snoozeMinutes: 10,
        fireAt: tomorrow,
      );
      await service.scheduleRitualNotification(
        id: _ritualNotificationId,
        ritual: RitualId.dailyPlanning,
        fireAt: tomorrow,
        payload: ritualPayload,
      );

      Future<Map<int, String?>> pendingPayloads() async => {
            for (final request in await FlutterLocalNotificationsPlugin()
                .pendingNotificationRequests())
              request.id: request.payload,
          };
      await _waitUntil(
        () async {
          final pending = await pendingPayloads();
          return pending[dueId] == duePayload &&
              pending[_ritualNotificationId] == ritualPayload;
        },
        reason: 'macOS does not hold both notifications with their payloads',
      );

      await _waitUntil(
        () async => (await service.dueDateNotificationsOnDevice())
            .delivered
            .contains(dueId),
        reason: 'the due-date notification was never delivered',
        timeout: const Duration(seconds: 60),
      );

      await service.cancelReminder(dueId);
      await service.cancelReminder(_ritualNotificationId);
      await _waitUntil(
        () async {
          final onDevice = await service.dueDateNotificationsOnDevice();
          return !onDevice.delivered.contains(dueId) &&
              !(await pendingPayloads()).containsKey(_ritualNotificationId);
        },
        reason: 'a cancelled notification is still there',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
