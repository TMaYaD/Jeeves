/// One simulated device: its own store, its own keypairs, a shared fake clock.
///
/// Everything a real device has except a UI and a network — which is the point.
/// The PowerSync engine could not run here, so the delete-on-absent windows in
/// `docs/SYNC.md` were only ever verified by hand; an op log over a plain
/// transport interface can be driven end to end in a unit test.
///
/// A device here enrols the same way a real one does: it runs the whole
/// ceremony in `EnrolmentService`, including obtaining Root from the passphrase.
/// No key is ever handed from one [SimDevice] to another, which is what makes
/// "a second device enrols with the passphrase alone" a claim the harness can
/// actually make.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/domain_projector.dart';
import 'package:jeeves/sync/domain_reconciler.dart';
import 'package:jeeves/sync/enrolment.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/key_wraps.dart';
import 'package:jeeves/sync/member_identity.dart';
import 'package:jeeves/sync/merge_strategy.dart';
import 'package:jeeves/sync/passphrase_policy.dart';
import 'package:jeeves/sync/pending_rotation_store.dart';
import 'package:jeeves/sync/preferences_store.dart';
import 'package:jeeves/sync/recovery_escrow.dart';
import 'package:jeeves/sync/reducer.dart';
import 'package:jeeves/sync/signal_listener.dart';
import 'package:jeeves/sync/signal_socket.dart';
import 'package:jeeves/sync/sync_client.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_health.dart';
import 'package:jeeves/sync/sync_transport.dart';
import 'package:jeeves/sync/workspace_key_store.dart';

import 'fake_sync_server.dart';
import 'signal_probe.dart';

/// Argon2id costs for the harness.
///
/// Reduced so a test suite that enrols dozens of devices does not spend minutes
/// in a pure-Dart KDF. They are injected as *both* the parameters and the floor,
/// so every blob still goes through the same floor-checking code path
/// production uses — the check is exercised, only the cost is not.
const Argon2idParameters harnessKdfParameters = Argon2idParameters(
  memoryKib: 32,
  timeCost: 1,
  parallelism: 1,
);

/// A manually advanced clock. Two devices reading the same value produce
/// genuinely concurrent HLCs, which is what the field-grain merge cases need —
/// racing real time would make them flaky instead of concurrent.
class FakeClock {
  FakeClock(this.nowMs);

  int nowMs;

  void advance(int milliseconds) => nowMs += milliseconds;

  DateTime get asDateTime => DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true);
}

/// A manually advanced timer wheel, plus an instant [delay].
///
/// Everything in the signal path that would otherwise wait — the server's
/// keepalive cadence, the transport's idle deadline, the listener's backoff —
/// is driven from here, so the whole reconnect ladder is exercised with no real
/// sleeps and no timing flake.
class SimTimers {
  Duration _now = Duration.zero;
  final List<_SimTimer> _pending = [];

  /// Every backoff wait the listener asked for, in order — the schedule a test
  /// asserts against.
  final List<Duration> requestedDelays = [];

  Timer create(Duration duration, void Function() callback) {
    final timer = _SimTimer(_now + duration, callback);
    _pending.add(timer);
    return timer;
  }

  /// Waits on the wheel, not on the clock. Completing instantly instead would
  /// let the reconnect ladder spin through a whole retry cycle in microtasks,
  /// which is both untestable and a busy loop.
  Future<void> delay(Duration duration) {
    requestedDelays.add(duration);
    final waited = Completer<void>();
    create(duration, waited.complete);
    return waited.future;
  }

  /// Fire every timer due within [by], in order, letting queued events settle
  /// between fires — a timer callback that emits a frame must reach the
  /// listener before the next one fires.
  Future<void> advance(Duration by) async {
    final target = _now + by;
    while (true) {
      _pending.removeWhere((timer) => !timer.isActive);
      final due = _pending.where((timer) => timer.due <= target).toList()
        ..sort((a, b) => a.due.compareTo(b.due));
      if (due.isEmpty) break;
      final next = due.first;
      _pending.remove(next);
      _now = next.due;
      next.callback();
      await pumpEvents(8);
    }
    _now = target;
  }
}

class _SimTimer implements Timer {
  _SimTimer(this.due, this.callback);

  final Duration due;
  final void Function() callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  void cancel() => _active = false;

