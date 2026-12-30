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
/// the vault's in `vault_journey.dart`.
library;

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

void main() {
  final run = syncEnvironment['JEEVES_SYNC_RUN'];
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
