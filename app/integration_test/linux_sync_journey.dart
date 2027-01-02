/// The Linux app syncing with other devices, against a real server, and without
/// a keyring (issue #1466), and showing a planning notification (issue #1469).
///
/// Built **once** as an app of its own and then opened once per run by
/// `infra/ci/linux-sync-check.sh`. A release build, as a user runs; the server
/// has to be named, or it would use the live one:
///
///     flutter build linux --release -t integration_test/linux_sync_journey.dart \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true \
///       --dart-define=JEEVES_API_URL=http://localhost:8000
///
/// The runs that sync are in `sync_journey.dart` and the vault's in
/// `vault_journey.dart`. The others are Linux's own:
///
/// - `no-keyring`: with nothing serving the Secret Service, the app says that
///   sign-in needs a keyring and keeps working.
/// - `notify`: without starting the app, a Daily Planning notification is
///   scheduled and fired. The script looks for it on a notification server.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/linux_keyring.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test/live_server/app_journey.dart';
import 'desktop_app.dart';
import 'sync_journey.dart';
import 'vault_journey.dart';

const String _noKeyringRun = 'no-keyring';
const String _notifyRun = 'notify';

Future<void> _noKeyring(WidgetTester tester) async {
  // The first-launch card is the way to the sign-in screen here: Settings
  // offers no sign-in while the keyring is shut.
  await tapKey(tester, 'onboarding_sign_in');
  await enterCredentials(tester);
  await tapKey(tester, 'sign_in_button');
  // No server is running, so this text also shows that none was asked.
  await waitFor(tester, find.text(keyringUnavailableMessage));
  await tapWhenReady(tester, find.byTooltip('Back'));

  await waitFor(tester, titleBar('Inbox'));
  await addCapture(tester, firstCapture);
  await openFromDrawer(tester, 'Settings');
  await waitFor(tester, find.byKey(const Key('keyring_unavailable_tile')));
  expect(find.byKey(const Key('sign_in_to_sync_tile')), findsNothing);
  await goBack(tester);
}

/// Schedules a Daily Planning notification ten seconds ahead and waits for the
/// app to fire it. The app is not started: this is about what a release build
/// gives the desktop. The script then looks for it on the notification server,
/// which is where it has to arrive to be seen.
Future<void> _notify(WidgetTester tester) async {
  requireDisposableStore();
  await NotificationService.initialize();
  final service = NotificationService.instance;

  const id = 900;
  final fireAt = DateTime.now().add(const Duration(seconds: 10));
  await service.scheduleRitualNotification(
    id: id,
    ritual: RitualId.dailyPlanning,
    fireAt: fireAt,
    payload: ritualNotificationPayload(
      RitualId.dailyPlanning,
      edge: fireAt,
      snoozeMinutes: 10,
      fireAt: fireAt,
    ),
  );
  await waitUntil(
    () async => (await service.deliveredRitualNotifications()).any(
      (shown) => shown.id == id && shown.ritual == RitualId.dailyPlanning,
    ),
    reason: 'the Daily Planning notification never fired',
    timeout: const Duration(seconds: 60),
  );
}

void main() {
  final run = syncEnvironment['JEEVES_SYNC_RUN'];
  if (run == _notifyRun) {
    testOnDesktop(
      'is notified by a release build',
      (tester) => reported(tester, run, () => _notify(tester)),
    );
    return;
  }
  testDesktopApp(
    'syncs with other devices: $run',
    (tester) => reported(tester, run, () {
      final body = run == _noKeyringRun
          ? _noKeyring
          : syncRuns[run] ??
              vaultRuns[run] ??
              (throw StateError('No run named "$run"'));
      return body(tester);
    }),
    beforeStart: run == _noKeyringRun ||
            syncRunsOnANewDevice.contains(run) ||
            vaultRunsOnANewDevice.contains(run)
        ? emptyTheApp
        : null,
  );
}