  @override
  int get tick => 0;
}

/// Full jitter that always picks the ceiling, so the schedule a test asserts is
/// the schedule the ladder defines rather than one sample from it.
class CeilingJitter implements Random {
  @override
  int nextInt(int max) => max - 1;

  @override
  bool nextBool() => true;

  @override
  double nextDouble() => 1;
}

/// The device's link to the server: where offline and fault injection live, so
/// [FakeSyncServer] stays a clean contract double.
///
/// It implements both credentials' surfaces because a *device* holds both — the
/// User's session and, after enrolment, its own. The server keeps them apart;
/// this is just where the network switch lives.
class DeviceLink implements SyncTransport, UserTransport {
  DeviceLink(
    this._userSession, {
    SimTimers? timers,
    this.keepaliveInterval = signalKeepaliveInterval,
  }) : timers = timers ?? SimTimers();

  final FakeSyncServerUserSession _userSession;

  /// Set by [completeMemberChallenge]. Typed as the concrete member session
  /// because the socket lives there: the raw frame stream is what fault
  /// injection needs, and only the member credential has one.
  FakeSyncServerMemberSession? _memberSession;

  /// Drives the transport's idle deadline, the half of the signal contract that
  /// lives on this side of the wire.
  final SimTimers timers;

  /// Held here rather than read off [_memberSession] so the idle deadline is
  /// known before enrolment — computing it must not be what reports that a
  /// device has no member credential yet.
  final Duration keepaliveInterval;

  bool online = true;

  /// Half-open: the socket is up, the server is still sending, and not one
  /// frame arrives — keepalives included. The failure mode the idle deadline
  /// exists for, and the only one that never announces itself.
  bool silent = false;

  /// Simulates a POST whose ops the server accepted but whose response never
  /// arrived. The device must re-send on the next sync, and that re-send must
  /// be a no-op — which is exactly what op-id dedupe is for.
  ///
  /// **One-shot**, like [pullFailure]: it clears itself as it fires. Latched on,
  /// the re-send would throw too, so the flush could never observe the duplicate
  /// result and the assertion the flag exists for would be unreachable unless
  /// every test remembered to reset it.
  bool dropPostResponse = false;

  /// Holds a pull mid-flight, so a test can decide what arrives while a sync is
  /// already running.
  Completer<void>? pullGate;

  /// Holds an upload mid-flight, so a test can decide what the User answers
  /// while a flush is already running.
  ///
  /// The hold is **before** the server sees the batch: the flush has read its
  /// queue and is waiting to post it, which is the moment a decision taken
  /// elsewhere can land behind the flush's back.
  Completer<void>? postGate;

  /// Completes when a POST has reached [postGate] — the point at which the
  /// flush has read its queue and is holding the batch.
  final Completer<void> postGateReached = Completer<void>();

  /// Fails the next [pullOps] — the poke-triggered sync failing on the one step
  /// a poke exists to trigger.
  Object? pullFailure;

  /// Fails the next [pullOps] for one Workspace, once.
  ///
  /// Workspace-scoped, because the ceremony pulls one Workspace at a time: this
  /// is the switch that stops an enrolment *between* its two Workspaces, where
  /// the first is registered and the second is not.
  String? failNextPullForWorkspaceId;

  /// Fails the next [fetchEpochKeys] for one Workspace, once.
  ///
  /// Key adoption is the last thing the ceremony does in a Workspace, after its
  /// registration is applied, so this stops an enrolment exactly there.
  String? failNextEpochKeysForWorkspaceId;

  /// How many times this device asked for a Workspace's epoch keys — what a
  /// test reads to say "this device did not adopt again".
  int epochKeysFetchCount = 0;

  /// How many times this device asked for its key wraps.
  int keyWrapsFetchCount = 0;

  /// Epochs whose wraps are left out of the answer — a wrap that has not reached
  /// the server yet.
  Set<int> withheldKeyWrapEpochs = {};

  /// One-shot: run just before the next key-wrap upload leaves the device, so a
  /// test can put something between a founder's last pull and its upload, or
  /// throw to stop the founding there.
  Future<void> Function(String workspaceId)? beforeKeyWraps;

