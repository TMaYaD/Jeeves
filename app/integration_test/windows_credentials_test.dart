/// The saved session and Device keys on a real Windows PC (issue #1473).
///
/// The headless tests mock the plugin, so only Windows shows that the values
/// round-trip through its file and are not readable in it. It writes to the
/// real Jeeves data folder, so it runs only where that may be thrown away:
///
///     flutter test integration_test/windows_credentials_test.dart -d windows \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jeeves/services/api_service.dart';
import 'package:jeeves/services/auth_service.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:path_provider/path_provider.dart';

import 'desktop_app.dart';

/// Whether [bytes] hold the UTF-8 form of [text].
bool _contains(Uint8List bytes, String text) =>
    latin1.decode(bytes).contains(latin1.decode(utf8.encode(text)));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a session and Device keys are stored encrypted, then cleared',
      (tester) async {
    requireDisposableStore();
    // Never sends a request: only its token storage is used.
    final auth = AuthService(
      apiService: ApiService(baseUrl: 'http://localhost'),
    );
    const keys = SecureStorageDeviceKeyStore();
    const workspace = 'credentials-test';
    final signSeed = Uint8List.fromList(List.generate(32, (i) => i));
    final kexSeed = Uint8List.fromList(List.generate(32, (i) => 255 - i));
    addTearDown(() async {
      await auth.clearTokens();
      await keys.clear(workspace);
    });

    expect(await auth.getToken(), isNull);
    expect(await keys.read(workspace), isNull);

    await auth.saveTokens('first access', 'first refresh');
    expect(await auth.getToken(), 'first access');
    expect(await auth.getRefreshToken(), 'first refresh');
    await auth.saveTokens('second access', 'second refresh');
    expect(await auth.getToken(), 'second access');
    expect(await auth.getRefreshToken(), 'second refresh');

    await keys.write(
      workspace,
      StoredDeviceKeys(
        memberId: 'member',
        signSeed: signSeed,
        kexSeed: kexSeed,
      ),
    );
    final stored = await keys.read(workspace);
    expect(stored!.memberId, 'member');
    expect(stored.signSeed, signSeed);
    expect(stored.kexSeed, kexSeed);

    final support = await getApplicationSupportDirectory();
    final file = File(
        '${support.path}${Platform.pathSeparator}flutter_secure_storage.dat');
    expect(file.existsSync(), isTrue, reason: 'no credential file at $file');
    final bytes = file.readAsBytesSync();
    for (final secret in [
      'second access',
      'second refresh',
      base64Encode(signSeed),
      base64Encode(kexSeed),
    ]) {
      expect(_contains(bytes, secret), isFalse,
          reason: 'a secret is readable in the credential file');
    }

    await auth.clearTokens();
    await keys.clear(workspace);
    expect(await auth.getToken(), isNull);
    expect(await auth.getRefreshToken(), isNull);
    expect(await keys.read(workspace), isNull);
  });
}
