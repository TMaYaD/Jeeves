/// The desktop app keeping a vault folder of pages: the runs the Mac (issue
/// #1460) and Linux (issue #1471) checks share. The check script answers the
/// real folder dialog, edits the page and moves the folder.
///
/// - `vault`: on an empty device, pick a folder for the vault through the real
///   dialog. A title the script changes in the Outcome's page comes back.
/// - `vault-reopened`: the app was closed. Nothing is picked, and an edit to
///   the page still comes back.
/// - `vault-moved`: the folder was moved while the app was closed. Settings
///   offers to choose it again, and picking its new place carries on.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/live_server/app_journey.dart';
import 'desktop_app.dart';
import 'sync_journey.dart';

/// The titles the check scripts write into the vault's Outcome page, one for
/// each vault run. The app reads the folder every 30 seconds.
const String _editedInTheVault = 'Vault edit one';
const String _editedAfterReopening = 'Vault edit two';
const String _editedAfterMoving = 'Vault edit three';
const Duration _vaultRead = Duration(seconds: 90);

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
  // The script now chooses the folder in the system's dialog.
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

/// The vault runs, each over the started app.
const Map<String, Future<void> Function(WidgetTester)> vaultRuns = {
  'vault': _vault,
  'vault-reopened': _vaultReopened,
  'vault-moved': _vaultMoved,
};

/// Those of them that begin on a device with nothing on it.
const Set<String> vaultRunsOnANewDevice = {'vault'};
