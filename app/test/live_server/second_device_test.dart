/// Two devices of one account against a real Jeeves server (issue #1440).
///
/// It needs that server on `localhost:8000` (`infra/ci/sync-server.sh`), so the
/// ordinary suite skips it (`dart_test.yaml`):
///
///     flutter test --tags live-server --run-skipped test/live_server/
@Tags(['live-server'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'app_journey.dart';
import 'second_device.dart';

void main() {
  test('a device joins with the passphrase and Captures travel both ways',
      () async {
    // The suite's test binding answers every request with a fake 400.
    HttpOverrides.global = null;
    // A new account each run, so the server may keep its data between runs.
    final email =
        'two-devices-${DateTime.now().microsecondsSinceEpoch}@example.com';
    const password = 'throwaway-password';
    const beforeTheJoin = 'made before the second device joined';
    const afterTheJoin = 'made on the second device';

    final first =
        await HeadlessDevice.register(email: email, password: password);
    addTearDown(first.close);
    final passphrase = await first.found();
    await first.addCapture(beforeTheJoin);

    final second =
        await HeadlessDevice.signIn(email: email, password: password);
    addTearDown(second.close);
    await second.join(passphrase);
    await second.waitForCapture(beforeTheJoin);

    await second.addCapture(afterTheJoin);
    await first.waitForCapture(afterTheJoin);
  });

  // The other device beside the real desktop app. The sync check script runs it
  // by name, between the app's runs, and says through `JEEVES_SYNC_SEEN` how far
  // the app has got.
  test('sees what the app made', () async {
    final environment = Platform.environment;
    final seen = environment['JEEVES_SYNC_SEEN'];
    if (seen == null) {
      markTestSkipped('needs the desktop app beside it');
      return;
    }
    HttpOverrides.global = null;
    final device = await HeadlessDevice.signIn(
      email: environment['JEEVES_SYNC_EMAIL']!,
      password: environment['JEEVES_SYNC_PASSWORD']!,
    );
    addTearDown(device.close);
    await device.join(environment['JEEVES_SYNC_PASSPHRASE']!);

    await device.waitForCapture(firstCapture);
    await device.waitForNext(firstOutcome);
    await device.waitForPlanned(firstOutcome);
    await device.waitForDeviceName(environment['JEEVES_SYNC_DEVICE_NAME']!);
    if (seen == 'found') return;

    await device.waitForCapture(offlineCapture);
    await device.waitForNext(offlineOutcome);
    await device.waitForPlanned(offlineOutcome);
    await device.addCapture(otherDeviceCapture);
    await device.waitUntilSent();
  });
}
