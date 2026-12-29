/// How the app's saved secrets are read on a Mac (issue #1439).
///
/// The plugin uses the data-protection Keychain by default, which needs a
/// Keychain entitlement and a provisioning profile. An unsigned build has
/// neither, and the saved session is read at every launch, so every store asks
/// for the login Keychain instead, under Jeeves's own service name and with no
/// accessibility level (`lib/services/mac_keychain.dart`, issue #1440).
/// `integration_test/macos_keychain_test.dart` checks what those options do on
/// a real Mac.
@TestOn('!browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/api_service.dart';
import 'package:jeeves/services/auth_service.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/pending_rotation_store.dart';
import 'package:jeeves/sync/workspace_key_store.dart';

const MethodChannel _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    calls = [];
    messenger.setMockMethodCallHandler(_secureStorageChannel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_secureStorageChannel, null);
  });

  void expectLoginKeychainOnEveryCall() {
    expect(calls.map((call) => call.method).toSet(),
        containsAll(['read', 'write', 'delete']));
    for (final call in calls) {
      final options =
          (call.arguments as Map<Object?, Object?>)['options']! as Map;
      expect(options['usesDataProtectionKeychain'], 'false',
          reason: call.method);
      // Unit tests are not release builds, so this is the development name.
      expect(options['accountName'], 'loonyb.in.jeeves.dev',
          reason: call.method);
      expect(options.containsKey('accessibility'), isFalse,
          reason: call.method);
    }
  }

  test('the saved session', () async {
    final auth = AuthService(
      apiService: ApiService(baseUrl: 'http://localhost'),
    );

    await auth.getToken();
    await auth.saveTokens('access', 'refresh');
    await auth.clearTokens();

    expectLoginKeychainOnEveryCall();
  });

  test('the Device keys', () async {
    const store = SecureStorageDeviceKeyStore();

    await store.read('workspace');
    await store.write(
      'workspace',
      StoredDeviceKeys(
        memberId: 'member',
        signSeed: Uint8List(32),
        kexSeed: Uint8List(32),
      ),
    );
    await store.clear('workspace');

    expectLoginKeychainOnEveryCall();
  });

  test('the Workspace keys', () async {
    final store = SecureStorageWorkspaceKeyStore();

    await store.read('workspace');
    await store.write('workspace', {0: Uint8List(32)});
    await store.clear('workspace');

    expectLoginKeychainOnEveryCall();
  });

  test('the pending key rotations', () async {
    final store = SecureStoragePendingRotationStore();

    await store.read('workspace');
    await store.write('workspace', {});
    await store.clear('workspace');

    expectLoginKeychainOnEveryCall();
  });
}
