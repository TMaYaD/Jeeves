/// The Linux app syncing with other devices, against a real server, and without
/// a keyring (issue #1466).
///
/// Built **once** as an app of its own and then opened once per run by
/// `infra/ci/linux-sync-check.sh`. A release build, as a user runs; the server
/// has to be named, or it would use the live one:
///
///     flutter build linux --release -t integration_test/linux_sync_journey.dart \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true \
///       --dart-define=JEEVES_API_URL=http://localhost:8000
///
/// The runs that sync are in `sync_journey.dart`. `no-keyring` is Linux's own:
/// with nothing serving the Secret Service, the app says that sign-in needs a
/// keyring and keeps working.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/linux_keyring.dart';

import '../test/live_server/app_journey.dart';
import 'desktop_app.dart';
import 'sync_journey.dart';

const String _noKeyringRun = 'no-keyring';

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

void main() {
  final run = syncEnvironment['JEEVES_SYNC_RUN'];
  testDesktopApp(
    'syncs with other devices: $run',
    (tester) => reported(tester, run, () {
      final body = run == _noKeyringRun
          ? _noKeyring
          : syncRuns[run] ?? (throw StateError('No run named "$run"'));
      return body(tester);
    }),
    beforeStart: run == _noKeyringRun || syncRunsOnANewDevice.contains(run)
        ? emptyTheApp
        : null,
  );
}
