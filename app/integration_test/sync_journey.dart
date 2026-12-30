/// The desktop app syncing with other devices, against a real server: the runs
/// the Mac (issue #1440), Windows (issue #1473) and Linux (issue #1466) checks
/// share. Mac and Windows also share `notify` and `import`. Each platform's
/// journey is built once as an app of its own and opened once per run by its
/// script, which says which run an opening is through `JEEVES_SYNC_RUN`.
///
/// - `found`: on an empty device, work without an account, then create one and
///   found its sync.
/// - `offline`: the server is stopped. Still signed in; keep working.
/// - `online`: the server is back. The other device sees that work, and what it
///   makes appears here while the app stays open.
/// - `join`: on an empty device again, join with the passphrase, then sign out.
/// - `notify`: without starting the app, the system delivers a Daily Planning
///   notification.
/// - `import`: on an empty device, import a Nirvana export through the real
///   open dialog, which the script answers.
///
/// A run reports through [say] and then keeps the app open, for the script to
/// end it the way a user does.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/sync_status_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/live_server/app_journey.dart';
import 'desktop_app.dart';

Map<String, String> syncEnvironment = Platform.environment;

/// Adds the settings in the file at [path], one `NAME=value` a line: for a
/// script that cannot count on handing them over in the environment.
void readSyncSettings(String path) {
  syncEnvironment = {
    ...Platform.environment,
    for (final line in File(path).readAsLinesSync())
      if (line.contains('='))
        line.substring(0, line.indexOf('=')):
            line.substring(line.indexOf('=') + 1),
  };
}

String _given(String name) =>
    syncEnvironment[name] ?? (throw StateError('$name is not set'));

/// How long founding, joining or a first sync may take.
const Duration _serverWork = Duration(minutes: 3);

/// Writes [line] for the script: to the file named by `JEEVES_SYNC_OUTPUT`, or
/// else to stdout. A packaged Windows app may have no stdout to write to.
Future<void> say(String line) async {
  final output = syncEnvironment['JEEVES_SYNC_OUTPUT'];
  if (output != null) {
    File(output)
        .writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    return;
  }
  stdout.writeln(line);
  await stdout.flush();
}

/// Makes this a new device: no stores, no preferences and no credentials. A PC
/// keeps its credentials in the folder emptied here; a Mac keeps them in the
/// Keychain and Linux in the keyring, which the script empties before the app
/// starts.
Future<void> emptyTheApp() async {
  final support = await getApplicationSupportDirectory();
  for (final entry in support.listSync()) {
    entry.deleteSync(recursive: true);
  }
  await (await SharedPreferences.getInstance()).clear();
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  final field = find.byKey(Key(key));
  await waitFor(tester, field);
  await tester.enterText(field, text);
  await letRun(tester);
}

/// Fills in the sign-in or create-account form with the script's account.
Future<void> enterCredentials(WidgetTester tester) async {
  await _enter(tester, 'email_field', _given('JEEVES_SYNC_EMAIL'));
  await _enter(tester, 'password_field', _given('JEEVES_SYNC_PASSWORD'));
}

/// Scrolls Settings to the row keyed [key]: the list builds only what is near
/// the screen, and how far down a row is differs between platforms.
Future<void> _scrollToSettingsRow(WidgetTester tester, String key) =>
    scrollSettingsTo(tester, find.byKey(Key(key)));

Future<void> _tapSettingsRow(WidgetTester tester, String key) async {
  await _scrollToSettingsRow(tester, key);
  await tapKey(tester, key);
}

Future<void> _openEnrolment(WidgetTester tester) async {
  await openFromDrawer(tester, 'Settings');
  await _tapSettingsRow(tester, 'enrolment_ceremony_tile');
}

/// From the finished enrolment screen back to the list.
Future<void> _leaveEnrolment(WidgetTester tester) async {
  await waitFor(
    tester,
    find.byKey(const Key('enrolment_state_enrolled')),
    timeout: _serverWork,
  );
  await tapWhenReady(tester, find.byTooltip('Back'));
  await waitFor(tester, titleBar('Settings'));
  await goBack(tester);
}

