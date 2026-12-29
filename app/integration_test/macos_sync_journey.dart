/// The Mac app syncing with other devices, against a real server (issue #1440),
/// and with a vault folder of pages (issue #1460).
///
/// Built **once** as an app of its own and then opened once per run by
/// `infra/ci/macos-sync-check.sh`, which says which run each opening is through
/// `JEEVES_SYNC_RUN`. One build, because macOS asks for the login password when
/// a differently signed app reads a Keychain item, and nobody answers on a
/// runner. A release build, so it is signed as the app we ship is (#1444); the
/// server has to be named, or it would use the live one:
///
///     flutter build macos --release -t integration_test/macos_sync_journey.dart \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true \
///       --dart-define=JEEVES_API_URL=http://localhost:8000
///
/// The runs that sync (`found`, `offline`, `online`, `join`) are in
/// `sync_journey.dart`. The others are the Mac's own:
///
/// - `notify`: without starting the app, macOS delivers a Daily Planning
///   notification.
/// - `import`: on an empty device, import a Nirvana export through the real
///   open dialog, which the script answers.
/// - `vault`: on an empty device, pick a folder for the vault through the real
///   dialog. A title the script changes in the Outcome's page comes back.
/// - `vault-reopened`: the app was quit. Nothing is picked, and an edit to the
///   page still comes back.
/// - `vault-moved`: the folder was moved while the app was closed. Settings
///   offers to choose it again, and picking its new place carries on.
library;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test/live_server/app_journey.dart';
import 'desktop_app.dart';
import 'sync_journey.dart';

/// The titles `macos-sync-check.sh` writes into the vault's Outcome page, one
/// for each vault run. The app reads the folder every 30 seconds.
const String _editedInTheVault = 'Vault edit one';
const String _editedAfterReopening = 'Vault edit two';
const String _editedAfterMoving = 'Vault edit three';
const Duration _vaultRead = Duration(seconds: 90);

Future<void> _import(WidgetTester tester) async {
  await tapWhenReady(tester, find.text('Start fresh'));
  await openFromDrawer(tester, 'Settings');
  await openImport(tester);
  await tapWhenReady(tester, find.text('Choose file'));
  // The script now chooses the file in the macOS dialog.
  await say('SYNC-RUN-CHOOSE');
  await waitFor(
    tester,
    find.textContaining('nirvana_small.json', skipOffstage: false),
    timeout: const Duration(minutes: 2),
  );
  await tapWhenReady(tester, find.text('Import', skipOffstage: false));
  await waitFor(tester, find.text('Import complete', skipOffstage: false));
  await goBack(tester);
  // What the JSON export holds.
  await expectImportedOnce(
    tester,
    inbox: ['Call the plumber'],
    next: ['Buy a tap washer'],
  );
}

/// Opens Settings at the vault's row.
Future<void> _openVaultSettings(WidgetTester tester) async {
  await openFromDrawer(tester, 'Settings');
  await scrollSettingsTo(tester, find.byKey(const Key('vault_folder_tile')));
}

/// Tells the script the folder is in use, and waits on Next for the [title] it
/// then writes into the page.
Future<void> _expectEdit(WidgetTester tester, String title) async {
  await say('SYNC-RUN-READY');
  await goBack(tester);
  await openFromDrawer(tester, 'Next');
  await waitFor(tester, find.text(title), timeout: _vaultRead);
}

Future<void> _vault(WidgetTester tester) async {
  await tapWhenReady(tester, find.text('Start fresh'));
  await addCapture(tester, firstClarifiedCapture);
  await clarifyToNext(tester, firstClarifiedCapture, firstOutcome);

  await _openVaultSettings(tester);
  await tapKey(tester, 'vault_folder_tile');
  // The script now chooses the folder in the macOS dialog.
  await say('SYNC-RUN-CHOOSE');
  await waitFor(
    tester,
    find.text('Stop syncing through this folder'),
    timeout: const Duration(minutes: 2),
  );
  await _expectEdit(tester, _editedInTheVault);
}

Future<void> _vaultReopened(WidgetTester tester) async {
  await waitFor(tester, titleBar('Inbox'));
  await _openVaultSettings(tester);
  await waitFor(tester, find.text('Stop syncing through this folder'));
  expect(find.byKey(const Key('vault_folder_attention_tile')), findsNothing);
  await _expectEdit(tester, _editedAfterReopening);
}

Future<void> _vaultMoved(WidgetTester tester) async {
  await waitFor(tester, titleBar('Inbox'));
  await _openVaultSettings(tester);
  final attention = find.byKey(const Key('vault_folder_attention_tile'));
  await waitFor(tester, attention);
  await tapWhenReady(tester, attention);
  // The script now chooses the folder where it has been moved to.
  await say('SYNC-RUN-CHOOSE');
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  while (attention.evaluate().isNotEmpty) {
    if (DateTime.now().isAfter(deadline)) fail('Never went away: $attention');
    await tester.pump(const Duration(milliseconds: 100));
  }
  await _expectEdit(tester, _editedAfterMoving);
}

/// Schedules a Daily Planning notification and waits for macOS to deliver it.
/// The app is not started: this is about what macOS takes from a release build.
Future<void> _notify(WidgetTester tester) async {
  requireDisposableStore();
  await NotificationService.initialize();
  final service = NotificationService.instance;
  await allowProvisionalNotifications();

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
    () async => (await FlutterLocalNotificationsPlugin()
            .getActiveNotifications())
        .any((shown) => shown.id == id),
    reason: 'the Daily Planning notification was never delivered',
    timeout: const Duration(seconds: 60),
  );
  await service.cancelReminder(id);
}

/// The runs that are the Mac's own, each over the started app.
const _macRuns = {
  'import': _import,
  'vault': _vault,
  'vault-reopened': _vaultReopened,
  'vault-moved': _vaultMoved,
};

/// Those of them that begin on a device with nothing on it.
const _macRunsOnANewDevice = {'import', 'vault'};

void main() {
  final run = syncEnvironment['JEEVES_SYNC_RUN'];
  if (run == 'notify') {
    IntegrationTestWidgetsFlutterBinding.ensureInitialized();
    testWidgets(
      'is notified by a release build',
      (tester) => reported(tester, run, () => _notify(tester)),
      timeout: const Timeout(Duration(minutes: 5)),
    );
    return;
  }
  testDesktopApp(
    'syncs with other devices: $run',
    (tester) => reported(tester, run, () {
      final body = _macRuns[run] ??
          syncRuns[run] ??
          (throw StateError('No run named "$run"'));
      return body(tester);
    }),
    beforeStart: _macRunsOnANewDevice.contains(run) ||
            syncRunsOnANewDevice.contains(run)
        ? emptyTheApp
        : null,
    timeout: const Duration(minutes: 30),
  );
}
