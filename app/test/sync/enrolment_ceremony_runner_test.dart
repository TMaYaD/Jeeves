/// The enrolment ceremony as the phone runs it: the real runner, over the real
/// [SyncStack], against the harness's fake server.
///
/// **This is the closest thing to the on-device path that runs in CI**, and it is
/// deliberately not a `SimDevice` test. A `SimDevice` hands every one of its
/// clients the same omnipresent `DeviceLink` at construction, so it can never
/// notice a production stack that fails to propagate the member transport to the
/// preferences Workspace's client — the one place production diverges from the
/// harness. Here the ceremony runs through `SyncStack`'s own factory closure, so
/// that propagation is under test rather than assumed.
///
/// The fake server is contract-tested case-for-case against `backend/app/sync/`,
/// which is what makes assertions about "the escrow landed server-side" evidence
/// about the real routes.
library;

import 'dart:typed_data';

import 'package:drift/drift.dart'
    show ApplyInterceptor, BooleanExpressionOperators, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/screens/enrolment/enrolment_ceremony_runner.dart';
import 'package:jeeves/sync/control_payload.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/enrolment_state.dart';
import 'package:jeeves/sync/envelope.dart'
    show
        OpHeader,
        opClassContent,
        opClassControl,
        parseBody,
        sameBytes,
        signatureLengthBytes,
        splitEnvelope,
        suiteAeadV1,
        suitePlaintextV1;
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/key_wraps.dart';
import 'package:jeeves/sync/recovery_escrow.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_rejection.dart';
import 'package:jeeves/sync/sync_stack.dart';
import 'package:jeeves/sync/sync_transport.dart';
import 'package:jeeves/sync/workspace_key_store.dart';

import 'harness/fake_sync_server.dart';
import 'harness/fault_injecting_store.dart';
import 'harness/reduced_state.dart' show canonicalReducedState;
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart' show simulationStartWallMs;

const String _userId = 'ceremony-user';

/// The entity id a content op this file writes carries.
///
/// A canonical lowercase UUID, because that is the only shape the op payload
/// accepts — the same rule the other codec enforces, so a device never applies
/// an op its peer quarantines.
const String _contentEntityId = '11111111-1111-4111-8111-111111111111';

/// A forged envelope: a content op in the clear at epoch 0, authored by a
/// member nobody has chained, with a signature that verifies against nothing.
///
/// The bytes are well formed enough to be read — a header that parses, a body
/// and a signature of the right lengths — and that is the point: a server has
/// to be able to serve bytes like these, and a client that trusts them without
/// checking who signed them has to be wrong about what its Workspace holds.
Uint8List _forgedPlaintextEnvelope(String workspaceId) {
  final header = OpHeader(
    workspaceId: workspaceId,
    opId: '22222222-2222-4222-8222-222222222222',
    authorMemberId: '33333333-3333-4333-8333-333333333333',
    authorKeyId: Uint8List(8),
    // Far ahead of any chain this device knows, so the refusal is a gap.
    authorSeq: 999,
  ).serialize();
  final body = Uint8List.fromList([1, 2, 3]);
  final signature = Uint8List(signatureLengthBytes);
  return Uint8List.fromList([...header, ...body, ...signature]);
}

/// A [UserTransport] that fails on demand, so the ceremony's crash windows are
/// staged against the production code path rather than described in a comment.
///
/// A decorator over the harness link — the same pattern `SimDevice.enrolmentAgainst`
/// uses — because the ceremony's recovery behaviour is only interesting if
/// everything except the injected fault is the real thing.
class _FaultyUserTransport implements UserTransport {
  _FaultyUserTransport(this._inner);

  final UserTransport _inner;

  /// How many more `POST /members` calls to fail. Counted down rather than
  /// latched, so a resume can succeed where the first attempt did not. Set after
  /// the stack is assembled, which is also when a test knows the Workspace ids.
  int failRegisterMemberTimes = 0;

  /// One-shot: fail the escrow PUT for this Workspace once. Aimed at the
  /// preferences slot, which is written *after* the default slot has been
  /// claimed and Root pinned and *before* the keypairs are stored.
  String? failEscrowPutForWorkspaceId;

  /// One-shot: fail the key-wrap upload for this Workspace once.
  ///
  /// The upload is the last thing the ceremony does in a Workspace, so this is
  /// the fault that stops it *after* the Workspace was claimed and *before* it
  /// held a key — the window a resumed enrolment has to survive.
  String? failKeyWrapsForWorkspaceId;

  /// One-shot: run just before the next key-wrap upload reaches the server, so
  /// a test can put something between the founder's last pull and its upload.
  Future<void> Function()? beforeKeyWraps;

  /// Every Workspace a key-wrap upload was attempted for, in order.
  final List<String> keyWrapUploads = [];

  /// One-shot: serve a forged op at a position this device has already passed.
  ///
  /// The stale-serve path refuses an op the server serves at or below the
  /// `since` a pull asked with, and keeps the bytes in the quarantine.
  String? forgeStaleOpForWorkspaceId;

  @override
  Future<MemberRecord> registerMember({
    required String memberId,
    required Uint8List signPk,
    required Uint8List kexPk,
  }) async {
    if (failRegisterMemberTimes > 0) {
      failRegisterMemberTimes--;
      throw const SyncTransportException(500, 'member registration exploded');
    }
    return _inner.registerMember(memberId: memberId, signPk: signPk, kexPk: kexPk);
  }

  @override
  Future<RecoveryEscrowRecord?> fetchRecoveryEscrow(String workspaceId) =>
      _inner.fetchRecoveryEscrow(workspaceId);

  @override
  Future<RecoveryEscrowRecord> putRecoveryEscrow(
    String workspaceId,
    RecoveryEscrowRecord record,
  ) async {
    if (workspaceId == failEscrowPutForWorkspaceId) {
      failEscrowPutForWorkspaceId = null;
      throw const SyncTransportException(500, 'escrow slot write exploded');
    }
    return _inner.putRecoveryEscrow(workspaceId, record);
  }

  @override
  Future<Uint8List> requestMemberChallenge(String memberId) =>
      _inner.requestMemberChallenge(memberId);

  @override
  Future<SyncTransport> completeMemberChallenge({
    required String memberId,
    required Uint8List nonce,
    required Uint8List signature,
  }) async {
    // The member transport is the only one that carries the key plane, so the
    // key-wrap fault rides on it: everything else the ceremony does is the
    // real thing, over the real transport.
    final transport = await _inner.completeMemberChallenge(
      memberId: memberId,
      nonce: nonce,
      signature: signature,
    );
    return _FaultyKeyWrapTransport(transport, this);
  }
}

/// A [SyncTransport] that fails one key-wrap upload, so the ceremony's
/// key-plane crash window can be staged against the production code path.
///
/// A decorator, because the fault has to be in the transport the ceremony
/// publishes through: everything else — what it decides to publish, and what it
/// does when the upload never lands — has to stay the real thing.
class _FaultyKeyWrapTransport implements SyncTransport {
  _FaultyKeyWrapTransport(this._inner, this._faults);

  final SyncTransport _inner;
  final _FaultyUserTransport _faults;

  @override
  Future<List<KeyWrapRecord>> putKeyWraps(
    String workspaceId, {
    required int epoch,
    required List<MemberKeyWrap> wraps,
    required Uint8List escrowWrap,
    Uint8List? keyWrapDigest,
  }) async {
    _faults.keyWrapUploads.add(workspaceId);
    final before = _faults.beforeKeyWraps;
    _faults.beforeKeyWraps = null;
    await before?.call();
    if (workspaceId == _faults.failKeyWrapsForWorkspaceId) {
      // One-shot, so the resume can publish where the first attempt could not.
      _faults.failKeyWrapsForWorkspaceId = null;
      throw const SyncTransportException(500, 'key wrap upload exploded');
    }
    return _inner.putKeyWraps(
      workspaceId,
      epoch: epoch,
      wraps: wraps,
      escrowWrap: escrowWrap,
      keyWrapDigest: keyWrapDigest,
    );
  }

