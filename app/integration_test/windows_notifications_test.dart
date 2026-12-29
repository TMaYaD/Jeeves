/// Whether Windows accepts, holds, shows and removes Jeeves' toasts, and
/// whether its notification setting can be read (issue #1474).
///
/// It does not start the app or touch the store. It clears this PC's toasts of
/// Jeeves, so it refuses to run unless the machine's Jeeves data is named as
/// disposable.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/windows_toasts.dart';

import 'desktop_app.dart';

const _outcomeId = 'notification-check';
const _ritualNotificationId = 900;

Future<int?> _notificationSetting() =>
    const MethodChannel('jeeves/windows_shell').invokeMethod<int>(
        'notificationSetting', kWindowsToastAppUserModelId);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Windows holds, shows and removes Jeeves toasts',
    (tester) async {
      requireDisposableStore();

      await NotificationService.initialize();
      final service = NotificationService.instance;
      addTearDown(service.cancelAll);

      // Windows has a setting for an app only once it knows it, and drops the
      // scheduled toasts of one it does not. Read through the channel itself:
      // the service answers "allowed" for a setting it cannot read, which
      // would hide a broken runner.
      await waitUntil(
        () async => await _notificationSetting() != null,
        reason: 'Windows does not know Jeeves after start-up',
      );

      final dueAt = DateTime.now().add(const Duration(seconds: 10));
      final dueId = dueDateNotificationId(_outcomeId);
      await service.scheduleReminder(
        id: dueId,
        title: 'Notification check',
        body: kDueDateNotificationBody,
        scheduledAt: dueAt,
        payload: dueDateNotificationPayload(_outcomeId, fireAt: dueAt),
      );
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

      Future<Set<int>> pendingRituals() async => {
            for (final ritual in await service.pendingRitualNotifications())
              ritual.id,
          };
      await waitUntil(
        () async =>
            (await service.dueDateNotificationsOnDevice())
                .pending
                .contains(dueId) &&
            (await pendingRituals()).contains(_ritualNotificationId),
        reason: 'Windows does not hold both toasts',
      );

      await waitUntil(
        () async => (await service.dueDateNotificationsOnDevice())
            .delivered
            .contains(dueId),
        reason: 'the due-date toast was never shown',
        timeout: const Duration(seconds: 60),
      );

      await service.cancelReminder(dueId);
      await service.cancelReminder(_ritualNotificationId);
      await waitUntil(
        () async {
          final due = await service.dueDateNotificationsOnDevice();
          return !due.delivered.contains(dueId) &&
              !due.pending.contains(dueId) &&
              !(await pendingRituals()).contains(_ritualNotificationId);
        },
        reason: 'a cancelled toast is still there',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