  /// Fails the next [postOps] for one Workspace, once, **before** the batch
  /// reaches the server.
  ///
  /// The other half of [dropPostResponse]: that one is a POST the server took
  /// and the device never heard about, and this one is a POST that never left
  /// the device at all. The difference is the whole of the two resumptions.
  String? failNextPostForWorkspaceId;

  /// Fails the next [postOps] for one Workspace, once, **after** the server took
  /// the batch.
  ///
  /// The scoped form of [dropPostResponse], and the fault that separates the
  /// two resumptions from the third: the server holds the ops and the device
  /// never heard it say so. A device that authored its registration in this
  /// Workspace still reads as not registered in it, because a control op is
  /// applied by the pull that follows it and that pull never ran.
  String? dropNextPostResponseForWorkspaceId;

  /// Read once per signal socket, exactly as [HttpSyncTransport] reads its
  /// injected provider: reassigning it and reconnecting is how a test proves a
  /// refreshed token is picked up by construction.
  Future<String> Function() bearerTokenProvider = () async => 'initial-token';

  /// Every value [bearerTokenProvider] returned, one entry per socket opened.
  final List<String> readBearerTokens = [];

  final List<StreamController<String>> _liveSignals = [];

  void _requireOnline() {
    if (!online) {
      throw const SyncTransportException.unreachable('device is offline');
    }
  }

  FakeSyncServerMemberSession get _member =>
      _memberSession ?? (throw StateError('device has not completed enrolment'));

  /// The network died under any open socket, and refuses to carry a new one.
  void dropSignals() {
    for (final relay in [..._liveSignals]) {
      if (!relay.isClosed) {
        relay.addError(const SyncTransportException.unreachable('device is offline'));
      }
    }
  }

  @override
  Future<MemberRecord> registerMember({
    required String memberId,
    required Uint8List signPk,
    required Uint8List kexPk,
  }) async {
    _requireOnline();
    return _userSession.registerMember(
      memberId: memberId,
      signPk: signPk,
      kexPk: kexPk,
    );
  }

  @override
  Future<RecoveryEscrowRecord?> fetchRecoveryEscrow(String workspaceId) async {
    _requireOnline();
    return _userSession.fetchRecoveryEscrow(workspaceId);
  }

  @override
  Future<RecoveryEscrowRecord> putRecoveryEscrow(
    String workspaceId,
    RecoveryEscrowRecord record,
  ) async {
    _requireOnline();
    return _userSession.putRecoveryEscrow(workspaceId, record);
  }

  @override
  Future<Uint8List> requestMemberChallenge(String memberId) async {
    _requireOnline();
    return _userSession.requestMemberChallenge(memberId);
  }

  @override
  Future<SyncTransport> completeMemberChallenge({
    required String memberId,
    required Uint8List nonce,
    required Uint8List signature,
  }) async {
    _requireOnline();
    _memberSession = await _userSession.completeMemberChallenge(
      memberId: memberId,
      nonce: nonce,
      signature: signature,
    ) as FakeSyncServerMemberSession;
    // The client syncs through the link, not around it, so `goOffline` keeps
    // working after enrolment.
    return this;
  }

  @override
  Future<List<OpAppendResult>> postOps(
    String workspaceId,
    List<Uint8List> envelopes,
  ) async {
    _requireOnline();
    if (workspaceId == failNextPostForWorkspaceId) {
      failNextPostForWorkspaceId = null;
      throw const SyncTransportException.unreachable('post failed before it left the device');
    }
    final gate = postGate;
    if (gate != null) {
      if (!postGateReached.isCompleted) postGateReached.complete();
      await gate.future;
      // The device can have gone offline while the batch was held: an upload
      // that was released after that never leaves it.
      _requireOnline();
    }
    final results = await _member.postOps(workspaceId, envelopes);
    if (workspaceId == dropNextPostResponseForWorkspaceId) {
      dropNextPostResponseForWorkspaceId = null;
      throw const SyncTransportException.unreachable('response lost after append');
    }
    if (dropPostResponse) {
      dropPostResponse = false;
      throw const SyncTransportException.unreachable('response lost after append');
    }
    return results;
  }