  @override
  Future<List<OpAppendResult>> postOps(
    String workspaceId,
    List<Uint8List> envelopes,
  ) =>
      _inner.postOps(workspaceId, envelopes);

  @override
  Future<PullPage> pullOps(
    String workspaceId, {
    required int since,
    required int limit,
    bool includeCompacted = false,
  }) async {
    final page = await _inner.pullOps(
      workspaceId,
      since: since,
      limit: limit,
      includeCompacted: includeCompacted,
    );
    final forge = _faults.forgeStaleOpForWorkspaceId;
    if (forge == null || forge != workspaceId) return page;
    // One-shot, so the resume sees it once.
    _faults.forgeStaleOpForWorkspaceId = null;
    // The op is served at a position this device has already passed, so the
    // pull refuses it as a stale serve rather than receiving it.
    return PullPage(
      ops: [
        ...page.ops,
        PulledOp(seq: since, envelope: _forgedPlaintextEnvelope(workspaceId)),
      ],
      hasMore: page.hasMore,
    );
  }

  @override
  Future<List<KeyWrapRecord>> fetchMyKeyWraps(String workspaceId) =>
      _inner.fetchMyKeyWraps(workspaceId);

  @override
  Future<List<EpochKeyRecord>> fetchEpochKeys(String workspaceId) =>
      _inner.fetchEpochKeys(workspaceId);

  @override
  Stream<void> newSeqSignals(String workspaceId) =>
      _inner.newSeqSignals(workspaceId);
}

/// One phone: its own store, its own key store, its own link to the server.
class _CeremonyDevice {
  _CeremonyDevice({
    required this.stack,
    required this.runner,
    required this.link,
    required this.keyStore,
    required this.faults,
    required this.database,
  });

  final SyncStack stack;
  final EnrolmentCeremonyRunner runner;
  final DeviceLink link;
  final InMemoryDeviceKeyStore keyStore;
  final _FaultyUserTransport faults;

  /// The device's own store, so a test can read what the ceremony wrote into
  /// it — the applied control log and the recorded founding choice.
  final SyncDatabase database;
}

