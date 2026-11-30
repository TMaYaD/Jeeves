/// One device's op-log stack, assembled: identity, clock, clients, ceremony.
///
/// **The production sync wiring.** Everything a real device needs to run the enrolment ceremony and to sync,
/// with every platform part injected: the store, the key store, the User
/// transport and the clock. That is what lets the multi-device harness assemble
/// the *same* closure production runs — including the member-transport
/// propagation below, which no harness fake can stand in for.
///
/// **The domain projector and reconciler are attached here, at assembly**, to
/// every client the factory builds — not later, on activation. Enrolment *pulls*
/// the existing log, and on a second device that pull has to project into the
/// domain store on the way in; a projector attached after activation would strand
/// the ceremony's own pull as reduced-but-unprojected, and an unattached
/// reconciler would leave the very first pull — the one most likely to carry a
/// peer's duplicate Tag — unconverged. Attaching before enrolment is harmless: an
/// un-enrolled client never pulls. Pass no `domain` and reduction stays headless,
/// which is what the collection-generic reducer tests want.
///
/// The DAO capture seam is *not* here: it is bound onto the `GtdDatabase`
/// construction site by `sync_lifecycle.dart`, because an un-enrolled device must
/// author nothing and the store is built before sign-in.
library;

import 'dart:math';

import '../database/gtd_database.dart';
import 'device_key_store.dart';
import 'enrolment.dart';
import 'domain_projector.dart';
import 'domain_reconciler.dart';
import 'enrolment_state.dart';
import 'hlc.dart';
import 'host/sync_host_service.dart';
import 'ids.dart';
import 'member_identity.dart';
import 'merge_strategy.dart';
import 'passphrase_policy.dart';
import 'pending_rotation_store.dart';
import 'recovery_escrow.dart';
import 'reducer.dart';
import 'sync_client.dart';
import 'sync_database.dart';
import 'sync_transport.dart';
import 'workspace_key_store.dart';

class SyncStack {
  SyncStack._({
    required this.userId,
    required this.database,
    required this.keyStore,
    required this.userTransport,
    required this.identity,
    required this.clock,
    required this.nowMs,
    required this.strategies,
    required this.defaultClient,
    required this.workspaceClientFactory,
    required this.enrolment,
    required this.passphrasePolicy,
  });