  @override
  Future<PullPage> pullOps(
    String workspaceId, {
    required int since,
    required int limit,
    bool includeCompacted = false,
  }) async {
    _requireOnline();
    final gate = pullGate;
    if (gate != null) await gate.future;
    final failure = pullFailure;
    if (failure != null) {
      pullFailure = null;
      throw failure;
    }
    if (workspaceId == failNextPullForWorkspaceId) {
      failNextPullForWorkspaceId = null;
      throw const SyncTransportException.unreachable('pull failed before it left the device');
    }
    return _member.pullOps(
      workspaceId,
      since: since,
      limit: limit,
      includeCompacted: includeCompacted,
    );
  }

  @override
  Future<List<KeyWrapRecord>> putKeyWraps(
    String workspaceId, {
    required int epoch,
    required List<MemberKeyWrap> wraps,
    required Uint8List escrowWrap,
    Uint8List? keyWrapDigest,
  }) async {
    _requireOnline();
    final before = beforeKeyWraps;
    beforeKeyWraps = null;
    await before?.call(workspaceId);
    _requireOnline();
    return _member.putKeyWraps(
      workspaceId,
      epoch: epoch,
      wraps: wraps,
      escrowWrap: escrowWrap,
      keyWrapDigest: keyWrapDigest,
    );
  }

  @override
  Future<List<KeyWrapRecord>> fetchMyKeyWraps(String workspaceId) async {
    _requireOnline();
    keyWrapsFetchCount++;
    final wraps = await _member.fetchMyKeyWraps(workspaceId);
    return [
      for (final wrap in wraps)
        if (!withheldKeyWrapEpochs.contains(wrap.epoch)) wrap,
    ];
  }

  @override
  Future<List<EpochKeyRecord>> fetchEpochKeys(String workspaceId) async {
    _requireOnline();
    epochKeysFetchCount++;
    if (workspaceId == failNextEpochKeysForWorkspaceId) {
      failNextEpochKeysForWorkspaceId = null;
      throw const SyncTransportException.unreachable('epoch keys fetch failed before it left the device');
    }
    return _member.fetchEpochKeys(workspaceId);
  }

  @override
  Stream<void> newSeqSignals(String workspaceId) => decodeSignalFrames(
        () async {
          _requireOnline();
          readBearerTokens.add(await bearerTokenProvider());
          final relay = StreamController<String>();
          // Through the member session: a device that has not enrolled has no
          // credential the socket would accept, and saying so here is the same
          // refusal the server makes at the handshake.
          final upstream = _member.signalFrames(workspaceId).listen(
            (frame) {
              if (!silent && !relay.isClosed) relay.add(frame);
            },
            onError: (Object error) {
              if (!relay.isClosed) relay.addError(error);
            },
            onDone: () {
              if (!relay.isClosed) relay.close();
            },
          );
          _liveSignals.add(relay);
          return SignalSocket(
            frames: relay.stream,
            close: () async {
              _liveSignals.remove(relay);
              await upstream.cancel();
              if (!relay.isClosed) await relay.close();
            },
          );
        },
        // The same three-missed-keepalives rule the real transport applies.
        idleDeadline: keepaliveInterval * 3,
        timerFactory: timers.create,
      );
}

class SimDevice {
  SimDevice._({
    required this.label,
    required this.userId,
    required this.database,
    required this.domain,
    required this.identity,
    required this.clock,
    required this.hlc,
    required this.registry,
    required this.client,
    required this.link,
    required this.projector,
    required this.reconciler,
    required this.keyStore,
    required this.workspaceKeys,
    required this.pendingRotations,
    required this.enrolment,
    required this.kdfParameters,
    required this.passphrasePolicy,
    required this.outcome,
    required this.storeDirectory,
    required this.workspaceClientFactory,
    required this.strategies,
    required SyncClient preferencesWorkspaceClient,
  })  : _syncStore = database,
        // Preferences are authored into the **preferences** Workspace, not the
        // GTD one: the entity id is `uuid5(workspace_id, key)`, so the id and the
        // Workspace the op lands in have to be the same Workspace or two devices
        // would converge on an id nobody's log holds.
        preferences =
            PreferencesStore(client: preferencesWorkspaceClient, registry: registry);

