/// The Mac app syncing with other devices, against a real server (issue #1440).
///
/// Built **once** as an app of its own and then opened four times by
/// `infra/ci/macos-sync-check.sh`, which says which run each opening is through
/// `JEEVES_SYNC_RUN`. One build, because macOS asks for the login password when
/// a differently signed app reads a Keychain item, and nobody answers on a
/// runner:
///
///     flutter build macos --debug -t integration_test/macos_sync_journey.dart \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true
///
/// - `found`: on an empty device, work without an account, then create one and
///   found its sync.
/// - `offline`: the server is stopped. Still signed in; keep working.
/// - `online`: the server is back. The other device sees that work, and what it
///   makes appears here while the app stays open.
/// - `join`: on an empty device again, join with the passphrase, then sign out.
///
/// A run reports on stdout and then keeps the app open, for the script to end
/// it the way a user does.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/sync_status_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/live_server/mac_journey.dart';
import 'mac_app.dart';

final Map<String, String> _environment = Platform.environment;

String _given(String name) =>
    _environment[name] ?? (throw StateError('$name is not set'));

/// How long founding, joining or a first sync may take.
const Duration _serverWork = Duration(minutes: 3);

Future<void> _say(String line) async {
  stdout.writeln(line);
  await stdout.flush();
}

/// Makes this a new device: no stores and no preferences. The script deletes
/// the Keychain items before the app starts.
Future<void> _emptyTheApp() async {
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

Future<void> _enterCredentials(WidgetTester tester) async {
  await _enter(tester, 'email_field', _given('JEEVES_SYNC_EMAIL'));
  await _enter(tester, 'password_field', _given('JEEVES_SYNC_PASSWORD'));
}

Future<void> _openEnrolment(WidgetTester tester) async {
  await openFromDrawer(tester, 'Settings');
  await tapKey(tester, 'enrolment_ceremony_tile');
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
  await waitFor(tester, find.byKey(const Key('sign_out_tile')));
  expect(find.byKey(const Key('sign_in_to_sync_tile')), findsNothing);
  expect(find.byKey(const Key('enrolment_ceremony_tile')), findsNothing);
  await goBack(tester);
}

/// Waits until the drawer's indicator says synced, and leaves the Inbox open.
Future<void> _waitForHealthySync(WidgetTester tester) async {
  await tapWhenReady(tester, find.byTooltip('Open navigation menu'));
  await waitFor(
    tester,
    find.byWidgetPredicate(
      (widget) =>
          widget is SyncIndicator &&
          widget.indication?.status == SyncStatus.synced,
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
  await tapWhenReady(tester, find.text('Start fresh'));
  await addCapture(tester, macCapture);
  await addCapture(tester, macClarifiedCapture);
  await clarifyToNext(tester, macClarifiedCapture, macOutcome);
  await planTheDay(tester, macOutcome);

  await openFromDrawer(tester, 'Settings');
  await tapKey(tester, 'sign_in_to_sync_tile');
  await tapWhenReady(tester, find.text("Don't have an account? Create one"));
  await waitFor(tester, find.byKey(const Key('create_account_button')));
  await _enterCredentials(tester);
  await tapKey(tester, 'create_account_button');
  await waitFor(tester, titleBar('Inbox'), timeout: _serverWork);

  await _openEnrolment(tester);
  await tapKey(tester, 'enrolment_generate_button');
  final passphrase = find.byKey(const Key('enrolment_passphrase'));
  await waitFor(tester, passphrase);
  // Printed for the script, which hands it to the other devices. Only ever the
  // throwaway account's, on a CI runner's own server.
  const serverOverride = String.fromEnvironment('JEEVES_API_URL');
  if (_environment['CI'] != 'true' ||
      !kDebugMode ||
      serverOverride.isNotEmpty) {
    fail('This run prints a recovery passphrase, so it runs only in CI '
        'against the local server.');
  }
  await _say(
      'SYNC-RUN-PASSPHRASE ${tester.widget<SelectableText>(passphrase).data}');
  await tapKey(tester, 'enrolment_written_down_checkbox');
  await tapKey(tester, 'enrolment_found_button');
  await _leaveEnrolment(tester);

  await _expectSetUp(tester);
  await _waitForHealthySync(tester);
}

Future<void> _offline(WidgetTester tester) async {
  await waitFor(tester, titleBar('Inbox'));
  await waitFor(tester, find.text(macCapture));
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
  await _expectOn(tester, 'Next', [macOutcome, offlineOutcome]);
  await _expectOn(tester, 'Now', [macOutcome, offlineOutcome]);
  await _expectOn(tester, 'Inbox', [macCapture, offlineCapture]);
  await _expectSetUp(tester);
  await _waitForHealthySync(tester);

  // The script now brings in the other device. Nothing is relaunched or
  // reopened here: what that device makes has to arrive by itself.
  await _say('SYNC-RUN-READY');
  await waitFor(
    tester,
    find.text(otherDeviceCapture),
    timeout: const Duration(minutes: 20),
  );
}

Future<void> _join(WidgetTester tester) async {
  await tapKey(tester, 'onboarding_sign_in');
  await _enterCredentials(tester);
  await tapKey(tester, 'sign_in_button');
  await waitFor(tester, titleBar('Inbox'), timeout: _serverWork);

  await _openEnrolment(tester);
  await _enter(
      tester, 'enrolment_resume_field', _given('JEEVES_SYNC_PASSPHRASE'));
  await tapKey(tester, 'enrolment_resume_button');
  await _leaveEnrolment(tester);

  await _expectSetUp(tester);
  await _waitForHealthySync(tester);
  await _expectOn(
      tester, 'Inbox', [macCapture, offlineCapture, otherDeviceCapture]);
  await _expectOn(tester, 'Next', [macOutcome, offlineOutcome]);
  await _expectOn(tester, 'Now', [macOutcome, offlineOutcome]);

  await openFromDrawer(tester, 'Settings');
  await tapKey(tester, 'sign_out_tile');
  await tapWhenReady(
    tester,
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Sign out'),
    ),
  );
  await waitFor(tester, find.byKey(const Key('sign_in_to_sync_tile')));
}

const _runs = {
  'found': _found,
  'offline': _offline,
  'online': _online,
  'join': _join,
};

/// The runs that begin on a device with nothing on it.
const _onANewDevice = {'found', 'join'};

void main() {
  final run = _environment['JEEVES_SYNC_RUN'];
  testMacApp(
    'syncs with other devices: $run',
    (tester) async {
      try {
        final body = _runs[run] ?? (throw StateError('No run named "$run"'));
        await body(tester);
        expect(tester.takeException(), isNull);
        await _say('SYNC-RUN-PASSED $run');
      } catch (error, stackTrace) {
        await _say('SYNC-RUN-FAILED $run: $error\n$stackTrace');
        rethrow;
      }
      // The script quits the app with ⌘Q while it is still running.
      await letRun(tester, const Duration(minutes: 3));
    },
    beforeStart: _onANewDevice.contains(run) ? _emptyTheApp : null,
    timeout: const Duration(minutes: 30),
  );
}
