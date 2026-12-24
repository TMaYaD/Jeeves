/// A device of an account that runs without a screen, against a real Jeeves
/// server (issue #1440).
///
/// It is assembled the way the app assembles itself — the sync host, the stack
/// and the lifecycle, over the production `HttpUserTransport`, the real clock
/// and the production passphrase settings — with in-memory stores in place of
/// the files and the platform keychain. The checks that need another device
/// beside the one under test use it.
library;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:jeeves/auth/jwt_utils.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/services/api_service.dart';
import 'package:jeeves/services/auth_service.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/hosted_capture.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/http_sync_transport.dart';
import 'package:jeeves/sync/pending_rotation_store.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_lifecycle.dart';
import 'package:jeeves/sync/sync_stack.dart';
import 'package:jeeves/sync/workspace_key_store.dart';
import 'package:uuid/uuid.dart';

/// Where `infra/ci/sync-server.sh` puts the server, and where a debug build of
/// the app looks for it.
const String liveServerUrl = 'http://localhost:8000';

/// How long something authored on one device may take to reach another.
const Duration _travelTimeout = Duration(seconds: 60);

class _SessionInMemory implements SecureStorage {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;

  @override
  Future<void> delete(String key) async => _values.remove(key);
}

class HeadlessDevice {
  HeadlessDevice._(
    this._userId,
    this._domain,
    this._syncStore,
    this._stack,
    this._lifecycle,
  );

  final String _userId;
  final GtdDatabase _domain;
  final SyncDatabase _syncStore;
  final SyncStack _stack;
  final SyncLifecycle _lifecycle;

  /// A device signed in to an account it has just registered.
  static Future<HeadlessDevice> register({
    required String email,
    required String password,
  }) =>
      _assemble((auth) => auth.register(email, password));

  /// A device signed in to an account that exists.
  static Future<HeadlessDevice> signIn({
    required String email,
    required String password,
  }) =>
      _assemble((auth) => auth.login(email, password));

  static Future<HeadlessDevice> _assemble(
    Future<({String accessToken, String refreshToken})> Function(AuthService)
        authenticate,
  ) async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final api = ApiService(baseUrl: liveServerUrl);
    final session = await authenticate(
      AuthService(apiService: api, storage: _SessionInMemory()),
    );
    final userId = extractUserIdFromJwt(session.accessToken)!;

    int nowMs() => DateTime.now().millisecondsSinceEpoch;
    final syncStore = SyncDatabase(NativeDatabase.memory());
    final capture = WorkspaceRoutingOpCapture();
    final clock = HlcClock(memberIdHex: '0' * 32, nowMs: nowMs);
    final hostedCapture = HostedDomainOpCapture(clock: clock);
    final domain =
        GtdDatabase(NativeDatabase.memory(), opCapture: hostedCapture);
    final host = SyncHostService(sync: syncStore, domain: domain, clock: clock)
      ..localChangeListener = capture.onLocalChanges;
    capture.onChangesLeftUnauthored = host.restampUnauthoredClocksAsDevice;
    capture.onChangeAuthoredOrRefused = host.forgetUnauthored;
    await host.start();
    hostedCapture.attach(host);

    final stack = await SyncStack.assemble(
      userId: userId,
      database: syncStore,
      keyStore: InMemoryDeviceKeyStore(),
      userTransport: HttpUserTransport(api.sessionDio),
      domain: domain,
      host: host,
      nowMs: nowMs,
      workspaceKeys: InMemoryWorkspaceKeyStore(),
      pendingRotations: InMemoryPendingRotationStore(),
    );
    final lifecycle = SyncLifecycle(
      stack: stack,
      domain: domain,
      capture: capture,
      host: host,
    );
    return HeadlessDevice._(userId, domain, syncStore, stack, lifecycle);
  }

  /// Founds the account's sync on this device, and returns the recovery
  /// passphrase every further device joins with.
  Future<String> found() async {
    final outcome = await _stack.enrolment.enrolFirstDevice();
    await _startSyncing();
    return outcome.passphrase;
  }

  /// Joins an account that another device founded.
  Future<void> join(String passphrase) async {
    await _stack.enrolment.enrolWithPassphrase(passphrase);
    await _startSyncing();
  }

  Future<void> _startSyncing() async {
    final activation = await _lifecycle.activate();
    if (activation != SyncActivation.active) {
      throw StateError('sync did not start: ${activation.name}');
    }
  }

  /// Puts a Capture in the Inbox.
  ///
  /// With an id of its own, unlike the quick-add field: a Capture inserted
  /// without one is never sent (GitHub #1597), and this device stands for
  /// syncing, not for typing.
  Future<void> addCapture(String title) async {
    final now = DateTime.now();
    await _domain.captureDao.insertCapture(CapturesCompanion(
      id: Value(const Uuid().v4()),
      title: Value(title),
      captureSource: const Value('manual'),
      userId: Value(_userId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
  }

  /// Waits until the Inbox holds a Capture titled [title].
  Future<void> waitForCapture(String title) async {
    await _domain.captureDao
        .watchInbox()
        .firstWhere((inbox) => inbox.any((capture) => capture.title == title))
        .timeout(
          _travelTimeout,
          onTimeout: () => throw StateError('"$title" never arrived'),
        );
  }

  Future<void> close() async {
    await _lifecycle.deactivate();
    await _domain.close();
    await _syncStore.close();
  }
}