  /// Build a device and run the enrolment ceremony on it.
  ///
  /// [passphrase] is null for the very first device of an account — the
  /// ceremony generates one and hands it back on [outcome], which is the only
  /// thing any later device is given.
  ///
  /// [chosenPassphrase] is the *first* device taking the user's own passphrase
  /// instead of a generated one. It is a different path from [passphrase], which
  /// enrols against an escrow that already exists, and the two are mutually
  /// exclusive.
  static Future<SimDevice> create({
    required String label,
    required String userId,
    required FakeSyncServer server,
    required FakeClock clock,
    String? memberId,
    Uint8List? seed,
    MergeStrategyRegistry strategies = const MergeStrategyRegistry(),
    String? passphrase,
    String? chosenPassphrase,
    bool encryptFromGenesis = false,
    Random? random,
    Argon2idParameters kdf = harnessKdfParameters,
    PassphrasePolicy passphrasePolicy = const PassphrasePolicy(),
    SimTimers? timers,
    Duration keepaliveInterval = signalKeepaliveInterval,
    int pullPageLimit = defaultPullPageLimit,
    bool fileBacked = false,
    QueryInterceptor? syncStoreInterceptor,
    WorkspaceKeyStore? keyStoreForEpochKeys,
  }) async {
    if (passphrase != null && chosenPassphrase != null) {
      throw ArgumentError(
        'passphrase enrols against an existing escrow and chosenPassphrase '
        'founds one; a device does exactly one of the two',
      );
    }
    // N devices means N stores, which is the whole premise. Drift's warning is
    // about several databases sharing one executor; each device here has its
    // own in-memory one, so there is nothing to race.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    // A memory store cannot demonstrate that anything survives a restart, so a
    // device that has to prove it gets a real file it can be reopened over.
    final storeDirectory =
        fileBacked ? Directory.systemTemp.createTempSync('jeeves-sim-device-') : null;
    final storeExecutor = storeDirectory == null
        ? NativeDatabase.memory()
        : NativeDatabase(File('${storeDirectory.path}/sync.sqlite'));
    // A fault injector wraps the executor so a test can kill one write mid-apply
    // and prove the receive pipeline recovers (#618). The interceptor is armed by
    // the test *after* enrolment, so construction here just installs it disarmed.
    final database = SyncDatabase(
      syncStoreInterceptor == null
          ? storeExecutor
          : storeExecutor.interceptWith(syncStoreInterceptor),
    );
    final identity = await MemberIdentity.generate(
      memberId: memberId,
      signSeed: seed,
      // A distinct KEX seed from the same deterministic source: using one seed
      // for two algorithms is exactly what F8's separate keys forbid.
      kexSeed: seed == null
          ? null
          : Uint8List.fromList([for (final byte in seed) (byte + 0x5A) % 256]),
    );
    final hlc = HlcClock(
      memberIdHex: identity.memberIdHex,
      nowMs: () => clock.nowMs,
    );
    final registry = CollectionRegistry(database);
    final simTimers = timers ?? SimTimers();
    final link = DeviceLink(
      // The clock the socket will run on is chosen here, and travels through
      // the ceremony onto the member session that actually subscribes.
      server.connectAsUser(
        userId,
        signalTimerFactory: simTimers.create,
        keepaliveInterval: keepaliveInterval,
      ),
      timers: simTimers,
      keepaliveInterval: keepaliveInterval,
    );
    // One store per device — N devices means N stores that cannot see each other,
    // which is what makes "this device could not read that epoch" a real claim.
    final workspaceKeys = keyStoreForEpochKeys ?? InMemoryWorkspaceKeyStore();
    final pendingRotations = InMemoryPendingRotationStore();
    final client = SyncClient(
      workspaceId: defaultWorkspaceId(userId),
      userId: userId,
      identity: identity,
      database: database,
      clock: hlc,
      reducer: Reducer(
        database,
        nowMs: () => clock.nowMs,
        workspaceId: defaultWorkspaceId(userId),
        userId: userId,
        strategies: strategies,
      ),
      workspaceKeys: workspaceKeys,
      pullPageLimit: pullPageLimit,
      now: () => clock.asDateTime,
    );
    // The two stores and the production wiring, in the order the cycle allows:
    // the domain store needs the capture seam, and the projector needs the domain
    // store. The seam is the production one — [WorkspaceRoutingOpCapture] — and it
    // is bound below, once the preferences Workspace's client exists. Binding
    // `SyncOpCapture(client)` instead would route a DAO-path preference write into
    // the *GTD* Workspace, whose id derivation nobody there shares; the harness
    // only got away with it because it writes preferences through
    // `PreferencesStore`.
    //
    // All of it before the ceremony below: a real device has its read model
    // attached from construction, so whatever enrolment pulls must project on
    // the way in rather than land in a store nothing is listening to yet.
    final capture = WorkspaceRoutingOpCapture();
    final domain = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    final projector = DomainProjector(registry: registry, domain: domain);
    // The reconciler rides alongside, on the same registry: its rehome pass reads
    // the same reduced state the projector does.
    final reconciler = DomainReconciler(registry: registry, domain: domain);
    client.projector = projector;
    client.reconciler = reconciler;

    // One client per Workspace, over the *same* store, identity and transport.
    // A real device is exactly this: two Workspaces of one User, one set of keys,
    // one credential — and the sync tables are all keyed by workspace id, so a
    // second client is a second scope rather than a second device.
    final workspaceClients = <String, SyncClient>{client.workspaceId: client};
    Future<SyncClient> workspaceClientFactory(String scopedWorkspaceId) async =>
        workspaceClients.putIfAbsent(
          scopedWorkspaceId,
          () => SyncClient(
            workspaceId: scopedWorkspaceId,
            userId: userId,
            identity: identity,
            database: database,
            clock: hlc,
            reducer: Reducer(
              database,
              nowMs: () => clock.nowMs,
              workspaceId: scopedWorkspaceId,
              userId: userId,
              strategies: strategies,
            ),
            transport: link,
            // The one directory, so a Member chained in one Workspace is not a
            // stranger in the other. Real devices share it for the same reason, and
            // the one key store for the same reason again — it is keyed by Workspace.
            directory: client.directory,
            workspaceKeys: workspaceKeys,
            pullPageLimit: pullPageLimit,
            now: () => clock.asDateTime,
          )
            ..projector = projector
            ..reconciler = reconciler,
        );

    await capture.bind(
      gtdClient: client,
      preferencesClient:
          await workspaceClientFactory(userPreferencesWorkspaceId(userId)),
    );

    final keyStore = InMemoryDeviceKeyStore();
    final enrolment = EnrolmentService(
      client: client,
      userTransport: link,
      keyStore: keyStore,
      pendingRotations: pendingRotations,
      workspaceClientFactory: workspaceClientFactory,
      nowMs: () => clock.nowMs,
      passphrasePolicy: passphrasePolicy,
      kdfParameters: kdf,
      kdfFloor: kdf,
      random: random ?? Random(label.codeUnitAt(0)),
    );
    final outcome = passphrase == null
        ? await enrolment.enrolFirstDevice(
            passphrase: chosenPassphrase,
            encryptFromGenesis: encryptFromGenesis,
          )
        : await enrolment.enrolWithPassphrase(
            passphrase,
            encryptFromGenesis: encryptFromGenesis,
          );

    return SimDevice._(
      label: label,
      userId: userId,
      database: database,
      domain: domain,
      identity: identity,
      clock: clock,
      hlc: hlc,
      registry: registry,
      client: client,
      link: link,
      projector: projector,
      reconciler: reconciler,
      keyStore: keyStore,
      workspaceKeys: workspaceKeys,
      pendingRotations: pendingRotations,
      enrolment: enrolment,
      kdfParameters: kdf,
      passphrasePolicy: passphrasePolicy,
      outcome: outcome,
      storeDirectory: storeDirectory,
      workspaceClientFactory: workspaceClientFactory,
      strategies: strategies,
      preferencesWorkspaceClient:
          await workspaceClientFactory(userPreferencesWorkspaceId(userId)),
    );
  }

