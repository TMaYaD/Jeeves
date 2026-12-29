/// Whether Windows accepts, holds, shows and removes Jeeves' toasts, and
/// whether its notification setting can be read (issue #1474).
///
/// It does not start the app or touch the store. It clears this PC's toasts of
/// Jeeves, so it refuses to run unless the machine's Jeeves data is named as
/// disposable.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/windows_toasts.dart';

import 'desktop_app.dart';

const _outcomeId = 'notification-check';
const _ritualNotificationId = 900;
const _atOnceNotificationId = 901;

Future<int?> _notificationSetting() =>
    const MethodChannel('jeeves/windows_shell').invokeMethod<int>(
        'notificationSetting', kWindowsToastAppUserModelId);

/// Says, in the log of a failed run, what Windows did with a toast that was
/// never shown, and whether it shows one at once.
Future<void> _describeUndelivered(int dueId) async {
  final service = NotificationService.instance;
  final plugin = FlutterLocalNotificationsPlugin();
  Future<String> state() async {
    final due = await service.dueDateNotificationsOnDevice();
    return 'still scheduled: ${due.pending.contains(dueId)}, shown: '
        '${[for (final t in await plugin.getActiveNotifications()) t.id]}, '
        'setting: ${await _notificationSetting()}';
  }

  debugPrint('TOAST ${DateTime.now()} ${await state()}');
  await plugin.show(
    id: _atOnceNotificationId,
    title: 'Shown at once',
    body: 'Notification check',
    notificationDetails:
        const NotificationDetails(windows: WindowsNotificationDetails()),
  );
  await Future<void>.delayed(const Duration(seconds: 10));
  debugPrint('TOAST after one shown at once: ${await state()}');

  // Whether one scheduled now, after the app has shown a toast, arrives.
  final dueAt = DateTime.now().add(const Duration(seconds: 10));
  await service.scheduleReminder(
    id: dueId,
    title: 'Notification check, again',
    body: kDueDateNotificationBody,
    scheduledAt: dueAt,
    payload: dueDateNotificationPayload(_outcomeId, fireAt: dueAt),
  );
  await Future<void>.delayed(const Duration(seconds: 40));
  debugPrint('TOAST scheduled after one was shown: ${await state()}');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Windows holds, shows and removes Jeeves toasts',
    (tester) async {
      requireDisposableStore();

      await NotificationService.initialize();
      final service = NotificationService.instance;
      addTearDown(service.cancelAll);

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

      try {
        await waitUntil(
          () async => (await service.dueDateNotificationsOnDevice())
              .delivered
              .contains(dueId),
          reason: 'the due-date toast was never shown',
          timeout: const Duration(seconds: 60),
        );
      } on TestFailure {
        await _describeUndelivered(dueId);
        rethrow;
      }

      // Read through the channel itself: the service answers "allowed" for a
      // setting it cannot read, which would hide a broken runner. Not before a
      // toast has been shown: Windows has no setting for the app until then.
      expect(await _notificationSetting(), isNotNull);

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