  /// Build the whole stack for [userId].
  ///
  /// The identity comes out of [keyStore] when this device has enrolled before,
  /// so a relaunch is the *same* Member rather than a stranger registering
  /// itself twice — that is what the store holds seeds for.
  ///
  /// **The member credential is not restored here, and cannot be.** It is
  /// minted by the proof-of-possession exchange and held in memory only, so a
  /// relaunched enrolled device has its keys, its pin and its whole log, and no
  /// transport until a ceremony (or a later #553 slice that persists the token)
  /// gives it one. Every read the ceremony surface makes is therefore a local
  /// read.
  ///
  /// **The directory of other devices' keys is restored here**, from the
  /// registrations this device already verified and applied — the applied
  /// control log, which outlives the process. The pull cursor outlives it too,
  /// so without that restore a relaunched device would never be served those
  /// registrations again and would refuse every change from another device.
  static Future<SyncStack> assemble({
    required String userId,
    required SyncDatabase database,
    required DeviceKeyStore keyStore,
    required UserTransport userTransport,
    required int Function() nowMs,
    GtdDatabase? domain,
    SyncHostService? host,
    WorkspaceKeyStore? workspaceKeys,
    PendingRotationStore? pendingRotations,
    MergeStrategyRegistry strategies = const MergeStrategyRegistry(),
    PassphrasePolicy passphrasePolicy = const PassphrasePolicy(),
    Argon2idParameters kdfParameters = Argon2idParameters.floor,
    Argon2idParameters kdfFloor = Argon2idParameters.floor,
    Random? random,
  }) async {
    final stored = await keyStore.read(defaultWorkspaceId(userId));
    final identity = stored == null
        ? await MemberIdentity.generate()
        : await MemberIdentity.generate(
            memberId: stored.memberId,
            signSeed: stored.signSeed,
            kexSeed: stored.kexSeed,
          );
    // With a sync host the device has one clock state: the op-log stack mints
    // from a view of it bound to its member id, so every clock the op-log client
    // makes itself is exactly what it was.
    final clock = host != null
        ? host.clockForMember(identity.memberIdHex)
        : HlcClock(memberIdHex: identity.memberIdHex, nowMs: nowMs);
    DateTime now() => DateTime.fromMillisecondsSinceEpoch(nowMs(), isUtc: true);

    // One registry, one projector and one reconciler over the whole device:
    // reduced state is keyed by collection and entity id, so both Workspaces feed
    // the same read model through the same views.
    final registry = host?.registry ?? CollectionRegistry(database);
    final projector = host != null
        ? host.projector
        : domain == null
            ? null
            : DomainProjector(registry: registry, domain: domain);
    // Attached alongside the projector, and consulted only at the pull tail: the
    // projector materialises reduced state, this takes the convergence decisions
    // that have to author ops to reach peers.
    final reconciler = host != null
        ? host.reconciler
        : domain == null
            ? null
            : DomainReconciler(registry: registry, domain: domain);

    // One store per device, keyed by Workspace inside — the platform keychain in
    // production, injected by a harness that needs N independent stores in one
    // process. It is *not* the sync database: an epoch key in the store that holds
    // the ciphertext would make the encryption decorative (review F22).
    final epochKeys = workspaceKeys ?? SecureStorageWorkspaceKeyStore();

    // The pending-rotation records live on the same keychain tier as the epoch keys,
    // one store shared across the stack, keyed by Workspace inside — the same
    // injection pattern `epochKeys` follows, and never the sync database (a pending
    // record carries `workspaceKey` in the clear).
    final pendingRotationStore =
        pendingRotations ?? SecureStoragePendingRotationStore();

    final defaultReducer = Reducer(
      database,
      nowMs: nowMs,
      workspaceId: defaultWorkspaceId(userId),
      userId: userId,
      strategies: strategies,
    );
    final defaultClient = SyncClient(
      workspaceId: defaultWorkspaceId(userId),
      userId: userId,
      identity: identity,
      database: database,
      clock: clock,
      reducer: defaultReducer,
      workspaceKeys: epochKeys,
      now: now,
    )
      ..projector = projector
      ..reconciler = reconciler
      ..host = host;
    // **After a key change, the clock starts at the floor of what this device
    // holds.** The merge rule is last-writer-wins by clock: a write whose
    // clock is not newer than the value it replaces is dropped — here and on
    // every peer — and nothing says so when it happens. A device that is set
    // up again under a new key starts with a fresh clock, while the values it
    // holds were written under the old key's clock, so the first edit after
    // the change could lose to the write it replaces.
    //
    // **Only after a key change.** A device that has not changed its key
    // keeps the clock it has always had: its own writes are its own history,
    // and the wall clock is what carries it past them. The signal for a key
    // change is durable — the outbox still holds the rows the former key
    // signed — and it stays true for the life of the store.
    //
    // A floor the reducer would still accept is seeded, even when it is a
    // little ahead of this device's own wall clock: the reducer refuses a
    // write whose clock is beyond the skew bound, and the floor came from an
    // op it accepted, so a floor inside that window is one this device's
    // writes can still be past. A millisecond of drift — which any pull of a
    // peer's clock leaves behind — is enough to lose the first edit otherwise.
    //
    // A floor beyond the skew bound is left alone: stamping past it would make
    // this device's writes look like they come from the future, and the skew
    // bound refuses those — a device that cannot write at all is worse than
    // one whose write loses.
    if (await defaultClient.holdsRowsFromFormerKeys()) {
      final clockFloor = await defaultClient.clockFloor();
      if (clockFloor != null &&
          clockFloor.wallMs <= nowMs() + defaultReducer.futureSkewBoundMs) {
        clock.receive(clockFloor);
      }
    }
    // The directory of other devices' keys is restored here, from the
    // registrations this device already verified and applied. It lives only in
    // memory and the pull cursor outlives the process, so a relaunch would
    // otherwise never be served those registrations again — and every change
    // from another device would be refused as `member_not_chained_to_root`.
    await defaultClient.restoreChainedMembersFromAppliedControlLog();

    // One client per Workspace over the *same* store, identity, clock and
    // member directory: a device is two Workspaces of one User, not two devices.
    final clientsByWorkspaceId = <String, SyncClient>{
      defaultClient.workspaceId: defaultClient,
    };
    Future<SyncClient> workspaceClientFactory(String scopedWorkspaceId) async {
      final scoped = clientsByWorkspaceId.putIfAbsent(
        scopedWorkspaceId,
        () => SyncClient(
          workspaceId: scopedWorkspaceId,
          userId: userId,
          identity: identity,
          database: database,
          clock: clock,
          reducer: Reducer(
            database,
            nowMs: nowMs,
            workspaceId: scopedWorkspaceId,
            userId: userId,
            strategies: strategies,
          ),
          // The one directory, so a Member chained in one Workspace is not a
          // stranger in the other; and the one key store, which is keyed by
          // Workspace and therefore already the right scope for both.
          directory: defaultClient.directory,
          workspaceKeys: epochKeys,
          now: now,
        )
            ..projector = projector
            ..reconciler = reconciler
            ..host = host,
      );
      // The same restore the default client got, and for the same reason: a
      // Workspace client built after a relaunch has the same empty directory
      // and the same stored cursor.
      await scoped.restoreChainedMembersFromAppliedControlLog();
      // **Lazily, on every call, and never at construction.** The ceremony
      // reaches this factory twice at different points of its own progress:
      // once at step 2 (`_writeEscrowSlot`) while no member credential exists
      // yet, and again at step 6 (`_claimPlaceIn`) to pull and claim. Attaching
      // only in the `putIfAbsent` body would build the preferences client
      // un-enrolled and leave it that way, and step 6's pull would throw
      // `StateError` — the ceremony would die on the preferences Workspace every
      // single time. The harness cannot catch that, because a `SimDevice` hands
      // every client the same omnipresent `DeviceLink` up front.
      if (defaultClient.isEnrolled && !scoped.isEnrolled) {
        scoped.useMemberTransport(defaultClient.transport);
      }
      return scoped;
    }

    return SyncStack._(
      userId: userId,
      database: database,
      keyStore: keyStore,
      userTransport: userTransport,
      identity: identity,
      clock: clock,
      nowMs: nowMs,
      strategies: strategies,
      defaultClient: defaultClient,
      workspaceClientFactory: workspaceClientFactory,
      enrolment: EnrolmentService(
        client: defaultClient,
        userTransport: userTransport,
        keyStore: keyStore,
        pendingRotations: pendingRotationStore,
        workspaceClientFactory: workspaceClientFactory,
        nowMs: nowMs,
        passphrasePolicy: passphrasePolicy,
        kdfParameters: kdfParameters,
        kdfFloor: kdfFloor,
        random: random,
      ),
      passphrasePolicy: passphrasePolicy,
    );
  }