/// Signed in and enrolled: Settings offers neither to sign in nor to set up
/// sync. Ends where it began.
Future<void> _expectSetUp(WidgetTester tester) async {
  await openFromDrawer(tester, 'Settings');
  await _scrollToSettingsRow(tester, 'sign_out_tile');
  expect(find.byKey(const Key('sign_in_to_sync_tile')), findsNothing);
  expect(find.byKey(const Key('enrolment_ceremony_tile')), findsNothing);
  await goBack(tester);
}

/// Waits until the drawer's indicator says [status], and leaves the Inbox open.
Future<void> waitForSyncStatus(WidgetTester tester, SyncStatus status) async {
  await tapWhenReady(tester, find.byTooltip('Open navigation menu'));
  await waitFor(
    tester,
    find.byWidgetPredicate(
      (widget) =>
          widget is SyncIndicator && widget.indication?.status == status,
    ),
    timeout: _serverWork,
  );
  await tapWhenReady(
    tester,
    find.descendant(
      of: find.byType(CustomDrawer),
      matching: find.widgetWithText(ListTile, 'Inbox'),
    ),
  );
  await waitFor(tester, titleBar('Inbox'));
}

/// Waits until each of [titles] is on the list named [list].
Future<void> _expectOn(
  WidgetTester tester,
  String list,
  List<String> titles,
) async {
  await openFromDrawer(tester, list);
  for (final title in titles) {
    await waitFor(tester, find.text(title), timeout: _serverWork);
  }
}

Future<void> _found(WidgetTester tester) async {
  // Before anything is written: this run creates an account and prints its
  // recovery passphrase, and an app built for another server would do both there.
  const serverOverride = String.fromEnvironment('JEEVES_API_URL');
  if (syncEnvironment['CI'] != 'true' ||
      serverOverride != 'http://localhost:8000') {
    fail('This run creates an account and prints its recovery passphrase, so '
        'it runs only in CI against the local server.');
  }

  await tapWhenReady(tester, find.text('Start fresh'));
  await addCapture(tester, firstCapture);
  await addCapture(tester, firstClarifiedCapture);
  await clarifyToNext(tester, firstClarifiedCapture, firstOutcome);
  await planTheDay(tester, firstOutcome);

  await openFromDrawer(tester, 'Settings');
  await _tapSettingsRow(tester, 'sign_in_to_sync_tile');
  await tapWhenReady(tester, find.text("Don't have an account? Create one"));
  await waitFor(tester, find.byKey(const Key('create_account_button')));
  await enterCredentials(tester);
  await tapKey(tester, 'create_account_button');
  await waitFor(tester, titleBar('Inbox'), timeout: _serverWork);

  await _openEnrolment(tester);
  await tapKey(tester, 'enrolment_generate_button');
  final passphrase = find.byKey(const Key('enrolment_passphrase'));
  await waitFor(tester, passphrase);
  // Printed for the script, which hands it to the other devices. Only ever the
  // throwaway account's, on a CI runner's own server.
  await say(
      'SYNC-RUN-PASSPHRASE ${tester.widget<SelectableText>(passphrase).data}');
  await tapKey(tester, 'enrolment_written_down_checkbox');
  await tapKey(tester, 'enrolment_found_button');
  await _leaveEnrolment(tester);

  await _expectSetUp(tester);
  await waitForSyncStatus(tester, SyncStatus.synced);
}

Future<void> _offline(WidgetTester tester) async {
  await waitFor(tester, titleBar('Inbox'));
  await waitFor(tester, find.text(firstCapture));
  await _expectSetUp(tester);

  await openFromDrawer(tester, 'Inbox');
  await addCapture(tester, offlineCapture);
  await addCapture(tester, offlineClarifiedCapture);
  await clarifyToNext(tester, offlineClarifiedCapture, offlineOutcome);

  await openFromDrawer(tester, 'Now');
  await tapKey(tester, 'focus_add_to_plan');
  await tapWhenReady(tester, find.text(offlineOutcome));
  await tapKey(tester, 'add_to_plan_confirm');
  await waitFor(tester, titleBar('Now'));
  await waitFor(tester, find.text(offlineOutcome));
}