  final String label;
  final String userId;

  /// The convergence substrate: reduced fields, clocks, tombstones, the log.
  final SyncDatabase database;

  /// The domain read model the projector feeds, and the DAOs write through.
  final GtdDatabase domain;

  final MemberIdentity identity;
  final FakeClock clock;
  final HlcClock hlc;
  final CollectionRegistry registry;
  final SyncClient client;
  final DeviceLink link;
  final DomainProjector projector;

  /// The convergence passes the pull tail drives — the Tag fold and the
  /// dangling-junction rehome.
  final DomainReconciler reconciler;
  final DeviceKeyStore keyStore;

  /// This device's `epoch -> K_{w,epoch}` map, per Workspace. A test asserts on it to
  /// say what this device can and cannot read.
  final WorkspaceKeyStore workspaceKeys;

  /// This device's pending-rotation records, per Workspace. Held so a second
  /// [enrolmentAgainst] service shares the one store the ceremony wrote through.
  final PendingRotationStore pendingRotations;

  final EnrolmentService enrolment;

  /// The costs this device's ceremony ran at, injected as both the parameters
  /// and the floor — kept so [enrolmentAgainst] can build a second service that
  /// reads the same blobs.
  final Argon2idParameters kdfParameters;
  final PassphrasePolicy passphrasePolicy;

