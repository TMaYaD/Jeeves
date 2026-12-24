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
}