  final String userId;

  /// The convergence substrate. Owned by whoever built the stack — the provider
  /// closes it, so nothing here does.
  final SyncDatabase database;

  final DeviceKeyStore keyStore;

  /// The User-credential transport the stack was assembled with.
  ///
  /// Held rather than merely passed to [enrolment] because the member credential
  /// is memory-only: a relaunched enrolled device has its keys and its whole log
  /// and no transport, and re-minting one is a proof-of-possession exchange over
  /// *this* transport. `sync_lifecycle.dart` does that on activation, which is
  /// why the stack has to keep the seam rather than consume it.
  final UserTransport userTransport;

  final MemberIdentity identity;
  final HlcClock clock;

  /// The wall clock every [Reducer] on this device reads, and the strategy
  /// registry every one of them arbitrates under.
  ///
  /// Both are held rather than merely used at assembly because a later slice may
  /// have to build a *second* reducer over the same device — a verification pass
  /// reducing the server log from zero, say — and
  /// a second reducer reading a different clock or a different registry would
  /// measure the tooling instead of the data: the skew guard's verdict and which
  /// lattice arbitrates a preference are both inputs to what reduction produces.
  final int Function() nowMs;
  final MergeStrategyRegistry strategies;

  /// The client for the default (GTD) Workspace.
  final SyncClient defaultClient;

  /// Memoising, and the one place the member transport propagates. See the
  /// closure's own comment for why the attach cannot move into construction.
  final Future<SyncClient> Function(String workspaceId) workspaceClientFactory;

  final EnrolmentService enrolment;

  /// The policy the ceremony generates and rates passphrases under, so a screen
  /// offering "generate one for me" cannot drift from what the service accepts.
  final PassphrasePolicy passphrasePolicy;

  /// Every Workspace this User's devices reach without a Grant round-trip.
  List<String> get workspaceIds => derivableWorkspaceIds(userId);

  /// What this device's own store says about its enrolment. **No network.**
  ///
  /// One reader for three callers — `sync_lifecycle.dart`, which decides whether
  /// to attach a transport and author anything; the session gate, which decides
  /// what Settings offers; and the enrolment surface, which decides which
  /// controls to show. The reads and the
  /// derivation are here because two copies of either would be free to disagree,
  /// and the lifecycle's answer has to be the one the screen shows.
  ///
  /// A Workspace counts only when **this device's own registration** is in its
  /// applied control log. A joining device applies the founder's genesis and
  /// Grant as soon as it pulls, so a non-empty control log says the Workspace
  /// exists — not that this device may claim it.
  ///
  /// And it counts only when no key adoption is pending there either (#993):
  /// the ceremony registers first and adopts the epoch keys second, so a
  /// device stopped between the two is registered in the Workspace and holds
  /// none of its keys.
  Future<EnrolmentCeremonyStatus> readEnrolmentStatus() async {
    final registered = <String>[];
    final pendingKeyAdoption = <String>[];
    for (final workspaceId in workspaceIds) {
      final client = await workspaceClientFactory(workspaceId);
      if (await client.ownRegistrationApplied()) registered.add(workspaceId);
      if (await client.isKeyAdoptionPending()) pendingKeyAdoption.add(workspaceId);
    }
    return deriveEnrolmentCeremonyStatus(
      workspaceIds: workspaceIds,
      registeredWorkspaceIds: registered,
      pendingKeyAdoptionWorkspaceIds: pendingKeyAdoption,
      storedMemberId: (await keyStore.read(defaultClient.workspaceId))?.memberId,
      pinnedRootPk: await defaultClient.pinnedRootPk(),
      highestEscrowVersionSeen: await defaultClient.highestEscrowVersionSeen(),
    );
  }
}
