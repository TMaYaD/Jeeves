/// The Windows app syncing with other devices, against a real server (issue
/// #1473).
///
/// Built **once** as an app of its own and then opened once per run by
/// `infra/ci/windows-sync-check.sh`. A release build, as a user runs; the server
/// has to be named, or it would use the live one:
///
///     flutter build windows --release -t integration_test/windows_sync_journey.dart \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true \
///       --dart-define=JEEVES_API_URL=http://localhost:8000
///
/// The runs are in `sync_journey.dart`, `notify` and `import` among them, and
/// the vault's in `vault_journey.dart`. The script's only argument names the
/// file of its settings.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_app.dart';
import 'sync_journey.dart';
import 'vault_journey.dart';

/// The runs over the started app.
const _windowsRuns = {
  ...syncRuns,
  'import': importThroughDialog,
  ...vaultRuns,
};

/// Those of them that begin on a device with nothing on it.
const _windowsRunsOnANewDevice = {
  ...syncRunsOnANewDevice,
  'import',
  ...vaultRunsOnANewDevice,
};

void main(List<String> arguments) {
  if (arguments.isNotEmpty) readSyncSettings(arguments.single);
  final run = syncEnvironment['JEEVES_SYNC_RUN'];
  // The script can read nothing but its file, so a failure anywhere in the
  // test, the app's start included, has to be said there.
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final report = reportTestException;
  reportTestException = (details, description) {
    unawaited(say('SYNC-RUN-FAILED $run: ${details.exception}\n'
        '${details.stack}'));
    report(details, description);
  };
  unawaited(say('SYNC-RUN-STARTED $run'));
  if (declaredNotifyRun(run)) return;
  testDesktopApp(
    'syncs with other devices: $run',
    (tester) => reported(tester, run, () {
      final body =
          _windowsRuns[run] ?? (throw StateError('No run named "$run"'));
      return body(tester);
    }),
    beforeStart:
        _windowsRunsOnANewDevice.contains(run) ? emptyTheApp : null,
  );
}