Future<void> _online(WidgetTester tester) async {
  await waitFor(tester, titleBar('Inbox'));
  await _expectOn(tester, 'Next', [firstOutcome, offlineOutcome]);
  await _expectOn(tester, 'Now', [firstOutcome, offlineOutcome]);
  await _expectOn(tester, 'Inbox', [firstCapture, offlineCapture]);
  await _expectSetUp(tester);
  await waitForSyncStatus(tester, SyncStatus.synced);

  // The script now brings in the other device. Nothing is relaunched or
  // reopened here: what that device makes has to arrive by itself.
  await say('SYNC-RUN-READY');
  await waitFor(
    tester,
    find.text(otherDeviceCapture),
    timeout: const Duration(minutes: 5),
  );
}

Future<void> _join(WidgetTester tester) async {
  await tapKey(tester, 'onboarding_sign_in');
  await enterCredentials(tester);
  await tapKey(tester, 'sign_in_button');
  await waitFor(tester, titleBar('Inbox'), timeout: _serverWork);

  await _openEnrolment(tester);
  await _enter(
      tester, 'enrolment_resume_field', _given('JEEVES_SYNC_PASSPHRASE'));
  await tapKey(tester, 'enrolment_resume_button');
  await _leaveEnrolment(tester);

  await _expectSetUp(tester);
  await waitForSyncStatus(tester, SyncStatus.synced);
  await _expectOn(
      tester, 'Inbox', [firstCapture, offlineCapture, otherDeviceCapture]);
  await _expectOn(tester, 'Next', [firstOutcome, offlineOutcome]);
  await _expectOn(tester, 'Now', [firstOutcome, offlineOutcome]);

  await openFromDrawer(tester, 'Settings');
  await _tapSettingsRow(tester, 'sign_out_tile');
  await tapWhenReady(
    tester,
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Sign out'),
    ),
  );
  // Signing out changes the rows: wait for that before looking for the new one.
  final signOut =
      find.byKey(const Key('sign_out_tile'), skipOffstage: false);
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (signOut.evaluate().isNotEmpty) {
    if (DateTime.now().isAfter(deadline)) fail('Never signed out');
    await tester.pump(const Duration(milliseconds: 100));
  }
  await _scrollToSettingsRow(tester, 'sign_in_to_sync_tile');
}

/// On an empty device, imports a Nirvana export through the real open dialog,
/// which the script answers.
Future<void> importThroughDialog(WidgetTester tester) async {
  await tapWhenReady(tester, find.text('Start fresh'));
  await openFromDrawer(tester, 'Settings');
  await openImport(tester);
  await tapWhenReady(tester, find.text('Choose file'));
  // The script now chooses the file in the dialog.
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

/// Schedules a Daily Planning notification and waits for the system to deliver
/// it. The app is not started: this is about what the system takes from a
/// release build.
Future<void> _notify(WidgetTester tester) async {
  requireDisposableStore();
  await NotificationService.initialize();
  final service = NotificationService.instance;
  if (Platform.isMacOS) await allowProvisionalNotifications();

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

/// Declares the run [run] as the `notify` one, which starts no app, and says
/// whether it did.
bool declaredNotifyRun(String? run) {
  if (run != 'notify') return false;
  testOnDesktop(
    'is notified by a release build',
    (tester) => reported(tester, run, () => _notify(tester)),
  );
  return true;
}

/// The runs that sync, each over the started app.
const Map<String, Future<void> Function(WidgetTester)> syncRuns = {
  'found': _found,
  'offline': _offline,
  'online': _online,
  'join': _join,
};

/// The runs that begin on a device with nothing on it.
const Set<String> syncRunsOnANewDevice = {'found', 'join'};

/// Runs [body] as the run [run] and tells the script how it ended.
Future<void> reported(
  WidgetTester tester,
  String? run,
  Future<void> Function() body,
) async {
  try {
    await body();
    expect(tester.takeException(), isNull);
    await say('SYNC-RUN-PASSED $run');
  } catch (error, stackTrace) {
    await say('SYNC-RUN-FAILED $run: $error\n$stackTrace');
    rethrow;
  }
  // The script closes the app while it is still running.
  await letRun(tester, const Duration(minutes: 3));
}
