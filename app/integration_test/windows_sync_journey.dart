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
/// The runs are in `sync_journey.dart`, and the vault's in `vault_journey.dart`.
library;

import 'desktop_app.dart';
import 'sync_journey.dart';
import 'vault_journey.dart';

void main() {
  final run = syncEnvironment['JEEVES_SYNC_RUN'];
  testDesktopApp(
    'syncs with other devices: $run',
    (tester) => reported(tester, run, () {
      final body = syncRuns[run] ??
          vaultRuns[run] ??
          (throw StateError('No run named "$run"'));
      return body(tester);
    }),
    beforeStart: syncRunsOnANewDevice.contains(run) ||
            vaultRunsOnANewDevice.contains(run)
        ? emptyTheApp
        : null,
  );
}