  /// What this device's enrolment produced — including the passphrase, which
  /// for the first device is the only copy that will ever exist.
  final EnrolmentOutcome outcome;

  final PreferencesStore preferences;

  /// Where a file-backed device's sync store lives, or null for a memory one.
  final Directory? storeDirectory;

  /// The per-Workspace client the ceremony used, memoised. A test that wants to
  /// drive the preferences Workspace asks for it here rather than building a
  /// second client with its own directory.
  final Future<SyncClient> Function(String workspaceId) workspaceClientFactory;

  /// The merge-strategy registry every [Reducer] on this device is built with —
  /// including the one [reopenSyncStore] builds. A device that reduced under a
  /// custom registry has to keep reducing under it across a restart, or the
  /// restart itself becomes the divergence the test is trying to rule out.
  final MergeStrategyRegistry strategies;

  /// The real [EnrolmentService], with its *recovery* fetch pointed elsewhere.
  ///
  /// Everything else — this device's client, key store, pin and high-water mark —
  /// stays as it is; only the User transport the escrow is read through changes.
  /// That is how "the server rolled the escrow back" and "the server substituted
  /// a blob signed by another Root" are staged against the production recovery
  /// path (`changePassphrase` -> `_recoverRoot`) instead of a test-local copy of
  /// it, without teaching the harness a second network.
  EnrolmentService enrolmentAgainst(UserTransport transport) => EnrolmentService(
        client: client,
        userTransport: transport,
        keyStore: keyStore,
        pendingRotations: pendingRotations,
        workspaceClientFactory: workspaceClientFactory,
        nowMs: () => clock.nowMs,
        passphrasePolicy: passphrasePolicy,
        kdfParameters: kdfParameters,
        kdfFloor: kdfParameters,
      );

  /// This device's client for the User-global preferences Workspace.
  Future<SyncClient> get preferencesClient =>
      workspaceClientFactory(userPreferencesWorkspaceId(userId));

  /// The live sync store — [database] until [reopenSyncStore] replaces it.
  SyncDatabase _syncStore;

  /// The currently-open store, so a test can inspect rows after a
  /// [reopenSyncStore] (where [database] is the closed pre-crash handle).
  SyncDatabase get syncStore => _syncStore;

  SimTimers get timers => link.timers;

