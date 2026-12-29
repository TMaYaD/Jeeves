/// The saved session in a real Mac's login Keychain (issue #1440).
///
/// The headless tests mock the plugin, so only a Mac shows whether the options
/// every store passes (`lib/services/mac_keychain.dart`) let an item be saved,
/// replaced, read and deleted by an app with no Keychain entitlement. It writes
/// to the real Keychain, so it runs only where that may be thrown away:
///
///     flutter test integration_test/macos_keychain_test.dart -d macos \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jeeves/services/api_service.dart';
import 'package:jeeves/services/auth_service.dart';

import 'desktop_app.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a session is saved, replaced, read and cleared', (tester) async {
    requireDisposableStore();
    // Never sends a request: only its token storage is used.
    final auth = AuthService(
      apiService: ApiService(baseUrl: 'http://localhost'),
    );
    addTearDown(auth.clearTokens);

    expect(await auth.getToken(), isNull);
    expect(await auth.getRefreshToken(), isNull);

    await auth.saveTokens('first access', 'first refresh');
    expect(await auth.getToken(), 'first access');
    expect(await auth.getRefreshToken(), 'first refresh');

    await auth.saveTokens('second access', 'second refresh');
    expect(await auth.getToken(), 'second access');
    expect(await auth.getRefreshToken(), 'second refresh');

    await auth.clearTokens();
    expect(await auth.getToken(), isNull);
    expect(await auth.getRefreshToken(), isNull);

    // Signing out twice finds nothing to delete, and says so quietly.
    await auth.clearTokens();
  });
}