void main() {
  late FakeSyncServer server;
  late FakeClock clock;

  setUp(() {
    // Every device here owns its own in-memory store, so there is nothing to
    // race — Drift's warning is about several databases over one executor.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    server = FakeSyncServer();
    clock = FakeClock(simulationStartWallMs);
  });

  /// A device on the shared clock, unless [deviceClock] says otherwise.
  ///
  /// A clock of its own is how a test stages a device whose view of the world
  /// differs from its peers': an op written at the shared clock is beyond the
  /// skew bound of a device an hour behind, so that device refuses it while the
  /// one that wrote it holds it as history.
  Future<_CeremonyDevice> phone({
    FaultInjectingInterceptor? storeFaults,
    FakeClock? deviceClock,
  }) async {
    final database = SyncDatabase(
      storeFaults == null
          ? NativeDatabase.memory()
          : NativeDatabase.memory().interceptWith(storeFaults),
    );
    addTearDown(database.close);
    final keyStore = InMemoryDeviceKeyStore();
    final link = DeviceLink(server.connectAsUser(_userId));
    final faults = _FaultyUserTransport(link);
    // Assembled exactly as `syncStackProvider` assembles it, with the platform
    // parts swapped for the harness's: the store, the key store, the User
    // transport and the clock. Everything between — identity, HLC, the clients,
    // the memoising factory, the `EnrolmentService` — is the production code.
    final stack = await SyncStack.assemble(
      userId: _userId,
      database: database,
      keyStore: keyStore,
      // The epoch keys live in secure storage on a device; in a test they live
      // in memory, because the ceremony reads and writes them and the platform
      // channel they would go through is not there.
      workspaceKeys: InMemoryWorkspaceKeyStore(),
      userTransport: faults,
      nowMs: () => (deviceClock ?? clock).nowMs,
      // Both, so the floor check runs on the production path at a cost a test
      // suite can afford.
      kdfParameters: harnessKdfParameters,
      kdfFloor: harnessKdfParameters,
    );
    return _CeremonyDevice(
      stack: stack,
      runner: StackEnrolmentCeremonyRunner(() async => stack),
      link: link,
      keyStore: keyStore,
      faults: faults,
      database: database,
    );
  }

  /// The control op types one Member authored in one Workspace, read from what
  /// the server stored.
  ///
  /// The server's log is the record of what a Workspace holds, so this is how a
  /// test says "this device is registered exactly once here" — and the only way
  /// that says anything about the *device* rather than about the Workspace.
  List<String> controlTypesAuthoredBy(String workspaceId, String memberId) => [
        for (final op in server.storedOps)
          if (op.workspaceId == workspaceId &&
              op.header?.authorMemberId == memberId &&
              op.header?.opClass == opClassControl)
            ControlPayload.decode(parseBody(splitEnvelope(op.envelope).body))
                .controlType,
      ];

  /// The end state every interrupted-and-resumed enrolment must leave: one
  /// registration and one Grant per Workspace, an empty queue in each, and a
  /// device that reads as enrolled and keeps syncing.
  Future<void> expectEnrolledAndClean(_CeremonyDevice device) async {
    final status = await device.runner.status();
    expect(status.state, EnrolmentState.enrolled);
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      final types =
          controlTypesAuthoredBy(workspaceId, device.stack.identity.memberId);
      expect(
        types.where((type) =>
            type == controlTypeWorkspaceGenesis || type == controlTypeMemberRegister),
        hasLength(1),
        reason: '$workspaceId holds exactly one registration from this device',
      );
      expect(
        types.where((type) => type == controlTypeGrant),
        hasLength(1),
        reason: '$workspaceId holds exactly one Grant from this device',
      );
      final client = workspaceId == device.stack.defaultClient.workspaceId
          ? device.stack.defaultClient
          : await device.stack.workspaceClientFactory(workspaceId);
      expect((await client.health()).pendingOpCount, 0,
          reason: '$workspaceId has an empty queue');
      await client.sync();
    }
  }

  /// The epoch this device holds a key for in a Workspace.
  ///
  /// Read off the one key store both of the device's clients share, so the
  /// answer is the device's and not one Workspace client's.
  Future<int?> epochHeld(_CeremonyDevice device, String workspaceId) =>
      device.stack.defaultClient.workspaceKeys.highestEpochHeld(workspaceId);

  /// The content ops the server stored, in the order it took them.
  List<StoredOp> contentOps() => [
        for (final op in server.storedOps)
          if (op.header?.opClass == opClassContent) op,
      ];

  /// The genesis rows this device applied, per Workspace.
  ///
  /// Read out of the device's own applied control log rather than off the
  /// server: the guard that decides whether this device may key a Workspace
  /// reads *this* log, so the test has to read it too.
  Future<Map<String, AppliedControlRow>> appliedGenesisBy(
    _CeremonyDevice device,
  ) async {
    final rows = await device.database.select(device.database.appliedControlLog).get();
    return {
      for (final row in rows)
        if (row.controlType == controlTypeWorkspaceGenesis) row.workspaceId: row,
    };
  }

  test('a fresh device founds the account and reads back as enrolled', () async {
    final device = await phone();

    expect((await device.runner.status()).state, EnrolmentState.notEnrolled);

    final passphrase = await device.runner.generatePassphrase();
    expect(passphrase.split(' ').length, 6);

    final outcome = await device.runner.found(passphrase);
    expect(outcome.passphrase, passphrase);
    expect(outcome.isFirstDevice, isTrue);
    expect(outcome.escrowVersion, firstEscrowVersion);
    expect(outcome.strength.warning, isNull,
        reason: 'a generated phrase re-estimated must not warn');

    // The escrow landed in **both** slots, which is the state the server needs to
    // verify a control op in either Workspace.
    final user = server.connectAsUser(_userId);
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      final escrow = await user.fetchRecoveryEscrow(workspaceId);
      expect(escrow?.version, firstEscrowVersion, reason: workspaceId);
      expect(escrow?.rootPk, outcome.rootPk, reason: workspaceId);
    }

    final status = await device.runner.status();
    expect(status.state, EnrolmentState.enrolled);
    expect(status.memberId, device.stack.identity.memberId);
    expect(status.escrowVersion, firstEscrowVersion);
    expect(status.rootPkFingerprint, isNotNull);
    // Both Workspaces applied their genesis and the owner Grant. The preferences
    // half is the assertion that fails if the member transport is attached at
    // construction instead of on every factory call: the preferences client is
    // first built at ceremony step 2, before any member credential exists, so a
    // one-shot attach leaves it un-enrolled and step 6's pull throws.
    expect(status.registeredWorkspaceIds, derivableWorkspaceIds(_userId));
    expect(device.stack.defaultClient.isEnrolled, isTrue);
    expect(
      (await device.stack
              .workspaceClientFactory(userPreferencesWorkspaceId(_userId)))
          .isEnrolled,
      isTrue,
    );
  });

  test('escrowExists distinguishes a fresh account from a founded one',
      () async {
    final device = await phone();

    // The question the store cannot answer: this device reads `notEnrolled`
    // either way, and only the account's slot says which door can open.
    expect(await device.runner.escrowExists(), isFalse);
    expect((await device.runner.status()).state, EnrolmentState.notEnrolled);

    await device.runner.found(await device.runner.generatePassphrase());
    expect(await device.runner.escrowExists(), isTrue);

    // And on a *second* device of the same account — the case the join-first
    // presentation exists for: an un-enrolled store over an occupied slot.
    final second = await phone();
    expect((await second.runner.status()).state, EnrolmentState.notEnrolled);
    expect(await second.runner.escrowExists(), isTrue);
  });

  test('an unreachable server makes escrowExists throw rather than answer',
      () async {
    final device = await phone();
    device.link.online = false;

    // Never `false`: reporting "no escrow" offline would send a second device
    // into a founding the account cannot accept.
    await expectLater(
      device.runner.escrowExists(),
      throwsA(isA<SyncTransportException>()),
    );
  });

  test('an enrolled device refuses a second founding, and writes nothing',
      () async {
    final device = await phone();
    await device.runner.found(await device.runner.generatePassphrase());
    final opsAfterFounding = server.storedOps.length;

    await expectLater(
      device.runner.found('unrelated passphrase words here now please'),
      throwsA(isA<EnrolmentCeremonyRefusal>()),
    );

    expect(server.storedOps.length, opsAfterFounding);
    final user = server.connectAsUser(_userId);
    expect(
      (await user.fetchRecoveryEscrow(defaultWorkspaceId(_userId)))?.version,
      firstEscrowVersion,
    );
    expect((await device.runner.status()).state, EnrolmentState.enrolled);
  });

  test('a server that never answered leaves the device un-enrolled', () async {
    final device = await phone();
    device.link.online = false;

    await expectLater(
      device.runner.found(await device.runner.generatePassphrase()),
      throwsA(
        isA<SyncTransportException>()
            .having((error) => error.isUnreachable, 'isUnreachable', isTrue),
      ),
    );

    expect(await device.keyStore.read(defaultWorkspaceId(_userId)), isNull);
    expect(await device.stack.defaultClient.pinnedRootPk(), isNull);
    expect((await device.runner.status()).state, EnrolmentState.notEnrolled);
    expect(server.storedOps, isEmpty);
  });

  test('a ceremony that died after registering resumes on the same passphrase',
      () async {
    final device = await phone();
    device.faults.failRegisterMemberTimes = 1;
    final passphrase = await device.runner.generatePassphrase();

    await expectLater(
      device.runner.found(passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    // Keys were stored (step 3) before `POST /members` (step 4) failed, and no
    // Workspace was founded — half-founded, and named as such.
    final interrupted = await device.runner.status();
    expect(interrupted.state, EnrolmentState.foundingIncomplete);
    expect(interrupted.memberId, device.stack.identity.memberId);
    expect(interrupted.registeredWorkspaceIds, isEmpty);
    expect(interrupted.escrowVersion, firstEscrowVersion);

    // Founding again cannot help — the escrow is already claimed — so the
    // surface refuses it and points at the passphrase instead.
    await expectLater(
      device.runner.found(passphrase),
      throwsA(isA<EnrolmentCeremonyRefusal>()),
    );

    final resumed = await device.runner.resume(passphrase);
    expect(resumed.isFirstDevice, isFalse);
    expect(resumed.escrowVersion, firstEscrowVersion);

    final status = await device.runner.status();
    expect(status.state, EnrolmentState.enrolled);
    expect(status.memberId, device.stack.identity.memberId);
    expect(status.registeredWorkspaceIds, derivableWorkspaceIds(_userId));
  });

  test('a crash before the keys were stored still reads as half-founded',
      () async {
    final device = await phone();
    // The preferences slot is written after the default slot's PUT and pin and
    // before `keyStore.write`, so failing it stages the pre-keys window exactly.
    device.faults.failEscrowPutForWorkspaceId = userPreferencesWorkspaceId(_userId);
    final passphrase = await device.runner.generatePassphrase();

    await expectLater(
      device.runner.found(passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    // No keys at all, and yet the account's escrow is claimed. Reading this as
    // "not enrolled" would offer a founding button whose only possible answer is
    // `escrow_version_regression` for ever.
    expect(await device.keyStore.read(defaultWorkspaceId(_userId)), isNull);
    final interrupted = await device.runner.status();
    expect(interrupted.state, EnrolmentState.foundingIncomplete);
    expect(interrupted.memberId, isNull);
    expect(interrupted.rootPkFingerprint, isNotNull);

    final resumed = await device.runner.resume(passphrase);
    expect(resumed.escrowVersion, firstEscrowVersion);
    final status = await device.runner.status();
    expect(status.state, EnrolmentState.enrolled);
    expect(status.registeredWorkspaceIds, derivableWorkspaceIds(_userId));
  });

  test('founding against an account that already has an escrow is typed',
      () async {
    final founder = await phone();
    await founder.runner.found(await founder.runner.generatePassphrase());

    final second = await phone();
    expect((await second.runner.status()).state, EnrolmentState.notEnrolled);

    // The refusal is the *signature* one, not the version one: the second phone
    // minted its own Root, and the server checks the record against the `root_pk`
    // already in the slot before it looks at versions. Both codes classify as
    // "already founded" for exactly that reason.
    Object? refusal;
    try {
      await second.runner.found(await second.runner.generatePassphrase());
    } catch (error) {
      refusal = error;
    }
    expect(refusal, isA<SyncTransportException>());
    expect((refusal! as SyncTransportException).code, badEscrowSignatureCode);
    expect(
      classifyEnrolmentCeremonyFailure(refusal),
      EnrolmentCeremonyFailure.escrowAlreadyExists,
    );
    expect(
      classifyEnrolmentCeremonyFailure(
        const SyncTransportException(409, 'conflict',
            code: escrowVersionRegressionCode),
      ),
      EnrolmentCeremonyFailure.escrowAlreadyExists,
    );
    expect((await second.runner.status()).state, EnrolmentState.notEnrolled,
        reason: 'a refused PUT pins nothing, so a passphrase-resume is still open');
  });

  test('a second phone enrols on the passphrase alone', () async {
    final founder = await phone();
    final passphrase = await founder.runner.generatePassphrase();
    await founder.runner.found(passphrase);

    final second = await phone();
    final outcome = await second.runner.resume(passphrase);

    expect(outcome.isFirstDevice, isFalse);
    final status = await second.runner.status();
    expect(status.state, EnrolmentState.enrolled);
    expect(status.memberId, second.stack.identity.memberId);
    expect(status.memberId, isNot(founder.stack.identity.memberId));
    expect(status.registeredWorkspaceIds, derivableWorkspaceIds(_userId));
  });

  // --- Resuming an interrupted enrolment -------------------------------------
  //
  // An enrolment that stops half-way is resumed by entering the passphrase
  // again, and the resume runs the whole ceremony again. What the resume must
  // not do is register the device a second time: the Workspace it already
  // registered in refuses the second registration (a registration is the
  // author's op 1), and the refusal wedges the device's send queue for good.

  test('a founding device interrupted between its Workspaces resumes once',
      () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();

    // The pull is the first thing the ceremony does in a Workspace, so failing
    // the preferences pull stops the ceremony between the two.
    device.link.failNextPullForWorkspaceId = userPreferencesWorkspaceId(_userId);

    await expectLater(
      device.runner.found(passphrase),
      throwsA(isA<SyncTransportException>()
          .having((error) => error.isUnreachable, 'isUnreachable', isTrue)),
    );

    // The default Workspace was registered before the interruption; the
    // preferences one was not.
    final interrupted = await device.runner.status();
    expect(interrupted.state, EnrolmentState.foundingIncomplete);
    expect(interrupted.registeredWorkspaceIds, [defaultWorkspaceId(_userId)]);

    await device.runner.resume(passphrase);

    await expectEnrolledAndClean(device);
  });

  test('a joining device interrupted between its Workspaces resumes once',
      () async {
    final founder = await phone();
    final passphrase = await founder.runner.generatePassphrase();
    await founder.runner.found(passphrase);

    final second = await phone();
    second.link.failNextPullForWorkspaceId = userPreferencesWorkspaceId(_userId);

    await expectLater(
      second.runner.resume(passphrase),
      throwsA(isA<SyncTransportException>()
          .having((error) => error.isUnreachable, 'isUnreachable', isTrue)),
    );

    final interrupted = await second.runner.status();
    expect(interrupted.state, EnrolmentState.foundingIncomplete);
    expect(interrupted.registeredWorkspaceIds, [defaultWorkspaceId(_userId)]);

    await second.runner.resume(passphrase);

    await expectEnrolledAndClean(second);
  });

  test('a registration the server took and the device never heard of is not '
      'repeated by the founding device', () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();

    // The server takes the batch; the response never arrives.
    device.link.dropPostResponse = true;

    await expectLater(
      device.runner.found(passphrase),
      throwsA(isA<SyncTransportException>()
          .having((error) => error.isUnreachable, 'isUnreachable', isTrue)),
    );

    await device.runner.resume(passphrase);

    await expectEnrolledAndClean(device);
  });

  test('a registration the server took and the device never heard of is not '
      'repeated by a joining device', () async {
    final founder = await phone();
    final passphrase = await founder.runner.generatePassphrase();
    await founder.runner.found(passphrase);

    final second = await phone();
    second.link.dropPostResponse = true;

    await expectLater(
      second.runner.resume(passphrase),
      throwsA(isA<SyncTransportException>()
          .having((error) => error.isUnreachable, 'isUnreachable', isTrue)),
    );

    await second.runner.resume(passphrase);

    await expectEnrolledAndClean(second);
  });

  test('a registration that never left the device is authored once', () async {
    final founder = await phone();
    final passphrase = await founder.runner.generatePassphrase();
    await founder.runner.found(passphrase);

    final second = await phone();
    // The default Workspace, so the interruption is before this device has
    // registered anywhere at all.
    second.link.failNextPostForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      second.runner.resume(passphrase),
      throwsA(isA<SyncTransportException>()
          .having((error) => error.isUnreachable, 'isUnreachable', isTrue)),
    );

    // The server never saw this device at all.
    expect(
      controlTypesAuthoredBy(
          defaultWorkspaceId(_userId), second.stack.identity.memberId),
      isEmpty,
    );

    await second.runner.resume(passphrase);

    await expectEnrolledAndClean(second);
  });

  test('a founding device whose registration never left the device founds it '
      'once', () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();
    device.link.failNextPostForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      device.runner.found(passphrase),
      throwsA(isA<SyncTransportException>()
          .having((error) => error.isUnreachable, 'isUnreachable', isTrue)),
    );

    expect(
      controlTypesAuthoredBy(
          defaultWorkspaceId(_userId), device.stack.identity.memberId),
      isEmpty,
    );

    await device.runner.resume(passphrase);

    await expectEnrolledAndClean(device);
  });

  test('a joining device stopped before its last registration left the device '
      'reads as unfinished, and resumes', () async {
    final founder = await phone();
    final passphrase = await founder.runner.generatePassphrase();
    await founder.runner.found(passphrase);

    final second = await phone();
    // The preferences Workspace is the last one the ceremony claims, so this
    // stops the joining device after it pulled it and before its registration
    // there reached the server.
    final prefs = userPreferencesWorkspaceId(_userId);
    second.link.failNextPostForWorkspaceId = prefs;

    await expectLater(
      second.runner.resume(passphrase),
      throwsA(isA<SyncTransportException>()
          .having((error) => error.isUnreachable, 'isUnreachable', isTrue)),
    );

    // The server never saw this device in the last Workspace.
    expect(
      controlTypesAuthoredBy(prefs, second.stack.identity.memberId),
      isEmpty,
    );

    // The device reads as unfinished, and names the one Workspace it is in.
    final interrupted = await second.runner.status();
    expect(interrupted.state, EnrolmentState.foundingIncomplete);
    expect(interrupted.registeredWorkspaceIds, [defaultWorkspaceId(_userId)]);

    await second.runner.resume(passphrase);

    await expectEnrolledAndClean(second);
  });

  test('a joining device whose last registration the server took unheard '
      'reads as unfinished, and resumes', () async {
    final founder = await phone();
    final passphrase = await founder.runner.generatePassphrase();
    await founder.runner.found(passphrase);

    final second = await phone();
    final prefs = userPreferencesWorkspaceId(_userId);
    second.link.dropNextPostResponseForWorkspaceId = prefs;

    await expectLater(
      second.runner.resume(passphrase),
      throwsA(isA<SyncTransportException>()
          .having((error) => error.isUnreachable, 'isUnreachable', isTrue)),
    );

    // The server took the registration; the device never heard it say so.
    expect(
      controlTypesAuthoredBy(prefs, second.stack.identity.memberId)
          .where((type) => type == controlTypeMemberRegister),
      hasLength(1),
    );

    // The device still reads as unfinished: it never applied the registration
    // it posted, so its applied control log does not hold it.
    final interrupted = await second.runner.status();
    expect(interrupted.state, EnrolmentState.foundingIncomplete);
    expect(interrupted.registeredWorkspaceIds, [defaultWorkspaceId(_userId)]);

    await second.runner.resume(passphrase);

    await expectEnrolledAndClean(second);
  });

  // --- A founding that keeps its choice to encrypt when it is resumed -------
  //
  // The choice to encrypt from the start is a decision, and a decision the
  // user made has to survive the ceremony being interrupted. It used not to:
  // the choice was a function argument, so a resumed enrolment — which runs the
  // ceremony again, with no argument to carry it — founded its Workspaces
  // unencrypted whatever the first attempt had asked for.

  test('an encrypted founding stopped before its default Workspace is keyed '
      'resumes encrypted', () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();

    // The key-wrap upload is the last thing the ceremony does in a Workspace,
    // so failing it stops the founding after the default Workspace was claimed
    // and before it held a key.
    device.faults.failKeyWrapsForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      device.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // The device is registered in the default Workspace and holds no key for
    // it. The ceremony is unfinished, and the passphrase is the way back into
    // it.
    expect((await device.runner.status()).state, EnrolmentState.foundingIncomplete);
    expect(await epochHeld(device, defaultWorkspaceId(_userId)), isNull);

    await device.runner.resume(passphrase);

    final status = await device.runner.status();
    expect(status.state, EnrolmentState.enrolled);
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      expect(await epochHeld(device, workspaceId), 0,
          reason: '$workspaceId was keyed at epoch 0 by the resumed ceremony');
      expect(server.keyedEpochs(workspaceId), [0],
          reason: '$workspaceId holds an epoch-0 wrap set');
      expect(server.keyWrapRecipients(workspaceId, 0),
          contains(device.stack.identity.memberId),
          reason: '$workspaceId wrapped this device');
    }
    await expectEnrolledAndClean(device);
  });

  test('an encrypted founding stopped before its default Workspace is keyed '
      'encrypts its content from the first op after the resume', () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();
    device.faults.failKeyWrapsForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      device.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );
    await device.runner.resume(passphrase);

    // The point of the whole change: a content op written after the resume
    // reaches the server encrypted, at epoch 0.
    await device.stack.defaultClient.capture(
      collection: 'todo',
      entityId: _contentEntityId,
      fields: {'title': 'a marker that must not travel in the clear'},
    );
    await device.stack.defaultClient.sync();

    final content = contentOps();
    expect(content, hasLength(1));
    expect(content.single.header!.suite, suiteAeadV1);
    expect(content.single.header!.keyEpoch, 0);
  });

  test('a founding without encryption stopped before its preferences '
      'Workspace is claimed resumes unencrypted', () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();

    // A founding that asked for no encryption never uploads a wrap set, so the
    // key-plane fault cannot stop it. The pull is what stops it instead, after
    // the default Workspace was claimed and before the preferences one was.
    device.link.failNextPullForWorkspaceId = userPreferencesWorkspaceId(_userId);

    await expectLater(
      device.stack.enrolment.enrolFirstDevice(passphrase: passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    expect((await device.runner.status()).state, EnrolmentState.foundingIncomplete);
    expect(await epochHeld(device, defaultWorkspaceId(_userId)), isNull);

    await device.runner.resume(passphrase);

    expect((await device.runner.status()).state, EnrolmentState.enrolled);
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      expect(await epochHeld(device, workspaceId), isNull,
          reason: '$workspaceId holds no epoch key');
      expect(server.keyedEpochs(workspaceId), isEmpty,
          reason: '$workspaceId holds no wrap set');
    }

    // And a content op after the resume travels in the clear, because the
    // account was founded without encryption.
    await device.stack.defaultClient.capture(
      collection: 'todo',
      entityId: _contentEntityId,
      fields: {'title': 'a marker that travels in the clear'},
    );
    await device.stack.defaultClient.sync();

    final content = contentOps();
    expect(content, hasLength(1));
    expect(content.single.header!.suite, suitePlaintextV1);
  });

  test('an encrypted founding stopped before its preferences Workspace is keyed '
      'resumes encrypted', () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();

    // The last Workspace this ceremony keys, so the fault lands after the
    // default one was keyed and after the preferences one was claimed.
    device.faults.failKeyWrapsForWorkspaceId = userPreferencesWorkspaceId(_userId);

    await expectLater(
      device.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // Registered in both Workspaces and keyed in one — and still unfinished,
    // because the preferences Workspace's key plane never finished (#993). The
    // device looks enrolled to anything that only asks about registrations.
    expect((await device.runner.status()).state, EnrolmentState.foundingIncomplete);
    expect(await epochHeld(device, defaultWorkspaceId(_userId)), 0,
        reason: 'the default Workspace was keyed before the fault fired');
    expect(await epochHeld(device, userPreferencesWorkspaceId(_userId)), isNull);

    await device.runner.resume(passphrase);

    expect((await device.runner.status()).state, EnrolmentState.enrolled);
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      expect(await epochHeld(device, workspaceId), 0,
          reason: '$workspaceId was keyed at epoch 0 by the resumed ceremony');
      expect(server.keyedEpochs(workspaceId), [0],
          reason: '$workspaceId holds an epoch-0 wrap set');
    }
    await expectEnrolledAndClean(device);
  });

  test('a founding choice recorded for a Root nobody escrowed is ignored',
      () async {
    final first = await phone();
    final passphrase = await first.runner.generatePassphrase();

    // The founding dies before its escrow lands, so the choice it recorded
    // names a Root the server never saw.
    first.faults.failEscrowPutForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // Another device founds the account instead, without encryption, under the
    // same passphrase — so the first device can enrol against it.
    final second = await phone();
    await second.runner.found(passphrase);

    // The choice the first device recorded says nothing about the account that
    // now exists: it names a Root the escrow does not carry.
    final recorded = await first.database
        .select(first.database.foundingIntents)
        .get();
    expect(recorded, hasLength(1));
    expect(recorded.single.encryptFromGenesis, isTrue,
        reason: 'the first device did ask for encryption');
    final escrow = await server
        .connectAsUser(_userId)
        .fetchRecoveryEscrow(defaultWorkspaceId(_userId));
    expect(sameBytes(recorded.single.rootPk, escrow!.rootPk), isFalse,
        reason: 'the recorded Root is not the Root the escrow carries');

    // And the first device enrols against the account that exists, unencrypted.
    await first.runner.resume(passphrase);

    expect((await first.runner.status()).state, EnrolmentState.enrolled);
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      expect(await epochHeld(first, workspaceId), isNull,
          reason: '$workspaceId holds no epoch key');
      expect(server.keyedEpochs(workspaceId), isEmpty,
          reason: '$workspaceId holds no wrap set');
    }
  });

  test('a choice recorded for a Root nobody escrowed does not key a Workspace '
      'this device found', () async {
    final first = await phone();
    final passphrase = await first.runner.generatePassphrase();

    // The founding dies before its escrow lands, so the choice it recorded
    // names a Root the server never saw.
    first.faults.failEscrowPutForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // Another device founds the account instead, without encryption, and is
    // stopped after the default Workspace and before the preferences one — so
    // the preferences Workspace is left unclaimed for whoever comes next.
    final second = await phone();
    second.link.failNextPullForWorkspaceId = userPreferencesWorkspaceId(_userId);

    await expectLater(
      second.runner.found(passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    // The first device's choice is still in its own store, and it names a
    // Root the escrow does not carry: it was about a founding that never
    // happened, so it says nothing about the account that now exists.
    final recorded = await first.database
        .select(first.database.foundingIntents)
        .get();
    expect(recorded, hasLength(1));
    expect(recorded.single.encryptFromGenesis, isTrue,
        reason: 'the first device did ask for encryption');
    final escrow = await server
        .connectAsUser(_userId)
        .fetchRecoveryEscrow(defaultWorkspaceId(_userId));
    expect(sameBytes(recorded.single.rootPk, escrow!.rootPk), isFalse,
        reason: 'the recorded Root is not the Root the escrow carries');

    await first.runner.resume(passphrase);

    expect((await first.runner.status()).state, EnrolmentState.enrolled,
        reason: 'the first device is enrolled against the account that exists');

    // This device founds the preferences Workspace, because the other device
    // never claimed it. And it must not key it: the choice it recorded was
    // about a founding that never happened, and the account it is now in was
    // founded without encryption.
    final prefs = userPreferencesWorkspaceId(_userId);
    expect(
      controlTypesAuthoredBy(prefs, first.stack.identity.memberId),
      contains(controlTypeWorkspaceGenesis),
      reason: 'this device founds the preferences Workspace',
    );
    expect(await epochHeld(first, prefs), isNull,
        reason: 'the preferences Workspace holds no epoch key');
    expect(server.keyedEpochs(prefs), isEmpty,
        reason: 'the preferences Workspace holds no wrap set');
  });

  test('a resumed founding does not key a Workspace another device founded',
      () async {
    final first = await phone();
    final passphrase = await first.runner.generatePassphrase();

    // The pull is the first thing the ceremony does in a Workspace, so failing
    // the preferences one stops this founding after the default Workspace was
    // founded and keyed, and before the preferences one was claimed.
    first.link.failNextPullForWorkspaceId = userPreferencesWorkspaceId(_userId);

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    expect(await epochHeld(first, defaultWorkspaceId(_userId)), 0,
        reason: 'the default Workspace was keyed before the fault fired');
    expect(server.keyedEpochs(defaultWorkspaceId(_userId)), [0]);

    // The Root the escrow carries is the Root this device recorded, so its own
    // choice is the one it resumes with.
    final recorded = await first.database
        .select(first.database.foundingIntents)
        .get();
    expect(recorded, hasLength(1));
    expect(recorded.single.encryptFromGenesis, isTrue);
    final escrow = await server
        .connectAsUser(_userId)
        .fetchRecoveryEscrow(defaultWorkspaceId(_userId));
    expect(sameBytes(recorded.single.rootPk, escrow!.rootPk), isTrue,
        reason: 'the recorded Root is the Root the escrow carries');

    // Another device enrols on the passphrase, and founds the preferences
    // Workspace that nobody had claimed — without encryption, because it
    // recorded no choice of its own.
    final second = await phone();
    await second.runner.resume(passphrase);

    final prefs = userPreferencesWorkspaceId(_userId);
    expect(
      controlTypesAuthoredBy(prefs, second.stack.identity.memberId),
      contains(controlTypeWorkspaceGenesis),
      reason: 'the second device founds the preferences Workspace',
    );
    expect(server.keyedEpochs(prefs), isEmpty,
        reason: 'the second device founded it without encryption');

    // The first device resumes, and its own choice is honoured — the Root the
    // escrow carries is the Root it recorded, so the choice is read back. The
    // preferences Workspace belongs to the other device, though, and only the
    // device that founded a Workspace may key it: keying it here would
    // encrypt a Workspace the user never asked to have a key, and publish a
    // key that was then the only one able to read the history the founder had
    // already written in the clear.
    await first.runner.resume(passphrase);

    expect((await first.runner.status()).state, EnrolmentState.enrolled);
    expect(await epochHeld(first, prefs), isNull,
        reason: 'this device holds no key for the preferences Workspace');
    expect(server.keyedEpochs(prefs), isEmpty,
        reason: 'the preferences Workspace holds no wrap set');
  });

  test('the genesis this device applied is authored by this device', () async {
    final device = await phone();
    await device.stack.enrolment.enrolFirstDevice(
      passphrase: await device.runner.generatePassphrase(),
      encryptFromGenesis: true,
    );

    // The guard that decides whether this device may key a Workspace reads
    // the applied control log, so the row it reads has to carry this device's
    // member id: the Root signs the genesis, but the Member authors the op.
    final genesis = await appliedGenesisBy(device);
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      expect(genesis[workspaceId], isNotNull,
          reason: '$workspaceId applied a genesis');
      expect(genesis[workspaceId]!.authorMemberId,
          device.stack.identity.memberId,
          reason: '$workspaceId\'s genesis is authored by this device');
    }
  });

  test('a founding whose first key is refused for content that landed after its '
      'last pull finishes unencrypted', () async {
    final first = await phone();
    final passphrase = await first.runner.generatePassphrase();
    final defaultId = defaultWorkspaceId(_userId);
    final second = await phone();
    first.faults.beforeKeyWraps = () async {
      // B joins the default Workspace and stops before the preferences one.
      second.link.failNextPullForWorkspaceId =
          userPreferencesWorkspaceId(_userId);
      await expectLater(
        second.runner.resume(passphrase),
        throwsA(isA<SyncTransportException>()),
      );
      await second.stack.defaultClient.capture(
        collection: 'todo',
        entityId: _contentEntityId,
        fields: {'title': 'written while the founder was keying'},
      );
      await second.stack.defaultClient.sync();
    };

    await first.stack.enrolment.enrolFirstDevice(
      passphrase: passphrase,
      encryptFromGenesis: true,
    );

    expect((await first.runner.status()).state, EnrolmentState.enrolled);
    expect(contentOps().single.header!.suite, suitePlaintextV1);
    expect(server.keyedEpochs(defaultId), isEmpty);
    expect(await epochHeld(first, defaultId), isNull);
    expect(server.keyedEpochs(userPreferencesWorkspaceId(_userId)), [0]);
    expect(first.faults.keyWrapUploads.where((id) => id == defaultId),
        hasLength(1),
        reason: 'the refused mint is not retried');

    await first.stack.defaultClient.sync();
    expect(await canonicalReducedState(first.database),
        contains(_contentEntityId));

    final third = await phone();
    await third.runner.resume(passphrase);
    await third.stack.defaultClient.sync();
    expect(await canonicalReducedState(third.database),
        contains(_contentEntityId));
  });

  test('any other refusal of the key-wrap upload still fails the enrolment',
      () async {
    final first = await phone();
    first.faults.beforeKeyWraps = () async => throw const SyncTransportException(
          409,
          'another refusal',
          code: 'keywrap_already_written',
        );

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: await first.runner.generatePassphrase(),
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );
    expect((await first.runner.status()).state,
        isNot(EnrolmentState.enrolled));
  });

  test('a resumed founding does not key a Workspace that already holds content '
      'at epoch 0', () async {
    final first = await phone();
    final passphrase = await first.runner.generatePassphrase();

    // The key-wrap upload is the last thing the ceremony does in a Workspace,
    // so failing it stops the founding after the default Workspace was claimed
    // and before it held a key.
    first.faults.failKeyWrapsForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // Another device enrols on the passphrase and joins the default Workspace
    // — which nobody has keyed — and is stopped before it claims the
    // preferences one, so the founder still has a Workspace of its own to
    // find.
    final second = await phone();
    second.link.failNextPullForWorkspaceId = userPreferencesWorkspaceId(_userId);
    await expectLater(
      second.runner.resume(passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    // The second device writes to the default Workspace. Nothing holds a key
    // for it, so what it writes travels in the clear at epoch 0.
    await second.stack.defaultClient.capture(
      collection: 'todo',
      entityId: _contentEntityId,
      fields: {'title': 'written while the founder was away'},
    );
    await second.stack.defaultClient.sync();

    final content = contentOps();
    expect(content, hasLength(1));
    expect(content.single.header!.suite, suitePlaintextV1);
    expect(content.single.header!.keyEpoch, 0);

    // The founder resumes. Its own choice is honoured — the Root the escrow
    // carries is the Root it recorded — and the preferences Workspace, which
    // nobody else claimed, is its own to found and to key.
    await first.runner.resume(passphrase);

    expect((await first.runner.status()).state, EnrolmentState.enrolled);

    // The preferences Workspace is keyed at epoch 0: the choice was read back
    // and honoured. Without that, the next assertion would hold for the wrong
    // reason — a Workspace that is not keyed because the choice was lost
    // looks exactly like one that is not keyed because of the guard below.
    final prefs = userPreferencesWorkspaceId(_userId);
    expect(await epochHeld(first, prefs), 0,
        reason: 'the preferences Workspace was empty, so it was keyed');
    expect(server.keyedEpochs(prefs), [0]);

    // The default Workspace is not. Epoch 0 is not empty: the content above is
    // already there, in the clear, and keying epoch 0 over it would make it
    // unreadable — a device holding the key refuses a `plaintext_v1` op at a
    // keyed epoch, so the history would be quarantined exactly when the
    // Workspace became encrypted.
    expect(await epochHeld(first, defaultWorkspaceId(_userId)), isNull,
        reason: 'a Workspace with content at epoch 0 is not keyed over it');
    expect(server.keyedEpochs(defaultWorkspaceId(_userId)), isEmpty,
        reason: 'the Workspace holds no wrap set');

    // And the content is still readable to the founder that pulled it.
    final state = await canonicalReducedState(first.database);
    expect(state, contains(_contentEntityId),
        reason: 'the founder still holds the content it pulled');
  });

  test('a resumed founding does not key a Workspace whose content this device '
      'refused', () async {
    // The founder's clock runs an hour behind the others'. That is what makes
    // a refusal here a fact about *this device* rather than about the op: the
    // op is written at the shared clock, so it is beyond this device's skew
    // bound — and applied history on the device that wrote it.
    final first = await phone(deviceClock: FakeClock(clock.nowMs - 3600000));
    final passphrase = await first.runner.generatePassphrase();

    // The founder stops after its default Workspace was claimed and before it
    // held a key — the window a resumed enrolment has to survive.
    first.faults.failKeyWrapsForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // Another device enrols on the passphrase, joins the default Workspace —
    // which nobody has keyed — and is stopped before it claims the preferences
    // one, so the founder still has a Workspace of its own to find.
    final second = await phone();
    second.link.failNextPullForWorkspaceId = userPreferencesWorkspaceId(_userId);
    await expectLater(
      second.runner.resume(passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    // The second device writes to the default Workspace. Nothing holds a key
    // for it, so what it writes travels in the clear at epoch 0.
    await second.stack.defaultClient.capture(
      collection: 'todo',
      entityId: _contentEntityId,
      fields: {'title': 'written while the founder was away'},
    );
    await second.stack.defaultClient.sync();

    final content = contentOps();
    expect(content, hasLength(1));
    expect(content.single.header!.suite, suitePlaintextV1);
    expect(content.single.header!.keyEpoch, 0);

    // And it is applied history on the device that wrote it: the refusal this
    // test stages is this device's answer to it, not a fact about the bytes.
    expect(
      await canonicalReducedState(second.database),
      contains(_contentEntityId),
      reason: 'the device that wrote it holds it as history',
    );

    // The founder resumes and pulls the op. Its clock is behind, so it
    // refuses it rather than applying it.
    await first.runner.resume(passphrase);

    final logged = await (first.database.select(first.database.opLog)
          ..where((row) => row.workspaceId.equals(defaultWorkspaceId(_userId))))
        .get();
    final refused = [
      for (final row in logged)
        if (row.refusedReason != null) row,
    ];
    expect(refused, hasLength(1),
        reason: 'the founder logged the one op it could not apply');
    expect(refused.single.refusedReason,
        SyncRejectionReason.hlcInTheFuture.code,
        reason: 'the op was beyond this device\'s skew bound');
    expect(refused.single.appliedAt, isNull,
        reason: 'an op this device refused is not history it holds');
    expect(sameBytes(refused.single.envelope, content.single.envelope), isTrue,
        reason: 'the refused op is the content op, byte for byte');

    expect((await first.runner.status()).state, EnrolmentState.enrolled);

    // The preferences Workspace is keyed at epoch 0: the recorded choice was
    // read back and honoured. Without that, the next assertion would hold for
    // the wrong reason — a Workspace that is not keyed because the choice was
    // lost looks exactly like one that is not keyed because of the guard.
    final prefs = userPreferencesWorkspaceId(_userId);
    expect(await epochHeld(first, prefs), 0,
        reason: 'the preferences Workspace was empty, so it was keyed');
    expect(server.keyedEpochs(prefs), [0]);

    // The default Workspace is not. The content op is in its log, refused by
    // this device — and it is applied history on the device that wrote it, so
    // keying epoch 0 over it would make it unreadable exactly when the
    // Workspace became encrypted.
    expect(await epochHeld(first, defaultWorkspaceId(_userId)), isNull,
        reason: 'a Workspace whose content this device refused is not keyed '
            'over it');
    expect(server.keyedEpochs(defaultWorkspaceId(_userId)), isEmpty,
        reason: 'the Workspace holds no wrap set');
  });

  test('a resumed founding does not key a Workspace whose content is held in '
      'quarantine', () async {
    final first = await phone();
    final passphrase = await first.runner.generatePassphrase();

    // The key-wrap upload is the last thing the ceremony does in a Workspace,
    // so failing it stops the founding after the default Workspace was claimed
    // and before it held a key.
    first.faults.failKeyWrapsForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // Another device enrols on the passphrase and joins the default Workspace
    // — which nobody has keyed — and is stopped before it claims the
    // preferences one, so the founder still has a Workspace of its own to
    // find.
    final second = await phone();
    second.link.failNextPullForWorkspaceId = userPreferencesWorkspaceId(_userId);
    await expectLater(
      second.runner.resume(passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    // The second device writes to the default Workspace. Nothing holds a key
    // for it, so what it writes travels in the clear at epoch 0.
    await second.stack.defaultClient.capture(
      collection: 'todo',
      entityId: _contentEntityId,
      fields: {'title': 'written while the founder was away'},
    );
    await second.stack.defaultClient.sync();

    final content = contentOps();
    expect(content, hasLength(1));
    expect(content.single.header!.suite, suitePlaintextV1);
    expect(content.single.header!.keyEpoch, 0);

    // The server withholds the op the content op chains to. The founder's pull
    // therefore brings it the content op without the predecessor that op
    // names, and it refuses it as an `author_chain_gap` — which quarantines
    // the envelope and writes **no op-log row**, so the content sits in
    // neither the log nor the queue the mint guard reads.
    final peerId = second.stack.identity.memberId;
    final predecessor = server.storedOps.firstWhere(
      (op) =>
          op.workspaceId == defaultWorkspaceId(_userId) &&
          op.header?.authorMemberId == peerId &&
          op.header?.authorSeq == content.single.header!.authorSeq - 1,
    );
    server.omitSeqs.add(predecessor.seq);

    // The founder resumes. Its own choice is honoured — the Root the escrow
    // carries is the Root it recorded — and the preferences Workspace, which
    // nobody else claimed, is its own to found and to key.
    await first.runner.resume(passphrase);

    // The content op is held in quarantine, and nowhere else: a gap refusal
    // never reaches the op log.
    final quarantined = await (first.database.select(first.database.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(defaultWorkspaceId(_userId))))
        .get();
    final held = [
      for (final row in quarantined)
        if (sameBytes(row.envelope, content.single.envelope)) row,
    ];
    expect(held, hasLength(1),
        reason: 'the content op is held in quarantine');
    expect(held.single.reason, SyncRejectionReason.authorChainGap.code,
        reason: 'it is held for want of its predecessor');

    final logged = await (first.database.select(first.database.opLog)
          ..where((row) => row.workspaceId.equals(defaultWorkspaceId(_userId))))
        .get();
    expect(
      [for (final row in logged)
        if (sameBytes(row.envelope, content.single.envelope)) row],
      isEmpty,
      reason: 'a chain-gap refusal writes no op-log row',
    );

    expect((await first.runner.status()).state, EnrolmentState.enrolled);

    // The preferences Workspace is keyed at epoch 0: the choice was read back
    // and honoured. Without that, the next assertion would hold for the wrong
    // reason — a Workspace that is not keyed because the choice was lost
    // looks exactly like one that is not keyed because of the guard below.
    final prefs = userPreferencesWorkspaceId(_userId);
    expect(await epochHeld(first, prefs), 0,
        reason: 'the preferences Workspace was empty, so it was keyed');
    expect(server.keyedEpochs(prefs), [0]);

    // The default Workspace is not. Its epoch 0 is not empty: the content the
    // peer wrote is waiting in the founder's quarantine for the predecessor
    // that would let it apply, and it is applied history on the device that
    // wrote it. Keying epoch 0 over it would make it unreadable exactly when
    // the Workspace became encrypted.
    expect(await epochHeld(first, defaultWorkspaceId(_userId)), isNull,
        reason: 'a Workspace whose content is held in quarantine is not keyed '
            'over it');
    expect(server.keyedEpochs(defaultWorkspaceId(_userId)), isEmpty,
        reason: 'the Workspace holds no wrap set');
  });

  test('a resumed founding keys a Workspace whose quarantine holds a forged op',
      () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();

    // The key-wrap upload is the last thing the ceremony does in a Workspace,
    // so failing it stops the founding after the default Workspace was claimed
    // and before it held a key.
    device.faults.failKeyWrapsForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      device.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // The server now serves a forged op at a position this device has already
    // passed: bytes that claim to be a content op in the clear at epoch 0,
    // authored by a member nobody has chained and signed by nobody. The pull
    // refuses it as a stale serve and keeps it, naming no author.
    device.faults.forgeStaleOpForWorkspaceId = defaultWorkspaceId(_userId);

    await device.runner.resume(passphrase);

    // The forged op is held in quarantine as a re-served change, not as content
    // waiting for its predecessor.
    final quarantined =
        await (device.database.select(device.database.quarantinedOps)
              ..where((row) =>
                  row.workspaceId.equals(defaultWorkspaceId(_userId))))
            .get();
    expect(quarantined, hasLength(1),
        reason: 'the forged op is held in quarantine');
    expect(quarantined.single.reason, SyncRejectionReason.staleReplayedOp.code);
    expect(quarantined.single.authorMemberId, isNull);

    expect((await device.runner.status()).state, EnrolmentState.enrolled);

    // Both Workspaces are keyed at epoch 0. The default Workspace's epoch 0
    // holds nothing this device can lose: the only op that claims otherwise is
    // one no author signed, so it says nothing about what the Workspace holds.
    // A forged row must not be able to keep a Workspace in the clear for good.
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      expect(await epochHeld(device, workspaceId), 0,
          reason: '$workspaceId was keyed at epoch 0 by the resumed ceremony');
      expect(server.keyedEpochs(workspaceId), [0],
          reason: '$workspaceId holds an epoch-0 wrap set');
    }
    await expectEnrolledAndClean(device);
  });

  test(
      'a resumed founding keys a Workspace that holds an unverified row from '
      'an earlier version', () async {
    final device = await phone();
    final passphrase = await device.runner.generatePassphrase();
    final workspaceId = defaultWorkspaceId(_userId);

    // The founding stops after the default Workspace was claimed and before it
    // held a key.
    device.faults.failKeyWrapsForWorkspaceId = workspaceId;

    await expectLater(
      device.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // A store written by an earlier version can hold this row: content in the
    // clear at epoch 0, filed as a gap, that no author signed.
    await device.database.into(device.database.quarantinedOps).insert(
          QuarantinedOpsCompanion.insert(
            workspaceId: workspaceId,
            reason: SyncRejectionReason.authorChainGap.code,
            detail: 'stored by an earlier version',
            envelope: _forgedPlaintextEnvelope(workspaceId),
            detectedAt: DateTime.utc(2026, 8, 2),
          ),
        );

    await device.runner.resume(passphrase);

    for (final id in derivableWorkspaceIds(_userId)) {
      expect(await epochHeld(device, id), 0,
          reason: '$id was keyed at epoch 0 by the resumed ceremony');
      expect(server.keyedEpochs(id), [0], reason: '$id holds an epoch-0 wrap set');
    }
  });

  test('a resumed founding does not key a Workspace whose content is only in '
      'its own queue', () async {
    final first = await phone();
    final passphrase = await first.runner.generatePassphrase();

    // The key-wrap upload is the last thing the ceremony does in a Workspace,
    // so failing it stops the founding after the default Workspace was claimed
    // and before it held a key.
    first.faults.failKeyWrapsForWorkspaceId = defaultWorkspaceId(_userId);

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );

    // The founder writes to the default Workspace and does not sync it. The
    // op sits in the founder's own queue, in the clear at epoch 0, because
    // nothing holds a key for that Workspace.
    await first.stack.defaultClient.capture(
      collection: 'todo',
      entityId: _contentEntityId,
      fields: {'title': 'written before the resume'},
    );

    final unsent = await (first.database.select(first.database.outbox)
          ..where((row) =>
              row.workspaceId.equals(defaultWorkspaceId(_userId)) &
              row.sentAt.isNull()))
        .get();
    expect(unsent, hasLength(1),
        reason: 'the founder wrote one op and has not sent it');
    final written = unsent.single.envelope;

    // The founder resumes. The resume pulls before it flushes the queue, so
    // the write is in the queue and not yet in the pulled log when the guard
    // reads both.
    await first.runner.resume(passphrase);

    final queued = await (first.database.select(first.database.outbox)
          ..where((row) =>
              row.workspaceId.equals(defaultWorkspaceId(_userId))))
        .get();
    expect(
      [for (final row in queued) if (sameBytes(row.envelope, written)) row],
      hasLength(1),
      reason: 'the write is in the founder\'s own queue',
    );

    final logged = await (first.database.select(first.database.opLog)
          ..where((row) => row.workspaceId.equals(defaultWorkspaceId(_userId))))
        .get();
    expect(
      [for (final row in logged) if (sameBytes(row.envelope, written)) row],
      isEmpty,
      reason: 'the pulled log does not hold it: the resume pulled before it '
          'flushed the queue',
    );

    expect((await first.runner.status()).state, EnrolmentState.enrolled);

    // The preferences Workspace is keyed at epoch 0: the choice was read back
    // and honoured. Without that, the next assertion would hold for the wrong
    // reason — a Workspace that is not keyed because the choice was lost
    // looks exactly like one that is not keyed because of the guard below.
    final prefs = userPreferencesWorkspaceId(_userId);
    expect(await epochHeld(first, prefs), 0,
        reason: 'the preferences Workspace was empty, so it was keyed');
    expect(server.keyedEpochs(prefs), [0]);

    // The default Workspace is not. Its epoch 0 is not empty: the founder's
    // own write is in its queue, in the clear, and keying epoch 0 over it
    // would make it unreadable exactly when the Workspace became encrypted.
    expect(await epochHeld(first, defaultWorkspaceId(_userId)), isNull,
        reason: 'a Workspace whose content is only in the queue is not keyed '
            'over it');
    expect(server.keyedEpochs(defaultWorkspaceId(_userId)), isEmpty,
        reason: 'the Workspace holds no wrap set');
  });

  test('a second founding does not replace the choice the first one recorded',
      () async {
    final storeFaults = FaultInjectingInterceptor();
    final first = await phone(storeFaults: storeFaults);
    final passphrase = await first.runner.generatePassphrase();

    // The escrow lands and the pin does not. The window between the two is
    // one a second founding can enter, because the store still reads
    // `notEnrolled` — nothing was written yet that says a ceremony started.
    storeFaults.failNextInsertInto('root_pins');

    await expectLater(
      first.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SqliteException>()),
    );
    expect(storeFaults.firedCount, 1, reason: 'the pin write was interrupted');

    // The escrow is on the server and the choice is in this device's store,
    // but the device still reads as never having started.
    expect((await first.runner.status()).state, EnrolmentState.notEnrolled);
    final escrow = await server
        .connectAsUser(_userId)
        .fetchRecoveryEscrow(defaultWorkspaceId(_userId));
    expect(escrow, isNotNull, reason: 'the escrow landed');

    // So a second founding starts — and it is refused, because the escrow slot
    // is taken. Its own choice must not replace the first founding's: the
    // first founding is the one whose escrow exists, and it is the one whose
    // choice the account was founded on.
    await expectLater(
      first.runner.found(passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    final recorded = await first.database
        .select(first.database.foundingIntents)
        .get();
    expect(recorded, hasLength(2),
        reason: 'each founding keeps the row that names its own Root');
    expect(
      await first.stack.defaultClient.foundingIntentFor(escrow!.rootPk),
      isTrue,
      reason: 'the founding whose escrow landed keeps its choice',
    );

    // And the device still enrols on that choice: encrypted, as the founding
    // that landed asked for.
    await first.runner.resume(passphrase);

    expect((await first.runner.status()).state, EnrolmentState.enrolled);
    for (final workspaceId in derivableWorkspaceIds(_userId)) {
      expect(await epochHeld(first, workspaceId), 0,
          reason: '$workspaceId was keyed at epoch 0 by the resumed ceremony');
      expect(server.keyedEpochs(workspaceId), [0]);
    }
    await expectEnrolledAndClean(first);
  });
}