  /// Close this device's sync store and open it again over the same file.
  ///
  /// Process death, as far as the store is concerned. The returned client is a
  /// reader over the reopened database: it can inspect quarantine rows and
  /// alarms, which is what "survives restart" has to mean to be worth asserting.
  /// Enrolment is deliberately not re-run — a real relaunch reloads its identity
  /// from the key store rather than registering itself a second time.
  ///
  /// The reopened store is a plain `NativeDatabase`, never the fault injector the
  /// pre-crash store may have carried: "reopen" is a clean process, and the
  /// interrupted write must not fault a second time on recovery.
  ///
  /// [attachTransport] wires this device's live transport onto the reopened
  /// client so a crash-recovery test can *re-pull* the op it was killed applying,
  /// not merely inspect the wreckage. The directory is restored from the applied
  /// control log, the way a real relaunch restores it: the registrations this
  /// device already verified are in that log, which outlives the process, and
  /// the pull cursor outlives it too — so without the restore a reopened client
  /// would never be served those registrations again, and a peer-authored op
  /// would be refused as `member_not_chained_to_root` instead of recovered.
  ///
  /// The reopened client gets its own [DomainProjector] and [DomainReconciler],
  /// over a fresh [CollectionRegistry] bound to `reopened` rather than the
  /// pre-crash [database] the original `registry` closed over — [CollectionRegistry]
  /// holds that binding as a `final` field, so the original instance cannot
  /// simply be reattached (it would read a closed connection). [domain] itself
  /// is untouched: it is memory-backed and independent of the sync store file,
  /// so the same read model keeps accumulating projected rows across the
  /// "restart".
  ///
  /// [restoreChainedMembers] false reproduces the relaunch of a build from
  /// before #980: the directory comes back empty of other devices' keys, so a
  /// peer's change is refused as `member_not_chained_to_root` even though this
  /// device verified that peer's registration before the restart. True — the
  /// default — is what a current build does.
  Future<SyncClient> reopenSyncStore({
    bool attachTransport = false,
    bool restoreChainedMembers = true,
  }) async {
    final directory = storeDirectory;
    if (directory == null) {
      throw StateError('a memory-backed device has no file to reopen');
    }
    await _syncStore.close();
    final reopened = SyncDatabase(NativeDatabase(File('${directory.path}/sync.sqlite')));
    _syncStore = reopened;
    final freshRegistry = CollectionRegistry(reopened);
    final reopenedClient = SyncClient(
      workspaceId: client.workspaceId,
      userId: userId,
      identity: identity,
      database: reopened,
      clock: hlc,
      reducer: Reducer(
        reopened,
        nowMs: () => clock.nowMs,
        workspaceId: client.workspaceId,
        userId: userId,
        strategies: strategies,
      ),
      transport: attachTransport ? link : null,
      workspaceKeys: workspaceKeys,
      now: () => clock.asDateTime,
    )
      ..projector = DomainProjector(registry: freshRegistry, domain: domain)
      ..reconciler = DomainReconciler(registry: freshRegistry, domain: domain);
    if (restoreChainedMembers) {
      await reopenedClient.restoreChainedMembersFromAppliedControlLog();
    }
    return reopenedClient;
  }

  /// The subscription lifecycle, on this device's deterministic hooks: the
  /// harness's timer wheel for backoff and a jitter that always picks the
  /// ceiling, so an asserted schedule is the ladder's, not a sample of it.
  late final SignalListener listener = SignalListener(
    client: client,
    transport: link,
    delay: link.timers.delay,
    random: CeilingJitter(),
  );

  /// The same lifecycle over the preferences Workspace.
  ///
  /// One listener per Workspace, because one socket is per Workspace: a poke on
  /// `/w/{default}/signal` says nothing about the preferences log, and syncing it
  /// on that poke would be reading news out of a channel that carries none.
  SignalListener? _preferencesListener;

  /// Start the subscription for **every** Workspace this device holds.
  ///
  /// What a real device does at launch. A test that only wants the default
  /// Workspace's ladder still uses [listener] directly.
  Future<void> startListeners() async {
    await listener.start();
    _preferencesListener ??= SignalListener(
      client: await preferencesClient,
      transport: link,
      delay: link.timers.delay,
      random: CeilingJitter(),
    );
    await _preferencesListener!.start();
  }

  void goOffline() {
    link.online = false;
    link.dropSignals();
  }

  void goOnline() => link.online = true;

  /// Half-open: the socket survives, and nothing crosses it. Distinguishable
  /// from healthy-idle only because a healthy server keeps sending keepalives.
  void goSilent() => link.silent = true;

  void goAudible() => link.silent = false;

  /// Push, then pull **every Workspace this device holds**, reporting the health
  /// of the default one.
  ///
  /// A device is enrolled into two Workspaces, so syncing one of them is not
  /// syncing the device. The reported health is the default Workspace's because
  /// every health query is workspace-scoped — a merged number would hide which
  /// Workspace is wedged, which is the one thing the indicator has to say.
  ///
  /// There is no directory refresh: a registering control op is its author's op 1,
  /// so the pull hydrates the directory in order by itself.
  Future<SyncHealth> sync() async {
    for (final scopedWorkspaceId in derivableWorkspaceIds(userId)) {
      if (scopedWorkspaceId == client.workspaceId) continue;
      await (await workspaceClientFactory(scopedWorkspaceId)).sync();
    }
    return client.sync();
  }

  /// Sync, tolerating the offline case — for tests that just want everyone as
  /// converged as the network allows.
  Future<void> syncIfOnline() async {
    if (!link.online) return;
    await sync();
  }

  Future<void> close() async {
    await listener.dispose();
    await _preferencesListener?.dispose();
    await domain.close();
    await _syncStore.close();
    storeDirectory?.deleteSync(recursive: true);
  }
}
