/// How the app's saved secrets are kept on a Windows PC (issue #1473).
///
/// The plugin's older storage mode must stay off: it does not support the `/`
/// in the key names. It is off by default in the options the stores pass, and
/// this pins that. `integration_test/windows_credentials_test.dart` checks what
/// is written on a real PC.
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
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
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

  void expectCurrentStoreOnEveryCall() {
    expect(calls.map((call) => call.method).toSet(),
        containsAll(['read', 'write', 'delete']));
    for (final call in calls) {
      final options =
          (call.arguments as Map<Object?, Object?>)['options']! as Map;
      expect(options['useBackwardCompatibility'], 'false', reason: call.method);
    }
  }

  test('the saved session', () async {
    final auth = AuthService(
      apiService: ApiService(baseUrl: 'http://localhost'),
    );

    await auth.getToken();
    await auth.saveTokens('access', 'refresh');
    await auth.clearTokens();

    expectCurrentStoreOnEveryCall();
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

    expectCurrentStoreOnEveryCall();
  });

  test('the Workspace keys', () async {
    final store = SecureStorageWorkspaceKeyStore();

    await store.read('workspace');
    await store.write('workspace', {0: Uint8List(32)});
    await store.clear('workspace');

    expectCurrentStoreOnEveryCall();
  });

  test('the pending key rotations', () async {
    final store = SecureStoragePendingRotationStore();

    await store.read('workspace');
    await store.write('workspace', {});
    await store.clear('workspace');

    expectCurrentStoreOnEveryCall();
  });
}
