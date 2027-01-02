/// Capture, push, pull, verify, reduce — the client half of the sync spine.
///
/// `sync()` is explicit and this class stays a verb-set: staying subscribed to
/// the payload-free "there's news" signal is a policy, and it lives in
/// `signal_listener.dart`. Everything else is here — the offline queue is
/// simply the outbox surviving a failed POST, and the pull loop runs the
/// fail-closed receive pipeline before anything reaches the reducer.
///
/// **The receive order is normative:**
///
/// ```
/// verifyEnvelope -> parseBody -> op_class routing -> per-author chain verdict
///                -> reducer guards -> apply -> clock.receive
/// ```
///
/// with one named carve-out: for `op_class = 2` the envelope-signature check
/// **defers** out of the first stage and into step 4 of the control
/// verification below. A MemberRegister's author key is unknowable before its
/// certificate parses — the directory by definition has no entry for an author
/// that is registering itself. The deviation is confined to control ops and
/// ends at that step; nothing else skips or reorders `verifyEnvelope`.
///
/// Three of those positions are load-bearing rather than incidental:
///
/// * The **chain verdict sits after decode**, because only an authentically
///   signed *and* codec-valid envelope may advance or accuse an author's chain.
///   Placed earlier, a server could poison an author's chain state with forged
///   garbage under their id, and a run of undecodable ops under one author would
///   log the first and then misclassify the rest as chain rewrites.
/// * **`_clock.receive` fires only on a successful apply.** A refused
///   `hlc_in_the_future` op must not be able to drag the local clock to the very
///   timestamp the guard just refused.
/// * A **reducer-guard refusal is still logged**, marked with its
///   `refused_reason`. Withholding it would make the author's honest next op
///   read as a chain gap. The codec-level invariant is untouched: an envelope
///   refused before the chain verdict never reaches `op_log` at all.
///
/// Control ops carry `author_seq` and `prev_author_hash` like any other, and
/// their logged envelopes are what later content ops chain to — but their own
/// position is checked by the control verification's own rules (a register is its
/// author's op 1, chained across authors by payload hash), not by the per-author
/// verdict. Control-op chain verification and `epoch_floor` are #549's.
///
/// There is no `refreshMemberDirectory`. A MemberRegister is its author's op 1
/// and seq ordering guarantees it is pulled before any of that author's content
/// ops, so the pull itself hydrates the directory in order. A directory refresh
/// racing a pull is not a hazard this client manages; it is a hazard this
/// client cannot have. After a relaunch the directory is restored from the
/// applied control log at assembly, because the pull cursor outlives the
/// process and the registrations would never be served again.
library;

import 'dart:async' show Completer, unawaited;
import 'dart:math' show Random, max, min;

import 'package:drift/drift.dart';
// The append to `op_log` is a plain insert whose uniqueness constraints are the
// authority on a taken slot (see [SyncClient._logReceived]), so this file has to
// be able to tell that one failure apart from every other database failure.
// `common.dart` is the platform-neutral half of the package: the exception type
// and the result codes, no FFI.
import 'package:sqlite3/common.dart' show SqlExtendedError, SqliteException;
import 'package:uuid/uuid.dart';

import '../services/linux_keyring.dart';
import 'alarm_resolution.dart';
import 'chain_verifier.dart';
import 'collection_codecs.dart'
    show userPreferencesCollection, vaultOnlyCollections;
import 'control_payload.dart';
import 'domain_projector.dart';
import 'host/change.dart';
import 'host/sync_host_service.dart';
import 'domain_reconciler.dart';
import 'envelope.dart';
import 'grants_view.dart';
import 'hlc.dart';
import 'key_wraps.dart';
import 'member_identity.dart';
import 'op_payload.dart';
import 'prune_payload.dart';
import 'reducer.dart';
import 'recovery_escrow.dart';
import 'sync_condition_class.dart';
import 'sync_database.dart';
import 'sync_health.dart';
import 'sync_transport.dart';
import 'workspace_key_store.dart';

/// not tunable per call: one page is a batch of ops, sized to keep a bootstrap
/// pull to a handful of round-trips without an unbounded response body.
const int defaultPullPageLimit = 500;

/// How long a pull waits to fetch key wraps again after a fetch that left an
/// epoch key missing. The wait doubles with each further such fetch, up to
/// [keyWrapFetchMaxWait], which is short because a device without its current
/// epoch's key also cannot save changes to that Workspace's log.
const Duration keyWrapFetchInitialWait = Duration(seconds: 5);
const Duration keyWrapFetchMaxWait = Duration(minutes: 5);

/// The extended result codes that mean *the slot this row claims is taken*.
///
/// The only append failure the receive pipeline is allowed to swallow. Every
/// other SQLite failure is a database problem rather than an accusation, and
/// filing one as a slot collision would both mislabel it and permanently skip an
/// op the next sync could have retried.
const Set<int> _slotTakenResultCodes = {
  SqlExtendedError.SQLITE_CONSTRAINT_PRIMARYKEY,
  SqlExtendedError.SQLITE_CONSTRAINT_UNIQUE,
};

/// Whether an arriving control op takes its position, or loses a fork.
enum _ControlPosition { accept, quarantineThis }

/// What the bridge found at the position just past a hole.
///
/// The answers are the ways a decision about a missing change can end:
/// nothing is held past the head, a hole was recorded, the range the answer
/// could accept is not there yet, or the position past the hole is contested
/// and the decision stops there.
enum _HoleDecision {
  /// Nothing is held past the head: there is no hole to record, and the
  /// decision has nothing left to bridge.
  nothingHeld,

  /// A hole was recorded, from a successor nothing else contests.
  recorded,

  /// The position just past the head is one the client holds a change for, so
  /// there is no range to accept yet. Nothing is recorded, and the decision
  /// asks again — the chain may have moved since the round before.
  blocked,

  /// A held change conflicts: two byte-different signed changes are held at the
  /// successor's position, or one just past the head does not follow the log.
  /// Nothing is recorded, the fork is accused, and the decision stops there.
  contested,
}

/// A clock an op names: an entity's [field] at that clock or, with a null
/// field, the entity's removal at it.
typedef _NamedClock = ({
  String collection,
  String entityId,
  String? field,
  Hlc clock,
});

/// One logged op that writes to a particular entity — what a compaction pass needs
/// to know about a candidate target without re-decoding it.
///
/// The envelope travels because the prune's attestation is a hash of it, and the
/// three header fields because the attestation names them.
typedef LoggedEntityOp = ({
  int seq,
  String authorMemberId,
  int authorSeq,
  int opClass,
  Uint8List envelope,
});

/// A control op whose bytes have verified, and nothing more.
///
/// The seam that lets the receive path log the envelope between verification and
/// application: [learned] is the registration the op *would* teach this device,
/// carried rather than remembered so a refusal leaves no key behind it.
class _VerifiedControlOp {
  _VerifiedControlOp({
    required this.payload,
    required this.payloadBytes,
    required this.learned,
  });

  final ControlPayload payload;
  final Uint8List payloadBytes;
  final RegistrationCertificate? learned;
}

/// The head of this Workspace's applied control log: the op every control op
/// chains on, and the transport `seq` it was logged at.
///
/// Both halves, because the two answer different questions. The hash is what an
/// arriving op names, and the `seq` is the boundary an arriving op has to sit
/// above: the log is ordered by transport `seq`, so its last row is the chain
/// head, and an op slotted under it would leave `applied.last` no longer the
/// head.
class _AppliedControlHead {
  const _AppliedControlHead({required this.seq, required this.payloadHash});

  final int seq;
  final Uint8List payloadHash;
}

/// The head of a Workspace that has applied no control op yet.
///
/// A value rather than null, so "this Workspace has no head" is a state the
/// scan compares against like any other — and not the same as "the scan has
/// not run yet", which is a different thing entirely: the first pull after a
/// launch runs the scan, and every pull after that must not. The `seq` sits
/// below every op's, so the empty head is never equal to a real one.
final _AppliedControlHead _noAppliedControlHead =
    _AppliedControlHead(seq: -1, payloadHash: zeroPrevControlHash);

/// What one [SyncClient.flushOutbox] concluded.
///
/// A return value rather than an exception because none of the three is an
/// error the caller should be forced to catch: only the enrolment ceremony acts
/// on the distinction, and [SyncClient.sync] is right to ignore it.
enum FlushOutcome {
  /// The queue was empty, or the server now holds everything that was in it.
  flushed,

  /// Nothing moved and the queue is retained: a 409 on our own chain, which
  /// re-numbers nothing and is recorded as a verdict instead (see
  /// [SyncClient.flushOutbox]). An unreachable server is not this — it throws,
  /// because "offline" is the caller's to see.
  retained,

  /// A queued `workspace_genesis` lost the founding race: another Root-holder
  /// founded this Workspace first. The staged ops are dropped and the author
  /// chain is rewound, so the queue is *not* wedged — the ceremony has to pull
  /// and claim its place on the register path instead.
  genesisSuperseded,
}

/// An authoring its caller cancelled before the op was committed. Nothing was
/// queued and nothing was applied.
class AuthoringCancelled implements Exception {
  const AuthoringCancelled();
}

class SyncClient {
  SyncClient({
    required this.workspaceId,
    required this.userId,
    required this.identity,
    required SyncDatabase database,
    required HlcClock clock,
    required Reducer reducer,
    SyncTransport? transport,
    MemberDirectory? directory,
    WorkspaceKeyStore? workspaceKeys,
    this.pullPageLimit = defaultPullPageLimit,
    DateTime Function()? now,
  })  : _db = database,
        _clock = clock,
        _reducer = _reducerFor(reducer, workspaceId),
        _transport = transport,
        directory = directory ?? MemberDirectory(),
        workspaceKeys = workspaceKeys ?? InMemoryWorkspaceKeyStore(),
        _now = now ?? DateTime.now {
    this.directory.rememberSelf(identity);
  }

  /// The reducer this client reduces through, checked against its Workspace.
  ///
  /// **The two cannot disagree.** The reducer holds the rule that refuses a
  /// change whose collection belongs to another Workspace, and it holds it
  /// against *its own* Workspace identity — so a client paired with another
  /// Workspace's reducer would refuse every honest change, and a client paired
  /// with a reducer that thinks it is the preferences Workspace would apply
  /// another Workspace's collections. Either is a wiring mistake, and a
  /// constructor that refuses it is cheaper than a device that quietly
  /// mis-reduces.
  static Reducer _reducerFor(Reducer reducer, String workspaceId) {
    if (reducer.workspaceId != workspaceId) {
      throw ArgumentError(
        'a SyncClient for workspace $workspaceId cannot reduce through a '
        'reducer built for workspace ${reducer.workspaceId}',
      );
    }
    return reducer;
  }

  final String workspaceId;

  /// The owning User. Half of the escrow slot key, and not otherwise trusted.
  final String userId;

  /// Whether this client speaks for the User-global preferences Workspace.
  ///
  /// The one place a Workspace's *identity* changes a rule: preferences grant
  /// every Device and no Service ever, and the boundary is structural rather than
  /// a policy the reducer could be talked out of.
  bool get isPreferencesWorkspace => _reducer.isPreferencesWorkspace;

  /// Whether [collection] belongs to this client's Workspace.
  ///
  /// Mirrors the author-side routing (`user_preferences` goes to the preferences
  /// Workspace, every other collection to the GTD one). Merge state has no
  /// Workspace column, so this is how a rebuild tells its own entities from the
  /// other Workspace's on the same Device.
  ///
  /// The rule itself lives on the reducer, which is what refuses a change that
  /// crosses the line; this is the same answer, read from the same place.
  bool ownsCollection(String collection) => _reducer.ownsCollection(collection);
  final MemberIdentity identity;
  final MemberDirectory directory;

  /// The `epoch -> K_{w,epoch}` map this device holds, per Workspace.
  ///
  /// Empty means `plaintext_v1`, which is what every pre-turn-on Workspace is:
  /// nothing in this class decides to encrypt, it encrypts iff a key exists for the
  /// epoch it is authoring at. Shared with the other Workspace's client on the same
  /// device the way [directory] is — the store is keyed by Workspace, so one store
  /// per device is one scope per Workspace.
  final WorkspaceKeyStore workspaceKeys;

  /// The nonce source, and deliberately not a seam.
  ///
  /// A 24-byte XChaCha20 nonce repeated under one key is a catastrophic failure of
  /// the stream cipher, so there is no injectable entropy here for a test to seed —
  /// the golden vectors pin nonces by calling `sealBody` with a header they built,
  /// which is the only way to get a chosen nonce into an envelope.
  final Random _nonceEntropy = Random.secure();

  final int pullPageLimit;

  final SyncDatabase _db;
  final HlcClock _clock;
  final Reducer _reducer;
  final DateTime Function() _now;

  /// Feeds reduced state into the domain read model. Assigned after
  /// construction because the projector needs a `GtdDatabase` whose capture
  /// seam needs this client — the cycle is broken here rather than by giving
  /// either store a reference to the other. Null leaves reduction headless,
  /// which is what the collection-generic reducer tests want.
  DomainProjector? projector;

  /// Takes the convergence decisions the projector must not — the Tag fold and
  /// the dangling-junction rehome (see [DomainReconciler]).
  ///
  /// Driven from the **pull tail only**, never from [capture] or
  /// [captureCompaction]: its passes author ops, which re-enter [capture] and
  /// therefore projection, so a reconcile on the author path recurses. Null for
  /// the same reason [projector] is — a headless reducer has no read model to
  /// reconcile.
  DomainReconciler? reconciler;

  /// The app-owned sync host, when one exists. The rebuild consults it to carry
  /// across merge state no op names.
  SyncHostService? host;

  SyncTransport? _transport;

  /// The authors whose quarantined successors a release scan is currently
  /// re-admitting.
  ///
  /// Re-entry suppression, and the reason the fixpoint is one flat loop: a
  /// released op goes back through [_receive], and if that call started a nested
  /// scan of its own then a hostile 500-op reorder would heal in 500 recursive
  /// frames instead of 500 iterations.
  ///
  /// A **set** rather than one author since #555: a prune raises several authors'
  /// chain floors in one apply, so a scan for one author has to be able to trigger
  /// a scan for another. Only the same author re-entering is suppressed, which is
  /// the case the flat loop already covers.
  final Set<String> _releasingChainOfAuthors = <String>{};

  /// The release scan in flight for each author, so a decision that lands while
  /// one is running can wait for it.
  ///
  /// A scan for an author that is already being scanned returns nothing rather
  /// than running twice. That empty result is not a verdict — it says the
  /// question was not asked — and a decision that read it as one would send
  /// releasable rows down the held-change path, which merges them without
  /// writing the log. The completion is what lets the decision wait for the
  /// scan in flight and ask the question itself.
  final Map<String, Future<void>> _chainReleaseCompletion =
      <String, Future<void>>{};

  /// Quarantine rows of control ops applied late by
  /// [_releaseOpsAwaitingControlPredecessor], stamped released only after the
  /// pull-tail [rebuildFromOpLog] has recomputed the grant verdicts they change
  /// and projection has succeeded.
  ///
  /// The unreleased row is the durable record that the rebuild is owed: a process
  /// exit before the stamp makes the next scan find the op already applied, raise
  /// the rebuild obligation again and retry.
  final Set<int> _releaseAfterRebuild = <int>{};

  /// The pull in flight, and whether another pull was asked for while it ran.
  ///
  /// **One pull at a time** (#989). A pull reads the cursor, fetches a page and
  /// moves the cursor; two pulls doing that at once read the same cursor and
  /// fetch the same ops — the signal listener's poke-driven pull overlapping a
  /// manual sync. The ops are then received twice, and a refused op is filed
  /// twice.
  ///
  /// A caller that arrives while a pull is running does not start a second one:
  /// it asks for one more pull after the current one and waits for that, so
  /// nothing that arrived meanwhile is left unsynced. Waiting for the *next*
  /// pull rather than the current one is what keeps a poke from being lost:
  /// the op the poke announced may have landed after the running pull fetched
  /// its page, and only a further pull would fetch it.
  Future<void>? _pullInFlight;
  bool _pullQueued = false;

  /// The tail of the quarantine chain: completes when the last queued
  /// quarantine has finished.
  Future<void> _quarantineTail = Future<void>.value();

  /// The member-scoped transport, or a refusal if enrolment has not finished.
  ///
  /// A client without one is not "offline": it has no credential that speaks
  /// for this Device, and posting under anything else is what F10 forbids.
  SyncTransport get transport =>
      _transport ??
      (throw StateError(
        'this device has no member credential yet — run the enrolment ceremony',
      ));

  bool get isEnrolled => _transport != null;

  /// This device's HLC clock.
  ///
  /// Exposed for exactly one caller — a compaction pass stamping a snapshot's
  /// op-level clock — so that clock is the same one every other op of this device
  /// is stamped with rather than a second source that could disagree with it.
  HlcClock get clock => _clock;

  /// Attach the transport the proof-of-possession exchange returned.
  void useMemberTransport(SyncTransport memberTransport) {
    _transport = memberTransport;
  }

  // --- Pinned Root ------------------------------------------------------------

  /// The Root this device pinned for its escrow slot, or null before enrolment.
  Future<Uint8List?> pinnedRootPk() async => (await _rootPin())?.rootPk;

  /// The highest escrow version this device has accepted for its slot.
  Future<int> highestEscrowVersionSeen() async =>
      (await _rootPin())?.highestEscrowVersionSeen ?? 0;

  Future<RootPinRow?> _rootPin() => (_db.select(_db.rootPins)
        ..where((row) => row.workspaceId.equals(workspaceId) & row.userId.equals(userId)))
      .getSingleOrNull();

  /// Trust on first use, against the passphrase: record the Root that a
  /// successful unwrap produced, and the version it came at.
  Future<void> pinRoot(Uint8List rootPk, int escrowVersion) async {
    final existing = await _rootPin();
    if (existing != null && !sameBytes(existing.rootPk, rootPk)) {
      // Reaching here means an unwrap succeeded under a *different* Root than
      // the one already pinned, which no honest server can produce.
      throw const RecoveryEscrowException(
        RecoveryEscrowFailure.rootMismatch,
        'a different Root was recovered for a slot that is already pinned',
      );
    }
    final seen = existing?.highestEscrowVersionSeen ?? 0;
    await _db.into(_db.rootPins).insertOnConflictUpdate(
          RootPinsCompanion.insert(
            workspaceId: workspaceId,
            userId: userId,
            rootPk: rootPk,
            // A high-water mark, so a later read of an older record is a
            // rollback rather than a quiet downgrade.
            highestEscrowVersionSeen: escrowVersion > seen ? escrowVersion : seen,
            pinnedAt: _now(),
          ),
        );
  }

  // --- Recorded founding choice -----------------------------------------------

  /// Record what this device's founding asked for.
  ///
  /// Written before the founding's escrow write, so a ceremony stopped between
  /// the two can still say what it was founding for.
  ///
  /// **One row per Root, so a second founding cannot replace the first's
  /// choice.** A founding that lands its escrow and then dies — before it pins
  /// the Root — leaves this device reading `notEnrolled`, so a second founding
  /// is allowed to start; that founding's escrow write is refused, but its row
  /// would otherwise overwrite the row of the founding that did land, and the
  /// choice that founding made would be gone. Keyed by the Root, both rows
  /// stand and the escrow picks the one that counts.
  Future<void> recordFoundingIntent(
    Uint8List rootPk, {
    required bool encryptFromGenesis,
  }) async {
    await _db.into(_db.foundingIntents).insertOnConflictUpdate(
          FoundingIntentsCompanion.insert(
            userId: userId,
            rootPk: rootPk,
            encryptFromGenesis: encryptFromGenesis,
            recordedAt: _now(),
          ),
        );
  }

  /// The choice this device's founding recorded for [rootPk], or null when it
  /// recorded none.
  ///
  /// **Null unless the recorded Root is the Root in hand.** A founding that
  /// failed before its escrow landed leaves a row naming a Root nobody
  /// escrowed; if another device then founds the account, that row says
  /// nothing about the account that exists, and reading it as if it did would
  /// key a Workspace the user never asked to have a key.
  Future<bool?> foundingIntentFor(Uint8List rootPk) async {
    final rows = await (_db.select(_db.foundingIntents)
          ..where((row) => row.userId.equals(userId)))
        .get();
    for (final row in rows) {
      if (sameBytes(row.rootPk, rootPk)) return row.encryptFromGenesis;
    }
    return null;
  }

  // --- Pending key adoption --------------------------------------------------

  /// Whether **this device's** enrolment in this Workspace has not finished its
  /// key plane — it is registered there and holds none of the Workspace's epoch
  /// keys.
  ///
  /// Read from the record and not derived from the key store: the absence of a
  /// key says nothing about whether the Workspace is encrypted, so the fact
  /// that the ceremony is unfinished has to be recorded (see
  /// `PendingKeyAdoptions`).
  ///
  /// **Scoped to this device's key.** A device that is set up again under a new
  /// key runs a second ceremony over the same store, and that ceremony's
  /// window is the *new* key's: the old key is enrolled and holds its keys.
  /// A record that named only the Workspace would leave the old device reading
  /// as half-enrolled after an attempt that failed, and it would stop syncing
  /// with nothing on the screen to say why.
  ///
  /// A record written before the column existed names no device, and belongs to
  /// the device that owns this store — the only one that could have written it.
  Future<bool> isKeyAdoptionPending() async {
    final row = await (_db.select(_db.pendingKeyAdoptions)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.userId.equals(userId)))
        .getSingleOrNull();
    if (row == null) return false;
    return row.deviceMemberId == null ||
        row.deviceMemberId == identity.memberId;
  }

  /// Record that this device's enrolment in this Workspace has not finished its
  /// key plane yet.
  ///
  /// The record is a **set**: writing it twice is the same fact written twice,
  /// so a second write replaces the row rather than making a second one — and
  /// replacing rather than ignoring is what keeps the record honest when a
  /// *different* device key writes it. The row names the key that is
  /// enrolling, so a key that is not this device's leaves this device's own
  /// record alone.
  Future<void> markKeyAdoptionPending() async {
    await _db.into(_db.pendingKeyAdoptions).insert(
          PendingKeyAdoptionsCompanion.insert(
            workspaceId: workspaceId,
            userId: userId,
            deviceMemberId: Value(identity.memberId),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  /// Clear the record: the ceremony finished this Workspace's key plane.
  Future<void> clearKeyAdoptionPending() async {
    await (_db.delete(_db.pendingKeyAdoptions)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.userId.equals(userId)))
        .go();
  }

  // --- Capture --------------------------------------------------------------

  /// Author an op: mint its HLC, sign it, queue it, and reduce it locally.
  ///
  /// The envelope is built and signed *now*, not at send time, so `author_seq`
  /// and `prev_author_hash` record the order this device actually authored in
  /// whatever the network then does. The local reduce is optimistic and needs
  /// no server round-trip; when the op is pulled back its HLC is equal to the
  /// stored one, so re-applying it is a no-op.
  ///
  /// [keyEpoch] null — the normal case — authors at the Workspace's **current**
  /// epoch. The floor is the only record of which epoch that is in this slice
  /// (#554's rotate ops are what will raise it), so authoring at the floor is
  /// authoring at the current epoch. Hard-coding 0 here would mean the first raise
  /// bricked every content capture on the device with `keyEpochBelowFloor`, which
  /// is the opposite of what a floor is for. An explicit value is for a caller that
  /// genuinely knows the epoch it is writing under; below the floor it is refused,
  /// which is the guard doing its job rather than the client refusing its own work.
  ///
  /// **The payload is round-tripped through the receive path's own codec before
  /// anything is signed.** `frameBody → parseBody → OpPayload.decode` is byte for
  /// byte the pipeline a pull runs, so a payload no receiver could apply — a
  /// non-canonical entity id being the one that bites in practice — is a thrown
  /// `SyncRejection` at this call site with the store, the outbox and the author
  /// chain all untouched. Without it such a payload applied locally, was signed
  /// and uploaded, and was then quarantined by every peer *and* by this device's
  /// own echo: silent permanent divergence, surfacing as "did not converge" a
  /// long way from the cause (#573, Phase 0 of #553). Reusing the literal receive
  /// functions rather than a parallel check is what makes a future tightening of
  /// the codec bind authors automatically, with no second site to update.
  ///
  /// The decoded payload then goes through `Reducer.guardPayload` — the receive
  /// path's own stateless refusals, the same method on the same instance rather
  /// than an author-side copy. The reducer runs it again inside `apply`; running
  /// it here is what puts it *before* the op is durable, so a payload every peer
  /// (and this device's own echo) would quarantine — a `user_preferences` value
  /// write naming no key being the case with a golden vector — never reaches the
  /// outbox. Both validations sit ahead of authoring for the same reason.
  ///
  /// Both run *before* `_authorAndQueue`, and therefore before the
  /// `keyEpochBelowFloor` guard: a stale-epoch capture that is also wire-invalid
  /// reports `malformed_payload`, which is intended — wire validity is the earlier
  /// question, and the answer is the same on every device regardless of its state.
  ///
  /// [isCancelled] is asked inside the transaction that queues the op. When it
  /// answers true the call throws [AuthoringCancelled], with nothing queued and
  /// nothing applied.
  ///
  /// The **decoded** payload is what gets reduced. That is a structural guarantee
  /// rather than a behavioural change: the author applies the exact object every
  /// peer will construct from the signed bytes, so no codec asymmetry that decode
  /// *accepts* can split this device's state from its peers'.
  Future<String> capture({
    required String collection,
    required String entityId,
    Map<String, Object?> fields = const {},
    bool tombstone = false,
    int? keyEpoch,
    Hlc? clock,
    bool Function()? isCancelled,
  }) async {
    final payload = OpPayload(
      collection: collection,
      entityId: entityId,
      hlc: clock ?? _clock.send(),
      fields: {
        for (final entry in fields.entries) entry.key: FieldWrite(entry.value),
      },
      tombstone: tombstone,
    );
    final wireBytes = payload.encode();
    final decoded = OpPayload.decode(parseBody(frameBody(wireBytes)));
    _reducer.guardPayload(decoded, authorMemberIdHex: identity.memberIdHex);
    final opId = await _authorAndQueue(
      opClass: opClassContent,
      payload: wireBytes,
      keyEpoch: keyEpoch ?? await epochFloor(),
      isCancelled: isCancelled,
    );
    final affected =
        await _reducer.apply(decoded, authorMemberIdHex: identity.memberIdHex);
    // The authoring device projects its own op too: that is what applies the
    // widened cascade and the `focus_session_tasks.id` realignment locally,
    // rather than leaving the author as the one device whose rows differ.
    //
    // **No reconcile here**, deliberately: a local write went through
    // `TagDao.findOrCreateTag`, which cannot mint a duplicate `(name, type)`, so
    // there is nothing to fold — and this is the recursion site, since the fold's
    // own ops emit back through this very method (see [DomainReconciler.reconcile]).
    await projector?.project(affected);
    return opId;
  }

  /// Author a control op. Nothing is reduced: control ops carry no content.
  ///
  /// The caller is `EnrolmentService`, which is the only thing in this slice
  /// that has a Root to sign a payload with.
  ///
  /// The bytes go through the **stateless prefix** of [_verifyControlOp], in its
  /// order — `parseBody` → `ControlPayload.decode` → `requireServedType` →
  /// `requireChainLinkShape` — for the same reason [capture] round-trips its
  /// payload, and with more at stake: a quarantined control op wedges every op
  /// chaining through it. The state-dependent stages (Root signature,
  /// certificate-binds-this-envelope, workspace match, chain position) stay
  /// receive-side deliberately. Their inputs are the *receiving* device's state —
  /// its pinned Root, its directory, its applied control log, the pulled envelope
  /// — so re-implementing them here would create a second verification path free
  /// to disagree with the first, which is the failure this validation exists to
  /// remove. The certificates themselves are minted and Root-signed moments
  /// earlier by the same code that verifies them.
  ///
  /// `async` and not an arrow: a refusal has to reach the caller as a *failed
  /// future*, the way [capture]'s does, rather than as a synchronous throw out of
  /// the call expression that no `.catchError` on the result could see. The body
  /// still runs to `_authorAndQueue` without an intervening `await`, so the
  /// authoring queue slot is claimed in call order exactly as before.
  Future<String> captureControl(Uint8List payload) async {
    final decoded = ControlPayload.decode(parseBody(frameBody(payload)));
    decoded.requireServedType();
    decoded.requireChainLinkShape();
    return _authorAndQueue(opClass: opClassControl, payload: payload, keyEpoch: 0);
  }

  /// Author a class-4 compaction snapshot, and self-apply it.
  ///
  /// [capture]'s discipline to the letter — round-trip the payload through the
  /// receive path's own codec, run the receive path's own guards, *then* sign — with
  /// one guard more: [guardOpClassShape] at class 4, so a snapshot whose fields do
  /// not carry their original clocks is a thrown [SyncRejection] here rather than an
  /// op every peer quarantines.
  ///
  /// **The self-apply is a provable no-op**, and this refuses if it ever is not.
  /// Every field of an honest snapshot carries the clock already stored for it, so
  /// reduction skips each one as an equal-HLC idempotent write. A snapshot that
  /// *changes* the compactor's own reduced state is a bug in whatever built it — it
  /// means the clocks are not the joined ones — and it must never be signed. The
  /// check runs *before* [_authorAndQueue], as a thrown [StateError] rather than an
  /// `assert`: an assertion is stripped from release builds and, worse, ran after
  /// the outbox row and `author_state` were already durable, so a dishonest snapshot
  /// shipped silently. Applying first is safe precisely because an honest snapshot
  /// is a no-op — nothing is undone when nothing changed — and the apply plus its
  /// before/after fingerprint check run inside one [SyncDatabase.transaction] so a
  /// *dishonest* snapshot's mutation rolls back with the throw rather than staying
  /// written until the next rebuild. The reducer's own transaction nests as a
  /// savepoint inside it; [_authorAndQueue] and projection run only once that
  /// transaction has committed the no-op.
  Future<String> captureCompaction(OpPayload snapshot) async {
    final wireBytes = snapshot.encode();
    final decoded = OpPayload.decode(parseBody(frameBody(wireBytes)));
    guardOpClassShape(decoded, opClass: opClassCompaction);
    _reducer.guardPayload(decoded, authorMemberIdHex: identity.memberIdHex);

    final affected = await _db.transaction(() async {
      final before =
          await _entityFingerprint(decoded.collection, decoded.entityId);
      final touched =
          await _reducer.apply(decoded, authorMemberIdHex: identity.memberIdHex);
      final after =
          await _entityFingerprint(decoded.collection, decoded.entityId);
      if (before != after) {
        throw StateError(
          'a compaction snapshot changed its own author\'s reduced state, so its '
          'per-field clocks are not the joined ones: $before -> $after',
        );
      }
      return touched;
    });

    final opId = await _authorAndQueue(
      opClass: opClassCompaction,
      payload: wireBytes,
      keyEpoch: await epochFloor(),
    );
    // No reconcile: the self-apply above is a *provable* no-op — this method
    // refuses the snapshot otherwise — so it changes no domain row and can create
    // no duplicate to fold.
    await projector?.project(affected);
    return opId;
  }

  /// Author a removal that is re-asserted at the clock of the link it removes.
  ///
  /// A repair that drops a link must not stamp the removal with *now*. The
  /// removal says "this link is gone", and the link's own clock is when it was
  /// last asserted — so a removal stamped with the repairer's fresh clock would
  /// also say "and nothing after this ever happened", burying a later
  /// assignment made on another device while the repair was in flight.
  ///
  /// So the removal carries two clocks: the op's own fresh clock (when this
  /// repair happened) and the removed link's clock (what the removal is
  /// about). A class-4 op is what can carry both — `tombstone_hlc` is the field
  /// a class-1 op has no room for, and [guardOpClassShape] fences it to class 4
  /// so the format stays unambiguous.
  ///
  /// **The tombstone clock must be strictly older than the op's own.** A
  /// removal re-asserted at its own clock or later claims no history at all, so
  /// it is refused rather than authored. The receivers' guards check only the
  /// op-level clock, so the author is the one place that stops a re-asserted
  /// clock from being newer than the op that carries it.
  ///
  /// **A refusal here is settled, not repeated.** A removal about a clock
  /// beyond the reducer's skew bound has no stamp this device can mint that
  /// sorts after it — the clock is in the future of this device, and a stamp
  /// past it would be refused by the very reducer that would apply it — so no
  /// op carries that removal from this device while that clock is out of
  /// reach. That is refused for good, as a [SyncRejection], so the op-log
  /// bridge settles the change instead of meeting the same failure on every
  /// start. The removal stays in the merge state at the link's own clock, so
  /// the link it removes stays hidden here, and a rebuild from the op log
  /// carries the removal across: no op carries it, so the log cannot rebuild
  /// it, and the rebuild would otherwise leave the link live again. Every
  /// Device that holds both links makes the same repair and authors its own
  /// removal, which carries the removal to this one. A clock the caller named
  /// that a stamp of this device's own could have beaten is a mistake rather
  /// than a fact about the device, and it stays an [ArgumentError].
  ///
  /// **When the caller names no clock, this device's own clock is advanced past
  /// the link's before the stamp is minted.** The link's clock can be ahead of
  /// this device's clock — it was made by a peer, or before a restart that left
  /// this device's wall clock behind — and a stamp that sorts before the link
  /// it removes is not a removal of that link. A floor beyond the reducer's
  /// skew bound is left alone: a stamp past it would be refused by the very
  /// reducer that would apply it, and a device that cannot write at all is
  /// worse than one whose write loses.
  ///
  /// [capture]'s discipline to the letter — round-trip the payload through the
  /// receive path's own codec, run the receive path's own guards, *then* sign —
  /// with one guard more: [guardOpClassShape] at class 4, so a removal no peer
  /// would apply is a thrown [SyncRejection] here rather than an op every peer
  /// quarantines. It does not reconcile, the same as [capture]: a removal
  /// removes a link, and no domain row is left to duplicate.
  ///
  /// [isCancelled] is the one [capture] describes.
  Future<String> captureReassertedTombstone({
    required String collection,
    required String entityId,
    required Hlc tombstoneClock,
    Map<String, Object?> fields = const {},
    Hlc? clock,
    bool Function()? isCancelled,
  }) async {
    final opClock = clock ?? _implicitStampPast(tombstoneClock);
    if (!(tombstoneClock < opClock)) {
      if (_clock.canAdvancePastWithinBound(
        tombstoneClock,
        skewBoundMs: _reducer.futureSkewBoundMs,
      )) {
        throw ArgumentError.value(
          tombstoneClock,
          'tombstoneClock',
          'a removal re-asserted at a clock that is not older than the op\'s own '
              '($opClock) is not a removal of that link',
        );
      }
      throw SyncRejection(
        SyncRejectionReason.hlcInTheFuture,
        'a removal re-asserted at $tombstoneClock has no stamp this device can '
            'mint that sorts after it',
      );
    }
    final payload = OpPayload(
      collection: collection,
      entityId: entityId,
      hlc: opClock,
      // A class-4 op needs a clock per field: the removal's own, so the fields
      // identify the row and revive nothing.
      fields: {
        for (final entry in fields.entries)
          entry.key: FieldWrite(entry.value, hlc: tombstoneClock),
      },
      tombstone: true,
      tombstoneHlc: tombstoneClock,
    );
    final wireBytes = payload.encode();
    final decoded = OpPayload.decode(parseBody(frameBody(wireBytes)));
    guardOpClassShape(decoded, opClass: opClassCompaction);
    _reducer.guardPayload(decoded, authorMemberIdHex: identity.memberIdHex);
    final opId = await _authorAndQueue(
      opClass: opClassCompaction,
      payload: wireBytes,
      keyEpoch: await epochFloor(),
      isCancelled: isCancelled,
    );
    final affected =
        await _reducer.apply(decoded, authorMemberIdHex: identity.memberIdHex);
    await projector?.project(affected);
    return opId;
  }

  /// The stamp for a removal whose own clock the caller did not name.
  ///
  /// The stamp has to sort after the clock the removal is about, so this
  /// device's clock is advanced past that clock before the stamp is minted.
  /// The floor is left alone when it is beyond the reducer's skew bound: a
  /// stamp past that bound would be refused by the very reducer that would
  /// apply it, and a device that cannot write at all is worse than one whose
  /// write loses.
  Hlc _implicitStampPast(Hlc tombstoneClock) {
    _clock.advancePastWithinBound(
      tombstoneClock,
      skewBoundMs: _reducer.futureSkewBoundMs,
    );
    return _clock.send();
  }

  /// The removals this device's own outbox already carries.
  ///
  /// The outbox is this device's record of what it authored: a row is kept
  /// after the server acknowledges it, and only a lost founding race deletes
  /// one — and then the op never reached the log, so the removal it carried
  /// was never published either, and publishing it again is right.
  ///
  /// **The merge state cannot answer this.** A removal published at its own
  /// clock is *equal* to the removal the merge state holds, so it stays
  /// device-stamped there — exactly like a removal that was never published.
  /// A second pass finds both, and only this read tells them apart.
  ///
  /// The key is `(collection, entity id, the removal's own clock)`: the clock
  /// is kept whole, because that is what the published op carries.
  Future<Set<(String, String, Hlc)>> removalsCarriedByOutbox() async {
    final rows = await (_db.select(_db.outbox)
          ..where((row) => row.workspaceId.equals(workspaceId)))
        .get();
    final removals = <(String, String, Hlc)>{};
    for (final row in rows) {
      final OpPayload payload;
      try {
        final parts = splitEnvelope(row.envelope);
        final header = OpHeader.parse(parts.header);
        // Only a class-4 op can carry a removal's clock of its own: a class-1
        // op has one clock for the whole op, and a control or a prune op
        // carries no content at all.
        if (header.opClass != opClassCompaction) continue;
        // The **same** dispatch the rebuild uses, and not a second decode.
        payload = await _decodeContentPayload(header, parts.header, parts.body);
        guardOpClassShape(payload, opClass: header.opClass);
      } on SyncRejection {
        // A row this device cannot read — a missing epoch key, most likely —
        // names no removal this read can vouch for. It stays as the evidence
        // it is.
        continue;
      }
      final removal = _removalCarriedBy(payload);
      if (removal != null) removals.add(removal);
    }
    return removals;
  }

  /// When this device first authored into the Workspace, under any key, or null
  /// when it never has. Enrolment writes the first row and acknowledged rows are
  /// kept, so this is when the device joined the account.
  Future<int?> firstAuthoredAtUtcMs() async {
    final first = await (_db.select(_db.outbox)
          ..where((row) => row.workspaceId.equals(workspaceId))
          ..orderBy([(row) => OrderingTerm(expression: row.id)])
          ..limit(1))
        .getSingleOrNull();
    return first?.capturedAt.millisecondsSinceEpoch;
  }

  /// The removal this op carries at a clock of its own, when it carries one.
  (String, String, Hlc)? _removalCarriedBy(OpPayload payload) {
    final removal = payload.tombstoneHlc;
    if (!payload.tombstone || removal == null) return null;
    return (payload.collection, payload.entityId, removal);
  }

  /// Author this Workspace's former-key writes again under this device's key.
  ///
  /// A device that enrolled again under a new key holds two authors' rows in
  /// one outbox: the writes its former key signed and never sent, and the ones
  /// the new key has signed since. The former key's writes are the user's own
  /// work, and the new key cannot post them: the server numbers a Member's
  /// writes per Member, so the former key's bytes under the new key would
  /// claim a position that belongs to another Member.
  ///
  /// So each write is authored **again**, under this key, at its own original
  /// clocks. The clocks are what make it the same write rather than a new one:
  /// a field's clock is the one the original carried, so on every device the
  /// re-assertion compares equal to what is already stored and changes
  /// nothing — including on this one, where the write was reduced when it was
  /// first authored. A write that *is* missing locally (the local state was
  /// rebuilt while the write was unsent) is restored by the same re-assertion,
  /// because an absent field loses to any clock.
  ///
  /// **Class 4, not class 1.** A class-1 op carries one clock for the whole
  /// op; a class-4 op carries a clock per field and a tombstone's own clock,
  /// which is the only way to re-assert a write at the clocks it was made at.
  /// The server admits a class-4 op from an owner, and every receiver reduces
  /// it through the same machinery a class-1 op goes through.
  ///
  /// **The source row is stamped, not deleted.** The former key's row stays —
  /// it is that Member's record of what it authored — and the stamp is what
  /// says the carry-over has happened, so a second activation does not author
  /// it again.
  ///
  /// **What the count covers.** Every former key's row this call has dealt
  /// with: the writes it authored again under this key, and the control and
  /// prune ops it stamped as history because they are another Member's
  /// authority record and are not sent again. A caller that asks for a flush
  /// when the count is above zero is asking for the settlement that follows
  /// the upload — and a device whose former key left only control or prune
  /// ops has nothing to upload, but still has an alarm to settle.
  Future<int> carryOverWritesOfFormerKeys() async {
    final rows = await (_db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.isNotNull() &
              row.authorMemberId.equals(identity.memberId).not() &
              row.sentAt.isNull() &
              row.carriedOverAt.isNull())
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    var dealtWith = 0;
    for (final row in rows) {
      final OpHeader header;
      try {
        header = OpHeader.parse(splitEnvelope(row.envelope).header);
      } on SyncRejection {
        // A row whose header does not parse is a row nothing can be read from.
        // It stays unstamped and unstamped is honest: it is still owed.
        continue;
      }
      if (header.opClass != opClassContent &&
          header.opClass != opClassCompaction) {
        // A control or prune op signed under the former key is that key's
        // authority record. Re-signing it under a new key would be a second
        // authority for the same act, so it is kept as history and not sent
        // again. Stamped, because it is not owed.
        await _stampCarriedOver(row.id);
        dealtWith += 1;
        continue;
      }
      final parts = splitEnvelope(row.envelope);
      final OpPayload original;
      try {
        original = await _decodeContentPayload(header, parts.header, parts.body);
      } on SyncRejection {
        // A write this device cannot read yet — a missing epoch key, most
        // likely — is a delivery gap, not a dead write. It stays unstamped, so
        // a later activation tries again once the key has arrived.
        continue;
      }
      final carried = OpPayload(
        collection: original.collection,
        entityId: original.entityId,
        // The op-level clock is this author's own: the reducer checks the
        // op-level clock against the header's author, and this op is this
        // Member's.
        hlc: _clock.send(),
        fields: {
          for (final entry in original.fields.entries)
            entry.key: FieldWrite(
              entry.value.value,
              hlc: original.clockFor(entry.key),
            ),
        },
        tombstone: original.tombstone,
        tombstoneHlc:
            original.tombstone ? original.effectiveTombstoneHlc : null,
      );
      final wireBytes = carried.encode();
      final decoded = OpPayload.decode(parseBody(frameBody(wireBytes)));
      guardOpClassShape(decoded, opClass: opClassCompaction);
      _reducer.guardPayload(decoded, authorMemberIdHex: identity.memberIdHex);
      await _authorAndQueue(
        opClass: opClassCompaction,
        payload: wireBytes,
        keyEpoch: await epochFloor(),
      );
      // Applied here rather than through [captureCompaction]: that method's
      // no-op assertion refuses a snapshot that changes its own author's
      // reduced state, and a re-assertion of a write whose local state was
      // rebuilt *does* change it — which is the point of the re-assertion.
      final affected =
          await _reducer.apply(decoded, authorMemberIdHex: identity.memberIdHex);
      await projector?.project(affected);
      await _stampCarriedOver(row.id);
      dealtWith += 1;
    }
    return dealtWith;
  }

  /// Whether this device's outbox still holds rows a **former key** signed.
  ///
  /// The durable signal that this device was set up again under a new key:
  /// the former key's rows stay in the outbox for good — they are that
  /// Member's record of what it authored — and this device's own rows are
  /// the only other ones there.
  ///
  /// A row with no author is not counted: a row written before the outbox
  /// learned who signed it belongs to whichever key this device had then,
  /// and cannot be attributed to a former one.
  Future<bool> holdsRowsFromFormerKeys() async {
    final row = await (_db.select(_db.outbox)
          ..where((row) =>
              row.authorMemberId.isNotNull() &
              row.authorMemberId.equals(identity.memberId).not())
          ..limit(1))
        .getSingleOrNull();
    return row != null;
  }

  /// The latest clock this device holds for anything it has reduced.
  ///
  /// **A write this device authors has to be past this.** The merge rule is
  /// last-writer-wins by clock: a write whose clock is not newer than the
  /// value it replaces is dropped — here and on every peer — and nothing says
  /// so when it happens. A device that is set up again under a new key starts
  /// with a fresh clock, while the values it holds were written under the old
  /// key's clock. Without this floor the first write after the change can be
  /// older than the value it replaces, and the user's edit is lost.
  ///
  /// The floor is over the whole store, not one Workspace: the clock is one
  /// per device, and a clock ahead of everything it holds is safe while a clock
  /// behind any of it is not.
  ///
  /// Null when this device holds nothing yet — there is nothing to be behind.
  Future<Hlc?> clockFloor() async {
    final field = await (_db.select(_db.fieldClocks)
          ..orderBy([
            (row) =>
                OrderingTerm(expression: row.wallMs, mode: OrderingMode.desc),
            (row) =>
                OrderingTerm(expression: row.counter, mode: OrderingMode.desc),
          ])
          ..limit(1))
        .getSingleOrNull();
    final tombstone = await (_db.select(_db.rowTombstones)
          ..orderBy([
            (row) =>
                OrderingTerm(expression: row.wallMs, mode: OrderingMode.desc),
            (row) =>
                OrderingTerm(expression: row.counter, mode: OrderingMode.desc),
          ])
          ..limit(1))
        .getSingleOrNull();
    if (field == null && tombstone == null) return null;
    final candidates = [
      if (field != null) Hlc(field.wallMs, field.counter, field.memberIdHex),
      if (tombstone != null)
        Hlc(tombstone.wallMs, tombstone.counter, tombstone.memberIdHex),
    ];
    return candidates.reduce((a, b) => a > b ? a : b);
  }

  /// Say that a former key's row has been carried over.
  ///
  /// The stamp is the only thing that changes: the row keeps its bytes, its
  /// position and its author.
  Future<void> _stampCarriedOver(int outboxRowId) async {
    await (_db.update(_db.outbox)..where((row) => row.id.equals(outboxRowId)))
        .write(OutboxCompanion(carriedOverAt: Value(_now())));
  }

  /// Author a class-5 prune. Nothing is applied here — see below.
  ///
  /// The codec round-trip enforces the shape rules (non-empty, no duplicate on
  /// either key, bounded), and suite 0x00 is picked by
  /// [mustStayPlaintextOpClasses] rather than by anything this method decides.
  ///
  /// **The compactor does not insert its own attestations at authoring**, and that
  /// is deliberate rather than an omission. A `pruned_attestations` row carries the
  /// prune's transport seq, which does not exist until the server appends; the
  /// alternative was a nullable-seq special case plus an echo-time backfill. Instead
  /// the rows land when the prune's own echo comes back through the ordinary class-5
  /// receive path — one code path for every device, author included. It costs
  /// nothing (the compactor's `op_log` holds the full history, so its own verdicts
  /// never need the bridge) and it buys a self-check: the echo's cross-check runs
  /// against the very rows the attestations were minted from, so a mismatch there
  /// would be the compactor accusing itself.
  Future<String> capturePrune(PrunePayload prune) async {
    final wireBytes = prune.encode();
    // Decoded and discarded, exactly as [capture] does: what matters is that the
    // bytes survive the receiver's own codec before they are signed.
    PrunePayload.decode(parseBody(frameBody(wireBytes)));
    return _authorAndQueue(
      opClass: opClassPrune,
      payload: wireBytes,
      keyEpoch: await epochFloor(),
    );
  }

  /// One entity's reduced fields and their clocks, as one comparable string.
  ///
  /// Only [captureCompaction]'s no-op assertion reads it, which is why it is a
  /// fingerprint rather than a structured value: the question is "did anything
  /// move", and a string answers it without a second equality to maintain.
  Future<String> _entityFingerprint(String collection, String entityId) async {
    final rows = await _db.customSelect(
      'SELECT f.field AS field, f.value_json AS value_json, c.wall_ms AS wall_ms, '
      'c.counter AS counter, c.member_id_hex AS member_id_hex '
      'FROM reduced_fields f JOIN field_clocks c '
      '  ON c.collection = f.collection AND c.entity_id = f.entity_id '
      ' AND c.field = f.field '
      'WHERE f.collection = ? AND f.entity_id = ? ORDER BY f.field',
      variables: [Variable<String>(collection), Variable<String>(entityId)],
      readsFrom: {_db.reducedFields, _db.fieldClocks},
    ).get();
    final tombstone = await (_db.select(_db.rowTombstones)
          ..where((row) =>
              row.collection.equals(collection) & row.entityId.equals(entityId)))
        .getSingleOrNull();
    return [
      for (final row in rows)
        '${row.read<String>('field')}=${row.read<String>('value_json')}'
            '@${row.read<int>('wall_ms')}.${row.read<int>('counter')}'
            '.${row.read<String>('member_id_hex')}',
      if (tombstone != null)
        'tombstone@${tombstone.wallMs}.${tombstone.counter}.${tombstone.memberIdHex}',
    ].join('|');
  }

  /// The whole log including superseded rows — the **history view** (#555).
  ///
  /// A read, not a sync: the envelopes are returned and deliberately **not** fed
  /// through the receive pipeline. A device asking for history already holds the
  /// state those ops reduced to, so re-receiving them would grow the quarantine and
  /// the alarm table for no gain — and a compacted position is one the chain floor
  /// already accounts for.
  Future<List<PulledOp>> history({int since = 0}) async {
    final ops = <PulledOp>[];
    var cursor = since;
    while (true) {
      final page = await transport.pullOps(
        workspaceId,
        since: cursor,
        limit: pullPageLimit,
        includeCompacted: true,
      );
      if (page.ops.isEmpty) break;
      ops.addAll(page.ops);
      final highest = page.ops.map((op) => op.seq).reduce(max);
      // The same no-forward-progress stop `pull` uses: a server ignoring `since`
      // on a log longer than one page would otherwise page for ever.
      if (highest <= cursor) break;
      cursor = highest;
      if (!page.hasMore) break;
    }
    return ops;
  }

  /// Every logged op that writes to one entity, oldest first — the scan a
  /// compaction pass finds its targets with.
  ///
  /// Lives here rather than in `compaction.dart` because decoding a body needs the
  /// suite dispatch and the epoch keys, and both belong to this class. Control and
  /// prune ops are excluded structurally: they carry no entity write, and both are
  /// exempt from compaction anyway.
  ///
  /// A full decode-scan of the log, and accepted as such for v1: there is no entity
  /// index on `op_log`, and compaction is a rare background pass rather than
  /// something on a read path. If it ever becomes hot, an index over the decoded
  /// `(collection, entity_id)` is the fix, and this is the one call site to change.
  Future<List<LoggedEntityOp>> loggedOpsForEntity({
    required String collection,
    required String entityId,
  }) async {
    final rows = await (_db.select(_db.opLog)
          ..where((row) => row.workspaceId.equals(workspaceId))
          ..orderBy([(row) => OrderingTerm(expression: row.seq)]))
        .get();
    final matches = <LoggedEntityOp>[];
    for (final row in rows) {
      try {
        final parts = splitEnvelope(row.envelope);
        final header = OpHeader.parse(parts.header);
        if (header.opClass != opClassContent && header.opClass != opClassCompaction) {
          continue;
        }
        final payload =
            await _decodeContentPayload(header, parts.header, parts.body);
        if (payload.collection != collection || payload.entityId != entityId) {
          continue;
        }
        matches.add((
          seq: row.seq,
          authorMemberId: header.authorMemberId,
          authorSeq: header.authorSeq,
          opClass: header.opClass,
          envelope: row.envelope,
        ));
      } on SyncRejection {
        // Bytes this device can no longer read are bytes it cannot claim to be
        // superseding. Skipping them is the fail-closed answer: a prune must attest
        // what it has actually accounted for.
        continue;
      }
    }
    return matches;
  }

  /// Every logged entity op, bucketed by `(collection, entity_id)` in one scan.
  ///
  /// The compaction sweep's shape: [Compactor.compactionCandidates] weighs every
  /// entity at once, and asking [loggedOpsForEntity] per entity would re-decode the
  /// whole `op_log` once per entity — O(entities × log) full decodes on a mature
  /// store. This decodes each row once and buckets it by the decoded
  /// `(collection, entity_id)`, so the sweep costs a single scan. Same structural
  /// exclusions and the same fail-closed skip on unreadable bytes as the per-entity
  /// scan, because it is the same scan.
  Future<Map<(String, String), List<LoggedEntityOp>>> loggedOpsByEntity() async {
    final rows = await (_db.select(_db.opLog)
          ..where((row) => row.workspaceId.equals(workspaceId))
          ..orderBy([(row) => OrderingTerm(expression: row.seq)]))
        .get();
    final buckets = <(String, String), List<LoggedEntityOp>>{};
    for (final row in rows) {
      try {
        final parts = splitEnvelope(row.envelope);
        final header = OpHeader.parse(parts.header);
        if (header.opClass != opClassContent &&
            header.opClass != opClassCompaction) {
          continue;
        }
        final payload =
            await _decodeContentPayload(header, parts.header, parts.body);
        (buckets[(payload.collection, payload.entityId)] ??= []).add((
          seq: row.seq,
          authorMemberId: header.authorMemberId,
          authorSeq: header.authorSeq,
          opClass: header.opClass,
          envelope: row.envelope,
        ));
      } on SyncRejection {
        continue;
      }
    }
    return buckets;
  }

  /// Every chain position a verified prune has attested, by author.
  ///
  /// Read by the compaction pass so it never proposes a target twice, and by the
  /// floor computation. Exposed rather than kept private because #575's predicate
  /// has to measure against the same set (see [effectiveChainHeadSeq]).
  Future<List<PrunedAttestationRow>> prunedAttestations({String? authorMemberId}) =>
      (_db.select(_db.prunedAttestations)
            ..where((row) => authorMemberId == null
                ? row.workspaceId.equals(workspaceId)
                : row.workspaceId.equals(workspaceId) &
                    row.authorMemberId.equals(authorMemberId))
            ..orderBy([(row) => OrderingTerm(expression: row.authorSeq)]))
          .get();

  /// The ranges of a chain the User accepted as missing, by author (#975).
  ///
  /// Shaped like [prunedAttestations] and read by the same floor walk: a prune
  /// attests a position the log does not hold because a signed op said what was
  /// there, while an accepted hole is a range the log will never hold because
  /// the User agreed that it never arrived. Both let the chain floor reach past
  /// the log; only the hole is a decision.
  ///
  /// Ordered by the first missing position, so a reader can walk the ranges in
  /// the order the chain reaches them.
  Future<List<AcceptedChainHoleRow>> acceptedChainHoles({
    String? authorMemberId,
  }) =>
      (_db.select(_db.acceptedChainHoles)
            ..where((row) => authorMemberId == null
                ? row.workspaceId.equals(workspaceId)
                : row.workspaceId.equals(workspaceId) &
                    row.authorMemberId.equals(authorMemberId))
            ..orderBy([
              (row) => OrderingTerm(expression: row.firstMissingAuthorSeq),
            ]))
          .get();

  /// Tail of the authoring queue: every `_authorAndQueue` waits on it.
  ///
  /// The chain head is *read* by [_authorChain], the envelope is *signed*
  /// against it, and only then does a transaction advance it — so the head
  /// cannot be re-read under the write lock, and one transaction cannot cover
  /// the whole ceremony. Two `capture()`/`captureControl()` calls that are not
  /// awaited sequentially would otherwise both observe the same head and mint
  /// two signed envelopes claiming one `author_seq` with one `prev_author_hash`:
  /// a fork this device authored against itself, which the server refuses with
  /// `author_chain_conflict` and which [chainVerdict] reads as an integrity
  /// event. No constraint catches it either — `op_log`'s unique
  /// `(workspace, author, author_seq)` index guards the *receive* path, while
  /// `outbox` and `author_state` hold no such key. Serialising the ceremony is
  /// therefore what makes one slot hold one op on the authoring side.
  Future<void> _authoring = Future<void>.value();

  /// [keyEpoch] is spelled at every call site rather than defaulted: a content op
  /// that silently inherited 0 would be refused by its own author the moment the
  /// floor rose above it, and the exemption that makes 0 correct belongs to
  /// control ops alone.
  Future<String> _authorAndQueue({
    required int opClass,
    required Uint8List payload,
    required int keyEpoch,
    bool Function()? isCancelled,
  }) {
    final authored = _authoring.then((_) => _authorAndQueueLocked(
          opClass: opClass,
          payload: payload,
          keyEpoch: keyEpoch,
          isCancelled: isCancelled,
        ));
    // A refused or failed author must not wedge the queue behind it: the next
    // caller waits for this one to *finish*, not to succeed. The error still
    // reaches the caller through the future returned here.
    _authoring = authored.then<void>((_) {}, onError: (Object _) {});
    return authored;
  }

  Future<String> _authorAndQueueLocked({
    required int opClass,
    required Uint8List payload,
    required int keyEpoch,
    bool Function()? isCancelled,
  }) async {
    // The floor is consulted on **authoring**, which is where it bites: refusing
    // to build an envelope below it is what makes a rotation stick rather than
    // being undone by the next offline write. Control ops are exempt — a `rotate`
    // that raises the floor cannot be required to already clear it — and a content
    // op reaches here at the current epoch, so this fires only for a genuinely
    // stale epoch an explicit caller supplied.
    if (opClass != opClassControl) {
      final floor = await epochFloor();
      if (keyEpoch < floor) {
        throw SyncRejection(
          SyncRejectionReason.keyEpochBelowFloor,
          'refusing to author at key_epoch $keyEpoch, below this Workspace\'s '
          'floor of $floor',
        );
      }
    }
    // **Encryption is a fact about the epoch, not a mode this client is in.** A
    // content op is sealed iff this device holds `K_{w,keyEpoch}`, so turning
    // encryption on is the arrival of a key and nothing else — no switch, no
    // per-call flag, and no way for two ops at one epoch to disagree about the
    // suite. Control ops are `plaintext_v1` for ever (the server materialises their
    // payloads and holds no key), which is why the lookup is skipped for them
    // rather than merely expected to miss.
    // [mustStayPlaintextOpClasses] rather than a bare control test: a prune is
    // 0x00 for ever for the same reason a control op is — the server acts on the
    // payload and holds no key — so the lookup is skipped rather than merely
    // expected to miss.
    final workspaceKey = mustStayPlaintextOpClasses.contains(opClass)
        ? null
        : await workspaceKeys.keyFor(workspaceId, keyEpoch);
    if (workspaceKey == null &&
        !mustStayPlaintextOpClasses.contains(opClass) &&
        keyEpoch > 0) {
      // **A missing key is never permission to emit plaintext.** The exemption is
      // [mustStayPlaintextOpClasses], not a bare control test: a prune is 0x00 for
      // ever for the same reason a control op is, so a missing key at epoch >= 1 is
      // never its problem — forcing it through this guard would kill compaction
      // pruning on every rotated Workspace. Above epoch 0 the epoch exists only
      // because a `rotate` created it, and a rotate commits to a wrap set before it
      // is authored — so "no key at epoch >= 1" is always a delivery gap on this
      // device for a *sealed* class, never a legitimately unkeyed epoch. Sealing is
      // still a fact about the epoch rather than a mode; this is the one case where
      // the fact cannot be read off the key alone. Authoring `plaintext_v1` here
      // would put the user's content on the server in the clear at an epoch that is
      // supposed to be encrypted, and every peer holding the key would refuse it as
      // `plaintext_at_encrypted_epoch` — a silent divergence where the capture
      // looks saved locally and reaches nobody. Refusing is loud and heals: the
      // pull tail fetches the wrap and the next capture seals.
      throw SyncRejection(
        SyncRejectionReason.missingEpochKey,
        'refusing to author at key_epoch $keyEpoch without K_{w,$keyEpoch}: the '
        'epoch is keyed and this device does not hold its key yet',
      );
    }
    final chain = await _authorChain();
    final header = OpHeader(
      workspaceId: workspaceId,
      opClass: opClass,
      suite: workspaceKey == null ? suitePlaintextV1 : suiteAeadV1,
      keyEpoch: keyEpoch,
      opId: _newOpId(),
      authorMemberId: identity.memberId,
      authorKeyId: identity.keyId,
      authorSeq: chain.nextAuthorSeq,
      prevAuthorHash: chain.lastEnvelopeHash,
      // Minted here and written into the header *before* it is serialized, so the
      // AAD and the signature both cover it. Zero under 0x00, as the codec requires.
      nonce: workspaceKey == null ? null : randomBytes(_nonceEntropy, nonceBytes),
    );
    final framedBody = frameBody(payload);
    // The same 158 bytes are the AAD here and the AAD on receive: `serialize()` is
    // a pure function of the header, and `buildEnvelope` calls it again to lay the
    // envelope out, so there is one definition of those bytes rather than a copy to
    // keep in step.
    final body = workspaceKey == null
        ? framedBody
        : await sealBody(
            headerBytes: header.serialize(),
            framedBody: framedBody,
            workspaceKey: workspaceKey,
          );
    final envelope = await identity.signer.buildEnvelope(header, body);

    await _db.transaction(() async {
      await _db.into(_db.outbox).insert(
            OutboxCompanion.insert(
              workspaceId: workspaceId,
              opId: header.opId,
              authorSeq: header.authorSeq,
              envelope: envelope,
              capturedAt: _now(),
              authorMemberId: Value(identity.memberId),
            ),
          );
      await _db.into(_db.authorState).insertOnConflictUpdate(
            AuthorStateCompanion.insert(
              workspaceId: workspaceId,
              memberId: identity.memberId,
              nextAuthorSeq: header.authorSeq + 1,
              lastEnvelopeHash: envelopeHash(envelope),
            ),
          );
      // Asked here, after the writes, because every await above is one a
      // cancellation can land in. Throwing rolls the writes back.
      if (isCancelled?.call() ?? false) throw const AuthoringCancelled();
    });
    return header.opId;
  }

  /// Random UUIDv4, namespaced by the author in the uniqueness key
  /// `(workspace, author, op_id)` — one member cannot burn another's op id
  /// space (review F13).
  String _newOpId() => const Uuid().v4();

  Future<({int nextAuthorSeq, Uint8List lastEnvelopeHash})> _authorChain() async {
    final state = await (_db.select(_db.authorState)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.memberId.equals(identity.memberId)))
        .getSingleOrNull();
    return (
      nextAuthorSeq: state?.nextAuthorSeq ?? 1,
      lastEnvelopeHash: state?.lastEnvelopeHash ?? Uint8List(prevAuthorHashBytes),
    );
  }

  // --- Sync -----------------------------------------------------------------

  /// Flush the outbox, then pull. A transport failure on either half leaves the
  /// queue and the cursor exactly where they were.
  ///
  /// Returns the post-sync [SyncHealth] — what the sync indicator reads.
  Future<SyncHealth> sync() async {
    await flushOutbox();
    await pull();
    return health();
  }

  /// Post everything unsent, and record a verdict when the server refuses our
  /// own history.
  ///
  /// A chain conflict is caught here and never rethrown. Single-writer-per-member
  /// means a 409 on our own POST is the server disagreeing with what it already
  /// acknowledged, and the fail-closed answer is to keep the outbox exactly as it
  /// is — re-numbering our own ops to fit the server's view would forge this
  /// device's chain. But a wedged *outbox* must never wedge the *pull*: reads keep
  /// working, and the wedge surfaces through [SyncHealth.pendingOpCount], which by
  /// construction makes `clean` false for as long as the queue is stuck.
  ///
  /// **`genesis_not_first` is the one refusal that is not a wedge and not an
  /// accusation.** It says another Root-holder founded this Workspace between our
  /// pull and our POST, which is a race the log-state-conditioned ceremony is
  /// *allowed* to lose (ADR-0031): both devices held Root, both observed an empty
  /// log, and exactly one genesis may exist. Retaining the queue here would wedge
  /// it for ever — our genesis can never become acceptable — so the staged ops go
  /// and the author chain rewinds to what the log actually acknowledges. See
  /// [_dropUnacceptedOps].
  /// The queue is posted in [maxOpsPerBatch] chunks, in `author_seq` order, each
  /// acknowledged before the next goes out. Unchunked, a device that authored
  /// more than the server's cap while offline would re-POST the same oversized
  /// batch on every `sync()`, be refused 413 `batch_too_large` every time, and
  /// never drain — a permanent outage in exactly the offline case the outbox is
  /// for. Chunking in chain order is what keeps the server seeing this author's
  /// positions in the order they were authored.
  ///
  /// **`plaintext_at_encrypted_epoch` is repaired here.** The Workspace was keyed
  /// while this device held unsent content in the clear. The server refused the
  /// batch whole, so those bytes are nowhere but here: they are sealed, signed
  /// again and sent. Without the key they stay queued, and the passphrase resume
  /// is offered to fetch it.
  Future<FlushOutcome> flushOutbox() => _flushOutbox(mayReseal: true);

  Future<FlushOutcome> _flushOutbox({required bool mayReseal}) async {
    final queueGeneration = _outboxQueueGeneration;
    final pending = await (_db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.sentAt.isNull() &
              // **Only this device's own key's rows.** A device that enrolled
              // again under a new key holds the former key's rows in the same
              // outbox, and posting them under the new key's session would
              // claim positions in the new Member's chain that the former
              // Member's ops do not belong to.
              row.authorMemberId.equals(identity.memberId))
          ..orderBy([(row) => OrderingTerm(expression: row.authorSeq)]))
        .get();
    if (pending.isEmpty) {
      await _settleKeptOursRollback();
      await _settleReEnrolledRollback();
      return FlushOutcome.flushed;
    }

    for (var start = 0; start < pending.length; start += maxOpsPerBatch) {
      final chunk = pending.sublist(
        start,
        min(start + maxOpsPerBatch, pending.length),
      );
      // The queue was re-made since this flush read it: what is left of this
      // batch is stale, and the next flush reads the new queue.
      if (queueGeneration != _outboxQueueGeneration) return FlushOutcome.retained;
      try {
        // A duplicate result is still an acknowledgement: the server holds the op.
        await transport.postOps(workspaceId, [for (final row in chunk) row.envelope]);
      } on AuthorChainConflictException catch (conflict) {
        // A refusal for a queue that was re-made mid-flight is stale: it names
        // a position in the old queue, and raising on it could wipe the
        // decision that re-made the queue. The next flush asks again.
        if (queueGeneration != _outboxQueueGeneration) return FlushOutcome.retained;
        await _recordOwnWritesVerdict(conflict, queueGeneration: queueGeneration);
        return FlushOutcome.retained;
      } on PlaintextAtKeyedEpochException catch (refusal) {
        final index = refusal.opIndex;
        // Sealed at most once per flush: a second refusal is not one that
        // sealing answers.
        if (!mayReseal || index == null || index < 0 || index >= chunk.length) {
          return FlushOutcome.retained;
        }
        final refused = chunk[index];
        await refreshEpochKeys();
        final keyEpoch = OpHeader.parse(refused.envelope).keyEpoch;
        if (await workspaceKeys.keyFor(workspaceId, keyEpoch) == null) {
          await markKeyAdoptionPending();
          return FlushOutcome.retained;
        }
        final resealed = await _resealOutboxFrom(
          refused,
          queueGeneration: queueGeneration,
        );
        if (!resealed) return FlushOutcome.retained;
        return _flushOutbox(mayReseal: false);
      } on SyncTransportException catch (refusal) {
        if (refusal.code != genesisNotFirstCode) rethrow;
        // Genesis sits at the head of the queue, so everything still unsent is
        // queued behind it and goes with it — not just this chunk.
        await _dropUnacceptedOps(pending.sublist(start));
        return FlushOutcome.genesisSuperseded;
      }
      // An acknowledgement for the old queue does not count toward the new one.
      if (queueGeneration != _outboxQueueGeneration) return FlushOutcome.retained;
      await _markSent(chunk);
    }
    await _settleKeptOursRollback();
    await _settleReEnrolledRollback();
    return FlushOutcome.flushed;
  }

  /// Seal and sign again every unsent op of this device from [refused] onwards,
  /// in one turn of the authoring queue so no capture interleaves.
  ///
  /// Starts at the refused op and not at the first plaintext one: an earlier row
  /// may be stored already, with the answer lost. Returns false, having written
  /// nothing, if any of it cannot be done.
  Future<bool> _resealOutboxFrom(
    OutboxRow refused, {
    required int queueGeneration,
  }) {
    final resealed = _authoring.then(
      (_) => _resealOutboxFromLocked(refused, queueGeneration: queueGeneration),
    );
    _authoring = resealed.then<void>((_) {}, onError: (Object _) {});
    return resealed;
  }

  Future<bool> _resealOutboxFromLocked(
    OutboxRow refused, {
    required int queueGeneration,
  }) async {
    if (queueGeneration != _outboxQueueGeneration) return false;
    // A position the log holds is spent: a second envelope there would be a fork
    // of this device's own chain.
    final head = await _chainHead(identity.memberId);
    if (head != null && head.authorSeq >= refused.authorSeq) return false;

    final rows = await (_db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.sentAt.isNull() &
              row.authorMemberId.equals(identity.memberId) &
              row.authorSeq.isBiggerOrEqualValue(refused.authorSeq))
          ..orderBy([(row) => OrderingTerm(expression: row.authorSeq)]))
        .get();
    if (rows.isEmpty) return false;

    // The envelope before the refused one does not change, so the chain
    // continues from the link the refused one already names.
    var previousHash = OpHeader.parse(rows.first.envelope).prevAuthorHash;
    final envelopes = <int, Uint8List>{};
    for (final row in rows) {
      final parts = splitEnvelope(row.envelope);
      final old = OpHeader.parse(parts.header);
      final staysPlaintext = mustStayPlaintextOpClasses.contains(old.opClass);
      var framedBody = parts.body;
      Uint8List? workspaceKey;
      if (!staysPlaintext) {
        workspaceKey = await workspaceKeys.keyFor(workspaceId, old.keyEpoch);
        if (workspaceKey == null) return false;
        if (old.suite == suiteAeadV1) {
          // The header is the body's authenticated data, so a sealed body has to
          // be opened under the old one before the link in it changes.
          try {
            framedBody = await openBody(
              headerBytes: parts.header,
              body: parts.body,
              workspaceKey: workspaceKey,
            );
          } on SyncRejection {
            return false;
          }
        }
      }
      final header = OpHeader(
        workspaceId: old.workspaceId,
        opClass: old.opClass,
        suite: workspaceKey == null ? suitePlaintextV1 : suiteAeadV1,
        keyEpoch: old.keyEpoch,
        opId: old.opId,
        authorMemberId: old.authorMemberId,
        authorKeyId: old.authorKeyId,
        authorSeq: old.authorSeq,
        prevAuthorHash: previousHash,
        observedHead: old.observedHead,
        // Always fresh: one nonce never covers two headers.
        nonce: workspaceKey == null ? null : randomBytes(_nonceEntropy, nonceBytes),
      );
      final body = workspaceKey == null
          ? framedBody
          : await sealBody(
              headerBytes: header.serialize(),
              framedBody: framedBody,
              workspaceKey: workspaceKey,
            );
      final envelope = await identity.signer.buildEnvelope(header, body);
      envelopes[row.id] = envelope;
      previousHash = envelopeHash(envelope);
    }

    return _db.transaction(() async {
      if (queueGeneration != _outboxQueueGeneration) return false;
      for (final MapEntry(key: id, value: envelope) in envelopes.entries) {
        await (_db.update(_db.outbox)..where((row) => row.id.equals(id)))
            .write(OutboxCompanion(envelope: Value(envelope)));
      }
      await (_db.update(_db.authorState)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.memberId.equals(identity.memberId)))
          .write(AuthorStateCompanion(lastEnvelopeHash: Value(previousHash)));
      // Flushes already in flight read the bytes this replaces.
      _outboxQueueGeneration++;
      return true;
    });
  }

  /// Resolve the rollback alarm the User settled by keeping this device's own
  /// writes, now that the server has acknowledged the upload.
  ///
  /// **The decision and the resolution are two moments.** The decision is the
  /// User's answer, recorded the moment they answer it; the resolution is the
  /// server acknowledging the re-send that answer asked for. The alarm stands
  /// in between — decided, unresolved, and reported — because the accusation
  /// has not been answered by the server yet.
  ///
  /// Only an alarm the User answered with *keep ours*, and only this member's
  /// own rollback, is settled here. A re-send the server refuses again goes
  /// down the refusal path instead, which re-raises the alarm and takes the
  /// decision with it.
  ///
  /// **The settlement is tied to the re-send, not to the flush that happens to
  /// be running.** A flush that read its queue before the User answered carries
  /// the queued write and not the re-send the answer asked for; if it settled
  /// the accusation, the accusation would be closed over bytes the server has
  /// never been sent. So the accusation is settled only when every row from
  /// the agreed position onwards has been sent — the re-send acknowledged.
  Future<void> _settleKeptOursRollback() async {
    final decided = await (_db.select(_db.integrityAlarms)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.kind.equals(IntegrityAlarmKind.ownWritesRollback.code) &
              row.authorMemberId.equals(identity.memberId) &
              row.resolution.equals(AlarmResolution.keptOurs.code) &
              row.resolvedAt.isNull()))
        .get();
    if (decided.isEmpty) return;
    final now = _now();
    for (final alarm in decided) {
      final from = alarm.repostFromAuthorSeq;
      // No agreed position means no re-send to wait for: the accusation was
      // answered, and there is nothing this flush could acknowledge.
      if (from == null) continue;
      await (_db.update(_db.integrityAlarms)
            ..where((row) =>
                row.id.equals(alarm.id) &
                row.resolvedAt.isNull() &
                // The decision and the position it was taken at, guarded with the
                // rest of the statement: a flush that re-raised the accusation
                // behind this settlement's back has cleared the decision and
                // moved the agreed position, and the answer the User gave was
                // about the smaller accusation. The occurrence count says the
                // same thing the other way round — a re-raise means the
                // accusation has grown since the User was asked.
                row.resolution.equals(AlarmResolution.keptOurs.code) &
                row.occurrenceCount.equals(alarm.occurrenceCount) &
                row.repostFromAuthorSeq.equals(from) &
                _noUnsentOutboxRowFrom(from)))
          .write(IntegrityAlarmsCompanion(resolvedAt: Value(now)));
    }
  }

  /// No outbox row from [from] onwards is still waiting to be sent.
  ///
  /// The re-send the User asked for runs from the position the server and this
  /// device last agreed on, so every row from there onwards is part of it: the
  /// accusation is settled when the last of them has been acknowledged, and not
  /// before.
  ///
  /// **This device's own key's rows only.** A device that enrolled again under a
  /// new key holds the former key's rows in the same outbox, and those rows
  /// stay unsent for good: they are another Member's positions and this key
  /// cannot post them. Counting them here would leave the accusation decided
  /// and unresolved for ever, because a row that can never be sent is a row
  /// that is never acknowledged.
  Expression<bool> _noUnsentOutboxRowFrom(int from) => notExistsQuery(
        _db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorSeq.isBiggerOrEqualValue(from) &
              row.authorMemberId.equals(identity.memberId) &
              row.sentAt.isNull()),
      );

  /// Record the decision to set this device up again under a new key.
  ///
  /// Stamped on every unresolved rollback of this Workspace that the server is
  /// holding ahead of and that this device is the author of: those are the rows
  /// the re-enrolment answers. A rollback the server *lost* writes of is not
  /// one of them — that one is answered by keeping ours, and it carries the
  /// position to repost from.
  ///
  /// **The queue is re-made in the same transaction.** A flush that started
  /// before this decision read a queue the re-enrolment is about to replace,
  /// and the refusal it comes back with — the server holding a position under
  /// the former key that this device never wrote — names that old queue. Read
  /// as current, it would re-raise the alarm and take the decision with it, so
  /// the attempt would end with the accusation unanswered and the choice
  /// withdrawn — the very state the re-enrolment is meant to leave behind. The
  /// refusal is stale in exactly the way keeping ours makes it stale.
  ///
  /// Returns how many rows were stamped.
  Future<int> recordReEnrolmentDecision() async {
    final now = _now();
    return _db.transaction(() async {
      final stamped = await (_db.update(_db.integrityAlarms)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.kind.equals(IntegrityAlarmKind.ownWritesRollback.code) &
                row.authorMemberId.equals(identity.memberId) &
                row.repostFromAuthorSeq.isNull() &
                row.resolution.isNull() &
                row.resolvedAt.isNull()))
          .write(IntegrityAlarmsCompanion(
        resolution: Value(AlarmResolution.reEnrolled.code),
        resolutionDecidedAt: Value(now),
      ));
      // Flushes already in flight read the queue before this decision. Their
      // refusals must not re-raise the alarm and clear it.
      _outboxQueueGeneration++;
      return stamped;
    });
  }

  /// Take the re-enrolment decision back.
  ///
  /// The attempt failed before the new key was stored, so this device is still
  /// the Member it was and the accusation stands unanswered: the choice is
  /// offered again.
  ///
  /// Returns how many rows were withdrawn.
  Future<int> withdrawReEnrolmentDecision() async {
    return (_db.update(_db.integrityAlarms)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.kind.equals(IntegrityAlarmKind.ownWritesRollback.code) &
              row.authorMemberId.equals(identity.memberId) &
              row.repostFromAuthorSeq.isNull() &
              row.resolution.equals(AlarmResolution.reEnrolled.code) &
              row.resolvedAt.isNull()))
        .write(IntegrityAlarmsCompanion(
      resolution: const Value<String?>(null),
      resolutionDecidedAt: const Value<DateTime?>(null),
    ));
  }

  /// Resolve the rollback alarm the User settled by setting this device up
  /// again, now that the carried-over writes have been acknowledged.
  ///
  /// **The decision and the resolution are two moments**, exactly as for *keep
  /// ours*: the decision is the User's answer, recorded when they answer it;
  /// the resolution is the server acknowledging the upload that answer set in
  /// motion. The alarm stands in between — decided, unresolved, and reported —
  /// because the accusation has not been answered by the server yet.
  ///
  /// Two things have to be true before it is settled:
  ///
  /// * **This device is a different Member now.** The alarm was raised about
  ///   the former key's chain, and the alarm row still names the former key as
  ///   its author. A device that is still that Member has not answered the
  ///   accusation at all.
  /// * **The carried-over writes are on the server.** Every former key's
  ///   unsent write has been authored again under this key and sent, and
  ///   nothing this key wrote is still waiting. A write that is still owed is
  ///   a write the server has not acknowledged, and the accusation is not
  ///   settled until it has.
  Future<void> _settleReEnrolledRollback() async {
    final decided = await (_db.select(_db.integrityAlarms)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.kind.equals(IntegrityAlarmKind.ownWritesRollback.code) &
              row.resolution.equals(AlarmResolution.reEnrolled.code) &
              row.resolvedAt.isNull()))
        .get();
    if (decided.isEmpty) return;
    final owed = await (_db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.sentAt.isNull() &
              (row.authorMemberId.equals(identity.memberId) |
                  row.carriedOverAt.isNull())))
        .get();
    if (owed.isNotEmpty) return;
    final now = _now();
    for (final alarm in decided) {
      await (_db.update(_db.integrityAlarms)
            ..where((row) =>
                row.id.equals(alarm.id) &
                row.resolvedAt.isNull() &
                row.resolution.equals(AlarmResolution.reEnrolled.code) &
                // The device really is a different Member than the one the
                // alarm was raised about: the decision was taken about the
                // former key, and only a new key answers it.
                row.authorMemberId.equals(identity.memberId).not() &
                row.occurrenceCount.equals(alarm.occurrenceCount)))
          .write(IntegrityAlarmsCompanion(resolvedAt: Value(now)));
    }
  }

  /// Stamp one acknowledged chunk in a single UPDATE.
  Future<void> _markSent(List<OutboxRow> acknowledged) =>
      (_db.update(_db.outbox)
            ..where((row) => row.id.isIn([for (final row in acknowledged) row.id])))
          .write(OutboxCompanion(sentAt: Value(_now())));

  /// Drop this Workspace's unsent control ops, and rewind the author chain to
  /// the head the log attests.
  ///
  /// **The caller's rows are the only ones dropped.** Two callers, one routine:
  /// a genesis the race is already lost (the flush's case) and an enrolment that
  /// was interrupted before its registration reached the server
  /// ([discardUnsentControlOps]'s case). Both are the same fact: the batch was
  /// never accepted, so the positions its rows claim are unspent.
  ///
  /// **This is not the outbox being edited as evidence.** The outbox is authored
  /// truth about what the *server holds* — that is what the own-writes comparison
  /// reads it for — and none of these rows were accepted: the batch failed whole,
  /// so the positions they claim are unspent. Keeping them would leave the queue
  /// re-posting a genesis that can never be accepted, and leave the author chain
  /// numbered past a slot the server still says is free, which is the second half
  /// of the wedge: the register that has to follow *must* be this author's op 1.
  ///
  /// So the chain is rewound to the head the **log** attests rather than to a
  /// remembered number — after a pull that is the winner's view of us, which for
  /// a device that has just lost a founding race is nothing at all.
  ///
  /// No alarm. A lost race is two honest devices doing the same correct thing.
  Future<void> _dropUnacceptedOps(List<OutboxRow> superseded) async {
    // Read the re-derived head *before* the transaction, so clearing `authorState`
    // and rewriting it are one atomic step. The head derives from `op_log`, which
    // this transaction does not touch, so reading it first is safe — whereas a
    // crash between a separate clear and a separate rewrite would leave the device
    // with no `authorState` at all, and `_authorChain` would then report
    // `nextAuthorSeq: 1` under the zero hash while the log still holds this
    // author's earlier positions: the next op authored would claim a spent slot.
    //
    // Whatever of ours the log *does* hold still owns its positions, so the
    // rewind is a re-derivation and not a reset to one.
    final head = await _chainHead(identity.memberId);
    await _db.transaction(() async {
      for (final row in superseded) {
        await (_db.delete(_db.outbox)..where((r) => r.id.equals(row.id))).go();
      }
      await (_db.delete(_db.authorState)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.memberId.equals(identity.memberId)))
          .go();
      // Left cleared when the log attests no head — a device that has just lost a
      // founding race has nothing of its own in the winner's view of the log.
      if (head != null) {
        await _db.into(_db.authorState).insertOnConflictUpdate(
              AuthorStateCompanion.insert(
                workspaceId: workspaceId,
                memberId: identity.memberId,
                nextAuthorSeq: head.authorSeq + 1,
                lastEnvelopeHash: head.envelopeHash,
              ),
            );
      }
    });
  }

  /// Drop this Workspace's unsent **control** ops, and rewind the author chain
  /// to the head the log attests.
  ///
  /// The case is an enrolment that was interrupted before its registration
  /// reached the server: the queue still holds the registration the server has
  /// never seen, and re-authoring one behind it would claim an author position
  /// the log says is free while the queue says otherwise. Dropping the queued
  /// rows and re-authoring against the freshly pulled head is what keeps the
  /// chain honest — and the head is the log's, not a remembered number.
  ///
  /// **Only control ops are ever dropped.** A queued content op is the user's
  /// own work, and discarding it is not this call's business: every unsent row
  /// is read first, and the call refuses rather than deleting anything if one
  /// of them is not a control op.
  ///
  /// **Only this Member's rows.** A device that enrolled again under a new key
  /// holds the former key's rows in the same outbox, and they are that Member's
  /// history — not this ceremony's queue to discard.
  Future<void> discardUnsentControlOps() async {
    final pending = await (_db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.sentAt.isNull() &
              row.authorMemberId.equals(identity.memberId))
          ..orderBy([(row) => OrderingTerm(expression: row.authorSeq)]))
        .get();
    if (pending.isEmpty) return;
    for (final row in pending) {
      final header = OpHeader.parse(row.envelope);
      if (header.opClass != opClassControl) {
        throw StateError(
          'refusing to discard unsent op ${header.opId}: it is a content op, '
          'and only control ops may be dropped',
        );
      }
    }
    await _dropUnacceptedOps(pending);
  }

  /// The own-writes verdict on one refused POST.
  ///
  /// The client cannot distinguish a server that rolled our writes back from a
  /// device restored off an older local backup, so the detail names both. The
  /// response is identical either way — retain the outbox, re-number nothing —
  /// and un-wedging is an operator action that needs the user in the loop.
  ///
  /// Three outcomes raise `own_writes_rollback`: the server expects a position
  /// at or below the acknowledged head (carries the repost position), beyond
  /// anything this device authored, or more than one past the acknowledged head
  /// (the last two carry none). Anything else raises nothing.
  ///
  /// **The verdict is one transaction with the generation check inside it.**
  /// Keep-ours also runs in a transaction and bumps [_outboxQueueGeneration]
  /// at its end, so the two serialize: a verdict either runs wholly before
  /// keep-ours (which then finds the accusation changed and refuses) or wholly
  /// after it (and sees the new generation and records nothing). A check made
  /// before the reads would leave a window in which keep-ours lands between
  /// the reads and the alarm write, and re-raising clears its decision.
  Future<void> _recordOwnWritesVerdict(
    AuthorChainConflictException conflict, {
    required int queueGeneration,
  }) async {
    await _db.transaction(() async {
      if (queueGeneration != _outboxQueueGeneration) return;
      await _recordOwnWritesVerdictWithin(conflict);
    });
  }

  Future<void> _recordOwnWritesVerdictWithin(
    AuthorChainConflictException conflict,
  ) async {
    final expected = conflict.expectedAuthorSeq;
    if (expected == null) {
      // The race-retry path resolves a raced insert without being able to name a
      // position. That is an ordinary transient conflict, not evidence of
      // anything: no alarm, outbox retained, next sync retries.
      return;
    }
    final acknowledged = await _acknowledgedAuthorSeq();
    final authored = (await _authorChain()).nextAuthorSeq - 1;
    if (expected <= acknowledged) {
      await _raiseAlarm(
        IntegrityAlarmKind.ownWritesRollback,
        authorMemberId: identity.memberId,
        // The position the server and this device last agreed on: everything
        // from here up was acknowledged and is now gone from the server. That
        // is where this device's writes can be put back, so the alarm carries
        // it — a rollback the User answers by keeping its own work needs to
        // know where to start.
        repostFromAuthorSeq: expected,
        detail: 'the server expects author_seq $expected, at or below the '
            '$acknowledged it has already acknowledged — either it rolled this '
            "device's writes back, or this device was restored from an older "
            'local backup and the server is honest. The outbox is retained and '
            'nothing is re-numbered.',
      );
      return;
    }
    if (expected > authored + 1) {
      await _raiseAlarm(
        IntegrityAlarmKind.ownWritesRollback,
        authorMemberId: identity.memberId,
        detail: 'the server expects author_seq $expected, beyond the $authored '
            'this device has ever authored — something may be authoring under '
            "this device's key.",
      );
      return;
    }
    // Between the two: the server holds a position this device never sent, but
    // this device has authored past it. A re-post of an op the server already
    // holds is answered as a duplicate before the position check, so a refusal
    // more than one past the acknowledged head means the server holds, under
    // this device's key, an op this outbox never sent. Exactly one past
    // (`acknowledged + 1`) stays silent: a flush that read its queue before a
    // *keep ours* answer is refused at precisely the first unsent position, and
    // the next flush settles it.
    if (expected > acknowledged + 1) {
      await _raiseAlarm(
        IntegrityAlarmKind.ownWritesRollback,
        authorMemberId: identity.memberId,
        detail: 'the server expects author_seq $expected, past the '
            '$acknowledged it has acknowledged from this device, and this '
            'device never sent the positions in between — something may be '
            "authoring under this device's key, or this device was restored "
            'from an older local backup. The outbox is retained and nothing is '
            're-numbered.',
      );
    }
  }

  /// The highest position of ours the server has acknowledged holding.
  ///
  /// Scoped to this device's own key: the former key's acknowledged rows are
  /// another Member's positions, and comparing them against this Member's
  /// would read a chain the server never mixed.
  Future<int> _acknowledgedAuthorSeq() async {
    final rows = await (_db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.sentAt.isNotNull() &
              row.authorMemberId.equals(identity.memberId))
          ..orderBy([
            (row) => OrderingTerm(expression: row.authorSeq, mode: OrderingMode.desc),
          ])
          ..limit(1))
        .get();
    return rows.isEmpty ? 0 : rows.first.authorSeq;
  }

  /// Pull from the cursor, refusing any regression of it.
  ///
  /// Two rules, and the boundary between them is load-bearing:
  ///
  /// * **Staleness is judged against the `since` this page asked with**, not
  ///   against the cursor as it moves through the page. `since` is a pure client
  ///   parameter, so an op at or below it is something an honest server cannot
  ///   serve. An op *above* it that arrives out of order is a reorder, which is a
  ///   different accusation and heals — judging it against a cursor already
  ///   dragged forward by a later op in the same page would refuse the very
  ///   predecessor that unlocks the rest.
  /// * **The cursor only ever moves forward**, so a reordered page leaves it at
  ///   the highest seq the page carried.
  ///
  /// A page that produces **no forward progress at all ends the pull** — without
  /// that rule a server ignoring `since` on a log longer than one page would keep
  /// `has_more` true against a pinned cursor forever.
  ///
  /// **One pull at a time** — see [_pullInFlight]. A caller that arrives while a
  /// pull is running waits for that pull and for one more after it, rather than
  /// fetching the same ops a second time.
  Future<void> pull() {
    final inFlight = _pullInFlight;
    if (inFlight != null) {
      // A pull is already running. Ask for one more after it — the op this
      // caller cares about may have landed after the running pull fetched its
      // page — and wait for that one instead of racing this one.
      _pullQueued = true;
      return inFlight;
    }
    final completer = Completer<void>();
    _pullInFlight = completer.future;
    unawaited(_runPulls(completer));
    return completer.future;
  }

  /// Run the pull until no further pull is asked for, and settle [completer].
  ///
  /// The loop is the same shape the signal listener's own single-flight uses:
  /// a pull that arrives mid-run is not dropped but coalesced into one more
  /// run, so a burst of pokes costs a bounded number of round-trips rather
  /// than one per poke.
  ///
  /// The failure of a run is the failure of every caller waiting on it: a
  /// transport error leaves the cursor where it was, and the next pull retries
  /// from there.
  Future<void> _runPulls(Completer<void> completer) async {
    try {
      do {
        _pullQueued = false;
        await _pullOnce();
      } while (_pullQueued);
    } catch (error, stackTrace) {
      _pullInFlight = null;
      completer.completeError(error, stackTrace);
      return;
    }
    _pullInFlight = null;
    completer.complete();
  }

  /// One pull, from the cursor to the end of the pages it fetched.
  Future<void> _pullOnce() async {
    var cursor = await _cursor();
    var hasMore = true;
    final affected = <AffectedEntity>{};
    while (hasMore) {
      final since = cursor;
      final page = await transport.pullOps(
        workspaceId,
        since: since,
        limit: pullPageLimit,
      );
      var advanced = false;
      for (final pulled in page.ops) {
        if (pulled.seq <= since) {
          await _refuseStaleServe(pulled, since);
          continue;
        }
        affected.addAll(await _receive(pulled));
        if (pulled.seq > cursor) {
          cursor = pulled.seq;
          await _saveCursor(cursor);
          advanced = true;
        }
      }
      hasMore = page.hasMore && page.ops.isNotEmpty && advanced;
    }
    // A change this device refused for an author key it did not know is
    // re-examined once it knows that key. The gate is the directory's
    // signing-key count: it runs on the first pull after any launch (the count
    // is unknown then) and on a pull that learned a key, and on no other pull,
    // so a standing stranger row costs nothing.
    //
    // Placed first on the tail so that whatever a re-received op sets in
    // motion — a `missing_epoch_key` refusal, a raised epoch floor,
    // the stored rebuild marker — is picked up by the blocks below in the same pull.
    //
    // A control op refused because its predecessor was not applied yet is
    // re-examined once the applied control head has moved (or on the first pull
    // after a launch). The two refusals feed each other — an unchained revoke
    // re-admitted below moves the head, which lets the registration refused
    // behind it in, which teaches a key, which lets that device's unchained grant
    // in — so the two scans run in one loop until neither has anything new to
    // look at. It terminates: each gate value is read *before* its scan and only
    // changes when a scan admits a row, an admitted row is stamped released and
    // leaves both scans' sets, and the rows are finite.
    while (true) {
      var scanned = false;
      final knownSigningKeyCount = directory.knownSigningKeyCount;
      if (knownSigningKeyCount != _knownSigningKeyCountAtLastUnchainedScan) {
        affected.addAll(await _releaseOpsAwaitingMemberRegistration());
        // Stored only after the scan returns, so a storage fault mid-scan — or a
        // key learned during it — re-arms the next pull.
        _knownSigningKeyCountAtLastUnchainedScan = knownSigningKeyCount;
        scanned = true;
      }
      final appliedControlHead = await _appliedControlHeadState();
      final headAtLastScan = _appliedControlHeadAtLastBreakScan;
      if (headAtLastScan == null || !_sameAppliedControlHead(appliedControlHead, headAtLastScan)) {
        affected.addAll(await _releaseOpsAwaitingControlPredecessor());
        _appliedControlHeadAtLastBreakScan = appliedControlHead;
        scanned = true;
      }
      if (!scanned) break;
    }
    // A rotation landed, or something is still waiting on a wrap. The fetch is
    // at most one round-trip per pull, never one per op. When there is a reason
    // to expect the wrap (the flag) it is made at once. Otherwise the stored
    // state alone asks for it, and it is made only once the wait since the last
    // fetch that brought too little is over — so the freshness race F14b names
    // (the wraps PUT landing moments after the rotate op) resolves on a later
    // pull rather than as a mystery decryption failure.
    //
    // The state is both halves: something quarantined for a key, and this device
    // being at a keyed epoch it does not hold the key for. The flag is memory, so
    // a device that exited between a rotate applying and its fetch comes back
    // without it, and with nothing quarantined to fetch on either — see
    // [_lacksCurrentEpochKey].
    final awaitsEpochKey =
        await _hasOpsAwaitingEpochKeys() || await _lacksCurrentEpochKey();
    final fetchRequired = _epochKeyRefreshRequired;
    final fetchesKeyWraps =
        fetchRequired || (awaitsEpochKey && _keyWrapFetchWaitIsOver());
    if (fetchesKeyWraps) {
      await refreshEpochKeys();
      // Cleared only once the fetch has actually happened. A rotate can raise this
      // flag while nothing is quarantined yet — no content at the new epoch has
      // arrived — so clearing it before a fetch that then fails on transport would
      // leave neither the flag nor a quarantine row to trigger the next attempt,
      // and this device would sit keyless at a keyed epoch until unrelated traffic
      // happened to quarantine something.
      _epochKeyRefreshRequired = false;
    }
    // Unconditional on what the fetch learned, or on there being one: a key can
    // also have arrived through the escrow path (an enrolling device adopting the
    // history), and gating the release on *this* fetch having learned something
    // would leave those ops quarantined for ever.
    if (fetchesKeyWraps || awaitsEpochKey) {
      affected.addAll(await _releaseOpsAwaitingEpochKeys());
    }
    if (fetchesKeyWraps) await _setKeyWrapFetchWait(restart: fetchRequired);
    // A rotate raised the floor this pull, so ops quarantined at an epoch that is
    // now established can be released. Placed **after** the key-refresh block above
    // so that when a rotate and its wrap both landed this pull, the key is already
    // remembered before the future-epoch op is re-received. Gated so a pull that
    // applied no floor-raising rotate *and* holds nothing quarantined skips the scan
    // entirely — the re-examination churn AC-4 forbids. The state-based half
    // ([_hasOpsAwaitingEpoch], mirroring [_hasOpsAwaitingEpochKeys]) is the
    // restart-safe fallback: a device torn down after a rotate durably raised the
    // floor but before this scan ran would otherwise lose the transient flag and
    // strand the quarantined op until some unrelated later rotation re-armed it.
    if (_epochFloorRaised || await _hasOpsAwaitingEpoch()) {
      affected.addAll(await _releaseOpsAwaitingEpoch());
      _epochFloorRaised = false;
    }
    // A chain-successor replay was interrupted by a storage fault mid-release,
    // so the winner is a claimant again but the cursor has long since moved past
    // its transport seq — the server will not re-serve it, and re-serving its
    // predecessor does not re-run the scan (the predecessor is already logged).
    // Re-arm the scan here, on the same shape as the epoch re-arm above: the
    // transient flag catches the same-session retry, and the durable
    // `release_started_at` marker ([_hasInterruptedChainReplay]) is the
    // restart-safe fallback across process death. Gated so a pull that
    // interrupted nothing *and* holds no marked row skips the scan — a standing
    // fork never carries the marker, so this re-runs for interrupted replays
    // only and re-raises no fork alarm (AC-4).
    if (_chainSuccessorReplayRetryRequired ||
        await _hasInterruptedChainReplay()) {
      _chainSuccessorReplayRetryRequired = false;
      for (final author in await _authorsWithInterruptedChainReplay()) {
        affected.addAll(await _releaseChainSuccessors(author));
        await _closeUnreleasableReplays(author);
      }
    }
    // A verdict-changing event (a resolved control fork, a late control op, a
    // newly learned epoch key) stored a marker when it happened, so the obligation
    // survives a restart and a rebuild that throws. The marker is cleared below,
    // only after the projection of what the rebuild changed (#1032).
    final rebuildRequiredSince = await _rebuildRequiredSince();
    if (rebuildRequiredSince != null) {
      // The authorization verdicts the content ops applied under are no longer
      // the right ones.
      affected.addAll(await rebuildFromOpLog());
    }
    // Keep the whole batch durable until projection succeeds, including entities
    // removed by the rebuild. An empty pull (or a new client) must retry them.
    if (projector != null) await _recordAwaitingProjection(affected);
    final toRelease = _releaseAfterRebuild.toList();
    // Projection is the tail of the receive order, one pass per batch: an
    // entity touched by three ops in one pull is projected once, from the
    // reduced state all three produced. It reads the durable record of reduced
    // entities as well as this pull's own set, so a change reduced by a pull that
    // later failed is projected by this one (#1031). The recorded rows are
    // deleted only after `project` returns.
    final recorded = projector == null
        ? const <AffectedEntity>{}
        : await _entitiesAwaitingProjection();
    affected.addAll(recorded);
    final touched = await projector?.project(affected);
    // A late control op still owes both its rebuild and projection until this
    // point. Its unreleased row re-arms the rebuild after a process exit.
    for (final rowId in toRelease) {
      await _markReleased(rowId);
      _releaseAfterRebuild.remove(rowId);
    }
    if (recorded.isNotEmpty) await _clearAwaitingProjection(recorded);
    if (rebuildRequiredSince != null) {
      await _clearRebuildRequirement(rebuildRequiredSince);
    }
    // And the convergence passes run on what it changed. This is the route by
    // which a peer's Tag entity first reaches the domain store, so it is where a
    // duplicate `(name, type)` group is folded and a junction stranded on a
    // tombstoned tag is rehomed. Outside any transaction, and never on the author
    // path — see [DomainReconciler.reconcile].
    if (touched != null) await _reconcileProjected(touched);
    // A decision whose projection never reached the screen is still work to be
    // done, and a pull that brings nothing new is enough to do it: the change
    // is in the reduced state, and the recovery puts it back on the screen.
    await _recoverUnprojectedResolutions();
    await _stampPullCompleted();
  }

  /// Record [entities] as reduced and not yet projected, in this Workspace.
  Future<void> _recordAwaitingProjection(Set<AffectedEntity> entities) async {
    for (final entity in entities) {
      await _db.into(_db.entitiesAwaitingProjection).insert(
            EntitiesAwaitingProjectionCompanion.insert(
              workspaceId: workspaceId,
              collection: entity.collection,
              entityId: entity.entityId,
            ),
            mode: InsertMode.insertOrIgnore,
          );
    }
  }

  /// The entities this Workspace reduced and has not yet projected.
  Future<Set<AffectedEntity>> _entitiesAwaitingProjection() async {
    final rows = await (_db.select(_db.entitiesAwaitingProjection)
          ..where((row) => row.workspaceId.equals(workspaceId)))
        .get();
    return {
      for (final row in rows)
        (collection: row.collection, entityId: row.entityId),
    };
  }

  /// Delete exactly the rows [projected] names — by key, never the whole table,
  /// so a row recorded while projection ran stays.
  Future<void> _clearAwaitingProjection(Set<AffectedEntity> projected) async {
    await _db.transaction(() async {
      for (final entity in projected) {
        await (_db.delete(_db.entitiesAwaitingProjection)
              ..where((row) =>
                  row.workspaceId.equals(workspaceId) &
                  row.collection.equals(entity.collection) &
                  row.entityId.equals(entity.entityId)))
            .go();
      }
    });
  }

  /// Run the convergence passes over what this batch projected, and **contain any
  /// failure to the passes themselves**.
  ///
  /// By the time this runs the batch is finished: every op is durable, the cursor
  /// has advanced, and the projection has committed. The reconcile is a *repair*
  /// layered on top of that, not a step of applying the batch — so a fold or
  /// rehome that throws must not take [_stampPullCompleted] down with it. Letting
  /// it propagate would be #605's own defect reintroduced with a new thrower:
  /// ops durable, cursor advanced past the batch, completion never stamped, and
  /// the server never asked for those seqs again.
  ///
  /// So the failure is swallowed and re-armed. Retrying is safe because both
  /// passes are idempotent and both detect from **durable** state — a duplicate
  /// `(name, type)` group and a junction whose `tag_id` has no row — rather than
  /// from the batch. Re-running them finds the same work, and finds nothing once
  /// it is done.
  ///
  /// [_reconcileRetryRequired] exists because the *gate* is batch-derived even
  /// though the work is not: a later pull carrying no tag op would skip the passes
  /// and leave the repair waiting on unrelated traffic. The flag forces one run.
  ///
  /// It is in-memory only, and that is the honest bound rather than an oversight:
  /// losing it to a restart delays the repair to the next tag-touching pull or the
  /// next `rebuildDomainFromOpLog`, both of which re-detect from scratch. Unlike
  /// the hole #605 names, nothing here becomes unreachable — the evidence is the
  /// duplicate row itself, and it does not go away.
  Future<void> _reconcileProjected(Set<String> touched) async {
    final pending = reconciler;
    if (pending == null) return;
    try {
      await pending.reconcile(touched, force: _reconcileRetryRequired);
      _reconcileRetryRequired = false;
    } catch (_) {
      _reconcileRetryRequired = true;
    }
  }

  /// Clear this Workspace's derived state and replay its retained log,
  /// recomputing **only** the authorization verdict.
  ///
  /// **Scoped to the collections this Workspace owns** ([ownsCollection]): the
  /// other Workspace on the Device shares the merge tables, and its log is not
  /// replayed here, so wiping its state would lose it (and delete its domain rows
  /// in the same pull).
  ///
  /// The honest mechanism behind "re-verdict content after a fork resolution".
  /// The reduced substrate is a join-semilattice with **no per-seq lineage**, so
  /// there is no such thing as discarding reduced state back to a seq: the only
  /// correct move is a full rebuild. Every retained envelope (#546) is replayed
  /// through the shipped reducer (#550) in seq order.
  ///
  /// One rule bounds the replay: **reducer-guard refusals are honoured from the
  /// persisted `refusedReason` (#551), never re-evaluated.** Replaying an
  /// `hlc_in_the_future` refusal hours later would flip the answer and diverge
  /// devices — the exact failure `refusedReason` exists to prevent. Only
  /// `no_live_grant` is recomputed, because that is the verdict the fork changed.
  ///
  /// **What no op names is carried across**, whichever device stamped it: every
  /// value and removal merge state held whose clock no logged or taken-upstream
  /// op writes is merged back after the replay — or the projector would delete
  /// rows the user has, and a link a removal hides would come back. Where an op
  /// does name the clock, the verdict on that op — applied or refused — settles
  /// it. Only the winning value is held, so what a refused op had overwritten
  /// cannot be brought back.
  ///
  /// **Idempotent**: running it twice from the same winning chain is a no-op, so
  /// the recovery path can never oscillate. #555 inherits this entry point, since
  /// compaction needs the same one and must keep it correct under pruning.
  ///
  /// **It commits whole or not at all.** What is carried across is held only in
  /// memory between the wipe and the restore, so the reads, the wipe, the replay
  /// and the restore share one sync-store transaction: a throw or a kill leaves
  /// merge state as it was (#1120).
  ///
  /// This is the replay only. Owing it, and clearing what is owed, is the pull
  /// tail's job: the stored marker stays set until the rebuild **and** the
  /// projection of what it changed have finished, so a throw part-way leaves it
  /// owed (#1032).
  ///
  /// **Entities the rebuild *un*-reduces are surfaced too**, which is the whole
  /// reason [_reducedEntities] is read before the wipe. An entity whose every op
  /// became refused reduces to nothing, so the replay never names it — and a
  /// projector told only about what re-applied would leave its domain row
  /// standing as the last visible trace of a quarantined branch. The pre-wipe set
  /// is unioned into the return value, so such an entity reaches
  /// [DomainProjector.project] with no live field and is deleted there.
  ///
  /// The pre-wipe set is the *reduced* state's memory of the entity, and a
  /// device whose rebuild failed before #1120 was fixed can hold reduced state
  /// that was wiped and not rebuilt, with nothing to read it from. The op log is
  /// the evidence that outlived that wipe: an op that was applied and that the
  /// corrected view now refuses names its entity here, so the entity reaches the
  /// projector either way.
  Future<Set<AffectedEntity>> rebuildFromOpLog() =>
      _db.transaction(_wipeAndReplayOpLog);

  /// The body of [rebuildFromOpLog], run only inside its transaction. It must
  /// not read the domain store: the projector holds that store while it waits
  /// for this one, so the two would deadlock.
  Future<Set<AffectedEntity>> _wipeAndReplayOpLog() async {
    final rows = await (_db.select(_db.opLog)
          ..where((row) => row.workspaceId.equals(workspaceId))
          ..orderBy([(row) => OrderingTerm(expression: row.seq)]))
        .get();

    // Read before the wipe: after it there is no way to tell an entity that
    // reduced to nothing from one this device never held.
    final reducedBefore = {
      for (final entity in await _reducedEntities())
        if (ownsCollection(entity.collection)) entity,
    };

    // What the log cannot rebuild: whatever no op names, whichever device
    // stamped it — an import from the vault or a folder, a write not yet pulled
    // back. Wiping it would make the projector delete rows the user has. Read
    // here, and merged back after the replay.
    final heldBefore = [
      for (final change in await host?.allMergeState() ?? const <Change>[])
        if (ownsCollection(change.collection) &&
            !vaultOnlyCollections.contains(change.collection))
          change,
    ];

    // Derived state only. The op log, the outbox, the applied control log and the
    // quarantine are all evidence, and evidence is not edited.
    // Once wiped, an entity removed by replay cannot be rediscovered from
    // reduced state. Queue it atomically with the wipe for projection retry.
    if (projector != null) await _recordAwaitingProjection(reducedBefore);
    final preferences = isPreferencesWorkspace;
    // The vault's bookkeeping is never an op, so the log could not put back
    // what another device minted: it stays.
    Expression<bool> owned(GeneratedColumn<String> collection) => preferences
        ? collection.equals(userPreferencesCollection)
        : collection.equals(userPreferencesCollection).not() &
            collection.isNotIn(vaultOnlyCollections);
    await (_db.delete(_db.reducedFields)..where((row) => owned(row.collection))).go();
    await (_db.delete(_db.fieldClocks)..where((row) => owned(row.collection))).go();
    await (_db.delete(_db.rowTombstones)..where((row) => owned(row.collection))).go();

    final view = await grantsView();
    // The clocks the op log names. The verdict on an op, applied or refused, is
    // what settles whether the values and removal it names survive the rebuild.
    final namedByOps = <_NamedClock>{};
    final affected = <AffectedEntity>{};
    for (final row in rows) {
      final OpHeader header;
      final OpPayload payload;
      try {
        final parts = splitEnvelope(row.envelope);
        header = OpHeader.parse(parts.header);
        // Neither class reduces to anything. A control op carries no content; a
        // prune's effect is `pruned_attestations`, which is *evidence* and so is not
        // among the derived tables the wipe above cleared — replaying it would
        // re-insert rows that never went away.
        if (header.opClass == opClassControl || header.opClass == opClassPrune) {
          continue;
        }
        // The **same** dispatch the receive path uses, and not a second decode: a
        // rebuild that ran `parseBody` on an `aead_v1` body would find every
        // encrypted row unparseable and quietly un-reduce the entire Workspace.
        payload = await _decodeContentPayload(header, parts.header, parts.body);
        guardOpClassShape(payload, opClass: header.opClass);
      } on SyncRejection catch (rejection) {
        if (rejection.reason == SyncRejectionReason.missingEpochKey) {
          // A row skipped for a key this device does not yet hold is a delivery
          // gap, not unparseable bytes: without this flag a rebuild during the
          // post-rotation window would silently un-reduce the new epoch's
          // content until an unrelated event forced another rebuild. The pull
          // tail sees the flag and heals it once the wrap arrives.
          _epochKeyRefreshRequired = true;
        }
        // Bytes that no longer parse cannot be re-applied, and the row stays as
        // the evidence it is. Refusing to replay it is the fail-closed answer.
        // It still names its clocks: what it wrote is not carried across.
        _nameClocks(namedByOps, await _readUnjudged(row.envelope));
        continue;
      }

      // Named whatever the verdict on the op turns out to be.
      _nameClocks(namedByOps, payload);

      final refused = row.refusedReason;
      if (refused != null && refused != SyncRejectionReason.noLiveGrant.code) {
        // A reducer-guard refusal: honoured verbatim, never re-evaluated.
        continue;
      }
      // The question "did the User refuse these bytes for good?" and everything
      // that follows from the answer happen in one transaction. A rejection is
      // recorded in a transaction too, so the two are serialized: if the
      // rejection lands first the change is skipped; if the admission lands
      // first the refusal is released, and the rejection finds nothing left to
      // cover.
      await _db.transaction(() async {
        if (refused != null && await _refusedForGood(row)) {
          // The User refused this change for good, and the log still carries
          // the verdict that refused it. A replay is not a second chance at the
          // User's decision: however the authorization question comes out this
          // time, these bytes are not applied.
          return;
        }

        final authorization = view.verdictFor(
          authorMemberId: header.authorMemberId,
          opClass: header.opClass,
          seq: row.seq,
        );
        if (authorization != null) {
          await _stampRefused(row.seq, authorization.reason);
          // An op that was applied and is now refused loses its place in the
          // reduced state, and the entity it belonged to has to be re-surfaced
          // so the projector hears of the removal. The pre-wipe reduced state
          // names that entity — but only while it still holds it, and a rebuild
          // that failed before #1120 was fixed left it wiped. The op log is the
          // evidence that outlived that wipe, so the entity is named from there:
          // `applied_at` says the op was applied, and the corrected view says it
          // no longer may be.
          if (row.appliedAt != null && ownsCollection(payload.collection)) {
            affected.add((
              collection: payload.collection,
              entityId: payload.entityId,
            ));
          }
          return;
        }
        try {
          affected.addAll(await _reducer.apply(
            payload,
            authorMemberIdHex: memberIdToHex(header.authorMemberId),
          ));
          // Newly authorized by the corrected view: clear the stale refusal so
          // the row stops claiming a verdict that no longer stands.
          if (refused != null) {
            await _clearRefused(row.seq);
            await _retireAdmittedRefusal(row, header.authorMemberId);
          }
          await _stampApplied(row.seq);
        } on SyncRejection catch (rejection) {
          // A guard that fires on a *fresh* evaluation is recorded as it was
          // the first time; the clock is not re-consulted for anything already
          // judged.
          await _stampRefused(row.seq, rejection.reason);
        }
      });
    }
    // A change the User took upstream is applied again here. The wipe above
    // cleared the merge state, and the log cannot rebuild it: the change was
    // never logged, because it was refused. Only the changes the User has
    // answered for, and only while they are still held, are re-applied — in the
    // order they arrived in, so the merge sees them the way it saw them before.
    final takenUpstream = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.resolution.equals(AlarmResolution.tookUpstream.code) &
              row.releasedAt.isNull())
          ..orderBy([(row) => OrderingTerm(expression: row.seq)]))
        .get();
    for (final row in takenUpstream) {
      _nameClocks(namedByOps, await _readUnjudged(row.envelope));
      affected.addAll(await _applyHeldChange(row));
    }
    // Carrying a named value across as well would let a refused op's change
    // outlive its refusal, on this device only.
    final carriedAcrossRebuild = <Change>[
      for (final change in heldBefore) ?_unnamedPart(change, namedByOps),
    ];
    if (carriedAcrossRebuild.isNotEmpty) {
      await host!.restore(carriedAcrossRebuild);
    }
    // Everything that *was* reduced, whether or not it reduced again: an entity
    // whose ops all became refused is exactly the case the projector has to hear
    // about, and it is the one the replay above can never name.
    return affected..addAll(reducedBefore);
  }

  /// The payload of a logged or held [envelope], read without judging its
  /// epoch, for the clocks it names. Null when the bytes cannot be read, for
  /// want of a key or otherwise.
  Future<OpPayload?> _readUnjudged(Uint8List envelope) async {
    try {
      final parts = splitEnvelope(envelope);
      final header = OpHeader.parse(parts.header);
      var body = parts.body;
      if (header.suite == suiteAeadV1) {
        final key = await workspaceKeys.keyFor(workspaceId, header.keyEpoch);
        if (key == null) return null;
        body = await openBody(
          headerBytes: parts.header,
          body: body,
          workspaceKey: key,
        );
      }
      return OpPayload.decode(parseBody(body));
    } on SyncRejection {
      return null;
    }
  }

  /// Add every clock [payload] writes, a field's or its removal's, to [named].
  void _nameClocks(Set<_NamedClock> named, OpPayload? payload) {
    if (payload == null) return;
    final change = payload.toChange();
    final collection = change.collection;
    final entityId = change.entityId;
    for (final field in change.fields.entries) {
      named.add((
        collection: collection,
        entityId: entityId,
        field: field.key,
        clock: field.value.hlc,
      ));
    }
    final tombstone = change.tombstone;
    if (tombstone != null) {
      named.add((
        collection: collection,
        entityId: entityId,
        field: null,
        clock: tombstone,
      ));
    }
  }

  /// What of [change] no op names, and so what a rebuild carries across. Null
  /// when nothing is left.
  Change? _unnamedPart(Change change, Set<_NamedClock> namedByOps) {
    bool isNamed(String? field, Hlc clock) => namedByOps.contains((
          collection: change.collection,
          entityId: change.entityId,
          field: field,
          clock: clock,
        ));
    final fields = {
      for (final field in change.fields.entries)
        if (!isNamed(field.key, field.value.hlc)) field.key: field.value,
    };
    var tombstone = change.tombstone;
    if (tombstone != null && isNamed(null, tombstone)) tombstone = null;
    if (fields.isEmpty && tombstone == null) return null;
    return Change(
      collection: change.collection,
      entityId: change.entityId,
      fields: fields,
      tombstone: tombstone,
    );
  }

  /// Every entity the reduced substrate currently holds any trace of — see the
  /// top-level [reducedEntities], which the first-open domain rebuild shares.
  Future<Set<AffectedEntity>> _reducedEntities() => reducedEntities(_db);

  /// A rebuild admitted a change the log had refused for want of a Grant.
  ///
  /// The refusal no longer stands, so neither does the offer to refuse it for
  /// good: offering it would close the accusation over a change that is
  /// applied, and no later rebuild would check the decision. The held copy is
  /// kept as evidence and marked released, like any refusal the world has
  /// answered, and the accusation is closed once nothing it covers is left.
  /// A refusal the User already decided is not touched.
  Future<void> _retireAdmittedRefusal(OpLogRow row, String? author) async {
    final held = await (_db.select(_db.quarantinedOps)
          ..where((r) =>
              r.workspaceId.equals(workspaceId) &
              r.seq.equals(row.seq) &
              r.reason.equals(SyncRejectionReason.noLiveGrant.code) &
              r.releasedAt.isNull() &
              r.resolution.isNull()))
        .get();
    for (final r in held) {
      if (sameBytes(r.envelope, row.envelope)) await _markReleased(r.id);
    }
    final kind = alarmForRejection(SyncRejectionReason.noLiveGrant);
    if (kind == null) return;
    final alarm = await _standingAlarm(kind, author);
    if (alarm == null) return;
    if ((await _rowsCoveredByAlarm(alarm, kind)).isEmpty) {
      await _resolveAlarm(kind, author);
    }
  }

  Future<void> _clearRefused(int seq) async {
    await (_db.update(_db.opLog)
          ..where((row) => row.workspaceId.equals(workspaceId) & row.seq.equals(seq)))
        .write(const OpLogCompanion(refusedReason: Value(null)));
  }

  /// Whether the User refused this exact change for good.
  ///
  /// The decision is recorded on the refused change, and the log keeps only the
  /// verdict that refused it. A rebuild re-asks the authorization question for
  /// a refusal whose verdict depended on the grants view — and the answer can
  /// change: a corrected control branch can authorize a change that was
  /// refused for want of a Grant, which is how an op ends up applied and
  /// un-refused by a rebuild. **A change the User has already refused for good
  /// is not one of those.**
  ///
  /// The bytes have to match. One position can carry different bytes, and only
  /// the bytes that were refused were refused.
  Future<bool> _refusedForGood(OpLogRow row) async {
    final reason = row.refusedReason;
    if (reason == null) return false;
    final refused = await (_db.select(_db.quarantinedOps)
          ..where((r) =>
              r.workspaceId.equals(workspaceId) &
              r.seq.equals(row.seq) &
              r.reason.equals(reason) &
              r.releasedAt.isNull() &
              r.resolution.equals(AlarmResolution.rejectedPermanently.code)))
        .get();
    return refused.any((r) => sameBytes(r.envelope, row.envelope));
  }

  /// A served op at or below the `since` it was asked past: alarm, and refuse it
  /// without applying.
  ///
  /// The alarm fires whatever the bytes are, because the *serving* is the
  /// accusation — and it fires **once per served op**, however many accusations
  /// those bytes then attract. What the bytes are decides how much more there is
  /// to say: the op we already hold at that seq is nothing further, and anything
  /// else is a second claim on a slot this device has spent — refused rather
  /// than written over, because the log is evidence and evidence is not edited.
  ///
  /// Those bytes name an author, and are put to the chain rules, only when they
  /// are of this Workspace and that author's registered key verifies them.
  Future<void> _refuseStaleServe(PulledOp pulled, int since) async {
    OpHeader? header;
    try {
      header = OpHeader.parse(splitEnvelope(pulled.envelope).header);
    } on SyncRejection {
      header = null;
    }
    final servedDetail = 'seq ${pulled.seq} was served for a pull since $since';
    final stored = await (_db.select(_db.opLog)
          ..where((row) => row.workspaceId.equals(workspaceId) & row.seq.equals(pulled.seq)))
        .getSingleOrNull();
    if (stored != null && sameBytes(stored.envelope, pulled.envelope)) {
      // Bytes we already hold: the serving is the whole accusation, and there is
      // no envelope to quarantine.
      await _raiseAlarm(
        IntegrityAlarmKind.stalePrefixServed,
        authorMemberId: header?.authorMemberId,
        detail: servedDetail,
      );
      return;
    }

    final authorKeyKnown = header != null &&
        directory.hasSigningKeyFor(header.authorMemberId, header.authorKeyId);
    var rejection = SyncRejection(
      SyncRejectionReason.staleReplayedOp,
      'seq ${pulled.seq} is at or below the since $since it was served for, and '
      'is not what this device holds there'
      '${header == null || authorKeyKnown ? '' : '; its signature was not '
          'checked, because this device does not know the author\'s key'}',
    );
    OpHeader? verifiedHeader;
    if (header != null && header.workspaceId != workspaceId) {
      // Asked before the signature: both of the User's Workspaces share the
      // member keys, so the other one's bytes would verify here.
      rejection = SyncRejection(
        SyncRejectionReason.workspaceMismatch,
        'envelope names workspace ${header.workspaceId}, pulled from $workspaceId',
      );
    } else if (header != null && authorKeyKnown) {
      try {
        await verifyEnvelope(
          pulled.envelope,
          directory.publicKeyFor(header.authorMemberId, header.authorKeyId),
        );
        verifiedHeader = header;
      } on SyncRejection catch (failure) {
        rejection = failure;
      }
    }
    if (verifiedHeader != null) {
      // The chain rules still have their own say: a *different* op claiming a
      // position this author's chain already holds is a rewrite, and filing it
      // under the transport-level code alone would lose that accusation.
      final verdict = await _chainVerdictFor(verifiedHeader, pulled.envelope);
      if (verdict.isRefusal) rejection = verdict.rejection!;
    }
    await _refuse(
      pulled,
      rejection,
      verifiedHeader,
      servingAccusation: (
        kind: IntegrityAlarmKind.stalePrefixServed,
        detail: servedDetail,
      ),
    );
  }

  /// The fail-closed receive pipeline, in its normative order.
  ///
  /// `backend/tests/sync/test_envelope_vectors.py` runs the same sequence
  /// against the same negative vectors, so the two stay in step. A refusal
  /// quarantines the op and the stream continues: one bad op from a server
  /// must not be able to stall a device.
  ///
  /// [reclaimRefusedControlSlot] is set only by
  /// [_releaseOpsAwaitingControlPredecessor]. A control op refused at the
  /// position check is *logged-but-refused*, so its `op_log` slot is taken by its
  /// own bytes and [_logReceived] would treat a second receipt as a re-serve and
  /// skip it. With the flag, the control branch takes that slot back instead —
  /// see [_reclaimRefusedControlSlot] — and every check after it runs unchanged.
  ///
  /// [onRefused] is told the refusal the op ended in, when it ended in one.
  /// [_releaseOpsAwaitingControlPredecessor] needs it: the `op_log` slot cannot
  /// always say what the re-examination decided, because a refusal raised
  /// **before** the transaction — a signature, a certificate, a grant, an
  /// authority — leaves the slot holding the verdict that refused the op the
  /// first time. The verdict is told here rather than read back, because it is
  /// the verdict this receive reached.
  Future<Set<AffectedEntity>> _receive(
    PulledOp pulled, {
    bool reclaimRefusedControlSlot = false,
    void Function(SyncRejection refusal)? onRefused,
  }) async {
    OpHeader? header;
    try {
      final parts = splitEnvelope(pulled.envelope);
      header = OpHeader.parse(parts.header);
      header.checkServed();
      if (header.workspaceId != workspaceId) {
        // Not a filtered row: a header disagreeing with the stream it arrived
        // in is a server-integrity event (review F6).
        throw SyncRejection(
          SyncRejectionReason.workspaceMismatch,
          'envelope names workspace ${header.workspaceId}, pulled from $workspaceId',
        );
      }

      if (header.opClass == opClassControl) {
        // Verify, **then** log, **then** apply — the content path's order, for the
        // content path's reasons. Logging before verifying would let a server burn
        // an honest author's chain slots with bytes that never verified; applying
        // before logging lands authority effects with no `op_log` row behind them,
        // so a server spending one transport `seq` on two chain-valid control ops
        // gets the second one's authority with nothing for a later content op to
        // chain to. A taken slot ends the op here, without applying anything.
        // A non-nullable capture: `header` is a nullable field, so its promotion
        // at the branch guard above does not carry into the transaction closure.
        final controlHeader = header;
        final verified = await _verifyControlOp(pulled, parts.body, header);
        // Log, apply and stamp as **one** transaction, so a crash mid-apply leaves
        // either all of it or none — never a raised epoch floor with no
        // applied-control record, nor an `op_log` row claiming an apply that never
        // completed (#618). `_db` is a [SyncDatabase], so `transaction()` is the
        // ordinary drift transaction the reducer already nests as a savepoint;
        // `_verifyControlOp` above has no side effects and stays outside it.
        SyncRejection? refused;
        RegistrationCertificate? learned;
        final logged = await _db.transaction(() async {
          // A taken slot ends the op here. On an own-reserve re-serve [_logReceived]
          // wrote nothing and returns false; on a genuine collision it wrote the
          // alarm and returns false. Returning normally (never throwing) commits
          // either way — the alarm, when there is one, must persist.
          final slotClaimed = reclaimRefusedControlSlot
              ? await _reclaimRefusedControlSlot(pulled)
              : await _logReceived(pulled, controlHeader);
          if (!slotClaimed) return false;
          try {
            learned = await _applyControlOp(pulled, controlHeader, verified);
          } on SyncRejection catch (rejection) {
            // Logged-but-refused (#551), the same shape the content path uses: the
            // envelope stays as chain evidence, no authority effect landed, and the
            // row records which guard fired. The stamp commits *with* the log row;
            // the rejection is rethrown *outside* the transaction (below) so the
            // outer catch still quarantines and accuses.
            await _stampRefused(pulled.seq, rejection.reason);
            refused = rejection;
            return true;
          }
          // `applied_at` is stamped only now — after verification and application
          // both succeeded — so a refused control op is logged-but-unapplied
          // evidence rather than a row claiming an apply that never happened.
          await _stampApplied(pulled.seq);
          return true;
        });
        // A genuine storage fault inside the body rolls the whole unit back and
        // propagates out here (caught by the outer `on SqliteException`); only a
        // refusal or a taken slot returns normally.
        if (refused != null) throw refused!;
        if (!logged) return const {};
        // The op taught this device a chained key. Remembered **after** the commit
        // and **only** on the committed, non-refused path, so a `controlChainFork`
        // throw (which never sets `learned`) never remembers one, and no in-memory
        // key outlives a durable record that rolled back.
        if (learned != null) directory.rememberChained(learned!);
        // A control op reduces to nothing, so it contributes no projection work; it
        // is logged because later content ops from the same author chain to it.
        return const {};
      }

      if (header.opClass == opClassPrune) {
        // The other class whose payload this device *reads* rather than reduces,
        // and the only one that can move another author's chain floor. Its own
        // pipeline, because what it does at the end is insert evidence rather than
        // apply a write — everything before that is the content path's order.
        return await _receivePrune(pulled, parts.body, header);
      }

      final signPk = directory.publicKeyFor(header.authorMemberId, header.authorKeyId);
      await verifyEnvelope(pulled.envelope, signPk);
      // Verify, **then** decrypt. Ed25519 authenticates the author over
      // `header || body`; the AEAD then authenticates the header binding and yields
      // the plaintext. The other order would have this device decrypting bytes no
      // registered key vouched for.
      final payload = await _decodeContentPayload(header, parts.header, parts.body);
      // Class 4 reduces through the same reducer as class 1 — the per-field-HLC
      // machinery already existed for it — so the only new thing on the way in is
      // the shape guard, and it sits between decode and apply exactly as every
      // other payload-semantics rule does.
      guardOpClassShape(payload, opClass: header.opClass);

      final verdict = await _chainVerdictFor(header, pulled.envelope);
      if (verdict.isRefusal) throw verdict.rejection!;
      await _checkOwnWrites(header, pulled.envelope);
      if (verdict.outcome != ChainOutcome.accept) {
        // Already held byte for byte, or a pruned original re-served with the bytes
        // a verified prune attested. Nothing to log, nothing to re-apply, and
        // nothing to accuse: the cursor moves on.
        return const {};
      }

      // Log, authorise, reduce and stamp as **one** transaction, the shape the
      // control and prune branches already use (#618). Run as separate statements,
      // a storage fault inside the reducer left the `op_log` row committed with
      // the cursor unmoved: the re-serve then stopped at "already held" and the op
      // was never reduced (#1031). Rolled back together, the re-serve takes the
      // ordinary path. `_refuse` (quarantine row, alarm) and the chain-successor
      // scan stay **after** the commit, as in the control branch; `_stampRefused`
      // is part of the receipt and commits with the log row.
      // `header` is reassigned above, so a closure sees it as nullable; bind the
      // parsed, non-null value once.
      final contentHeader = header;
      SyncRejection? refused;
      var affected = const <AffectedEntity>{};
      final logged = await _db.transaction(() async {
        if (!await _logReceived(pulled, contentHeader)) return false;

        // The authorization stage, between the chain verdict and the reducer
        // guards. Evaluated at the op's *own* server seq, never against current
        // control state — see [GrantsView]. A refusal here is #551's
        // logged-but-refused class: the row above is already written and advances
        // per-author accounting, so an honest successor is never falsely gapped.
        final authorization = (await grantsView()).verdictFor(
          authorMemberId: contentHeader.authorMemberId,
          opClass: contentHeader.opClass,
          seq: pulled.seq,
        );
        if (authorization != null) {
          await _stampRefused(pulled.seq, authorization.reason);
          refused = authorization;
          return true;
        }

        try {
          affected = await _reducer.apply(
            payload,
            authorMemberIdHex: memberIdToHex(contentHeader.authorMemberId),
          );
          await _stampApplied(pulled.seq);
          // Recorded with the reduction, so a pull that fails before its
          // projection tail still projects this entity on the next pull.
          await _recordAwaitingProjection(affected);
        } on SyncRejection catch (rejection) {
          // Logged-but-refused: the envelope is chain evidence and stays, the
          // payload never applies, and the row records which guard fired.
          await _stampRefused(pulled.seq, rejection.reason);
          refused = rejection;
        }
        return true;
      });
      if (!logged) return const {};
      if (refused != null) {
        await _refuse(pulled, refused!, contentHeader);
      } else {
        // After the commit, so a rolled-back apply never advances the clock.
        _clock.receive(payload.hlc);
      }
      // The head advanced either way, so a quarantined successor may now be valid.
      return {
        ...affected,
        ...await _releaseChainSuccessors(contentHeader.authorMemberId),
      };
    } on SyncRejection catch (rejection) {
      // The verdict this op reached, for the caller that asked for it. Every
      // refusal ends here — the ones raised while verifying, before the
      // transaction, and the ones raised while applying, after it.
      onRefused?.call(rejection);
      await _refuse(pulled, rejection, header);
      return const {};
    } on SqliteException {
      // Storage failures keep [_logReceived]'s contract: a transient
      // `SQLITE_BUSY` is an op the next sync retries with the cursor unmoved,
      // never one skipped for ever under a refusal label it did not earn. This
      // is about *our* database, not about the envelope.
      rethrow;
    } catch (error) {
      // The one exception to "refuse and move on": a locked keyring is about
      // this device, not the op received. Rethrown, the cursor stays put and a
      // later pull applies the change. No retry here, since every read can open
      // the system's unlock prompt.
      if (isKeyringUnavailable(error)) rethrow;
      // The fail-closed guarantee has to be total, not best-effort. Anything
      // else escaping the pipeline un-classified — a parse, verify or decode
      // path throwing something that is not a `SyncRejection` — would otherwise
      // propagate out of `pull()` before the cursor advances, so every later
      // pull refetches the same op and throws on it again: one adversarial
      // envelope, an indefinitely wedged receive. Quarantining under
      // `unexpected_receive_failure` keeps the op unapplied and surfaced while
      // the stream moves on, exactly as a named refusal does.
      await _refuse(
        pulled,
        SyncRejection(SyncRejectionReason.unexpectedReceiveFailure, '$error'),
        header,
      );
      return const {};
    }
  }

  // --- Prune ops, and the chain floor they bridge (#555) -----------------------

  /// The attestations of a class-5 op **currently being judged**, before it is
  /// applied and its rows exist.
  ///
  /// Held on the instance rather than threaded through every call because the whole
  /// pre-judgement pass — the verdict, the release scan it triggers, and the nested
  /// [_receive] of every claimant that scan re-admits — has to see the same set. A
  /// parameter would have to be forwarded through all three, and the one that
  /// forgot would silently refuse the op.
  ///
  /// **Why a prune needs to bridge with its own payload at all.** In the v1
  /// single-user fleet the owner device self-compacts, so a prune sits *above* the
  /// holes it attests in its own author chain. Judged against stored attestations
  /// alone it would be an `author_chain_gap` for ever, and nothing would ever apply
  /// it to create those attestations — a deadlock in exactly the shape the design
  /// prescribes. Admitting it on its own signed, per-position, hash-linked
  /// enumeration is what breaks that, and it concedes nothing: every position the
  /// bridge steps over is either in the log or individually attested, and every
  /// claimant the pre-pass releases is still hash-checked against its predecessor.
  PrunePayload? _provisionalPrune;

  /// Receive one class-5 op: the content pipeline, then evidence instead of a write.
  ///
  /// The pipeline is the content one and deliberately not a subset of it —
  /// signature, chain verdict, [_checkOwnWrites], `op_log`, then the authorization
  /// verdict at the op's own seq. A prune moves other authors' chain floors, so a
  /// forged or unauthorized one must get no further than any other op would.
  Future<Set<AffectedEntity>> _receivePrune(
    PulledOp pulled,
    Uint8List body,
    OpHeader header,
  ) async {
    await verifyEnvelope(
      pulled.envelope,
      directory.publicKeyFor(header.authorMemberId, header.authorKeyId),
    );
    final prune = PrunePayload.decode(parseBody(body));

    final outerProvisional = _provisionalPrune;
    _provisionalPrune = prune;
    final ChainVerdict verdict;
    try {
      var judged = await _chainVerdictFor(header, pulled.envelope);
      if (judged.isRefusal &&
          judged.rejection!.reason == SyncRejectionReason.authorChainGap) {
        // The self-compaction case: this prune's own position sits above holes only
        // this prune attests. Bridge with its payload, let the survivors between the
        // head and here become chain-valid, and ask once more. Bounded to one retry
        // — the scan runs to fixpoint, so a second attempt would learn nothing new.
        await _releaseChainSuccessors(
          header.authorMemberId,
          attestationBridged: true,
        );
        judged = await _chainVerdictFor(header, pulled.envelope);
      }
      verdict = judged;
    } finally {
      _provisionalPrune = outerProvisional;
    }
    if (verdict.isRefusal) throw verdict.rejection!;
    await _checkOwnWrites(header, pulled.envelope);
    if (verdict.outcome != ChainOutcome.accept) return const {};

    // Log, then either refuse-and-stamp or apply-and-stamp, as **one**
    // transaction: a crash between the attestation inserts and the stamp leaves
    // the evidence and the stamp all-or-nothing, never an orphan `op_log` row
    // (#618). The release scan re-enters [_receive] (which opens its own
    // transaction), so it stays **outside** this unit — below.
    SyncRejection? authorizationRefusal;
    final logged = await _db.transaction(() async {
      if (!await _logReceived(pulled, header)) return false;
      final authorization = (await grantsView()).verdictFor(
        authorMemberId: header.authorMemberId,
        opClass: header.opClass,
        seq: pulled.seq,
      );
      if (authorization != null) {
        await _stampRefused(pulled.seq, authorization.reason);
        authorizationRefusal = authorization;
        return true;
      }
      await _applyPrune(pulled.seq, prune);
      await _stampApplied(pulled.seq);
      return true;
    });
    if (!logged) return const {};
    if (authorizationRefusal != null) {
      // Quarantined **outside** the unit, mirroring the control path (#618): a
      // storage fault raised by `_refuse`'s own writes must not roll back the
      // log-and-stamp row this transaction just committed.
      await _refuse(pulled, authorizationRefusal!, header);
      // The chain head advanced, so a quarantined successor may now be valid.
      return _releaseChainSuccessors(header.authorMemberId);
    }

    // The scan runs for **every author this prune attests**, not just its own: the
    // floor it just raised is what makes those authors' quarantined survivors
    // chain-valid, and nothing else would ever ask.
    final affected = <AffectedEntity>{};
    for (final author in {header.authorMemberId, ...prune.attestedAuthors}) {
      affected.addAll(
        await _releaseChainSuccessors(author, attestationBridged: true),
      );
      // Re-asked even when the scan released nothing: a settlement in [_applyPrune]
      // can empty the unreleased set on its own, and the gap alarm has to notice.
      //
      // **And only once nothing is still waiting to be put on screen.** The
      // prune's attestation settles the claimant, but it does not put the change
      // on the User's screen: a *take upstream* whose projection failed is still
      // work to be done, and the accusation stays standing until it is done.
      // The same rule the chain release follows applies here — closing the alarm
      // would leave the change reduced but unseen, with nothing left to ask
      // about.
      if (!await _hasUnreleasedGap(author) &&
          !await _hasUnprojectedTakeUpstream(author)) {
        await _resolveAlarm(IntegrityAlarmKind.authorChainGap, author);
      }
    }
    return affected;
  }

  /// Insert what a verified prune attested, and cross-check it against what this
  /// device already holds.
  ///
  /// Three steps per attested position, and the order matters:
  ///
  /// 1. **Insert the row** — evidence of what a signed op said, and never edited. A
  ///    position already attested with *different* bytes keeps the first row and
  ///    earns an accusation: two prunes cannot both be right about one position.
  /// 2. **Cross-check `op_log`.** A stored row whose hash differs is a device
  ///    holding the originals catching a lying compactor. A matching one is the
  ///    full-history case and there is nothing to do.
  /// 3. **Cross-check `quarantined_ops`.** A gap claimant at the position whose
  ///    bytes match is the genuine op caught in the quarantine-before-prune race —
  ///    released *without* re-receiving it, because its content is superseded by the
  ///    snapshot and the position is now below the effective head. No alarm: the
  ///    claimant and the compactor agree byte for byte, and a gap row exists only
  ///    after `verifyEnvelope` passed. A claimant whose bytes *differ* stays
  ///    quarantined and stands accused.
  Future<void> _applyPrune(int pruneSeq, PrunePayload prune) async {
    for (final target in prune.targets) {
      final existing = await (_db.select(_db.prunedAttestations)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.authorMemberId.equals(target.authorMemberId) &
                row.authorSeq.equals(target.authorSeq)))
          .getSingleOrNull();
      if (existing == null) {
        await _db.into(_db.prunedAttestations).insert(
              PrunedAttestationsCompanion.insert(
                workspaceId: workspaceId,
                authorMemberId: target.authorMemberId,
                authorSeq: target.authorSeq,
                envelopeHash: target.envelopeHash,
                pruneSeq: pruneSeq,
              ),
            );
      } else if (!sameBytes(existing.envelopeHash, target.envelopeHash)) {
        await _raiseAlarm(
          IntegrityAlarmKind.pruneAttestationDivergence,
          authorMemberId: target.authorMemberId,
          detail: 'the prune at seq $pruneSeq attests author_seq '
              '${target.authorSeq} with bytes the prune at seq '
              '${existing.pruneSeq} attested differently',
        );
        continue;
      }

      final stored =
          await _storedAtAuthorSeq(target.authorMemberId, target.authorSeq);
      if (stored != null) {
        if (!sameBytes(envelopeHash(stored.envelope), target.envelopeHash)) {
          await _raiseAlarm(
            IntegrityAlarmKind.pruneAttestationDivergence,
            authorMemberId: target.authorMemberId,
            detail: 'the prune at seq $pruneSeq attests author_seq '
                '${target.authorSeq} with bytes this device does not hold there',
          );
        }
        // Agreement with the log needs nothing further, and disagreement is already
        // an accusation: either way there is no claimant question to ask, because
        // the position is settled by evidence stronger than a quarantine row.
        continue;
      }

      for (final claimant in await _quarantinedGapClaimantsAt(
        target.authorMemberId,
        target.authorSeq,
      )) {
        if (sameBytes(envelopeHash(claimant.envelope), target.envelopeHash)) {
          await _markReleased(claimant.id);
        } else {
          await _raiseAlarm(
            IntegrityAlarmKind.pruneAttestationDivergence,
            authorMemberId: target.authorMemberId,
            detail: 'a quarantined claimant at author_seq ${target.authorSeq} '
                'is not the op the prune at seq $pruneSeq attested there; both '
                'bear real signatures, so either the author forked its own chain '
                'or the compactor attested a fabrication',
            quarantineOpRowId: claimant.id,
          );
        }
      }
    }
  }

  /// The highest position of one author's chain this device can account for.
  ///
  /// `max(derived head, bridged floor)`, factored as one function because **#575
  /// has to measure against this number rather than the raw derived head**: #555
  /// widens what "settled" means, and a predicate that excluded gap rows at or
  /// below the raw head would half-work on a compacted Workspace.
  Future<int> effectiveChainHeadSeq(String authorMemberId) async {
    final head = await _chainHead(authorMemberId);
    final floor = await _bridgedChainFloor(authorMemberId, head: head);
    return max(head?.authorSeq ?? 0, floor?.seq ?? 0);
  }

  /// One author's attested positions and the verified chain floor they bridge, in
  /// a single `pruned_attestations` fetch and a single `accepted_chain_holes`
  /// fetch.
  ///
  /// `attested` maps each attested `author_seq` to its envelope hash, **stored
  /// rows first**: they have already been cross-checked against this device's own
  /// evidence, so a provisional prune's target only fills a position no stored row
  /// covers (`putIfAbsent`). `floor` is the end of the contiguous run of attested
  /// positions starting just above the derived head, or null when nothing bridges.
  ///
  /// The walk is contiguous **except across a hole the User accepted** (#975).
  /// Every step above the real head is either individually attested by a prune —
  /// a signed op said what sat there and named its hash — or lies in a hole the
  /// User accepted, and a hole bridges as a whole: only the *last* position of
  /// the range has a known hash, and it comes from the signed header of the
  /// change after the hole. The positions inside the range are gone, and so are
  /// their hashes: that is what the User gave up when they accepted the hole.
  ///
  /// The walk needs no `op_log` lookups because the derived head *is* the highest
  /// logged position, so nothing above it is in the log by definition.
  ///
  /// Both a verdict's floor and its stored-attestation-at-a-position answer come
  /// out of the one map, so `_chainVerdictFor` reads the table once per op rather
  /// than twice (#621).
  Future<({VerifiedChainFloor? floor, Map<int, Uint8List> attested})>
      _attestedPositions(
    String authorMemberId, {
    required AuthorChainHead? head,
  }) async {
    final attested = <int, Uint8List>{
      for (final row in await prunedAttestations(authorMemberId: authorMemberId))
        row.authorSeq: row.envelopeHash,
    };
    for (final target in _provisionalPrune?.targetsOf(authorMemberId) ??
        const <PruneTarget>[]) {
      // Stored rows win: they have already been cross-checked against this device's
      // own evidence, and a provisional one has not.
      attested.putIfAbsent(target.authorSeq, () => target.envelopeHash);
    }
    // One small read per verdict. The table is empty on almost every device, and
    // a hole that is there is the User's own decision (#975).
    final holes = await acceptedChainHoles(authorMemberId: authorMemberId);

    var seq = head?.authorSeq ?? 0;
    Uint8List? hash;
    while (true) {
      if (attested.containsKey(seq + 1)) {
        seq += 1;
        hash = attested[seq];
        continue;
      }
      final hole = _holeCovering(holes, seq + 1);
      if (hole == null) break;
      // The hole bridges as a whole: the walk lands on its last position, whose
      // hash the change after the hole named.
      seq = hole.lastMissingAuthorSeq;
      hash = hole.lastMissingEnvelopeHash;
    }
    return (
      floor: hash == null ? null : (seq: seq, envelopeHash: hash),
      attested: attested,
    );
  }

  /// The accepted hole that covers [authorSeq], or null when none does.
  ///
  /// The holes are ordered by their first missing position, and the ranges they
  /// name do not overlap: one range of missing positions is one decision.
  AcceptedChainHoleRow? _holeCovering(
    List<AcceptedChainHoleRow> holes,
    int authorSeq,
  ) {
    for (final hole in holes) {
      if (hole.firstMissingAuthorSeq > authorSeq) return null;
      if (hole.lastMissingAuthorSeq >= authorSeq) return hole;
    }
    return null;
  }

  /// The verified chain floor for one author — the floor half of
  /// [_attestedPositions], kept as a named entry point for [effectiveChainHeadSeq]
  /// (and so the hot release-scan path reads only the floor it needs).
  Future<VerifiedChainFloor?> _bridgedChainFloor(
    String authorMemberId, {
    required AuthorChainHead? head,
  }) async =>
      (await _attestedPositions(authorMemberId, head: head)).floor;

  // --- Per-author chain enforcement -------------------------------------------

  /// The chain rules, against what this device's log already holds.
  Future<ChainVerdict> _chainVerdictFor(OpHeader header, Uint8List envelope) async {
    final head = await _chainHead(header.authorMemberId);
    // One `pruned_attestations` fetch answers both the floor and the
    // stored-attestation lookups (#621); one `accepted_chain_holes` fetch adds
    // the holes the User accepted (#975). The map is built stored-rows-first, so
    // reading `attested[authorSeq]` preserves the stored-over-provisional
    // precedence the two separate queries had.
    final positions = await _attestedPositions(header.authorMemberId, head: head);
    final stored = await _storedAtAuthorSeq(header.authorMemberId, header.authorSeq);
    final verdict = chainVerdict(
      header: header,
      envelope: envelope,
      head: head,
      storedAtAuthorSeq: stored,
      storedUnderOpId: await _storedUnderOpId(header.authorMemberId, header.opId),
      acceptedHole: stored == null && !positions.attested.containsKey(header.authorSeq)
          ? await _acceptedHoleNeighbours(header)
          : null,
      // The seam #551 left dormant, now live: a verified prune or an accepted
      // hole is what can supply a floor, and the floor wins above the derived
      // head so a mid-chain hole is bridgeable rather than a permanent gap.
      verifiedFloor: positions.floor,
      storedAttestation: positions.attested.containsKey(header.authorSeq)
          ? (
              authorSeq: header.authorSeq,
              envelopeHash: positions.attested[header.authorSeq]!,
            )
          : null,
    );
    // A hole bridges the head before the change it was recorded from is
    // released, so a rival naming the same predecessor passes the chain rules
    // and would be logged in its place.
    if (verdict.outcome == ChainOutcome.accept &&
        await _contestsAcceptedChange(
          authorMemberId: header.authorMemberId,
          authorSeq: header.authorSeq,
          envelope: envelope,
        )) {
      return ChainVerdict.refuse(
        SyncRejection(
          SyncRejectionReason.authorChainGap,
          'author_seq ${header.authorSeq} contests the change accepted after '
          'a missing range',
        ),
        IntegrityAlarmKind.authorChainFork,
      );
    }
    return verdict;
  }

  /// What an accepted hole pins down around [header]'s position, or null when the
  /// position lies in no accepted hole (#975).
  Future<AcceptedHoleNeighbours?> _acceptedHoleNeighbours(OpHeader header) async {
    final holes = await acceptedChainHoles(authorMemberId: header.authorMemberId);
    final hole = _holeCovering(holes, header.authorSeq);
    if (hole == null) return null;
    final before = await _storedAtAuthorSeq(header.authorMemberId, header.authorSeq - 1);
    final after = await _storedAtAuthorSeq(header.authorMemberId, header.authorSeq + 1);
    Uint8List? successorPrevAuthorHash;
    if (after != null) {
      successorPrevAuthorHash =
          OpHeader.parse(splitEnvelope(after.envelope).header).prevAuthorHash;
    } else if (header.authorSeq == hole.lastMissingAuthorSeq) {
      successorPrevAuthorHash = hole.lastMissingEnvelopeHash;
    }
    return (
      predecessorEnvelopeHash: before == null ? null : envelopeHash(before.envelope),
      successorPrevAuthorHash: successorPrevAuthorHash,
    );
  }

  /// One author's verified head, derived from the log rather than stored.
  Future<AuthorChainHead?> _chainHead(String authorMemberId) async {
    final rows = await (_db.select(_db.opLog)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(authorMemberId))
          ..orderBy([
            (row) => OrderingTerm(expression: row.authorSeq, mode: OrderingMode.desc),
          ])
          ..limit(1))
        .get();
    if (rows.isEmpty) return null;
    return (
      authorSeq: rows.first.authorSeq,
      envelopeHash: envelopeHash(rows.first.envelope),
    );
  }

  Future<StoredChainOp?> _storedAtAuthorSeq(String authorMemberId, int authorSeq) async {
    final row = await (_db.select(_db.opLog)
          ..where((r) =>
              r.workspaceId.equals(workspaceId) &
              r.authorMemberId.equals(authorMemberId) &
              r.authorSeq.equals(authorSeq)))
        .getSingleOrNull();
    return row == null ? null : (authorSeq: row.authorSeq, envelope: row.envelope);
  }

  Future<StoredChainOp?> _storedUnderOpId(String authorMemberId, String opId) async {
    final row = await (_db.select(_db.opLog)
          ..where((r) =>
              r.workspaceId.equals(workspaceId) &
              r.authorMemberId.equals(authorMemberId) &
              r.opId.equals(opId)))
        .getSingleOrNull();
    return row == null ? null : (authorSeq: row.authorSeq, envelope: row.envelope);
  }

  /// Compare an envelope this device authored against the outbox row it was
  /// signed into.
  ///
  /// The outbox is retained after acknowledgement precisely for this: it is the
  /// *authored* truth, and the pull is the *received* view, so comparing them is
  /// the whole own-writes check. A substituted register needs no equivalent —
  /// step 4 of the control verification checks the envelope signature against the
  /// certificate's own key, so a stranger cannot wear our registration.
  Future<void> _checkOwnWrites(OpHeader header, Uint8List envelope) async {
    if (header.authorMemberId != identity.memberId) return;
    final authored = await (_db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorSeq.equals(header.authorSeq) &
              row.authorMemberId.equals(identity.memberId)))
        .getSingleOrNull();
    // No local record of authoring at that position: nothing to compare, and an
    // accusation needs a comparison.
    if (authored == null) return;
    if (sameBytes(authored.envelope, envelope)) return;
    throw SyncRejection(
      SyncRejectionReason.ownWritesDivergence,
      'the server served this device\'s own author_seq ${header.authorSeq} with '
      'different bytes than the outbox holds; the local copy stands',
    );
  }

  /// Re-admit quarantined successors, all claimants at head + 1 at a time, to
  /// fixpoint.
  ///
  /// Reorder heals; drop and fork do not, and that is what makes the three end in
  /// distinct surfaced states. Arrival order 3, 2, 1 converges in a single sync
  /// because every accepted op re-asks the same question — *which quarantined
  /// envelopes claim head + 1, and does one of them chain to the head?* — and a
  /// hostile 500-op reorder is 500 iterations of one flat loop rather than 500
  /// recursive frames.
  ///
  /// Several envelopes can claim one position, so the winner is chosen by
  /// **verification and not by arrival order**: the quarantine row id records who
  /// the server served first, and the server is the party under suspicion. A
  /// forged alternate quarantined before the genuine op arrives must not outrank
  /// it by winning a race it controls, and the head's envelope hash is the only
  /// tiebreak the attacker cannot forge. Every claimant that refuses is accused
  /// and stays refused; exactly one verifying claimant is released.
  ///
  /// Two byte-different claimants that both verify cannot happen without the
  /// author signing two continuations of its own chain — a gap row exists only
  /// after `verifyEnvelope` passed, so both bear the author's own signature. The
  /// lowest row id wins deterministically and every further verifying claimant is
  /// accused as `author_chain_fork` here, in the pass that saw it. Leaving it to
  /// the head passing the contested position and the server re-serving the loser
  /// as `author_chain_rewrite` would rest a real fork on a re-serve the server
  /// chooses whether to make: the evidence is already local, so the accusation is
  /// raised from it. Byte-identical claimants are one op quarantined under two
  /// transport seqs and accuse nobody.
  ///
  /// A genuine drop leaves `author_chain_gap` standing forever, which is correct:
  /// withholding is detectable, not preventable.
  ///
  /// [attestationBridged] suppresses the reorder accusation. A prune raising an
  /// author's floor makes that author's quarantined survivors chain-valid, and a
  /// documented compaction shape is not a server accused of shuffling a stream —
  /// which is what `author_stream_reordered` says. The gap alarm still resolves the
  /// same way, on there being no unreleased gap row left.
  Future<Set<AffectedEntity>> _releaseChainSuccessors(
    String authorMemberId, {
    bool attestationBridged = false,
  }) async {
    // Per author, not one global flag: a prune raises several authors' floors at
    // once, so a scan for one must be able to trigger a scan for another. A nested
    // scan of the *same* author is still suppressed — the outer loop re-asks the
    // same question anyway, and recursing would turn a hostile 500-op reorder into
    // 500 stack frames.
    if (_releasingChainOfAuthors.contains(authorMemberId)) return const {};
    _releasingChainOfAuthors.add(authorMemberId);
    final completion = Completer<void>();
    _chainReleaseCompletion[authorMemberId] = completion.future;
    final affected = <AffectedEntity>{};
    var releasedAny = false;
    // The rows this scan looked at. The re-arm marker is cleared only on
    // these: a marker written while the scan was running — by a decision
    // taking a hole upstream — belongs to a row this scan never examined, and
    // clearing it would lose the obligation the marker carries.
    final examinedRowIds = <int>{};
    try {
      while (true) {
        // The **effective** head, so the scan looks just above the highest position
        // this device can account for rather than just above the highest it holds.
        // On a compacted chain those differ by every hole a prune attested.
        final claimants = await _quarantinedGapClaimantsAt(
          authorMemberId,
          await effectiveChainHeadSeq(authorMemberId) + 1,
        );
        if (claimants.isEmpty) break;
        examinedRowIds.addAll(claimants.map((claimant) => claimant.id));

        QuarantineRow? winner;
        for (final claimant in claimants) {
          // No transport seq to re-receive under, so there is nothing to release
          // even if it would verify.
          if (claimant.seq == null) continue;
          final OpHeader header;
          try {
            header = OpHeader.parse(splitEnvelope(claimant.envelope).header);
          } on SyncRejection {
            // A gap refusal implies a header that parsed, so this is unreachable;
            // skipping the claimant is still the only safe answer if it ever is not.
            continue;
          }
          final verdict = await _chainVerdictFor(header, claimant.envelope);
          if (!verdict.isRefusal) {
            if (winner == null) {
              // First verifying claimant in row-id order; the rest of the loop is
              // still walked so every other claimant gets its accusation.
              winner = claimant;
            } else if (!sameBytes(winner.envelope, claimant.envelope)) {
              // A second set of bytes chaining to the same head, under the same
              // author signature the gap row already proved: the author forked its
              // own chain. Only one of them can be released, so the other is
              // accused now rather than silently dropped — the loop will never look
              // at this position again once the head moves past it.
              await _raiseAlarm(
                IntegrityAlarmKind.authorChainFork,
                authorMemberId: authorMemberId,
                detail: 'author_seq ${header.authorSeq} has a second claimant '
                    'that also chains to the head: the author signed two '
                    'continuations of its own chain and only one was released',
                quarantineOpRowId: claimant.id,
              );
            }
            continue;
          }
          // The missing predecessor arrived and this claimant provably does not
          // chain to it: two incompatible continuations claim one position. It
          // stays quarantined — the predecessor is here, and it is not the one
          // this op was chained to. The alarm upserts by `(workspace, kind,
          // author)` and keeps the first `quarantine_op_row_id` it saw, so N
          // refusing claimants raise one row whose occurrence count grows; the
          // row id names the first claimant accused, never the whole set.
          await _raiseAlarm(
            verdict.rejection!.reason == SyncRejectionReason.prevAuthorHashMismatch
                ? IntegrityAlarmKind.authorChainFork
                : verdict.alarm!,
            authorMemberId: authorMemberId,
            detail: 'author_seq ${header.authorSeq} did not become chain-valid '
                'when its predecessor arrived: ${verdict.rejection!.message}',
            quarantineOpRowId: claimant.id,
          );
        }
        // Nothing at head + 1 chains to the head: a lone refusing claimant ends
        // the scan exactly as it always did.
        if (winner == null) break;
        final releasing = winner;
        // Durable re-arm marker, committed as its **own** statement *before* the
        // replay unit below so a storage fault that rolls the release back cannot
        // take it with it. Only the winner is ever marked — a fork/mismatch
        // claimant never reaches here (`winner` is set only for a non-refusing
        // verdict) — so `release_started_at` names an interrupted replay and
        // nothing else, which is what keeps the re-arm off a standing fork.
        await _markReleaseStarted(releasing.id);
        // Release + re-entry as one **top-level** unit (#620). A storage fault
        // rolls the `_markReleased` back and keeps the row a claimant, while the
        // pre-committed marker above survives to re-arm the next pull. Released
        // *before* re-entry so the loop's unreleased set strictly shrinks and it
        // still terminates; the winner's own #618 `_receive` transaction nests
        // under this one as a savepoint. Losers keep no `released_at` and are
        // re-alarmed at most once per iteration — if the winner's re-receive
        // refuses for a *non-storage* reason it returns normally, the head does
        // not advance, and the next iteration sees them again.
        try {
          affected.addAll(await _db.transaction(() async {
            await _markReleased(releasing.id);
            return _receive(
              PulledOp(seq: releasing.seq!, envelope: releasing.envelope),
            );
          }));
        } on SqliteException {
          // The transaction rolled `_markReleased` back, so the row is a claimant
          // again and the pre-committed `release_started_at` re-arms the next
          // pull. A storage fault is about our DB, not the envelope — retrying
          // the same write in a spin would not help — so it unwinds the whole
          // scan rather than continuing the loop.
          _chainSuccessorReplayRetryRequired = true;
          rethrow;
        }
        releasedAny = true;
      }
      // A full scan completed with no storage fault (a fault rethrows above and
      // never reaches here). Every marker still standing on a row this pass
      // looked at now belongs to a claimant this pass did not release — a
      // standing fork/gap, not an in-flight replay — so clear it. This is what
      // keeps the re-arm predicate off a winner that has since become a fork,
      // so repeated pulls neither re-run the scan nor re-raise its alarm
      // (AC-4).
      //
      // **Only the rows this pass looked at.** A decision taking a hole
      // upstream can write its marker while this scan is running, and that
      // marker says a release is still owed for a row this scan never
      // examined. Clearing it would lose the obligation, and a device that
      // lost it could merge a change without writing it to the log.
      await _clearReleaseStarted(authorMemberId, examinedRowIds: examinedRowIds);
      if (releasedAny) {
        if (!attestationBridged) {
          await _raiseAlarm(
            IntegrityAlarmKind.authorStreamReordered,
            authorMemberId: authorMemberId,
            detail: 'quarantined successors became chain-valid as their '
                'predecessors arrived',
          );
        }
        // The standing-gap rule: the gap alarm is only reclassified away once
        // nothing is still missing. While one refused row stands unreleased, the
        // reorder is recorded alongside the gap rather than instead of it.
        //
        // **And only once nothing is still waiting to be put on screen.** The
        // User may have answered a gap with *take upstream* and the projection
        // that puts the change on their screen may have failed. The chain
        // release does not finish that work — it re-admits the row and writes
        // the change into the log, and neither puts it on the screen — so the
        // accusation stays standing until the recovery has projected it. Closing
        // it here would leave the change reduced but unseen, with nothing left
        // to ask about.
        if (!await _hasUnreleasedGap(authorMemberId) &&
            !await _hasUnprojectedTakeUpstream(authorMemberId)) {
          await _resolveAlarm(IntegrityAlarmKind.authorChainGap, authorMemberId);
        }
      }
    } finally {
      _releasingChainOfAuthors.remove(authorMemberId);
      _chainReleaseCompletion.remove(authorMemberId);
      if (!completion.isCompleted) completion.complete();
    }
    return affected;
  }

  /// Wait for a release scan for [authorMemberId] that is already running.
  ///
  /// The scan refuses to run while another scan for the same author is in
  /// flight: it is the same question, asked twice, and the flat loop already
  /// covers it. That refusal is not a verdict — it says the question was not
  /// asked. A decision that read it as one would send rows the scan never
  /// examined down the held-change path, which merges them without writing the
  /// log, and settle the accusation over a change the log does not hold. So the
  /// decision waits for the scan in flight and asks the question itself.
  Future<void> _awaitChainRelease(String authorMemberId) async {
    while (_releasingChainOfAuthors.contains(authorMemberId)) {
      final pending = _chainReleaseCompletion[authorMemberId];
      if (pending == null) return;
      await pending;
    }
  }

  /// Every row that could now be chain-valid at one position — still a point
  /// lookup by `(author, head + 1)`, never a table walk.
  ///
  /// It returns a list because several envelopes can claim one `author_seq`: a
  /// forged alternate and the genuine op both quarantine as gap rows there, and
  /// which of them arrived first is the server's choice rather than evidence.
  Future<List<QuarantineRow>> _quarantinedGapClaimantsAt(
    String authorMemberId,
    int authorSeq,
  ) =>
      (_db.select(_db.quarantinedOps)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.authorMemberId.equals(authorMemberId) &
                row.authorSeq.equals(authorSeq) &
                row.releasedAt.isNull() &
                row.reason.equals(SyncRejectionReason.authorChainGap.code))
            ..orderBy([(row) => OrderingTerm(expression: row.id)]))
          .get();

  /// One author's unreleased gap rows, lowest position first, then row id.
  Future<List<QuarantineRow>> _unreleasedGapRows(String authorMemberId) =>
      (_db.select(_db.quarantinedOps)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.authorMemberId.equals(authorMemberId) &
                row.releasedAt.isNull() &
                row.reason.equals(SyncRejectionReason.authorChainGap.code))
            ..orderBy([
              (row) => OrderingTerm(expression: row.authorSeq),
              (row) => OrderingTerm(expression: row.id),
            ]))
          .get();

  Future<bool> _hasUnreleasedGap(String authorMemberId) async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(authorMemberId) &
              row.releasedAt.isNull() &
              row.reason.equals(SyncRejectionReason.authorChainGap.code))
          ..limit(1))
        .get();
    return rows.isNotEmpty;
  }

  /// The author has a take upstream that has not reached the domain store yet.
  ///
  /// The decision was recorded and the change was applied to the reduced
  /// state, but the projection that puts it on the User's screen has not
  /// succeeded. That is work still to be done, and it stays work to be done
  /// until the projection succeeds — a chain release re-admits the row and
  /// writes the change into the log, and neither of those puts it on screen.
  ///
  /// **A change the log refused for good is not work waiting to be done.** The
  /// ordinary receive path decided it and wrote the verdict, and the rebuild
  /// honours that verdict without re-evaluating it, so the change will never
  /// reach the domain store. Counting it would leave the accusation standing
  /// for ever, over a projection that cannot happen — and a second answer
  /// would return normally while the accusation was still in front of the
  /// User.
  ///
  /// **A change the log refused at its slot is not work waiting to be done
  /// either.** The change was released through the ordinary receive path and
  /// the log would not take it, because another change holds that slot; the
  /// receive path accused the collision under its own name. The change can
  /// never reach the domain store, and counting it would leave the accusation
  /// standing for ever with nothing to wait for.
  Future<bool> _hasUnprojectedTakeUpstream(String authorMemberId) async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(authorMemberId) &
              row.resolution.equals(AlarmResolution.tookUpstream.code) &
              row.resolutionProjectedAt.isNull()))
        .get();
    for (final row in rows) {
      if (!await _finishedByReceipt(row)) return true;
    }
    return false;
  }

  Future<void> _markReleased(int quarantineRowId) async {
    await (_db.update(_db.quarantinedOps)..where((row) => row.id.equals(quarantineRowId)))
        .write(QuarantinedOpsCompanion(releasedAt: Value(_now())));
  }

  /// Stamp the interrupted-chain-replay re-arm marker on one winner (#620).
  ///
  /// Written as its own committed statement *before* the release transaction, so
  /// a storage fault that rolls the release back leaves this timestamp standing —
  /// the signal that a replay began and never finished.
  Future<void> _markReleaseStarted(int quarantineRowId) async {
    await (_db.update(_db.quarantinedOps)..where((row) => row.id.equals(quarantineRowId)))
        .write(QuarantinedOpsCompanion(releaseStartedAt: Value(_now())));
  }

  /// Clear the re-arm marker on the rows a scan looked at, once that scan has
  /// completed without a storage fault.
  ///
  /// After a clean pass, any marked row the scan looked at is either released
  /// (its `released_at` is set) or a claimant the scan did not release — a
  /// standing fork/gap, no longer an interrupted replay. Clearing the marker
  /// keeps [_hasInterruptedChainReplay] from matching it, so the standing-fork
  /// steady state never re-runs the scan.
  ///
  /// **A row the scan did not look at keeps its marker.** A decision taking a
  /// hole upstream writes the marker on the change after the hole, and it can
  /// do that while a scan is running. The marker says a release is still owed,
  /// and the scan that owes it has not looked at that row: clearing the marker
  /// would lose the obligation, and the row would then be merged by the
  /// recovery without being written to the log.
  Future<void> _clearReleaseStarted(
    String authorMemberId, {
    required Set<int> examinedRowIds,
  }) async {
    if (examinedRowIds.isEmpty) return;
    await (_db.update(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(authorMemberId) &
              row.releaseStartedAt.isNotNull() &
              row.id.isIn(examinedRowIds)))
        .write(const QuarantinedOpsCompanion(releaseStartedAt: Value(null)));
  }

  /// Finish with the marked rows that can no longer be released: those at or
  /// below the effective chain head. The head never moves back, so the scan,
  /// which looks only just past it, never looks at them again (#1134).
  ///
  /// Only a row whose position a logged change or a stored attestation accounts
  /// for is finished with. A prune being judged can carry the scan, and so the
  /// log, past a position, and then be refused with its attestations unstored.
  /// A row there keeps its marker, so what it owes stays accused.
  ///
  /// A row carrying *take upstream* is also stamped released. Unmarked but not
  /// released, the recovery later in the same pull would merge it without
  /// writing it to the log. Released, it is merged only if the log holds its
  /// bytes. A row with no answer only loses the marker: it stays held, and the
  /// User can still answer for it.
  ///
  /// Where the log holds other bytes at the row's position, the author signed
  /// two changes for it, and `author_chain_fork` names the one left out. Where
  /// it holds none and a prune attested other bytes there,
  /// `prune_attestation_divergence` names it.
  ///
  /// Not part of [_releaseChainSuccessors]: a scan can run while a prune is
  /// still being judged ([_provisionalPrune]), which raises the effective head
  /// and can yet be refused. The pull tail judges none.
  Future<void> _closeUnreleasableReplays(String authorMemberId) async {
    // One transaction over the head, the rows and the writes: a decision
    // commits its hole and its marker together, so the head read here counts
    // that hole. Attested positions can carry it over the row at once.
    await _db.transaction(() async {
      final head = await effectiveChainHeadSeq(authorMemberId);
      final rows = await (_db.select(_db.quarantinedOps)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.authorMemberId.equals(authorMemberId) &
                row.releasedAt.isNull() &
                row.releaseStartedAt.isNotNull() &
                row.authorSeq.isSmallerOrEqualValue(head)))
          .get();
      if (rows.isEmpty) return;
      var releasedAny = false;
      final finished = <(QuarantineRow, StoredChainOp?)>[];
      for (final row in rows) {
        final stored = await _storedAtAuthorSeq(authorMemberId, row.authorSeq!);
        if (stored == null && await _attestedAt(row) == null) continue;
        finished.add((row, stored));
        final answered = row.resolution == AlarmResolution.tookUpstream.code;
        releasedAny |= answered;
        await (_db.update(_db.quarantinedOps)..where((r) => r.id.equals(row.id)))
            .write(QuarantinedOpsCompanion(
          releaseStartedAt: const Value(null),
          releasedAt: answered ? Value(_now()) : const Value.absent(),
        ));
      }
      if (releasedAny) await _settleAuthorAlarms(authorMemberId, _now());
      for (final (row, stored) in finished) {
        if (stored == null) {
          if (await _attestedOtherwise(row)) {
            await _accuseAttestedOtherwise(row);
          }
          continue;
        }
        if (sameBytes(stored.envelope, row.envelope)) continue;
        await _raiseAlarm(
          IntegrityAlarmKind.authorChainFork,
          authorMemberId: authorMemberId,
          detail: 'author_seq ${row.authorSeq} is taken by a second change the '
              'author signed, so the held change can no longer be released',
          quarantineOpRowId: row.id,
        );
      }
    });
  }

  /// Whether a verified prune attested other bytes than the held [row] at its
  /// position.
  Future<bool> _attestedOtherwise(QuarantineRow row) async {
    final attested = await _attestedAt(row);
    return attested != null &&
        !sameBytes(attested, envelopeHash(row.envelope));
  }

  /// The envelope hash a prune attested at the held [row]'s position, or null.
  Future<Uint8List?> _attestedAt(QuarantineRow row) async {
    final author = row.authorMemberId!;
    return (await _attestedPositions(
      author,
      head: await _chainHead(author),
    )).attested[row.authorSeq];
  }

  Future<void> _accuseAttestedOtherwise(QuarantineRow row) => _raiseAlarm(
        IntegrityAlarmKind.pruneAttestationDivergence,
        authorMemberId: row.authorMemberId,
        detail: 'the held change at author_seq ${row.authorSeq} is not '
            'the one a verified prune attested there',
        quarantineOpRowId: row.id,
      );

  /// Whether any row is mid-interrupted-replay — the restart-safe half of the
  /// chain-successor re-arm, counterpart to [_hasOpsAwaitingEpoch].
  ///
  /// A row released to a claimant by a rolled-back replay reads
  /// `released_at IS NULL AND release_started_at IS NOT NULL`, until it is
  /// released or its position is taken ([_closeUnreleasableReplays]). A standing fork
  /// never carries `release_started_at`, so this stays false for it and the
  /// re-arm reintroduces none of the churn AC-4 forbids. The `LIMIT 1` gates a
  /// pull that interrupted nothing out of the scan entirely.
  Future<bool> _hasInterruptedChainReplay() async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.releasedAt.isNull() &
              row.releaseStartedAt.isNotNull())
          ..limit(1))
        .get();
    return rows.isNotEmpty;
  }

  /// The authors with an interrupted chain-successor replay to retry — the scan
  /// runs per author, so the re-arm has to know whose chains to re-drive.
  Future<List<String>> _authorsWithInterruptedChainReplay() async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.releasedAt.isNull() &
              row.releaseStartedAt.isNotNull() &
              row.authorMemberId.isNotNull()))
        .get();
    return {for (final row in rows) row.authorMemberId!}.toList();
  }

  /// Per-type control verification, in D7's normative order, before anything is
  /// applied.
  ///
  /// Four served types, one dispatch. Two of them — `workspace_genesis` and
  /// `member_register` — carry their author's own registration, which is why the
  /// envelope-signature check *defers* into here: the directory by definition has
  /// no entry for an author that is registering itself. The other two are authored
  /// by members the directory already knows, so their envelopes are verified
  /// against the ordinary chain-gated key.
  ///
  /// Step "the certificate's key must actually have signed this envelope" is the
  /// load-bearing one for the registering pair. A genuine certificate is public
  /// the moment it is in the log; without it, anyone holding a copy could wrap it
  /// around self-signed envelopes and manufacture forks in the victim's chain.
  ///
  /// **Produces no side effects.** Nothing here writes, so the caller can log the
  /// envelope between this and [_applyControlOp] — the op_log row must exist before
  /// any authority effect does, and it must not exist for bytes that never verified.
  /// Whatever the type teaches this device is carried out in the returned
  /// [_VerifiedControlOp] rather than applied here.
  Future<_VerifiedControlOp> _verifyControlOp(
    PulledOp pulled,
    Uint8List body,
    OpHeader header,
  ) async {
    final payloadBytes = parseBody(body);
    final payload = ControlPayload.decode(payloadBytes);
    payload.requireServedType();
    payload.requireChainLinkShape();

    final rootPk = await pinnedRootPk();
    if (rootPk == null) {
      throw const SyncRejection(
        SyncRejectionReason.badRootSignature,
        'no Root is pinned on this device, so no control op can be verified',
      );
    }

    // Verification first, and it produces no side effects: whatever the type
    // teaches this device is held back until the chain check below has run, so a
    // refused op never leaves a key in the directory behind it.
    RegistrationCertificate? learned;
    switch (payload.controlType) {
      case controlTypeWorkspaceGenesis:
        await verifyGenesisCertificate(payload.certBytes, payload.rootSig, rootPk);
        final genesis = payload.genesisCertificate();
        // Workspace before Root, which is the order the ops route asks them in.
        // With two distinct codes the sub-order decides which one a genesis that
        // disagrees on *both* fields earns, so the two verifiers have to agree
        // about the order and not merely about each check in isolation — pinned
        // by `control_certificate_workspace_and_root_pk_mismatch`.
        if (genesis.workspaceId != workspaceId) {
          throw SyncRejection(
            SyncRejectionReason.certWorkspaceMismatch,
            'genesis names workspace ${genesis.workspaceId}, pulled from $workspaceId',
          );
        }
        if (!sameBytes(genesis.rootPk, rootPk)) {
          // The Root inside the signed genesis must be the Root this device
          // pinned: that cross-check is why it is in there at all. The Root
          // signature verified over these very bytes, so nothing is wrong with
          // the signature — what disagrees is the Root the document names.
          throw const SyncRejection(
            SyncRejectionReason.certRootPkMismatch,
            'the genesis names a different Root than this device pinned',
          );
        }
        learned = genesis.asRegistration();
        await _bindRegistrationToEnvelope(learned, pulled, header);

      case controlTypeMemberRegister:
        await verifyRegistrationCertificate(payload.certBytes, payload.rootSig, rootPk);
        final certificate = payload.certificate();
        if (certificate.workspaceId != workspaceId) {
          throw SyncRejection(
            SyncRejectionReason.certWorkspaceMismatch,
            'certificate names workspace ${certificate.workspaceId}, pulled from '
            '$workspaceId',
          );
        }
        await _bindRegistrationToEnvelope(certificate, pulled, header);
        learned = certificate;

      case controlTypeGrant:
        await _receiveGrant(pulled, payload, header, rootPk);

      case controlTypeRevoke:
        await _receiveRevoke(pulled, payload, header, rootPk);

      case controlTypeRotate:
        await _receiveRotate(pulled, payload, header);

      default:
        // Unreachable: `requireServedType` already refused it.
        throw SyncRejection(
          SyncRejectionReason.unsupportedControlType,
          'control type "${payload.controlType}" is not served',
        );
    }

    return _VerifiedControlOp(
      payload: payload,
      payloadBytes: payloadBytes,
      learned: learned,
    );
  }

  /// Position a verified control op and apply what it stands for.
  ///
  /// Split from [_verifyControlOp] so the `op_log` row lands between the two: the
  /// authority effects below — the directory entry, the epoch floor, the
  /// `applied_control_log` row — must never exist without a row behind them, or a
  /// server spending one transport `seq` on two chain-valid control ops lands the
  /// second one's authority with nothing for a later content op to chain to.
  /// Returns the [RegistrationCertificate] this op teaches the directory, or null.
  /// The caller applies it to [directory] **after** the receive transaction
  /// commits (see [_receive]'s control branch), so a rolled-back durable record
  /// never leaves a live chained key behind it.
  Future<RegistrationCertificate?> _applyControlOp(
    PulledOp pulled,
    OpHeader header,
    _VerifiedControlOp verified,
  ) async {
    final payload = verified.payload;
    // Position and chain, **last** — the same place #548's six-step order put it.
    // Authority is judged on the bytes, which is a question about the op alone; the
    // chain is a question about this receiver's own state, and asking it first
    // would mask a forged certificate behind a chain complaint. A fork here is
    // *resolved* rather than refused (F14e), and only the winning branch applies.
    final applied = await _appliedControlLog();
    if (await _resolveControlPosition(pulled, payload, header, applied) ==
        _ControlPosition.quarantineThis) {
      throw SyncRejection(
        SyncRejectionReason.controlChainFork,
        _forkRefusalDetail(pulled.seq, payload.prevControlHash),
      );
    }

    // Verified *and* positioned: the op may now teach this device a chained key,
    // but the caller remembers it post-commit (see [_receive]) rather than here,
    // so no in-memory key outlives a durable record that rolled back.
    final learned = verified.learned;
    if (payload.controlType == controlTypeWorkspaceGenesis) {
      // Genesis fixes the epoch floor at 0. Recorded rather than assumed, so a
      // Workspace's floor exists from the moment the Workspace does.
      await raiseEpochFloor(0);
    }
    if (payload.controlType == controlTypeRotate) {
      // **The floor's only production raiser**, and the whole point of applying a
      // rotate. From here this device refuses to *author* below the new epoch, so a
      // rotation cannot be undone by the next offline write — and a suppressed
      // rotation is detectable as the author-chain gap in the rotating owner's
      // stream plus a floor that stopped moving.
      //
      // The statement's `from_epoch` is deliberately **not** checked against the
      // local floor. `raiseEpochFloor` clamps, so an older rotate re-served is the
      // no-op it should be, and a *skipped* rotation is impossible for a receiver to
      // reach: `to_epoch == from_epoch + 1` is a decode invariant and the control
      // chain fixes the order the steps apply in. A second check here would be a
      // second place for the two to disagree.
      final priorFloor = await epochFloor();
      final raisedFloor = await raiseEpochFloor(payload.rotateStatement().toEpoch);
      _epochKeyRefreshRequired = true;
      // Arm the future-epoch release only when the floor genuinely rose.
      // `raiseEpochFloor` returns the clamped maximum, so an older rotate re-served
      // returns the unchanged floor and must not arm a scan with nothing to release
      // — that would be the re-examination churn the flag exists to prevent.
      if (raisedFloor > priorFloor) _epochFloorRaised = true;
    }
    await _appendAppliedControlOp(pulled, payload, header, verified.payloadBytes);
    return learned;
  }

  /// The detail of a control op that lost the fork tie-break.
  ///
  /// Shared with [_replaceRefusedBreak], so a refusal the scan recovers says
  /// the same thing as the one the receive filed.
  String _forkRefusalDetail(int seq, Uint8List prevControlHash) =>
      'control op at seq $seq lost the fork tie-break for '
      'prev_control_hash ${_hex(prevControlHash)}';

  /// The registering pair's binding steps: the certificate must be *about* this
  /// author, and its own key must have signed this envelope.
  Future<void> _bindRegistrationToEnvelope(
    RegistrationCertificate certificate,
    PulledOp pulled,
    OpHeader header,
  ) async {
    if (certificate.memberId != header.authorMemberId) {
      throw SyncRejection(
        SyncRejectionReason.certMemberMismatch,
        'certificate names ${certificate.memberId}, envelope author is '
        '${header.authorMemberId}',
      );
    }
    await verifyEnvelope(pulled.envelope, certificate.signPk);
    if (!sameBytes(certificate.signKeyId, header.authorKeyId)) {
      throw const SyncRejection(
        SyncRejectionReason.certKeyMismatch,
        'certificate key id is not the one the header names',
      );
    }
    if (header.authorSeq != 1) {
      // D1's generalisation of #548's rule: an author's first op must be the
      // control op that registers it.
      throw SyncRejection(
        SyncRejectionReason.controlChainBreak,
        'a registering control op must be its author\'s first op, not seq '
        '${header.authorSeq}',
      );
    }
  }

  /// Verify one Grant: the authority signed it, and the grantee is resolvable.
  Future<void> _receiveGrant(
    PulledOp pulled,
    ControlPayload payload,
    OpHeader header,
    Uint8List rootPk,
  ) async {
    // The envelope first: a Grant's author is an already-registered member, so
    // the chain-gated directory holds its key and there is nothing to defer.
    await verifyEnvelope(
      pulled.envelope,
      directory.publicKeyFor(header.authorMemberId, header.authorKeyId),
    );
    final authorityPk = await _authorityPublicKey(payload.authority, header, pulled.seq, rootPk);
    await verifyGrantCertificate(payload.certBytes, payload.signature, authorityPk);
    // Decoded *after* the signature check: parsing first would be reading an
    // unauthenticated document. `owner_grant_requires_root` fires in here.
    final grant = payload.grantCertificate();
    if (grant.workspaceId != workspaceId) {
      throw SyncRejection(
        SyncRejectionReason.certWorkspaceMismatch,
        'grant names workspace ${grant.workspaceId}, pulled from $workspaceId',
      );
    }
    if (grant.granter != payload.authority) {
      // The signed certificate names its own granter; the payload's field only
      // says which key to check it against. The certificate verified under that
      // key, so this is a forgery attempt rather than a broken signature —
      // `bad_grant_signature` would accuse a signature nothing is wrong with.
      throw const SyncRejection(
        SyncRejectionReason.certGranterMismatch,
        'the certificate and the payload disagree about the granter',
      );
    }
    if (!directory.isChained(grant.memberId)) {
      // Fail closed on an unmaterialised grantee: never a dangling forward
      // reference. The bar is the chain-gated directory, which is stricter than
      // anything the server could assert.
      throw SyncRejection(
        SyncRejectionReason.unknownGrantee,
        'no verified registration for grantee ${grant.memberId}',
      );
    }
    if (isPreferencesWorkspace && directory.kindOf(grant.memberId) != memberKindDevice) {
      // The client-side half of "every Device, no Service ever". Refused to
      // *apply*, not merely refused to author: a served Service grant into the
      // preferences Workspace must be inert on every device.
      throw SyncRejection(
        SyncRejectionReason.serviceGrantForbidden,
        'the user_preferences Workspace grants no Service; ${grant.memberId} is '
        'a ${directory.kindOf(grant.memberId)}',
      );
    }
  }

  /// Verify one `rotate`: the envelope's own signature, and a live owner Grant.
  ///
  /// **The one served type with no second signature to check**, and that is a
  /// consequence rather than a gap. Every other type's authority is somebody other
  /// than the author — Root, or a granting Member — so its certificate travels
  /// separately signed. A rotate's authority is the author's *own* live `owner`
  /// Grant, which is the `(role, op_class)` rule already applied everywhere, and the
  /// fields it asserts **are** the body the envelope signature covers. A rotate
  /// therefore cannot land on a Root signature alone, unlike every sibling.
  Future<void> _receiveRotate(
    PulledOp pulled,
    ControlPayload payload,
    OpHeader header,
  ) async {
    await verifyEnvelope(
      pulled.envelope,
      directory.publicKeyFor(header.authorMemberId, header.authorKeyId),
    );
    // Decoded after the signature check, as the grant path decodes after its own:
    // parsing first would be reading an unauthenticated document.
    final rotate = payload.rotateStatement();
    if (rotate.workspaceId != workspaceId) {
      throw SyncRejection(
        SyncRejectionReason.certWorkspaceMismatch,
        'rotate names workspace ${rotate.workspaceId}, pulled from $workspaceId',
      );
    }
    if (!(await grantsView()).wasOwnerAt(header.authorMemberId, pulled.seq)) {
      // Positional, at the op's own seq, like every other authorization verdict: a
      // rotate authored while its author still held owner stays valid when a later
      // revocation arrives.
      throw SyncRejection(
        SyncRejectionReason.noLiveGrant,
        'member ${header.authorMemberId} held no live owner Grant at seq '
        '${pulled.seq}, so it cannot rotate this Workspace\'s key',
      );
    }
  }

  /// Verify one Revoke, including the revoke half of the owner ceiling.
  Future<void> _receiveRevoke(
    PulledOp pulled,
    ControlPayload payload,
    OpHeader header,
    Uint8List rootPk,
  ) async {
    await verifyEnvelope(
      pulled.envelope,
      directory.publicKeyFor(header.authorMemberId, header.authorKeyId),
    );
    final authorityPk = await _authorityPublicKey(payload.authority, header, pulled.seq, rootPk);
    await verifyRevokeCertificate(payload.certBytes, payload.signature, authorityPk);
    final revoke = payload.revokeCertificate();
    if (revoke.workspaceId != workspaceId) {
      throw SyncRejection(
        SyncRejectionReason.certWorkspaceMismatch,
        'revoke names workspace ${revoke.workspaceId}, pulled from $workspaceId',
      );
    }
    if (revoke.revoker != payload.authority) {
      // The same reading as the Grant half, and under the *same* code: the
      // server does not split granter from revoker at 422, so neither may a
      // client.
      throw const SyncRejection(
        SyncRejectionReason.certGranterMismatch,
        'the certificate and the payload disagree about the revoker',
      );
    }
    final target = (await grantsView()).grants[revoke.grantId];
    if (target == null) {
      throw SyncRejection(
        SyncRejectionReason.unknownGrant,
        'no applied Grant ${revoke.grantId} for this Revoke to unmake',
      );
    }
    if (target.role == roleOwner && payload.authority != granterRoot) {
      // The revoke half of the ceiling, and the one half that *needs* state: the
      // frozen revoke certificate names a grant id, not a role, so only a
      // receiver holding the Grant can tell an owner revocation from any other.
      throw const SyncRejection(
        SyncRejectionReason.ownerRevokeRequiresRoot,
        'an owner Grant may only be revoked by Root',
      );
    }
  }

  /// Whose key must have signed a grant or revoke certificate.
  ///
  /// Root, or the authoring Member itself — **authority does not travel by
  /// courier**. A member-signed control op additionally needs a live *owner*
  /// Grant at this op's own seq, which is the matrix's `op_class = 2` row.
  Future<Uint8List> _authorityPublicKey(
    String authority,
    OpHeader header,
    int seq,
    Uint8List rootPk,
  ) async {
    if (authority == granterRoot) return rootPk;
    if (authority != header.authorMemberId) {
      // The same code the server's `_authority_public_key` returns, and for the
      // same reason: nothing has been verified yet, so this is no claim about a
      // signature — the payload nominates an authority the envelope's author
      // does not hold.
      throw SyncRejection(
        SyncRejectionReason.certGranterMismatch,
        'a member-signed control op must be authored by the member whose '
        'authority it claims',
      );
    }
    if (!(await grantsView()).wasOwnerAt(authority, seq)) {
      throw SyncRejection(
        SyncRejectionReason.noLiveGrant,
        'member $authority held no live owner Grant at seq $seq',
      );
    }
    return directory.publicKeyFor(header.authorMemberId, header.authorKeyId);
  }
  // --- The applied control log, and the grants view derived from it -----------

  Future<List<AppliedControlRow>> _appliedControlLog({bool includeQuarantined = false}) =>
      (_db.select(_db.appliedControlLog)
            ..where((row) => includeQuarantined
                ? row.workspaceId.equals(workspaceId)
                : row.workspaceId.equals(workspaceId) & row.quarantinedAt.isNull())
            ..orderBy([(row) => OrderingTerm(expression: row.seq)]))
          .get();

  /// The head of the applied control log, or [_noAppliedControlHead] for a
  /// Workspace that has applied no control op yet.
  ///
  /// Read from the log rather than from [appliedControlHead], because the two can
  /// part company: a fork resolution quarantines a branch, and the log's head is
  /// then a row the chain state has not caught up with yet.
  Future<_AppliedControlHead> _appliedControlHeadState() async {
    final applied = await _appliedControlLog();
    if (applied.isEmpty) return _noAppliedControlHead;
    final head = applied.last;
    return _AppliedControlHead(seq: head.seq, payloadHash: head.payloadHash);
  }

  /// Whether two applied control heads are the same head.
  ///
  /// Both halves are compared: the scan's gate asks whether the head *moved*,
  /// and the head's transport `seq` moves the boundary a refused op has to sit
  /// above even when the payload hash does not change.
  bool _sameAppliedControlHead(_AppliedControlHead a, _AppliedControlHead b) =>
      a.seq == b.seq && sameBytes(a.payloadHash, b.payloadHash);

  /// Whether the chained-member directory has been refilled from the applied
  /// control log yet.
  bool _chainedMembersRestored = false;

  /// Refill [directory] from the registrations this device already verified and
  /// applied.
  ///
  /// The directory of other devices' keys lives only in memory, and the only
  /// thing that ever fills it is a *pulled* registration. The pull cursor is
  /// stored and outlives the process, so after a relaunch the server never
  /// serves those registrations again: the directory comes back empty and every
  /// change from another device is refused as `member_not_chained_to_root`.
  ///
  /// The registrations are not stored a second time — they are already in the
  /// applied control log, byte for byte, and this reads them from there. A row
  /// exists in that table only after the full verification in `_verifyControlOp`
  /// and the chain check in `_applyControlOp`, so restoring one restores a fact
  /// this device already established rather than trusting something new: a key
  /// Root never vouched for has no row and is still refused.
  ///
  /// The Root signature is not re-checked here. The rows were verified before
  /// they were written, the grants view already trusts them unverified, and
  /// anyone able to rewrite this database could rewrite the pinned Root too, so a
  /// second check would protect nothing.
  ///
  /// Rows on a losing control-fork branch are left out, which is the same row
  /// set the grants view reads. A running session keeps such a key until it
  /// exits, so for that one case a restarted device reports
  /// `member_not_chained_to_root` where a running one reports `no_live_grant`.
  /// Both refuse the change; the restart is the stricter of the two.
  Future<void> restoreChainedMembersFromAppliedControlLog() async {
    if (_chainedMembersRestored) return;
    for (final row in await _appliedControlLog()) {
      switch (row.controlType) {
        case controlTypeWorkspaceGenesis:
          directory.rememberChained(
            ControlPayload.decode(row.payloadBytes)
                .genesisCertificate()
                .asRegistration(),
          );
        case controlTypeMemberRegister:
          directory.rememberChained(
            ControlPayload.decode(row.payloadBytes).certificate(),
          );
      }
    }
    _chainedMembersRestored = true;
  }

  /// The grants view, derived from the applied control log.
  ///
  /// Nothing about the view is *stored*: [_grantsViewCache] lives only in memory
  /// and only until the applied control log next changes, which is the one thing
  /// that can move a verdict. It exists because the receive path asks for the view
  /// once per **content** op, and recomputing it means re-reading every control row
  /// and base64+JSON-decoding every payload again — a bootstrap pull of N content
  /// ops over M control ops costs N×M decodes without it, and O(M) with it.
  ///
  /// Per the repo naming rule the retained copy says so in its name. Every writer
  /// of `applied_control_log` — [_appendAppliedControlOp] and
  /// [_quarantineControlBranch] — drops it, so there is no window in which a stale
  /// view can be read.
  GrantsView? _grantsViewCache;

  void _invalidateGrantsViewCache() => _grantsViewCache = null;

  Future<GrantsView> grantsView() async {
    final cached = _grantsViewCache;
    if (cached != null) return cached;
    return _grantsViewCache = await _deriveGrantsView();
  }

  Future<GrantsView> _deriveGrantsView() async {
    final rows = await _appliedControlLog();
    final grants = <String, DerivedGrant>{};
    for (final row in rows) {
      final payload = ControlPayload.decode(row.payloadBytes);
      switch (row.controlType) {
        case controlTypeGrant:
          final grant = payload.grantCertificate();
          grants[grant.grantId] = DerivedGrant(
            grantId: grant.grantId,
            memberId: grant.memberId,
            role: grant.role,
            granter: grant.granter,
            grantedSeq: row.seq,
          );
        case controlTypeRevoke:
          final revoke = payload.revokeCertificate();
          final existing = grants[revoke.grantId];
          // A Revoke for a Grant this device never applied is dropped rather than
          // remembered: the verification stage already refused that case, so
          // reaching here means the Grant was quarantined on a losing fork branch.
          if (existing == null) continue;
          // First revocation wins. The verdict is positional
          // (`grantedSeq < seq < revokedBySeq`), so letting a later Revoke move
          // `revokedBySeq` forward would *widen* the window an already-revoked
          // Grant covers — the boundary is immutable once stamped.
          if (existing.revokedBySeq != null) continue;
          grants[revoke.grantId] = DerivedGrant(
            grantId: existing.grantId,
            memberId: existing.memberId,
            role: existing.role,
            granter: existing.granter,
            grantedSeq: existing.grantedSeq,
            revokedBySeq: row.seq,
          );
      }
    }
    return GrantsView(grants);
  }

  /// Every applied Grant, live or not — the surface #553's device list reads.
  Future<List<DerivedGrant>> grants() async =>
      (await grantsView()).grants.values.toList()
        ..sort((a, b) => a.grantedSeq.compareTo(b.grantedSeq));

  /// Live Grants with no current-epoch KeyWrap.
  ///
  /// **Decidable for this device's own Grants and no others.** A KeyWrap is sealed to
  /// one Member and `GET /w/{w}/keywraps/me` is the only wrap route there is, so a
  /// device cannot observe whether a *peer* was wrapped to — and reporting every peer
  /// as orphaned for want of evidence would make the surface useless. Peers are
  /// therefore passed as wrapped: not an optimistic assumption but the only honest
  /// one, and the wrap set they belong to is already committed to by the `rotate`
  /// op's digest, which the server cannot curate.
  ///
  /// An orphaned own Grant is what drives the bounded KeyWrap re-fetch (F14b): it
  /// says "this device holds a live Grant and cannot read the current epoch", which
  /// is the freshness window after a rotation, and it clears itself when the wrap
  /// arrives.
  Future<List<DerivedGrant>> orphanedGrants() async {
    final currentEpoch = await epochFloor();
    final view = await grantsView();
    final holdsCurrentKey =
        await workspaceKeys.keyFor(workspaceId, currentEpoch) != null;
    return view
        .orphanedGrants(
          currentEpoch: currentEpoch,
          keyWrappedGrantIds: {
            for (final grant in view.grants.values)
              if (holdsCurrentKey || grant.memberId != identity.memberId)
                grant.grantId,
          },
        )
        .toList();
  }

  Future<void> _appendAppliedControlOp(
    PulledOp pulled,
    ControlPayload payload,
    OpHeader header,
    Uint8List payloadBytes,
  ) async {
    final hlc = _certificateHlc(payload);
    await _db.into(_db.appliedControlLog).insertOnConflictUpdate(
          AppliedControlLogCompanion.insert(
            workspaceId: workspaceId,
            seq: pulled.seq,
            controlType: payload.controlType,
            payloadBytes: payloadBytes,
            payloadHash: controlPayloadHash(payloadBytes),
            prevControlHash: payload.prevControlHash,
            authorMemberId: header.authorMemberId,
            certWallMs: hlc.wallMs,
            certCounter: hlc.counter,
            appliedAt: _now(),
          ),
        );
    _invalidateGrantsViewCache();
    // The head is derived from the log rather than incremented, so a fork
    // resolution that quarantines a branch cannot leave the counter lying — and
    // that derivation is the *only* writer of `controlChainState`. An upsert here
    // would be superseded by it a line later, and would meanwhile publish the
    // pre-insert `appliedCount`, leaving the counter short if the process died in
    // between.
    await _refreshControlChainHead();
  }

  /// The certificate's own clock — the fork tie-break's first key.
  ///
  /// Deliberately not the op-level HLC: a forking author could otherwise move the
  /// tie by re-signing an envelope around the same certificate.
  Hlc _certificateHlc(ControlPayload payload) => switch (payload.controlType) {
        controlTypeWorkspaceGenesis => payload.genesisCertificate().createdAtHlc,
        controlTypeMemberRegister => payload.certificate().registeredAtHlc,
        controlTypeGrant => payload.grantCertificate().grantedAtHlc,
        controlTypeRevoke => payload.revokeCertificate().revokedAtHlc,
        // A rotate carries no certificate, so its own `rotated_at_hlc` is the clock
        // the tie-break reads — the same field, one document up.
        controlTypeRotate => payload.rotateStatement().rotatedAtHlc,
        _ => throw SyncRejection(
            SyncRejectionReason.unsupportedControlType,
            'control type "${payload.controlType}" carries no certificate clock',
          ),
      };

  /// Recompute `controlChainState` from the applied log.
  Future<void> _refreshControlChainHead() async {
    final rows = await _appliedControlLog();
    await _db.into(_db.controlChainState).insertOnConflictUpdate(
          ControlChainStateCompanion.insert(
            workspaceId: workspaceId,
            lastControlPayloadHash:
                rows.isEmpty ? zeroPrevControlHash : rows.last.payloadHash,
            appliedCount: rows.length,
          ),
        );
  }

  Future<ControlChainRow?> _controlChain() => (_db.select(_db.controlChainState)
        ..where((row) => row.workspaceId.equals(workspaceId)))
      .getSingleOrNull();

  /// The chain link a control op this device authors next must name.
  Future<Uint8List> appliedControlHead() async =>
      (await _controlChain())?.lastControlPayloadHash ?? zeroPrevControlHash;

  /// Whether this Workspace's applied control log already holds **this device's**
  /// own registration.
  ///
  /// A registration is a `workspace_genesis` — the device founded the Workspace —
  /// or a `member_register` — it joined one. The *author* is what makes it this
  /// device's: the control log is shared by every Member of the Workspace, and
  /// a peer's registration says nothing about whether this device may claim one.
  ///
  /// Read from the applied log and not from the member directory, because the
  /// directory is shared by the Workspaces of one User: it would report this
  /// device as registered in a Workspace it has never claimed.
  Future<bool> ownRegistrationApplied() async {
    final memberId = identity.memberId;
    for (final row in await _appliedControlLog()) {
      if (row.authorMemberId != memberId) continue;
      if (row.controlType == controlTypeMemberRegister ||
          row.controlType == controlTypeWorkspaceGenesis) {
        return true;
      }
    }
    return false;
  }

  /// Whether **this device** authored this Workspace's genesis.
  ///
  /// Narrower than [ownRegistrationApplied], which is also true of a device that
  /// merely *joined* a Workspace somebody else founded. The difference is the
  /// whole of what may be done to that Workspace afterwards: the founder may
  /// key it at epoch 0, and a joiner may not — a joiner minting `K_{w,0}` over
  /// a Workspace somebody else founded unencrypted would encrypt a Workspace
  /// the user never asked to have a key.
  ///
  /// Read from the applied control log, where the author is the **Member** that
  /// posted the op. The Root signs the genesis certificate, but the op is
  /// authored by the Member, and it is the Member that has to be this device.
  Future<bool> ownGenesisApplied() async {
    final memberId = identity.memberId;
    for (final row in await _appliedControlLog()) {
      if (row.authorMemberId != memberId) continue;
      if (row.controlType == controlTypeWorkspaceGenesis) return true;
    }
    return false;
  }

  /// Whether this Workspace already holds content in the clear at [epoch].
  ///
  /// The question a mint of `K_{w,0}` has to answer before it publishes a wrap
  /// set: **epoch 0 has to be empty for the key to mean anything.** A content
  /// op written in the clear at epoch 0 stops being readable the moment epoch 0
  /// is keyed — a device holding the key refuses a `plaintext_v1` op at a keyed
  /// epoch (`plaintext_at_encrypted_epoch`), so the history would be quarantined
  /// exactly when the Workspace became encrypted. The founder's own content
  /// counts: it was written in the clear too.
  ///
  /// Read from the op log and from this device's own queue rather than from the
  /// key store: the absence of a key says nothing about what the Workspace
  /// holds. The queue's ops count because a content op captured before the mint
  /// and not yet seen come back from the server would still be in the clear at a
  /// keyed epoch.
  ///
  /// **The log's ops count whether or not this device applied them.** A refusal
  /// is not always a fact about the op: `hlc_in_the_future` depends on this
  /// device's clock and on this moment, and the very same op is applied history
  /// on a device whose clock agrees. An op this device refused can therefore be
  /// history somebody can lose, and counting it is the fail-closed answer — the
  /// Workspace stays unkeyed rather than keyed over content that may well be
  /// readable somewhere else.
  ///
  /// **A content op held in quarantine for a chain gap counts too — but only
  /// when its signature verifies.** A peer can write a content op that reaches
  /// this device before the predecessor it chains to does: `_receive` refuses
  /// it as `author_chain_gap` and quarantines it, which writes **no op-log
  /// row** — the op never got far enough to be logged. It is waiting to be
  /// applied the moment the missing predecessor arrives, so keying epoch 0 over
  /// it is how that content is lost: the release re-receives it at a keyed
  /// epoch, and the reducer refuses it as `plaintext_at_encrypted_epoch`.
  ///
  /// The quarantine does not on its own say that a row was signed by its
  /// author. It holds rows however they were refused, including rows stored by
  /// earlier versions that may not have been verified. So a held row counts
  /// only when the author's own registered key verifies its signature — a row
  /// whose author this device has never chained, or whose signature does not
  /// check out, says nothing about what the Workspace holds and must not
  /// block the mint.
  ///
  /// Only the gap reason counts. The other chain reasons are permanent
  /// refusals rather than waiting history.
  ///
  /// **The answer is as of this device's last pull.** Content another device
  /// posts after it is refused by the server, which will not key epoch 0 over
  /// content it holds.
  ///
  /// A full header scan, and accepted as such: neither the op log nor the
  /// quarantine carries an index over the decoded epoch, and this runs once, in
  /// a ceremony, over the log of one Workspace.
  Future<bool> hasPlaintextContentAtEpoch(int epoch) async {
    final logged = await (_db.select(_db.opLog)
          ..where((row) => row.workspaceId.equals(workspaceId)))
        .get();
    for (final row in logged) {
      if (_isPlaintextContentAt(row.envelope, epoch)) return true;
    }
    final queued = await (_db.select(_db.outbox)
          ..where((row) => row.workspaceId.equals(workspaceId)))
        .get();
    for (final row in queued) {
      if (_isPlaintextContentAt(row.envelope, epoch)) return true;
    }
    final held = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.reason.equals(SyncRejectionReason.authorChainGap.code)))
        .get();
    for (final row in held) {
      // A held row is not on its own a fact about the author's signature: a
      // row stored by an earlier version may not have been verified. Only a
      // row whose signature verifies says the Workspace holds content.
      if (!await _signedByItsAuthor(row.envelope)) continue;
      if (_isPlaintextContentAt(row.envelope, epoch)) return true;
    }
    return false;
  }

  /// Whether [envelope] carries a content op written in the clear at [epoch].
  ///
  /// The classes are the ones whose plaintext form is refused at a keyed epoch,
  /// and the suite is what makes it plaintext: an op already sealed under the
  /// epoch's key is not what the refusal is about.
  bool _isPlaintextContentAt(Uint8List envelope, int epoch) {
    // The envelope-length check [splitEnvelope] makes, kept because the header
    // is read where it lies rather than out of a split copy: an envelope with
    // no body to it is not a content op.
    if (envelope.length <= envelopeOverheadBytes) return false;
    final header = _headerOf(envelope);
    if (header == null) return false;
    if (header.keyEpoch != epoch) return false;
    if (header.suite != suitePlaintextV1) return false;
    return plaintextRefusedAtKeyedEpochOpClasses.contains(header.opClass);
  }

  /// The header of [envelope], or null for bytes this device cannot read.
  ///
  /// The header is the envelope's first [headerLengthBytes], so it is parsed
  /// where it lies: [splitEnvelope] would copy the body and the signature of
  /// every row examined, and only the header is read here.
  OpHeader? _headerOf(Uint8List envelope) {
    try {
      return OpHeader.parse(envelope);
    } on SyncRejection {
      // Bytes this device cannot read are bytes it cannot claim to hold.
      return null;
    }
  }

  /// Whether [envelope] carries a signature that verifies against the author's
  /// own registered key.
  ///
  /// The quarantine holds rows this device refused, and it holds them however
  /// they were refused, including rows stored by earlier versions that may not
  /// have been verified. A row whose author this device has never chained, or
  /// whose signature does not check out, is not a fact about what the
  /// Workspace holds — so it must not decide whether a Workspace is keyed.
  Future<bool> _signedByItsAuthor(Uint8List envelope) async {
    final header = _headerOf(envelope);
    if (header == null) return false;
    if (!directory.hasSigningKeyFor(header.authorMemberId, header.authorKeyId)) {
      // An author this device has never chained is an author whose signature
      // nothing here can vouch for.
      return false;
    }
    final signPk =
        directory.publicKeyFor(header.authorMemberId, header.authorKeyId);
    try {
      await verifyEnvelope(envelope, signPk);
    } on SyncRejection {
      return false;
    }
    return true;
  }

  // --- Control fork resolution (F14e) ----------------------------------------

  /// Whether an arriving control op wins its position, and what to do if it does.
  ///
  /// Two applied-or-arriving control ops naming the same predecessor are a fork.
  /// The winner is **earliest certificate HLC, then lowest author member id** —
  /// deterministic and order-independent, so every device reaches the same answer
  /// whichever order it saw them in. Mutual owner revocation is exactly this case
  /// and needs no extra machinery.
  Future<_ControlPosition> _resolveControlPosition(
    PulledOp pulled,
    ControlPayload payload,
    OpHeader header,
    List<AppliedControlRow> applied,
  ) async {
    final expected = applied.isEmpty ? zeroPrevControlHash : applied.last.payloadHash;
    if (sameBytes(payload.prevControlHash, expected)) {
      return _ControlPosition.accept;
    }

    final rival = applied
        .where((row) => sameBytes(row.prevControlHash, payload.prevControlHash))
        .firstOrNull;
    if (rival == null) {
      // Not a fork — a skip or a restart. The chain names a predecessor this
      // device does not hold at the head, and nothing here claims that position.
      throw SyncRejection(
        SyncRejectionReason.controlChainBreak,
        'prev_control_hash does not name the last applied control op '
        '(${applied.length} applied)',
      );
    }

    final hlc = _certificateHlc(payload);
    if (_arrivalWinsTieBreak(
      arrivalWallMs: hlc.wallMs,
      arrivalCounter: hlc.counter,
      arrivalAuthorMemberId: header.authorMemberId,
      rival: rival,
    )) {
      // The already-applied branch loses. Quarantine it and everything chaining
      // through it, then re-reduce content under the corrected view.
      await _quarantineControlBranch(rival);
      return _ControlPosition.accept;
    }
    return _ControlPosition.quarantineThis;
  }

  /// Earliest cert HLC, then lowest author member id. Total and order-independent.
  bool _arrivalWinsTieBreak({
    required int arrivalWallMs,
    required int arrivalCounter,
    required String arrivalAuthorMemberId,
    required AppliedControlRow rival,
  }) {
    if (arrivalWallMs != rival.certWallMs) return arrivalWallMs < rival.certWallMs;
    if (arrivalCounter != rival.certCounter) return arrivalCounter < rival.certCounter;
    return arrivalAuthorMemberId.compareTo(rival.authorMemberId) < 0;
  }

  /// Quarantine a losing branch: the loser and every op chaining through it.
  ///
  /// Rows are marked rather than deleted — the log is evidence — and the branch is
  /// walked forward by payload hash so a long losing tail goes in one pass.
  Future<void> _quarantineControlBranch(AppliedControlRow loser) async {
    final applied = await _appliedControlLog();
    final doomed = <int>{loser.seq};
    var hashes = <Uint8List>[loser.payloadHash];
    while (hashes.isNotEmpty) {
      final next = <Uint8List>[];
      for (final row in applied) {
        if (doomed.contains(row.seq)) continue;
        if (hashes.any((hash) => sameBytes(row.prevControlHash, hash))) {
          doomed.add(row.seq);
          next.add(row.payloadHash);
        }
      }
      hashes = next;
    }
    final now = _now();
    for (final seq in doomed) {
      await (_db.update(_db.appliedControlLog)
            ..where((row) => row.workspaceId.equals(workspaceId) & row.seq.equals(seq)))
          .write(AppliedControlLogCompanion(quarantinedAt: Value(now)));
    }
    _invalidateGrantsViewCache();
    await _raiseAlarm(
      IntegrityAlarmKind.controlChainFork,
      detail: 'control fork resolved against ${doomed.length} applied op(s) '
          'starting at seq ${loser.seq}; the branch is quarantined and content '
          'was re-reduced under the winning grants view',
    );
    // A resolved control fork can change which *content* ops were authorized, so
    // convergence of the grants view alone is not convergence. Written inside
    // the transaction that stamped the quarantine, so the two commit together.
    await _requireRebuild();
  }

  // --- Suite dispatch and epoch keys -------------------------------------------

  /// Decode one content op's body under whichever suite its header names.
  ///
  /// The **whole** of the encryption read path, and it is a two-branch dispatch on
  /// one question — does this device hold `K_{w,key_epoch}`:
  ///
  /// * `aead_v1` with the key: open under the *literal received header bytes* as
  ///   AAD, then run [parseBody] on the plaintext. The padding rules therefore run
  ///   inside the AEAD rather than beside it, through the same function a
  ///   `plaintext_v1` body goes through.
  /// * `aead_v1` without the key: [SyncRejectionReason.missingEpochKey] — a
  ///   healable delivery gap, quarantined and re-tried once the wrap arrives.
  /// * `plaintext_v1` at an epoch we hold a key for:
  ///   [SyncRejectionReason.plaintextAtEncryptedEpoch] — the upgrade is one-way, and
  ///   this is the boundary that keeps it so.
  /// * `plaintext_v1` at an unkeyed epoch: the pre-turn-on path, unchanged for ever.
  Future<OpPayload> _decodeContentPayload(
    OpHeader header,
    Uint8List headerBytes,
    Uint8List body,
  ) async {
    // The epoch floor doubles as the applied-epoch **ceiling** on receive. The
    // floor is raised only by an applied genesis (to 0) or a verified `rotate`, so
    // `epochFloor()` is precisely the highest epoch this device's own control log
    // has established. Content above it is content from outside the rotation
    // boundary — an epoch no `rotate` this device applied created — so it is refused
    // on the server's word alone, the client mirror of the server's
    // `key_epoch_unknown` ceiling (#590). Checked **before** the `keyFor` lookup
    // because the verdict is about the epoch, not the key: `refreshEpochKeys` fetches
    // every epoch the server holds, so the wrap can arrive before its `rotate`. The
    // healer is the floor rising, not the key — see [_releaseOpsAwaitingEpoch].
    final floor = await epochFloor();
    if (header.keyEpoch > floor) {
      throw SyncRejection(
        SyncRejectionReason.keyEpochUnknown,
        'content at epoch ${header.keyEpoch} exceeds the applied epoch floor of '
        '$floor, which no rotate this device has applied has established',
      );
    }
    final workspaceKey = await workspaceKeys.keyFor(workspaceId, header.keyEpoch);
    if (header.suite == suiteAeadV1) {
      if (workspaceKey == null) {
        throw SyncRejection(
          SyncRejectionReason.missingEpochKey,
          'no key for epoch ${header.keyEpoch} of this Workspace on this device',
        );
      }
      return OpPayload.decode(parseBody(await openBody(
        headerBytes: headerBytes,
        body: body,
        workspaceKey: workspaceKey,
      )));
    }
    if (header.keyEpoch > 0 || workspaceKey != null) {
      // Judged on the **epoch**, not on whether this device happens to hold the
      // key. Above epoch 0 the epoch exists only because a `rotate` created it, so
      // a plaintext content op there is a downgrade whoever is reading — and
      // deciding it on local key availability would have devices awaiting their
      // wrap quietly reduce cleartext that every keyed peer refuses, which is the
      // two halves of one Workspace disagreeing about what applied.
      throw SyncRejection(
        SyncRejectionReason.plaintextAtEncryptedEpoch,
        'a content op at suite plaintext_v1 arrived at epoch ${header.keyEpoch}, '
        'which is a keyed epoch of this Workspace',
      );
    }
    return OpPayload.decode(parseBody(body));
  }

  /// Set when this pull learned that an epoch key it does not hold now exists:
  /// an applied `rotate`, the first change refused at an epoch for want of its
  /// key, or a rebuild that skipped a row for one.
  ///
  /// Acted on at the end of the pull rather than mid-page, for the stored rebuild marker's
  /// reason: a rotate and the first op at the new epoch usually arrive in one page,
  /// and re-fetching per op would spend a round-trip per op. It fetches during a
  /// wait too, and starts the wait over.
  bool _epochKeyRefreshRequired = false;

  /// When the last key wrap fetch that left a key missing returned. Null means
  /// no wait is running. Memory only, so the first pull after a launch fetches.
  DateTime? _lastFruitlessKeyWrapFetchAt;

  /// How long after [_lastFruitlessKeyWrapFetchAt] the next fetch waits.
  Duration _keyWrapFetchWait = keyWrapFetchInitialWait;

  /// The epochs at which a change has been refused for want of the key.
  ///
  /// The first such change shows that the epoch's wraps are on the server —
  /// nobody can seal at an epoch before they are uploaded — so it is worth one
  /// fetch at once. Later ones at the same epoch prove nothing more.
  final Set<int> _epochsRefusedForMissingKey = {};

  /// Bumped every time the outbox is re-queued for a re-send ("keep ours") or
  /// its unsent envelopes are replaced.
  ///
  /// A flush remembers the generation it read its queue in. An acknowledgement
  /// that comes back after the queue was re-made belongs to the old queue: the
  /// server may have lost that very write in the rollback the re-send answers,
  /// so it must not mark the re-queued row sent.
  int _outboxQueueGeneration = 0;

  /// The directory's signing-key count at the last
  /// [_releaseOpsAwaitingMemberRegistration] scan.
  ///
  /// Null until that scan has run, so the first pull after any launch runs it:
  /// that is the heal for the rows a pre-#980 build left behind, because
  /// [SyncStack.assemble] has already restored the directory by then.
  int? _knownSigningKeyCountAtLastUnchainedScan;

  /// The applied control head at the last
  /// [_releaseOpsAwaitingControlPredecessor] scan.
  ///
  /// Null until that scan has run, so the first pull after any launch runs it and
  /// heals the rows an earlier build left behind. A Workspace with no applied
  /// control op has no head, and that is [_noAppliedControlHead] rather than
  /// null: the scan has run, and found nothing to work on.
  ///
  /// The head is remembered as a **sequence and a payload hash**, not as the hash
  /// alone: the scan's own gate asks whether a refused op sits above the head, and
  /// that is a question about the head's transport `seq`. A head whose hash did not
  /// change but whose `seq` did — the same control op read at another position —
  /// moves that boundary, so a scan gated on the hash alone would skip an op the
  /// new head now admits.
  _AppliedControlHead? _appliedControlHeadAtLastBreakScan;

  /// Set when this pull applied a `rotate` that actually **raised** the epoch floor.
  ///
  /// The trigger for [_releaseOpsAwaitingEpoch], the floor-keyed healer for
  /// [SyncRejectionReason.keyEpochUnknown]. Gating the release scan on this flag is
  /// what keeps a quarantined future-epoch op from being re-examined on every pull
  /// while its epoch is still unreached (no release churn): a pull that applied no
  /// floor-raising rotate leaves nothing to release, so the scan is skipped. Armed
  /// only when the floor genuinely rose — a re-served older rotate clamps to a no-op
  /// and must not arm it — and cleared once the scan has run.
  bool _epochFloorRaised = false;

  /// Set when a storage fault rolled a chain-successor replay back this session
  /// (#620), so the winner is a claimant again with its release unfinished.
  ///
  /// The same-session trigger for the re-arm at the end of [pull], mirroring
  /// [_epochFloorRaised]. The durable [_hasInterruptedChainReplay] marker is the
  /// restart-safe fallback across process death; this flag saves the read on the
  /// pull that raised it. Cleared once the re-arm scan has run.
  bool _chainSuccessorReplayRetryRequired = false;

  /// Set when a convergence pass threw, so the next pull runs them whatever it
  /// touched.
  ///
  /// The repair the flag re-arms is the only thing lost when it is — see
  /// [_reconcileProjected] for why that is a delay rather than a hole, and why the
  /// failure is swallowed at all.
  bool _reconcileRetryRequired = false;

  /// Fetch this Member's KeyWraps and learn every epoch key they carry.
  ///
  /// The ordinary delivery path, and it needs **no passphrase**: a wrap is sealed to
  /// this Device's own registered X25519 key, so the device that holds the seed can
  /// open it. The passphrase is only needed for the escrow route, which is the
  /// bootstrap case with no wrap yet (see `key_ceremony.dart`).
  ///
  /// Returns how many new epochs were learned. A wrap that does not open under our
  /// own key is an accusation rather than a crash: it is raised as an
  /// `aead_failure` alarm and the loop continues, because one substituted wrap must
  /// not stop the others from arriving.
  Future<int> refreshEpochKeys() async {
    final ownKexKeyId = deriveKeyId(identity.kexPk);
    var learned = 0;
    for (final record in await transport.fetchMyKeyWraps(workspaceId)) {
      // Neither of these is reachable through the real route — it serves
      // `jwt.member == row.member` only — so they are the fail-closed answer to a
      // server that serves something else, not a filter the protocol needs.
      if (record.memberId != identity.memberId) continue;
      if (!sameBytes(record.kexKeyId, ownKexKeyId)) continue;
      if (await workspaceKeys.keyFor(workspaceId, record.epoch) != null) continue;
      try {
        final epochKey = await unwrapEpochKeyForMember(
          wrap: record.wrap,
          kexKeyPair: identity.kexKeyPair,
          workspaceId: workspaceId,
          epoch: record.epoch,
          memberId: identity.memberId,
          kexKeyId: ownKexKeyId,
        );
        // A rebuild skips rows it cannot decode, and those rows are in `op_log`
        // rather than the quarantine, so the release scan never reaches them. A
        // newly arrived epoch key is the one event that can change that verdict,
        // so it owes a replay. Gated on *learning* rather than on the skip,
        // because an unconditional re-arm would replay the whole log on every
        // pull for as long as a key stayed missing. Stored **before** the key
        // is: a kill in between costs one extra, idempotent rebuild, where the
        // reverse order would learn the key and never owe the replay.
        await _requireRebuild();
        await workspaceKeys.remember(workspaceId, record.epoch, epochKey);
        learned++;
      } on SyncRejection catch (rejection) {
        await _raiseAlarm(
          IntegrityAlarmKind.aeadFailure,
          detail: 'the KeyWrap served for epoch ${record.epoch} did not open under '
              'this Device\'s own KEX key: ${rejection.message}',
        );
      }
    }
    return learned;
  }

  /// Re-receive the ops quarantined for a key that has since arrived.
  ///
  /// The healing half of [SyncRejectionReason.missingEpochKey]. Released *after*
  /// [_receive] returns, which is the opposite of the chain-successor scan and for
  /// a reason that scan does not share: this one walks a list fetched once, so
  /// nothing about termination depends on the row leaving the unreleased set
  /// early, while `_releaseChainSuccessors` re-queries the unreleased rows every
  /// iteration and would loop for ever without it.
  ///
  /// The ordering matters because [_receive] rethrows [SqliteException] rather
  /// than quarantining it — a storage failure is about *our* database, not the
  /// envelope. Releasing first would drop the row out of this scan while the
  /// cursor has already moved past the op, so the envelope would exist nowhere
  /// and the write would be lost. A re-receive that *refuses* still returns
  /// normally, having quarantined a fresh row, so releasing afterwards keeps the
  /// "never re-examined for ever" property the early release was there for.
  Future<Set<AffectedEntity>> _releaseOpsAwaitingEpochKeys() async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.releasedAt.isNull() &
              row.reason.equals(SyncRejectionReason.missingEpochKey.code))
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    final affected = <AffectedEntity>{};
    for (final row in rows) {
      final seq = row.seq;
      if (seq == null) continue;
      final OpHeader header;
      try {
        header = OpHeader.parse(splitEnvelope(row.envelope).header);
      } on SyncRejection {
        continue;
      }
      if (await workspaceKeys.keyFor(workspaceId, header.keyEpoch) == null) continue;
      affected.addAll(await _receive(PulledOp(seq: seq, envelope: row.envelope)));
      await _markReleased(row.id);
    }
    return affected;
  }

  /// Re-receive the ops quarantined at an epoch the floor has since reached.
  ///
  /// The healing half of [SyncRejectionReason.keyEpochUnknown], and deliberately
  /// **not** [_releaseOpsAwaitingEpochKeys]. That scan gates release on holding the
  /// key — already true for a future-epoch op, since `refreshEpochKeys` fetches
  /// every epoch the server holds — so filing a future-epoch op under
  /// [SyncRejectionReason.missingEpochKey] would release, re-refuse and
  /// re-quarantine it on every pull. What heals a future-epoch refusal is the
  /// **floor rising** to reach the op's epoch, a different predicate.
  ///
  /// Only runs when a `rotate` raised the floor this pull ([_epochFloorRaised]), so
  /// a quarantined op whose epoch is still unreached is not re-examined on pulls
  /// where nothing changed. Even when it does run, an op still above the (now higher
  /// but not yet high enough) floor is skipped rather than re-received, so a rotate
  /// that raised the floor part-way toward the op's epoch never churns it.
  ///
  /// The `_receive`-then-`_markReleased` ordering, and the `SqliteException` rethrow
  /// it depends on, are [_releaseOpsAwaitingEpochKeys]'s for the same reason: a
  /// storage fault must not drop the row out of the scan with the cursor already
  /// past the op.
  Future<Set<AffectedEntity>> _releaseOpsAwaitingEpoch() async {
    // Read once: the floor cannot change during this scan. The rows are filtered
    // to `keyEpochUnknown` (content/compaction-only), so no nested rotate can
    // raise it mid-loop, and `_receive` on those rows never moves it either.
    final floor = await epochFloor();
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.releasedAt.isNull() &
              row.reason.equals(SyncRejectionReason.keyEpochUnknown.code))
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    final affected = <AffectedEntity>{};
    for (final row in rows) {
      final seq = row.seq;
      if (seq == null) continue;
      final OpHeader header;
      try {
        header = OpHeader.parse(splitEnvelope(row.envelope).header);
      } on SyncRejection {
        continue;
      }
      // Still above the floor: the rotate that raised it did not reach this op's
      // epoch. Leave it quarantined rather than re-receive it into a fresh refusal.
      if (header.keyEpoch > floor) continue;
      affected.addAll(await _receive(PulledOp(seq: seq, envelope: row.envelope)));
      await _markReleased(row.id);
    }
    return affected;
  }

  /// Re-receive the ops refused for an author key this device did not know.
  ///
  /// The healing half of [SyncRejectionReason.memberNotChainedToRoot]: a device
  /// that refused a peer's change because its directory of other devices' keys
  /// was empty applies that change once it knows the author's key again. The
  /// rows are already here — a refusal quarantines the envelope and the pull
  /// cursor moves past it, so the server never serves it again.
  ///
  /// The per-row gate decides only *whether to ask again*. The ordinary receive
  /// pipeline then decides the row's fate with no check skipped: signature,
  /// decrypt, shape, chain and grant all run again. A key Root never vouched for
  /// therefore stays refused — the gate skips that row, so the pipeline is
  /// never asked about it, the row keeps its reason and stays unreleased, and
  /// no second row is filed.
  ///
  /// `_receive` comes before `_markReleased` for the reason
  /// [_releaseOpsAwaitingEpochKeys] gives: `_receive` rethrows
  /// [SqliteException] rather than quarantining it, so a storage fault must not
  /// drop the row out of this scan with the cursor already past the op. A
  /// re-receive that *refuses* returns normally, having quarantined a fresh row
  /// under the true reason; this row is then stamped released, so the scan does
  /// not examine it again.
  ///
  /// A row leaves this scan when the op is **in**, when another refusal for
  /// these bytes stands for it, or when the op can **never** be applied
  /// ([_reReceiveIsFinal]). A row released while its op could still apply,
  /// with nothing refusing it, is a refusal that disappeared: the User would
  /// have nothing to answer.
  ///
  /// A **control** op re-admitted here carries two follow-ons the content path
  /// gets for free and the control path does not: its authority can change the
  /// grant verdict of content already judged, and it occupies a position in its
  /// author's chain, so the successors held behind it are released with it.
  Future<Set<AffectedEntity>> _releaseOpsAwaitingMemberRegistration() async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.releasedAt.isNull() &
              row.reason.equals(SyncRejectionReason.memberNotChainedToRoot.code))
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    final affected = <AffectedEntity>{};
    for (final row in rows) {
      final seq = row.seq;
      if (seq == null) continue;
      final OpHeader header;
      try {
        header = OpHeader.parse(splitEnvelope(row.envelope).header);
      } on SyncRejection {
        continue;
      }
      // The author's key is unknown here, so the refusal stands — but only for
      // now: a device that learns the key asks again on the next pull that
      // learned one.
      if (!directory.hasSigningKeyFor(header.authorMemberId, header.authorKeyId)) {
        continue;
      }
      affected.addAll(await _receive(PulledOp(seq: seq, envelope: row.envelope)));
      if (!await _reReceiveIsFinal(seq, row)) continue;
      // A control op admitted late does two things the content path gets for
      // free and the control path does not. Both run **before** the row is
      // stamped released: the unreleased row is the durable record that they
      // are owed, so a fault or a kill between here and the stamp makes the next
      // scan do them again (re-receiving a logged op is a no-op) instead of
      // dropping the row out of the scan with the obligation unmet.
      if (header.opClass == opClassControl) {
        // Its authority can change the grant verdict of content already judged
        // at a later `seq`; the tail's existing `rebuildFromOpLog` recomputes
        // exactly that verdict.
        await _requireRebuild();
        // A control op occupies a position in its author's chain, but the
        // control branch of `_receive` returns without asking whether a held
        // successor is now valid — the content and prune branches end in
        // `_releaseChainSuccessors` and this one does not. Without this call,
        // content held as `author_chain_gap` behind a re-admitted control op
        // stays held.
        affected.addAll(await _releaseChainSuccessors(header.authorMemberId));
      }
      await _markReleased(row.id);
    }
    return affected;
  }

  /// Whether nothing is left for [row] to wait for: its op is applied, another
  /// refusal for the same bytes stands behind it, or it can never be applied.
  ///
  /// It can never be applied when the log holds other bytes at its transport
  /// `seq` or at its author's chain position, or a verified prune has attested
  /// these bytes at that position. The log is never overwritten and an
  /// attestation is never edited, so all three are permanent. Nothing more is
  /// filed: the slot-collision alarm is the record of a taken slot, and a
  /// pruned op's content arrives with the compaction.
  ///
  /// Otherwise the row stays. The case this guards is an op that was logged,
  /// refused, and had the replacement refusal row lost to a storage fault: its
  /// own bytes are in the log, unapplied, and this row is the only record.
  Future<bool> _reReceiveIsFinal(int seq, QuarantineRow row) async {
    final slot = await _opLogRowAt(seq);
    if (slot != null &&
        sameBytes(slot.envelope, row.envelope) &&
        slot.appliedAt != null) {
      return true;
    }
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((r) =>
              r.workspaceId.equals(workspaceId) & r.seq.equals(seq)))
        .get();
    for (final other in rows) {
      if (other.id == row.id) continue;
      if (sameBytes(other.envelope, row.envelope)) return true;
    }

    final authorMemberId = row.authorMemberId;
    final authorSeq = row.authorSeq;
    if (authorMemberId != null && authorSeq != null) {
      final position = await (_db.select(_db.opLog)
            ..where((r) =>
                r.workspaceId.equals(workspaceId) &
                r.authorMemberId.equals(authorMemberId) &
                r.authorSeq.equals(authorSeq)))
          .getSingleOrNull();
      // The op's own bytes in the log decide it, whatever holds `seq`: the
      // same change served twice is logged once.
      if (position != null) {
        return !sameBytes(position.envelope, row.envelope) ||
            position.appliedAt != null;
      }
    }
    if (slot != null && !sameBytes(slot.envelope, row.envelope)) return true;
    if (authorMemberId == null || authorSeq == null) return false;

    final attestations =
        await prunedAttestations(authorMemberId: authorMemberId);
    final hash = envelopeHash(row.envelope);
    return attestations.any((attestation) =>
        attestation.authorSeq == authorSeq &&
        sameBytes(attestation.envelopeHash, hash));
  }

  /// Re-receive the control ops refused because their predecessor was not applied.
  ///
  /// The healing half of the *positional* [SyncRejectionReason.controlChainBreak]:
  /// a control op naming a predecessor this device had not applied yet. A zero
  /// link or a genesis with a link is a shape break, permanent by construction,
  /// and never passes the gate.
  ///
  /// The gate decides only *whether to ask again*; it verifies nothing. The row's
  /// `op_log` slot must hold the op's own bytes, unapplied and refused for this
  /// reason — a positional break is *logged but refused*, and a row refused
  /// before it was logged is not this scan's row. The row's `prev_control_hash`
  /// must then name an op in the applied control log, and the row must sit
  /// above the op it names: the applied log is ordered by transport `seq` and
  /// its last row is the chain head, so an op slotted *under* the op it names
  /// would leave `applied.last` reading as that op rather than as the new tip.
  /// What happens to the row then is decided where it would be live: an op
  /// naming the head is an ordinary append, and an op naming an earlier applied
  /// op takes the fork path and is settled by tie-break, so that a device which
  /// saw it before its rival and a device which saw it after keep the same
  /// branch.
  ///
  /// Calling [_receive] on the row is not enough. A positional break is
  /// logged-but-refused, so the `op_log` slot holds the op's own bytes and
  /// [_logReceived] would read a second receipt as a re-serve and skip it —
  /// the row would be stamped released with nothing applied. The scan passes
  /// `reclaimRefusedControlSlot`, which takes the slot back inside the receive
  /// transaction. Verification, authority, position and fork resolution all run
  /// again.
  ///
  /// `_receive` comes before `_markReleased`, for the reason
  /// [_releaseOpsAwaitingEpochKeys] gives. What the re-receive decided is
  /// **told** by `_receive`, not read back from `op_log`: a refusal raised
  /// while verifying — a signature, a certificate, a grant, an authority —
  /// never reaches the transaction, so the slot keeps the verdict that
  /// refused the op the first time and cannot say what the second attempt
  /// found. Still a positional break leaves the row unreleased; an applied op,
  /// or a different refusal (which `_receive` has already filed under its true
  /// reason), stamps it released.
  ///
  /// A row the User has refused for good is not examined at all: their decision
  /// is the end of the question, so the scan skips it and the op stays refused.
  /// It is reached for one thing only — the recovery below — because a verdict
  /// that replaced the break is lost evidence whether or not the User has
  /// answered the break, and the accusation it stands for is a fork, which no
  /// answer to the break takes away.
  ///
  /// A row whose slot carries a verdict **other** than the break is not asked
  /// about again: the re-examination reached one, and the row is the break it
  /// replaced. The refusal that replaced it is filed by `_receive`, in a second
  /// transaction after the receive transaction commits, so a storage fault
  /// between the two can leave the slot carrying the verdict, the refusal
  /// unfiled and this row unreleased — which is what
  /// [_replaceRefusedBreak] recovers.
  Future<Set<AffectedEntity>> _releaseOpsAwaitingControlPredecessor() async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.releasedAt.isNull() &
              row.reason.equals(SyncRejectionReason.controlChainBreak.code))
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    final affected = <AffectedEntity>{};
    for (final row in rows) {
      final seq = row.seq;
      if (seq == null) continue;
      // Parse the control op to get its author for chain successor release, and
      // the predecessor it names, for the detail a replaced break is filed
      // under.
      final OpHeader header;
      final ControlPayload payload;
      try {
        final parts = splitEnvelope(row.envelope);
        header = OpHeader.parse(parts.header);
        payload = ControlPayload.decode(parseBody(parts.body));
      } on SyncRejection {
        continue;
      }
      // The `op_log` slot is what makes this row worth re-examining. A control
      // op refused at the position check is *logged but refused*, so the slot
      // holds the op's own bytes with the refusal stamped on it. A row refused
      // before it was logged — a shape break, or a registering op that is not
      // its author's first — has no slot at all, and shares this row's reason
      // with a break that can heal. It is not this scan's row: it was never
      // waiting for a predecessor, and asking again would re-run the same
      // verdict for ever.
      final slot = await _opLogRowAt(seq);
      if (slot == null || !sameBytes(slot.envelope, row.envelope)) continue;
      if (row.resolution != null) {
        // The User has answered this break, so their decision ends the question:
        // the op is not admitted and not examined again. It does not end the
        // recovery, though. A verdict that replaced the break is evidence the
        // User never saw, and the accusation it stands for is a fork — a chain
        // event, not a decision about these bytes. So the replacement is
        // recovered, and only that.
        final answeredVerdict = slot.refusedReason;
        if (answeredVerdict != null &&
            answeredVerdict != SyncRejectionReason.controlChainBreak.code) {
          await _replaceRefusedBreak(row, answeredVerdict, payload, header);
        }
        continue;
      }
      if (slot.appliedAt != null) {
        // Applied already (a stop between the receive commit and the stamp, or a
        // failed read-back): nothing to apply, but the rebuild is still owed.
        await _requireRebuild();
        _releaseAfterRebuild.add(row.id);
        // Control op already applied; release its author's chain successors.
        affected.addAll(await _releaseChainSuccessors(header.authorMemberId));
        continue;
      }
      final slotVerdict = slot.refusedReason;
      if (slotVerdict != null &&
          slotVerdict != SyncRejectionReason.controlChainBreak.code) {
        // The slot holds these bytes and carries a verdict **other** than the
        // break: the re-examination reached one, and this row is the break it
        // replaced. The verdict is stamped inside the receive transaction and
        // the refusal it reached is filed in a second one, so a storage fault
        // between the two leaves the slot carrying the verdict, the refusal
        // unfiled and this row unreleased — and a guard on the reason would
        // skip the row for ever. So the row is reached here.
        await _replaceRefusedBreak(row, slotVerdict, payload, header);
        continue;
      }
      if (!await _namesAppliedPredecessor(row.envelope, seq)) continue;
      // The verdict the re-examination reaches, told by `_receive` rather than
      // read back from the slot.
      SyncRejection? refusal;
      affected.addAll(await _receive(
        PulledOp(seq: seq, envelope: row.envelope),
        reclaimRefusedControlSlot: true,
        onRefused: (verdict) => refusal = verdict,
      ));
      final after = await _opLogRowAt(seq);
      if (after == null) continue;
      // Verify the envelope identity: the read-back op_log row must be for the
      // same envelope we're examining, or its verdict is for a different op.
      if (!sameBytes(after.envelope, row.envelope)) continue;
      if (after.appliedAt != null) {
        // Its authority can change the grant verdict of content already judged at
        // a later `seq`; the tail's `rebuildFromOpLog` recomputes that verdict.
        // Control op newly admitted; release its author's chain successors.
        await _requireRebuild();
        _releaseAfterRebuild.add(row.id);
        affected.addAll(await _releaseChainSuccessors(header.authorMemberId));
        continue;
      }
      final verdict = refusal;
      if (verdict == null ||
          verdict.reason == SyncRejectionReason.controlChainBreak) {
        // No verdict, or the same positional break again: the slot was not in the
        // state the reclaim needs, or the position check still fails. The op is
        // still waiting for its predecessor, so it stays in the set.
        continue;
      }
      // A different guard refused it. The break is answered — the op cannot
      // apply — and the row `_receive` filed carries the true reason. This row
      // is released, or the scan would ask again on every pull that applies a
      // control op, and re-run the accusation each time.
      await _markReleased(row.id);
    }
    return affected;
  }

  /// Retire a break row that a later verdict replaced, filing that verdict if
  /// it was never filed.
  ///
  /// The re-examination's verdict is stamped on the `op_log` slot inside the
  /// receive transaction, and the refusal it reached is filed, with its
  /// accusation, in a second one ([_refuse]). A storage fault between the two leaves the slot carrying the
  /// new verdict, the replacement refusal unfiled and the break row unreleased
  /// — and the scan would then skip the row for ever, because the slot no
  /// longer carries the break it is here to heal.
  ///
  /// So the row is reached: the replacement refusal is filed from the verdict
  /// the slot carries — the stamp the receive transaction committed, which is
  /// the verdict the re-examination reached — and the break row is retired.
  /// The op itself is not touched: it stays refused, and the refusal that
  /// replaced the break says why.
  Future<void> _replaceRefusedBreak(
    QuarantineRow row,
    String verdictCode,
    ControlPayload payload,
    OpHeader header,
  ) async {
    final seq = row.seq;
    if (seq == null) return;
    final reason = SyncRejectionReason.values
        .where((candidate) => candidate.code == verdictCode)
        .firstOrNull;
    // A code this build does not know: the stamp is not a verdict it can file,
    // and the row is left alone rather than retired on a guess.
    if (reason == null) return;
    final replacement = await _refusalRowAt(seq, reason, row.envelope);
    if (replacement == null) {
      // The replacement was never filed: a storage fault hit `_refuse`.
      // File it now, under the verdict the slot carries.
      await _refuse(
        PulledOp(seq: seq, envelope: row.envelope),
        SyncRejection(reason, _verdictDetail(seq, reason, payload)),
        header,
      );
    } else {
      // The refusal is filed. A store written by an earlier build can hold it
      // without the alarm it raises, because the two were separate writes
      // there: raise it now, with the detail the filed refusal carries.
      //
      // **The rule is `_refuse`'s own**, so the recovery and the uninterrupted
      // path reach the same state: a refusal the User has answered raises
      // nothing, and an unanswered one raises its accusation. The alarm is one
      // row per kind and author, so raising it again counts another occurrence
      // and re-opens it; an answer it carried is stale after that, and the store
      // refuses a stale answer (`resolveAlarm`'s expected occurrence count).
      // The answer to the **refusal row** — about these bytes — is never taken
      // back: the row keeps it, and a refusal the User has answered raises
      // nothing either way.
      final kind = alarmForRejection(reason);
      if (kind != null && replacement.resolution == null) {
        await _raiseAlarm(
          kind,
          detail: replacement.detail,
          authorMemberId: header.authorMemberId,
          quarantineOpRowId: replacement.id,
        );
      }
    }
    // The break is answered: the op cannot apply, and the refusal that
    // replaced it is filed. Retiring the row keeps the scan from asking about
    // it again.
    await _markReleased(row.id);
  }

  /// The detail a refusal filed under [reason] carries.
  ///
  /// The fork's detail is the receive path's own text, so an accusation the
  /// User reads says the same thing whether the refusal was filed by the
  /// receive or recovered by the scan.
  String _verdictDetail(
    int seq,
    SyncRejectionReason reason,
    ControlPayload payload,
  ) =>
      reason == SyncRejectionReason.controlChainFork
          ? _forkRefusalDetail(seq, payload.prevControlHash)
          : 'control op at seq $seq was refused as ${reason.code}';

  /// The refusal filed for these bytes under [reason] at [seq], released or not.
  ///
  /// Released rows count: a refusal the User has already dealt with was still
  /// filed, and filing it again would accuse a second time about a change that
  /// has already been answered.
  Future<QuarantineRow?> _refusalRowAt(
    int seq,
    SyncRejectionReason reason,
    Uint8List envelope,
  ) async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.seq.equals(seq) &
              row.reason.equals(reason.code)))
        .get();
    for (final row in rows) {
      if (sameBytes(row.envelope, envelope)) return row;
    }
    return null;
  }

  /// Whether [envelope], held at [seq], is a control op that names a predecessor
  /// this device has applied. Advisory only: see
  /// [_releaseOpsAwaitingControlPredecessor].
  ///
  /// The predecessor's being applied is what makes the op worth asking about
  /// again. What happens to it is **not** decided here. Two things are, and both
  /// are about **order**:
  ///
  ///  * The op has to sit **above** the op it names. The applied log is ordered
  ///    by transport `seq` and its last row is the chain head, so an op slotted
  ///    under the op it names would leave `applied.last` reading as that op
  ///    rather than as the new tip — and every op chained after it would then be
  ///    refused, because the head this device offers is one step behind the one
  ///    the chain is on. A server that hands out a lower `seq` for an op than
  ///    the op it names produces exactly that, and the op stays refused.
  ///  * Nothing about the fork. An op naming the **head** is an ordinary
  ///    append; an op naming an **earlier** applied op is a fork candidate, and
  ///    the tie-break in [_resolveControlPosition] settles it: the branch it
  ///    beats is quarantined, and the branch it loses is quarantined instead.
  ///
  /// Refusing every fork candidate here would decide the fork wrongly: a device
  /// that saw the op *before* its rival would keep the rival's branch for ever,
  /// while a device that saw it after would take the op's. The tie-break is
  /// total and order-independent, so it is the one place that decides, and it is
  /// the same answer whichever order the two ops arrived in.
  Future<bool> _namesAppliedPredecessor(Uint8List envelope, int seq) async {
    final ControlPayload payload;
    try {
      final parts = splitEnvelope(envelope);
      final header = OpHeader.parse(parts.header);
      if (header.opClass != opClassControl) return false;
      payload = ControlPayload.decode(parseBody(parts.body));
    } on SyncRejection {
      return false;
    }
    final applied = await _appliedControlLog(includeQuarantined: false);
    if (applied.isEmpty) return false;
    // The applied op this one names: its predecessor.
    final predecessor = applied
        .where((row) => sameBytes(row.payloadHash, payload.prevControlHash))
        .firstOrNull;
    if (predecessor == null) return false;
    // It has to sit above the op it names. Above the head, when it names the
    // head — the ordinary append — and above an earlier op, when it names one:
    // the tie-break settles which of the two branches survives, and the winner
    // becomes the new head, so the winner has to be the last row of the log.
    return seq > predecessor.seq;
  }

  Future<OpLogRow?> _opLogRowAt(int seq) => (_db.select(_db.opLog)
        ..where((row) => row.workspaceId.equals(workspaceId) & row.seq.equals(seq)))
      .getSingleOrNull();

  /// Take back the `op_log` slot of a control op refused as a positional
  /// [SyncRejectionReason.controlChainBreak], so it can be applied.
  ///
  /// Returns true only when the slot holds exactly this op's bytes, unapplied,
  /// refused for that reason; the refusal stamp is then cleared and the caller
  /// goes on to apply it. Any other state returns false and the op ends there, as
  /// a taken slot does. Runs inside the receive transaction.
  Future<bool> _reclaimRefusedControlSlot(PulledOp pulled) async {
    final existing = await _opLogRowAt(pulled.seq);
    if (existing == null ||
        !sameBytes(existing.envelope, pulled.envelope) ||
        existing.appliedAt != null ||
        existing.refusedReason != SyncRejectionReason.controlChainBreak.code) {
      return false;
    }
    // The user may have permanently rejected this op via quarantined_ops.resolution.
    // Re-read it in this transaction; if set, the decision is final and the op
    // stays refused.
    //
    // Read every row at this seq, not one: a server that hands out the same
    // transport seq twice leaves two refusals here, and the decision belongs to
    // the row for *these* bytes — a decision about another op at the same seq
    // is about another op.
    final quarantined = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.seq.equals(pulled.seq) &
              row.reason.equals(SyncRejectionReason.controlChainBreak.code)))
        .get();
    if (quarantined.any((row) =>
        sameBytes(row.envelope, pulled.envelope) && row.resolution != null)) {
      return false;
    }
    await _clearRefused(pulled.seq);
    return true;
  }

  /// Whether this device is at a keyed epoch whose key it does not hold — the
  /// state-based half of the refresh trigger, and the restart-safe form of
  /// [_epochKeyRefreshRequired].
  ///
  /// A `rotate` raises the floor and sets that flag in memory, and the pull tail
  /// fetches the wraps on the strength of it. A device that exits between the
  /// rotate applying and the fetch comes back with the flag cleared, and with no
  /// quarantine row to fetch from either: nothing has been received at the new
  /// epoch yet, so nothing has been refused for a missing key. The device would
  /// sit at its own current epoch without the key for it, and every local
  /// capture would be refused as `missing_epoch_key`, until some peer's op
  /// happened to quarantine and fetch.
  ///
  /// So the obligation is read from the state rather than remembered: a floor
  /// above zero means this device's own control log established a keyed epoch,
  /// and the key for it is a wrap the server holds for this Member. While the
  /// wrap stays missing, the fetch is made after growing waits rather than on
  /// every pull — see [_keyWrapFetchWaitIsOver].
  Future<bool> _lacksCurrentEpochKey() async {
    final floor = await epochFloor();
    if (floor <= 0) return false;
    return await workspaceKeys.keyFor(workspaceId, floor) == null;
  }

  /// Whether anything is still waiting on a key — the state-based half of the
  /// refresh trigger.
  ///
  /// Read from the quarantine rather than from a flag, so a device that was offline
  /// when the wrap was published retries after a restart or a wait instead of only
  /// on the pull that first saw the gap.
  Future<bool> _hasOpsAwaitingEpochKeys() async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.releasedAt.isNull() &
              row.reason.equals(SyncRejectionReason.missingEpochKey.code))
          ..limit(1))
        .get();
    return rows.isNotEmpty;
  }

  /// Whether a fetch asked for by stored state alone may be made now.
  bool _keyWrapFetchWaitIsOver() {
    final lastFetchAt = _lastFruitlessKeyWrapFetchAt;
    if (lastFetchAt == null) return true;
    final elapsed = _now().difference(lastFetchAt);
    // Negative when the device clock was set back, which must not block fetching.
    return elapsed.isNegative || elapsed >= _keyWrapFetchWait;
  }

  /// Start, lengthen or end the wait after a key wrap fetch that returned.
  Future<void> _setKeyWrapFetchWait({required bool restart}) async {
    if (!await _hasOpsAwaitingEpochKeys() && !await _lacksCurrentEpochKey()) {
      _lastFruitlessKeyWrapFetchAt = null;
      _keyWrapFetchWait = keyWrapFetchInitialWait;
      return;
    }
    if (restart || _lastFruitlessKeyWrapFetchAt == null) {
      _keyWrapFetchWait = keyWrapFetchInitialWait;
    } else {
      final doubled = _keyWrapFetchWait * 2;
      _keyWrapFetchWait =
          doubled < keyWrapFetchMaxWait ? doubled : keyWrapFetchMaxWait;
    }
    _lastFruitlessKeyWrapFetchAt = _now();
  }

  /// Whether anything is still waiting on the floor rising — the state-based half
  /// of the future-epoch release trigger, and the counterpart to
  /// [_hasOpsAwaitingEpochKeys].
  ///
  /// It exists for the same reason that one does: the transient [_epochFloorRaised]
  /// flag is set inside `_applyControlOp` and consumed at the end of the *same*
  /// `pull()`, so a device torn down after a rotate has durably raised the floor but
  /// before the release scan ran would lose the trigger. Nothing else calls
  /// [_releaseOpsAwaitingEpoch], so the quarantined future-epoch op would sit stuck
  /// until an unrelated later rotation happened to re-arm the flag — or for ever if
  /// the Workspace never rotated again. Reading the quarantine on every pull while a
  /// row is pending costs only a bounded `LIMIT 1`, and the per-row floor check in
  /// [_releaseOpsAwaitingEpoch] already leaves still-too-high rows quarantined
  /// without re-receiving them, so this reintroduces none of the churn AC-4 forbids.
  Future<bool> _hasOpsAwaitingEpoch() async {
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.releasedAt.isNull() &
              row.reason.equals(SyncRejectionReason.keyEpochUnknown.code))
          ..limit(1))
        .get();
    return rows.isNotEmpty;
  }

  // --- epoch_floor ------------------------------------------------------------

  /// The monotone `key_epoch` floor for this Workspace. Absent reads as 0.
  Future<int> epochFloor() async {
    final row = await (_db.select(_db.epochFloors)
          ..where((r) => r.workspaceId.equals(workspaceId)))
        .getSingleOrNull();
    return row?.keyEpochFloor ?? 0;
  }

  /// When the current epoch was established, as the **log** records it.
  ///
  /// The `rotated_at_hlc` of the latest applied `rotate`, or the genesis's
  /// `created_at_hlc` for a Workspace that has never rotated. Read from the signed
  /// control ops rather than from `epoch_floors.raised_at`, because that column
  /// stamps *this device's* local clock at the moment it applied the op — two
  /// devices would then disagree about the epoch's age, and a device that enrolled
  /// yesterday would think a two-year-old epoch was a day old.
  ///
  /// Null before any control op has applied.
  Future<DateTime?> currentEpochEstablishedAt() async {
    final rows = await _appliedControlLog();
    for (final row in rows.reversed) {
      if (row.controlType == controlTypeRotate) {
        return DateTime.fromMillisecondsSinceEpoch(row.certWallMs, isUtc: true);
      }
    }
    for (final row in rows) {
      if (row.controlType == controlTypeWorkspaceGenesis) {
        return DateTime.fromMillisecondsSinceEpoch(row.certWallMs, isUtc: true);
      }
    }
    return null;
  }

  /// Raise the floor, clamping to the maximum ever seen.
  ///
  /// **Raise-only by construction**: a request to lower it is silently the
  /// no-op it has to be, because a floor that could fall would let a rotation be
  /// undone by an older op — which is the whole thing the floor prevents. #554's
  /// verified `rotate` control op is the only production caller; until then this
  /// is exercised through the API and across restart.
  Future<int> raiseEpochFloor(int keyEpoch) async {
    final current = await epochFloor();
    final raised = keyEpoch > current ? keyEpoch : current;
    await _db.into(_db.epochFloors).insertOnConflictUpdate(
          EpochFloorsCompanion.insert(
            workspaceId: workspaceId,
            keyEpochFloor: raised,
            raisedAt: _now(),
          ),
        );
    return raised;
  }


  /// Append to the log, or record that the append itself was refused.
  ///
  /// A **plain insert, never an upsert.** The log is evidence, and evidence is
  /// not edited: a row already at this position is a second claim on a slot this
  /// device has spent, so a server serving two different chain-valid ops under
  /// one transport `seq` must not be able to replace the first with the second.
  /// The uniqueness constraints are the authority on that — `(workspace, seq)`
  /// for the transport position, the `op_log_author_chain` index for the chain
  /// position.
  ///
  /// Returns false when the op could not be logged and must be skipped. A taken
  /// slot is the only failure that ends there: it is an integrity event to
  /// surface and skip, because throwing would abort the rest of the page and let
  /// one poisoned position stall every op behind it. Every **other** database
  /// failure propagates and aborts the pull with the cursor unmoved — a
  /// transient `SQLITE_BUSY` is an op the next sync retries, not one permanently
  /// skipped under a slot-collision label it never earned.
  Future<bool> _logReceived(
    PulledOp pulled,
    OpHeader header, {
    DateTime? appliedAt,
  }) async {
    try {
      await _db.into(_db.opLog).insert(
            OpLogCompanion.insert(
              seq: pulled.seq,
              workspaceId: workspaceId,
              envelope: pulled.envelope,
              opId: header.opId,
              authorMemberId: header.authorMemberId,
              authorSeq: header.authorSeq,
              receivedAt: _now(),
              appliedAt: Value(appliedAt),
            ),
          );
      return true;
    } on SqliteException catch (error) {
      if (!_slotTakenResultCodes.contains(error.extendedResultCode)) rethrow;
      // Our own already-committed reserve, re-served because the cursor save
      // ([pull]'s [_saveCursor]) never landed before a crash: the row at this
      // transport seq is byte-identical to what we are re-serving. Skip silently —
      // it is already logged and, under the receive-path transaction wrap, already
      // fully applied. No alarm, and the caller returns `{}` so nothing re-applies;
      // the cursor then advances on the next pull and self-heals. The same
      // `(workspaceId, seq)` byte-compare [_refuseStaleServe] uses.
      final existing = await (_db.select(_db.opLog)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) & row.seq.equals(pulled.seq)))
          .getSingleOrNull();
      if (existing != null && sameBytes(existing.envelope, pulled.envelope)) {
        return false;
      }
      // Divergent bytes at one transport seq (a genuine double-serve), or a real
      // author-chain slot collision on the `(authorMemberId, authorSeq)` unique
      // index with no byte-identical row at `pulled.seq`: the accusation stands,
      // exactly as before.
      await _raiseAlarm(
        IntegrityAlarmKind.authorChainSlotCollision,
        authorMemberId: header.authorMemberId,
        detail: 'author_seq ${header.authorSeq} could not be logged at seq '
            '${pulled.seq}: $error',
      );
      return false;
    }
  }

  Future<void> _stampApplied(int seq) async {
    await (_db.update(_db.opLog)
          ..where((row) => row.workspaceId.equals(workspaceId) & row.seq.equals(seq)))
        .write(OpLogCompanion(appliedAt: Value(_now())));
  }

  Future<void> _stampRefused(int seq, SyncRejectionReason reason) async {
    await (_db.update(_db.opLog)
          ..where((row) => row.workspaceId.equals(workspaceId) & row.seq.equals(seq)))
        .write(OpLogCompanion(refusedReason: Value(reason.code)));
  }

  /// Quarantine a refusal and raise whatever accusations it stands for.
  ///
  /// [servingAccusation] is what the *serving* is accused of independently of the
  /// bytes — only [_refuseStaleServe] has one. Accusations are collected by kind
  /// before any is raised, so one refused op bumps a kind's occurrence count once
  /// even when both routes arrive at the same accusation.
  ///
  /// **A refusal the user has already answered raises nothing.** The row the
  /// refusal is filed under carries the decision, and a server re-serving the
  /// same bytes must not put the accusation back in front of the user: the
  /// decision was about those bytes. The accusation about the *serving* is a
  /// separate matter and still stands — it is not about the refused change, it
  /// is about how the server offered it.
  ///
  /// **A gap refusal that contests an accepted change is a fork.** The change
  /// can have been judged a gap before the change at its position was accepted;
  /// filed as a gap it would read as a change still waiting to be taken.
  Future<void> _refuse(
    PulledOp pulled,
    SyncRejection rejection,
    OpHeader? header, {
    ({IntegrityAlarmKind kind, String detail})? servingAccusation,
  }) async {
    // **The row and its accusations are written together or not at all.** A
    // reader never sees a refused change whose accusation has not been raised
    // yet. The lock alone would not do that: an answer reads the rows and the
    // occurrence count without it. The lock is outermost, because a body that
    // holds it uses the database, and a transaction that waited for it would
    // wait on that body while that body waits on the transaction.
    await _runQuarantineExclusive(() => _db.transaction(() async {
          final quarantineRow = await _quarantine(pulled, rejection, header);
          final accusations = <IntegrityAlarmKind, String>{};
          if (servingAccusation != null) {
            accusations[servingAccusation.kind] = servingAccusation.detail;
          }
          final escalated = alarmForRejection(rejection.reason);
          if (escalated != null && quarantineRow.resolution == null) {
            final contests =
                rejection.reason == SyncRejectionReason.authorChainGap &&
                    header != null &&
                    await _contestsAcceptedChange(
                      authorMemberId: header.authorMemberId,
                      authorSeq: header.authorSeq,
                      envelope: pulled.envelope,
                    );
            accusations.putIfAbsent(
              contests ? IntegrityAlarmKind.authorChainFork : escalated,
              () => rejection.message,
            );
          }
          for (final accusation in accusations.entries) {
            await _raiseAlarm(
              accusation.key,
              authorMemberId: header?.authorMemberId,
              detail: accusation.value,
              quarantineOpRowId: quarantineRow.id,
            );
          }
        }));
    if (rejection.reason == SyncRejectionReason.missingEpochKey &&
        header != null &&
        _epochsRefusedForMissingKey.add(header.keyEpoch)) {
      _epochKeyRefreshRequired = true;
    }
  }

  /// Record one refused envelope, or bump the accusation it already produced.
  ///
  /// Dedupe lives here rather than in one caller so it is a property of every
  /// quarantine path: a server re-serving the same refused bytes on every sync
  /// raises the alarm's occurrence count instead of growing the table without
  /// bound. Returns the row the refusal is filed under, so the caller can see
  /// whether the user has already answered it.
  ///
  /// **The dedupe is one unit** (#989). The read and the insert below are a
  /// single step under the quarantine lock, which the caller holds, so two
  /// callers that refuse the same op at the same time cannot both decide to
  /// insert and file one refusal twice.
  ///
  /// The lock is the whole of the concurrency here, and deliberately so: the
  /// store is per-device and this process is its only writer, so there is no
  /// second writer to serialise against. A database constraint would be the
  /// wrong tool — a unique index over `(workspace, seq, reason, envelope)`
  /// cannot be added without a migration that fails on the very duplicate rows
  /// this defect produced, and dropping those rows would lose the evidence
  /// they are.
  ///
  /// What the dedupe means is unchanged: **the op**, not the slot. Two
  /// different envelopes refused for the same reason at the same seq are two
  /// refusals and both are filed.
  Future<QuarantineRow> _quarantine(
    PulledOp pulled,
    SyncRejection rejection,
    OpHeader? header,
  ) async {
    final existing = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.seq.equals(pulled.seq) &
              row.reason.equals(rejection.reason.code) &
              row.releasedAt.isNull()))
        .get();
    for (final row in existing) {
      if (sameBytes(row.envelope, pulled.envelope)) return row;
    }
    final rowId = await _db.into(_db.quarantinedOps).insert(
          QuarantinedOpsCompanion.insert(
            workspaceId: workspaceId,
            seq: Value(pulled.seq),
            reason: rejection.reason.code,
            detail: rejection.message,
            envelope: pulled.envelope,
            detectedAt: _now(),
            authorMemberId: Value(header?.authorMemberId),
            authorSeq: Value(header?.authorSeq),
          ),
        );
    return (_db.select(_db.quarantinedOps)..where((row) => row.id.equals(rowId)))
        .getSingle();
  }

  /// Run [body] under the quarantine lock, **waiting** (FIFO) for any in-flight
  /// quarantine to finish first.
  ///
  /// Built on the future-chain idiom `EnrolmentService` uses for its ceremony
  /// lock, because there is no `Mutex`/`synchronized` package in this codebase
  /// to lean on. The chain's tail swallows the body's error so a failed
  /// quarantine does not poison the next one's chain; the caller still sees it.
  ///
  /// The lock covers the quarantine table, so it is what makes "the rows I read
  /// are the rows there are" true for anything that reads them and then writes
  /// — the refusal in [_refuse], with its dedupe in [_quarantine], and the
  /// decision about a hole in [_recordAcceptedHole]. A body that runs under it
  /// must not refuse anything itself: it would wait for the lock it already
  /// holds.
  Future<T> _runQuarantineExclusive<T>(Future<T> Function() body) {
    final next = _quarantineTail.then((_) => body());
    _quarantineTail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  // --- Integrity alarms --------------------------------------------------------

  /// Raise [IntegrityAlarmKind.epochKeySetUnpublishable] for this Workspace.
  ///
  /// A narrow public seam so [_raiseAlarm] stays private: the rotation resume lives
  /// in `EnrolmentService` and holds a scoped client, and this is the one accusation
  /// it needs to file. `authorMemberId` is deliberately **null** — the condition
  /// accuses nobody, and the server was right to refuse.
  ///
  /// Because the upsert key is `(workspace, kind, author)`, every epoch of one
  /// Workspace shares one row: [detail] carries the most recent and
  /// `occurrenceCount` counts terminalisations. Acceptable, because at most one
  /// pending record is ever live in practice (`pending_rotation_store.dart`).
  ///
  /// [detail] must stand on its own for #584 — no reader should need this call site
  /// to interpret it.
  Future<void> raiseEpochKeySetUnpublishableAlarm({required String detail}) async {
    await _raiseAlarm(IntegrityAlarmKind.epochKeySetUnpublishable, detail: detail);
  }

  /// Raise [IntegrityAlarmKind.ownWriteRefusedPermanently] for this Workspace.
  ///
  /// Carries `authorMemberId` the way `own_writes_rollback` does — this *is* an
  /// own-writes accusation — and is epoch-agnostic, because the flush it comes from
  /// is one call per Workspace.
  Future<void> raiseOwnWriteRefusedPermanentlyAlarm({
    required String detail,
  }) async {
    await _raiseAlarm(
      IntegrityAlarmKind.ownWriteRefusedPermanently,
      detail: detail,
      authorMemberId: identity.memberId,
    );
  }

  /// Raise or re-raise one accusation, keyed by `(workspace, kind, author)`.
  ///
  /// Re-raising un-resolves: an accusation that stands again is not history.
  /// It also un-decides: the User's answer was about the accusation as it
  /// stood then, and a new accusation is a new question. The row keeps the
  /// answer only until the next time the accusation stands again.
  ///
  /// While the accusation stands it keeps naming the first quarantine row it
  /// named. A resolved one that stands again names [quarantineOpRowId], the row
  /// the new question is about, and falls back to the old row when it is null.
  ///
  /// [repostFromAuthorSeq] is the author's chain position this device's writes
  /// would be reposted from, for the rollback alarm where the server lost
  /// writes it had acknowledged. Null for every other alarm, and null for the
  /// rollback raised when the server holds a position this device never wrote —
  /// there is no agreed position to repost from.
  Future<int> _raiseAlarm(
    IntegrityAlarmKind kind, {
    required String detail,
    String? authorMemberId,
    int? quarantineOpRowId,
    int? repostFromAuthorSeq,
  }) async {
    final now = _now();
    final existing = await (_db.select(_db.integrityAlarms)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.kind.equals(kind.code) &
              (authorMemberId == null
                  ? row.authorMemberId.isNull()
                  : row.authorMemberId.equals(authorMemberId)))
          ..limit(1))
        .get();
    if (existing.isNotEmpty) {
      final alarm = existing.first;
      await (_db.update(_db.integrityAlarms)..where((row) => row.id.equals(alarm.id)))
          .write(IntegrityAlarmsCompanion(
        detail: Value(detail),
        occurrenceCount: Value(alarm.occurrenceCount + 1),
        lastDetectedAt: Value(now),
        resolvedAt: const Value(null),
        quarantineOpRowId: Value(alarm.resolvedAt == null
            ? alarm.quarantineOpRowId ?? quarantineOpRowId
            : quarantineOpRowId ?? alarm.quarantineOpRowId),
        resolution: const Value(null),
        resolutionDecidedAt: const Value(null),
        repostFromAuthorSeq: Value(repostFromAuthorSeq),
      ));
      return alarm.id;
    }
    return _db.into(_db.integrityAlarms).insert(
          IntegrityAlarmsCompanion.insert(
            workspaceId: workspaceId,
            kind: kind.code,
            authorMemberId: Value(authorMemberId),
            detail: detail,
            quarantineOpRowId: Value(quarantineOpRowId),
            occurrenceCount: 1,
            firstDetectedAt: now,
            lastDetectedAt: now,
            repostFromAuthorSeq: Value(repostFromAuthorSeq),
          ),
        );
  }

  /// Mark an accusation as no longer standing.
  Future<void> _resolveAlarm(IntegrityAlarmKind kind, String? authorMemberId) async {
    await (_db.update(_db.integrityAlarms)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.kind.equals(kind.code) &
              row.resolvedAt.isNull() &
              (authorMemberId == null
                  ? row.authorMemberId.isNull()
                  : row.authorMemberId.equals(authorMemberId))))
        .write(IntegrityAlarmsCompanion(resolvedAt: Value(_now())));
  }

  // --- Resolutions ------------------------------------------------------------

  /// What the log holds about the change a quarantined row holds.
  ///
  /// **The receipt has to be this change's bytes.** The log is keyed by the
  /// server's transport seq, and one seq can carry a different change: a slot
  /// collision means the change this row holds was never written to the log,
  /// and the row that sits at that seq is another change's receipt. Reading
  /// that row's verdict as this change's would apply a change the log does
  /// not hold, and a rebuild from the log would not reproduce it.
  ///
  /// [holds] says the log has this change's envelope at this row's seq, and
  /// [refusalCode] is the verdict the log recorded for it — null when the log
  /// holds it without refusing it.
  Future<({bool holds, String? refusalCode})> _logReceipt(
    QuarantineRow row,
  ) async {
    final seq = row.seq;
    if (seq == null) return (holds: false, refusalCode: null);
    final logged = await (_db.select(_db.opLog)
          ..where((logRow) =>
              logRow.workspaceId.equals(workspaceId) & logRow.seq.equals(seq)))
        .getSingleOrNull();
    if (logged == null) return (holds: false, refusalCode: null);
    if (!sameBytes(logged.envelope, row.envelope)) {
      return (holds: false, refusalCode: null);
    }
    return (holds: true, refusalCode: logged.refusedReason);
  }

  /// Whether the ordinary receive path finished with this change for good.
  ///
  /// A change the log holds under a verdict that refuses it will never be
  /// applied: the rebuild honours that verdict without re-evaluating it, and
  /// the held-change path refuses it too. So nothing is owed for it — not a
  /// merge, and not a projection — and the accusation it was holding open must
  /// not wait for a projection that cannot happen.
  ///
  /// A change refused for want of a Grant is **not** finished: that is the one
  /// refusal the User can undo by restoring the Grant, so it is re-asked
  /// rather than taken as recorded.
  ///
  /// **A released change the log does not hold is finished too.** Either the
  /// release put the change through the ordinary receive path and it was
  /// refused at the slot it would have taken, under its own name
  /// ([IntegrityAlarmKind.authorChainSlotCollision]), or the log gave its
  /// position to other bytes before the release reached it, and
  /// [_closeUnreleasableReplays] released it. Such a change can never
  /// reach the domain store — the held-change path refuses to merge what the
  /// log does not hold, because a rebuild from the log would not reproduce it
  /// — so no projection is owed for it, and the accusation the decision was
  /// holding open must not wait for one that cannot happen. The alarm that
  /// names why stands in its own right.
  ///
  /// A change that is **still held** and not in the log is not finished: the
  /// release is still owed, and until it is made the change may yet reach the
  /// log.
  Future<bool> _finishedByReceipt(QuarantineRow row) async {
    final receipt = await _logReceipt(row);
    if (!receipt.holds) return row.releasedAt != null;
    return receipt.refusalCode != null &&
        receipt.refusalCode != SyncRejectionReason.noLiveGrant.code;
  }

  /// Whether [envelope] is a change [authorMemberId] signed for [authorSeq] in
  /// this Workspace.
  ///
  /// Held bytes that fail this are nobody's change, so they never contest a
  /// genuine one.
  Future<bool> _isSignedChangeAt(
    Uint8List envelope, {
    required String authorMemberId,
    required int authorSeq,
  }) async {
    try {
      final header = OpHeader.parse(splitEnvelope(envelope).header);
      if (header.workspaceId != workspaceId) return false;
      if (header.authorMemberId != authorMemberId) return false;
      if (header.authorSeq != authorSeq) return false;
      await verifyEnvelope(
        envelope,
        directory.publicKeyFor(header.authorMemberId, header.authorKeyId),
      );
      return true;
    } on SyncRejection {
      return false;
    }
  }

  /// Whether [envelope] is a second, different signed change for a position
  /// where this device already accepted one.
  ///
  /// The accepted change is the one the log holds there. When the log holds
  /// none, it is the change the accepted hole just below was recorded from.
  Future<bool> _contestsAcceptedChange({
    required String authorMemberId,
    required int authorSeq,
    required Uint8List envelope,
  }) async {
    var accepted =
        (await _storedAtAuthorSeq(authorMemberId, authorSeq))?.envelope;
    if (accepted == null) {
      final holes = await acceptedChainHoles(authorMemberId: authorMemberId);
      final hole = holes
          .where((h) => h.lastMissingAuthorSeq == authorSeq - 1)
          .firstOrNull;
      if (hole == null) return false;
      final defining = await (_db.select(_db.quarantinedOps)
            ..where((row) => row.id.equals(hole.definingQuarantineOpRowId)))
          .getSingleOrNull();
      // Released or not: a release leaves the change out of the log when its
      // transport slot was already taken, and it is still the accepted one.
      accepted = defining?.envelope;
      if (accepted == null) return false;
    }
    if (sameBytes(accepted, envelope)) return false;
    return _isSignedChangeAt(
      envelope,
      authorMemberId: authorMemberId,
      authorSeq: authorSeq,
    );
  }

  /// Whether taking [row] upstream would settle a fork: it contests the change
  /// accepted at its position, or another of the [held] rows that nobody has
  /// accepted or answered.
  Future<bool> _contestsHeldChange(
    QuarantineRow row,
    List<QuarantineRow> held,
  ) async {
    final authorMemberId = row.authorMemberId;
    final authorSeq = row.authorSeq;
    if (authorMemberId == null || authorSeq == null) return false;
    // Bytes that do not verify are not a change the author signed, so they
    // contest nothing: they are left to fail to apply, and be reported.
    if (!await _isSignedChangeAt(
      row.envelope,
      authorMemberId: authorMemberId,
      authorSeq: authorSeq,
    )) {
      return false;
    }
    if (await _contestsAcceptedChange(
      authorMemberId: authorMemberId,
      authorSeq: authorSeq,
      envelope: row.envelope,
    )) {
      return true;
    }
    for (final other in held) {
      if (other.releasedAt != null || other.resolution != null) continue;
      if (other.authorSeq != authorSeq) continue;
      if (sameBytes(other.envelope, row.envelope)) continue;
      if (await _isSignedChangeAt(
        other.envelope,
        authorMemberId: authorMemberId,
        authorSeq: authorSeq,
      )) {
        return true;
      }
    }
    return false;
  }

  /// Apply one held change, without checking where it sits in its author's
  /// chain.
  ///
  /// Taking upstream records the hole and releases the held changes through the
  /// ordinary pipeline (see [_takeUpstream]), so this is only for the rows that
  /// bridge could not release — a change that is not the successor of the hole,
  /// or one the release refused for another reason. It is the User breaking the
  /// fail-closed rule on purpose: the change's *position* is unverified, and
  /// every other check about it runs exactly as it does on the receive path —
  /// the author's signature over the bytes, the codec, the payload's shape, and
  /// the author's Grant at the change's own server seq.
  ///
  /// The chain verdict is the one check left out, and so is the `op_log`
  /// write: the change was refused, so it was never logged, and logging it now
  /// would put bytes in the log that the chain never vouched for. The row stays
  /// where it is — held, with no `released_at` — so the normal chain release
  /// still owns it: if the missing change ever arrives, the log heals and this
  /// re-apply is a no-op.
  ///
  /// A change the log *has* refused is not applied here either, though it is
  /// logged: the release that put it there went through the ordinary pipeline,
  /// and the refusal it recorded is the verdict. Re-evaluating it would be a
  /// second chance at a decision that was already made — the clock is not
  /// re-consulted for anything already judged — and it would leave a device
  /// that recovered in a state a rebuilt device could not reach.
  ///
  /// A change that contests another signed change at its position is not this
  /// method's to judge: the caller must not hand it over (see [_takeUpstream]).
  ///
  /// Returns the entities the change touched. An **empty set means the change
  /// did not apply**: a refusal — corrupt bytes, a missing key, a revoked Grant
  /// — leaves the row exactly as it was.
  Future<Set<AffectedEntity>> _applyHeldChange(QuarantineRow row) async {
    // **A row that still owes ordinary receipt is not applied here.** The
    // marker says a release was begun and has not finished, so the release
    // scan owns that row: it re-arms on the next pull and puts the change
    // through the ordinary receive path, which writes it to the log. This path
    // does not: it merges the change and leaves nothing behind it, so a device
    // that merged it that way cannot rebuild itself from its own log. The rule
    // is here rather than at one caller, because every caller of this method
    // merges a change without writing the log — the rebuild that replays the
    // rows the User took upstream, the answer that applies the rows the
    // bridge could not release, and the recovery that puts on screen a
    // decision whose projection never reached the domain store.
    if (row.releasedAt == null && row.releaseStartedAt != null) {
      return const {};
    }
    try {
      final parts = splitEnvelope(row.envelope);
      final header = OpHeader.parse(parts.header);
      // The header gates the receive path applies before its chain verdict. A
      // held row can have been filed without them (a stale-serve refusal), so
      // they are asked again here, once, for every caller.
      header.checkServed();
      if (header.workspaceId != workspaceId) return const {};
      if (header.opClass != opClassContent &&
          header.opClass != opClassCompaction) {
        return const {};
      }
      if (header.authorMemberId != row.authorMemberId ||
          header.authorSeq != row.authorSeq) {
        return const {};
      }
      // This device's own position held with other bytes than the outbox has is
      // a divergence, and the local copy stands — the receive path refuses it
      // the same way, and taking upstream must not apply what it refuses.
      await _checkOwnWrites(header, row.envelope);
      final signPk =
          directory.publicKeyFor(header.authorMemberId, header.authorKeyId);
      await verifyEnvelope(row.envelope, signPk);
      final payload =
          await _decodeContentPayload(header, parts.header, parts.body);
      guardOpClassShape(payload, opClass: header.opClass);
      final seq = row.seq;
      // A held row with no transport seq has no position to read a Grant at,
      // and no position to be the log's own.
      if (seq == null) return const {};
      // A change the log has already refused is not one this helper may
      // apply. `refused_reason` is a **record**, not a cache of a re-runnable
      // decision: a change refused for a wall time beyond the skew bound would
      // pass the guard once the clock has moved on, and applying it then would
      // leave the device in a state a rebuild cannot reproduce — the rebuild
      // skips the row for exactly this reason, so the two have to agree.
      //
      // The grant re-check below is untouched: a change refused for want of a
      // Grant is the one refusal the User can undo by restoring the Grant, so
      // it is re-asked rather than taken as recorded.
      final receipt = await _logReceipt(row);
      if (receipt.refusalCode != null &&
          receipt.refusalCode != SyncRejectionReason.noLiveGrant.code) {
        return const {};
      }
      // **A released change the log does not hold is not applied here.** The
      // release says the change went through the ordinary receive path, and the
      // log is where that path writes it. A change that is not there was
      // refused at the slot it would have taken, and merging it here would put
      // a change on the User's screen that the log does not hold — so a
      // rebuild from the log would not reproduce it.
      if (row.releasedAt != null && !receipt.holds) {
        return const {};
      }
      // The Grant is read at the change's **own** server seq, never against
      // current control state — the same rule the receive path follows.
      final authorization = (await grantsView()).verdictFor(
        authorMemberId: header.authorMemberId,
        opClass: header.opClass,
        seq: seq,
      );
      if (authorization != null) return const {};
      final affected = await _reducer.apply(
        payload,
        authorMemberIdHex: memberIdToHex(header.authorMemberId),
      );
      _clock.receive(payload.hlc);
      return affected;
    } on SyncRejection {
      return const {};
    }
  }

  /// Take the changes the server holds, and settle the accusation they were
  /// holding open.
  ///
  /// The decision is the User's: the server's chain is the one to keep, so the
  /// range of the author's chain that never arrived is **accepted unverified**.
  /// It is recorded as an `accepted_chain_holes` row, and the held changes are
  /// then released through the ordinary pipeline — so they are written to
  /// `op_log`, and every later change from the author is admitted on its own
  /// signed predecessor hash. Every other check, and every chain check past the
  /// hole, still runs. [_applyHeldChange] is left for the rows the bridge could
  /// not release.
  ///
  /// **A hole is recorded only from a successor nothing else contests.** The
  /// hash a hole stores is what every later change is verified against, so it is
  /// taken from the change just past the hole only when every verifying row at
  /// that position holds the same bytes. Two byte-different signed changes there
  /// are a fork, and the decision does not settle a fork: `author_chain_fork` is
  /// raised, nothing is accepted, and the contested rows and everything past
  /// them stay held. The choice is never made by row id, transport seq or the
  /// predecessor a change names — the row id is only the order the server served
  /// them in.
  ///
  /// **The rows and the hole are read and written as one step.** A pull runs
  /// beside this decision and can quarantine a rival successor while it is
  /// running, so the decision reads the rows and writes the hole under the
  /// quarantine lock — the lock every quarantine insert takes. A rival that
  /// arrives before the hole is written is seen, and no hole is recorded; one
  /// that arrives after it contests the accepted change, so it is refused
  /// wherever it is judged, filed or about to be merged.
  ///
  /// **The answer covers the gaps that belonged to it.** The rows it bridges
  /// are the ones that were held when the User answered: a change the server
  /// sends while they are answering is a new question, it raises the
  /// accusation again, and this answer neither decides it nor releases it. It
  /// can still be the change just past a shorter range — that is where the
  /// hole's predecessor hash comes from — but the range the answer accepts
  /// stops before its position, so the change is not stranded below the chain
  /// floor.
  ///
  /// **And the accusation is read with the rows.** The accusation and the rows
  /// this answer is about are read one after the other, and a refusal
  /// quarantined in between would be in the rows without having been shown to
  /// the User. The count of the accusation is the witness — a refusal that
  /// raises an accusation raises its count — so an accusation whose count has
  /// moved says the answer is about a question that has changed, and the
  /// answer is refused rather than deciding a gap the User never saw.
  ///
  /// **A held change just past the head that does not follow the log is not
  /// part of this answer.** The bridge stops before recording anything, and the
  /// held change is neither merged nor answered: `author_chain_fork` is raised
  /// and both alarms stand until the User rejects it. A change at or below the
  /// head that the log holds nothing for, and a prune attested other bytes for,
  /// leaves nothing to reject, so it is finished with, unmerged.
  ///
  /// **The decision waits for a release scan that is already running.** The
  /// scan refuses to run twice for one author and returns nothing when it
  /// does, and nothing is not a verdict — it says the question was not asked.
  /// Read as one, the rows the scan never examined would fall to the
  /// held-change path, which merges them without writing the log, and the
  /// accusation would be settled over a change the log does not hold.
  ///
  /// A row the receive path would refuse is not a successor of anything: the
  /// change it holds is not one of this Workspace's chain, or does not sit at
  /// the position its row claims, so it cannot define the range in front of it.
  /// Those rows stay undecided, and the decision falls back to the held-change
  /// path for them.
  ///
  /// **A contested change is never merged.** A held change that contests the
  /// one accepted at its position, or another still held one there, stays held
  /// and undecided, and `author_chain_fork` stands. When those are the only
  /// changes left, the answer returns normally.
  ///
  /// The alarm is settled only when nothing is left undecided. A change that
  /// cannot be applied — corrupt bytes, a revoked Grant — leaves its row
  /// undecided, and an undecided row keeps the alarm standing.
  ///
  /// **The accusation is settled after the change has reached the domain
  /// store, not before.** The decision is the User's answer; it takes effect
  /// when the app shows the change. A projection that fails, or an app that is
  /// killed between the two moments, leaves the accusation standing and
  /// unanswered — so the answer is still on offer and the work is done again
  /// when the User gives it.
  Future<void> _takeUpstream(IntegrityAlarmRow alarm) async {
    final affected = <AffectedEntity>{};
    final now = _now();
    var stoppedOnAmbiguousSuccessor = false;
    final bridgedAuthor = alarm.authorMemberId;
    if (bridgedAuthor != null) {
      final unreleasedBefore = await _unreleasedGapRows(bridgedAuthor);
      final rememberedRowIds = [for (final row in unreleasedBefore) row.id];
      // **The rows this answer is about are the ones held when it was read.**
      // A change the server sends while the User is answering is a new
      // question: it raises the accusation again, and this answer must not
      // decide it. The rows it brought are not in this set, so the bridge does
      // not record a hole for them and does not release them.
      final rememberedRowIdSet = rememberedRowIds.toSet();
      // **And the accusation must still be the one the User was shown.** The
      // accusation and the rows were read one after the other, so a refusal
      // quarantined in between would raise the accusation again and still be
      // in the rows this answer is about — and this answer would decide a gap
      // the User was never shown. The count of the accusation is the witness:
      // a refusal that raises an accusation raises its count (see [_refuse]),
      // so a count that has moved says a refusal landed between the two reads,
      // and the answer is about a question that has changed.
      //
      // The check is here, before the bridge does anything, because a refusal
      // that lands afterwards is a different case: it is not in the rows this
      // answer is about, so the answer still covers what it was asked about,
      // and the accusation stands again for the new gap.
      final currentAlarm = await _alarmRow(alarm.id);
      if (currentAlarm == null ||
          currentAlarm.occurrenceCount != alarm.occurrenceCount) {
        throw StateError(
          'the accusation changed after it was shown; ask again',
        );
      }
      // **Each round records at most one hole, and each hole needs a witness
      // row of its own.** A row that arrived while the User was answering can
      // add one — it is the successor of a shorter range — so the bound is
      // twice the rows the answer was read with. The loop also stops on its
      // own: a round that finds nothing to record ends it.
      final maxRounds = rememberedRowIds.length * 2 + 2;
      for (var round = 0; round <= maxRounds; round++) {
        // A release scan for this author that is already running makes this
        // scan return nothing, and nothing is not a verdict: it says the
        // question was not asked. Waiting for that scan keeps the rows it never
        // examined out of the held-change path, which merges them without
        // writing the log.
        await _awaitChainRelease(bridgedAuthor);
        affected.addAll(
          await _releaseChainSuccessors(
            bridgedAuthor,
            attestationBridged: true,
          ),
        );
        final decision = await _recordAcceptedHole(
          bridgedAuthor,
          now,
          eligibleRowIds: rememberedRowIdSet,
        );
        if (decision == _HoleDecision.nothingHeld) break;
        if (decision == _HoleDecision.contested) {
          stoppedOnAmbiguousSuccessor = true;
          break;
        }
        // **A blocked range is not a verdict.** The chain may have moved since
        // the round before — the release scan runs first — so the next round
        // asks the question again.
      }
      if (rememberedRowIds.isNotEmpty) {
        await (_db.update(_db.quarantinedOps)
              ..where((row) =>
                  row.id.isIn(rememberedRowIds) &
                  row.releasedAt.isNotNull() &
                  row.resolution.isNull()))
            .write(QuarantinedOpsCompanion(
          resolution: Value(AlarmResolution.tookUpstream.code),
          resolutionDecidedAt: Value(now),
        ));
      }
      if (stoppedOnAmbiguousSuccessor) {
        final projector = this.projector;
        if (projector != null) {
          final touched = await projector.project(affected);
          await _reconcileProjected(touched);
        }
        return;
      }
    }
    var complete = false;
    var stale = false;
    var onlyContestedLeft = false;
    String? author;
    final decidedRowIds = <int>[];
    final contestedRows = <QuarantineRow>[];
    await _db.transaction(() async {
      // The accusation must still be the one the User answered: a refusal that
      // arrived while they were answering is a new question, not this one.
      final current = await _alarmRow(alarm.id);
      if (current == null || current.occurrenceCount != alarm.occurrenceCount) {
        stale = true;
        return;
      }
      author = current.authorMemberId;
      // The snapshot is taken inside the transaction, so the rows it stamps and
      // the rows the settlement asks about are the same rows.
      final held = await (_db.select(_db.quarantinedOps)
            ..where((t) => _takenUpstreamRows(
                  t,
                  authorMemberId: current.authorMemberId,
                ))
            ..orderBy([
              (row) => OrderingTerm(expression: row.authorSeq),
              (row) => OrderingTerm(expression: row.id),
            ]))
          .get();
      final decided = <int>{};
      // The decision is complete when every row **still held** has been
      // applied. A row the chain release has re-admitted is no longer the
      // decision's work: the release owns it now, and it went into the log
      // through the verified path. It is still applied here — the projection
      // may be the thing that never saw it — but it does not decide whether
      // the decision is complete.
      var heldCount = 0;
      var appliedHeldCount = 0;
      for (final row in held) {
        final stillHeld = row.releasedAt == null;
        if (stillHeld) heldCount++;
        if (stillHeld &&
            row.resolution == null &&
            await _contestsHeldChange(row, held)) {
          contestedRows.add(row);
          continue;
        }
        final touched = await _applyHeldChange(row);
        if (touched.isEmpty) continue;
        affected.addAll(touched);
        decided.add(row.id);
        if (stillHeld) appliedHeldCount++;
        // A row the decision was already recorded on is not stamped twice: it
        // is the work of a take upstream whose projection did not finish, and
        // it is done again so the projection sees it this time.
        if (row.resolution != null) continue;
        await (_db.update(_db.quarantinedOps)..where((r) => r.id.equals(row.id)))
            .write(QuarantinedOpsCompanion(
          resolution: Value(AlarmResolution.tookUpstream.code),
          resolutionDecidedAt: Value(now),
        ));
      }
      complete = appliedHeldCount == heldCount;
      decidedRowIds.addAll(decided);
      onlyContestedLeft =
          heldCount - appliedHeldCount == contestedRows.length;
      final forkAuthor = author;
      if (contestedRows.isNotEmpty &&
          await _standingAlarm(
                IntegrityAlarmKind.authorChainFork,
                forkAuthor,
              ) ==
              null) {
        await _raiseAlarm(
          IntegrityAlarmKind.authorChainFork,
          authorMemberId: forkAuthor,
          detail: 'author_seq ${contestedRows.last.authorSeq} is held with a '
              'second, different signed change, so it was not merged',
          quarantineOpRowId: contestedRows.last.id,
        );
      }
    });
    // The projection is the tail of the receive order, as it is at the end of a
    // pull: what the applied changes touched is projected once, and the
    // convergence passes run over what it changed.
    //
    // **A projection that fails leaves the accusation standing.** The error
    // travels to the caller, the rows keep the decision that was recorded on
    // them, and the alarm is still unanswered — so the User is asked again and
    // the work is done again. The settlement below is not reached.
    final projector = this.projector;
    if (projector != null) {
      final touched = await projector.project(affected);
      await _reconcileProjected(touched);
    }
    // The change is on the User's screen now, so the decision has taken
    // effect. The stamp is what tells the recovery there is nothing left to put
    // there — it is only written once the projection has succeeded — and it
    // commits **with** the settlement: an app stopped between the two would
    // leave an open accusation that no later pull looks at.
    await _db.transaction(() async {
      await _stampResolutionsProjected(decidedRowIds);
      // The change is in the domain store now, so the accusation is settled:
      // nothing is left to decide about this author — and so is the fork the
      // gap was holding open.
      if (complete && !stale) {
        await _settleAuthorAlarms(author, now, gapAlarmId: alarm.id);
      }
    });
    if (stale) {
      throw StateError(
        'the accusation changed while the answer was being recorded',
      );
    }
    // What was applied stays applied and projected. The ones that could not be
    // applied are said out loud, and their rows stay undecided.
    // A contested change is not a failed one: the fork says why it is held.
    if (!complete && !onlyContestedLeft) {
      throw StateError(
        'some of the changes that arrived could not be applied, so the '
        'accusation stands',
      );
    }
  }

  /// Record the hole the User's decision accepts, when the position just past
  /// it holds nothing but one change.
  ///
  /// **The rows and the hole are one step.** The candidates are quarantined
  /// rows, and a pull runs beside this decision — it can quarantine a rival
  /// successor while the decision is between reading the rows and writing the
  /// hole. Under the quarantine lock, the lock every quarantine insert takes,
  /// the rows read here are the rows there are: a rival a pull quarantined
  /// while this waited for the lock is seen, and no hole is recorded. One that
  /// arrives after the lock is released contests the accepted change: it is
  /// held and accused, and never merged ([_contestsAcceptedChange]).
  ///
  /// The lock is not held across the release scan, which quarantines rows
  /// itself and would wait for this lock for ever.
  ///
  /// **A hole is recorded only from a successor nothing else contests.** The
  /// hash a hole stores is what every later change of that author is verified
  /// against, so it is never chosen by the order the server served things in:
  /// two byte-different signed changes held at that position record nothing,
  /// `author_chain_fork` is raised against the second one, and the decision
  /// stops there. The same holds for a held change just past the head that the
  /// chain verdict refuses: it conflicts with the log, so no range is accepted
  /// over it and the answer does not merge it. The User rejects it first.
  ///
  /// **The answer covers the gaps that belonged to it, and no others.**
  /// [eligibleRowIds] is the set of rows that were held when the User's answer
  /// was read. A change the server sends while they are answering is a new
  /// question — it raises the accusation again — so this answer does not decide
  /// it and does not release it. The *candidates* are still every row held at
  /// the position, including one that arrived later: a rival is a rival whether
  /// it was there when the User answered or not, and a hole taken from a
  /// contested position is exactly what must not happen.
  ///
  /// **The range stops before a position the client holds a change for.** Such
  /// a change is not missing, and accepting its position as missing would
  /// strand it below the chain floor for ever: the device would hold the bytes
  /// and never apply them. It can still be the change just past a shorter
  /// range — that is where the hole's predecessor hash comes from — and the
  /// release scan puts it through the ordinary receive path like any other.
  ///
  /// **A change the User refused for good does not choose the successor.** It
  /// is never applied, so its position is not a gap this answer can close, and
  /// letting it choose would put the answer back in front of the fork the User
  /// was already told about. Its position may still be inside a range: the
  /// change is not applied, and the User said so.
  ///
  /// The rows are the witness, and not the accusation's occurrence count: the
  /// rows are durable and they say which gaps the User was shown.
  Future<_HoleDecision> _recordAcceptedHole(
    String authorMemberId,
    DateTime now, {
    Set<int>? eligibleRowIds,
  }) =>
      _runQuarantineExclusive(() async {
        final head = await effectiveChainHeadSeq(authorMemberId);
        final held = await _unreleasedGapRows(authorMemberId);
        // **A held change just past the head is judged before any range is.**
        // The position is not missing. If the change does not follow the log it
        // is for the User to answer on the fork alarm; if it does, the next
        // release scan admits it. This runs before the search for a successor,
        // because with none the answer would go on to merge the held change. An
        // answered row is not asked about again.
        var waitingForRelease = false;
        for (final row in held) {
          final position = row.authorSeq;
          if (position == null || position > head + 1) continue;
          if (row.resolution != null) continue;
          final header = await _admissibleHeader(row);
          if (header == null) continue;
          if (position <= head) {
            // A change that contests a logged one is left to the merge, which
            // holds it. Where the log holds nothing and a prune attested other
            // bytes there is nothing to reject, so the answer finishes with it
            // here, unmerged.
            if (await _storedAtAuthorSeq(authorMemberId, position) == null &&
                await _attestedOtherwise(row) &&
                (eligibleRowIds?.contains(row.id) ?? true)) {
              await _db.transaction(() async {
                await _markReleased(row.id);
                await _accuseAttestedOtherwise(row);
              });
            }
            continue;
          }
          final verdict = await _chainVerdictFor(header, row.envelope);
          if (!verdict.isRefusal) {
            waitingForRelease = true;
            continue;
          }
          await _raiseAlarm(
            IntegrityAlarmKind.authorChainFork,
            authorMemberId: authorMemberId,
            detail: 'author_seq ${head + 1} is held and does not follow the '
                'log, so no hole was accepted',
            quarantineOpRowId: row.id,
          );
          return _HoleDecision.contested;
        }
        if (waitingForRelease) return _HoleDecision.blocked;
        // **A change the User refused for good does not choose the successor.**
        // It is never applied, so its position is not a gap this answer can
        // close, and letting it choose would put the answer back in front of
        // the fork the User was already told about.
        final beyond = [
          for (final row in held)
            if (row.authorSeq != null &&
                row.authorSeq! > head + 1 &&
                row.resolution != AlarmResolution.rejectedPermanently.code &&
                (eligibleRowIds == null || eligibleRowIds.contains(row.id)))
              row,
        ];
        if (beyond.isEmpty) return _HoleDecision.nothingHeld;
        final lowestSeq = beyond.first.authorSeq!;
        // **The range stops before a position the client holds a change for.**
        // A change that arrived while the User was answering is a new
        // question, and its position is not missing: a range that covered it
        // would accept that position as missing and strand the change below
        // the chain floor for ever. The successor of the shorter range is that
        // change — it defines the hole without being decided by it.
        final lateSeq = _lowestLateHeldSeq(
          held,
          head: head,
          successorSeq: lowestSeq,
          eligibleRowIds: eligibleRowIds,
        );
        final successorSeq = lateSeq ?? lowestSeq;
        final lastMissingSeq = successorSeq - 1;
        if (lastMissingSeq < head + 1) {
          // The position just past the head is one the client holds a change
          // for, so there is no range to accept yet. The chain may move — the
          // release scan runs first — so the decision asks again.
          return _HoleDecision.blocked;
        }
        // **The candidates are every row held at that position**, not only the
        // ones this answer is about: a rival that arrived after the User
        // answered is still a rival, and the hash a hole stores is what every
        // later change of that author is verified against.
        final heldAtPosition = [
          for (final row in held)
            if (row.authorSeq == successorSeq) row,
        ];
        final candidates = <({QuarantineRow row, OpHeader header})>[];
        for (final row in heldAtPosition) {
          final header = await _admissibleHeader(row);
          if (header != null) candidates.add((row: row, header: header));
        }
        if (candidates.isEmpty) return _HoleDecision.nothingHeld;
        final defining = candidates.first;
        final contesting = candidates
            .where((c) => !sameBytes(c.row.envelope, defining.row.envelope))
            .firstOrNull;
        if (contesting != null) {
          await _raiseAlarm(
            IntegrityAlarmKind.authorChainFork,
            authorMemberId: authorMemberId,
            detail: 'author_seq $successorSeq is held twice with different '
                'signed changes behind a missing change, so no hole was '
                'accepted',
            quarantineOpRowId: contesting.row.id,
          );
          return _HoleDecision.contested;
        }
        // **The hole, the decision it carries and the obligation it creates
        // commit together.** The stamp on the defining row says the change
        // after the hole is being taken upstream, and the marker beside it says
        // the change still has to be released. A stamp without the marker
        // would leave a row that says "decided" and nothing that says "still
        // owed", and the recovery would then merge that change without
        // writing it to the log — a device that cannot rebuild itself.
        await _db.transaction(() async {
          // **The release obligation comes first, and it comes on every row
          // that can carry it.** The marker says the change after the hole
          // still has to go through the ordinary receive path — into the log —
          // instead of being merged by the recovery with nothing behind it. An
          // upgraded store can hold a row the old merge path already marked
          // `took_upstream`; that row still has to carry the obligation, and
          // the decision it already carries is left exactly as it is.
          final obligation = await (_db.update(_db.quarantinedOps)
                ..where((row) => row.id.equals(defining.row.id)))
              .write(QuarantinedOpsCompanion(releaseStartedAt: Value(now)));
          if (obligation == 0) {
            // The row cannot carry the obligation, so the hole is not
            // committed: a hole without the obligation beside it would say a
            // range was accepted while the change after it can still be
            // merged without being written to the log.
            throw StateError(
              'the change after the hole cannot carry the release obligation',
            );
          }
          // **The decision is the User's, and it is recorded on the rows this
          // answer is about.** A successor that arrived while they were
          // answering is a new question: this answer does not decide it, and
          // it does not release it.
          final answersFor = eligibleRowIds == null ||
              eligibleRowIds.contains(defining.row.id);
          if (answersFor && defining.row.resolution == null) {
            // **The decision is recorded before the scan that releases the
            // row.** The release scan closes a gap accusation once the author
            // has no unreleased gap row left and no take upstream waiting for
            // the screen; while the change the bridge is taking upstream is
            // still waiting, the accusation has to keep standing — the answer
            // is only complete when the change has reached the domain store.
            // So the row the hole is defined by carries the decision now, and
            // the scan that releases it in the next round sees the work that
            // is still owed.
            await (_db.update(_db.quarantinedOps)
                  ..where((row) =>
                      row.id.equals(defining.row.id) & row.resolution.isNull()))
                .write(QuarantinedOpsCompanion(
              resolution: Value(AlarmResolution.tookUpstream.code),
              resolutionDecidedAt: Value(now),
            ));
          }
          // **The hole is written once.** A decision that was interrupted after
          // the hole was written — the app killed between the two — has to be
          // able to answer again without the write colliding with itself.
          final existing = await (_db.select(_db.acceptedChainHoles)
                ..where((row) =>
                    row.workspaceId.equals(workspaceId) &
                    row.authorMemberId.equals(authorMemberId) &
                    row.firstMissingAuthorSeq.equals(head + 1)))
              .getSingleOrNull();
          if (existing == null) {
            await _db.into(_db.acceptedChainHoles).insert(
                  AcceptedChainHolesCompanion.insert(
                    workspaceId: workspaceId,
                    authorMemberId: authorMemberId,
                    firstMissingAuthorSeq: head + 1,
                    lastMissingAuthorSeq: lastMissingSeq,
                    lastMissingEnvelopeHash: defining.header.prevAuthorHash,
                    definingQuarantineOpRowId: defining.row.id,
                    decidedAt: now,
                  ),
                );
          } else if (existing.lastMissingAuthorSeq != lastMissingSeq ||
              !sameBytes(
                existing.lastMissingEnvelopeHash,
                defining.header.prevAuthorHash,
              )) {
            // A different range at the same start is not this hole, and a
            // decision may not quietly replace a range the User accepted.
            throw StateError(
              'a different range is already accepted from author_seq ${head + 1}',
            );
          }
        });
        return _HoleDecision.recorded;
      });

  /// The signed header of a held [row] that is a change this device could
  /// admit, or null when it is not one.
  ///
  /// A hole's range comes from the row's position and its hash from the signed
  /// header, and the change it releases goes through the ordinary receive path,
  /// so the header has to name this Workspace and this author's chain at the
  /// row's position. A row that disagrees is not a successor of anything: the
  /// hole it would define describes a range the change does not occupy, and the
  /// release would refuse the change anyway.
  Future<OpHeader?> _admissibleHeader(QuarantineRow row) async {
    if (row.seq == null) return null;
    try {
      final header = OpHeader.parse(splitEnvelope(row.envelope).header);
      if (header.workspaceId != workspaceId) return null;
      if (header.authorSeq != row.authorSeq) return null;
      await verifyEnvelope(
        row.envelope,
        directory.publicKeyFor(header.authorMemberId, header.authorKeyId),
      );
      return header;
    } on SyncRejection {
      return null;
    }
  }

  /// The lowest position the client holds a change for that this answer does
  /// not cover.
  ///
  /// A change that arrived while the User was answering is a new question, and
  /// its position is not missing: the range this answer accepts stops before
  /// it, so the change is not stranded below the chain floor for ever.
  ///
  /// A change the User refused for good is not one of these. It is never
  /// applied, so accepting its position as missing agrees with the decision the
  /// User already made — and its position is not a gap this answer can close.
  int? _lowestLateHeldSeq(
    List<QuarantineRow> held, {
    required int head,
    required int successorSeq,
    required Set<int>? eligibleRowIds,
  }) {
    int? lowest;
    for (final row in held) {
      final seq = row.authorSeq;
      if (seq == null) continue;
      if (seq <= head || seq >= successorSeq) continue;
      if (row.resolution == AlarmResolution.rejectedPermanently.code) continue;
      if (eligibleRowIds != null && eligibleRowIds.contains(row.id)) continue;
      if (lowest == null || seq < lowest) lowest = seq;
    }
    return lowest;
  }

  /// Stamp the rows whose take upstream has reached the domain store.
  Future<void> _stampResolutionsProjected(List<int> rowIds) async {
    if (rowIds.isEmpty) return;
    await (_db.update(_db.quarantinedOps)
          ..where((row) => row.id.isIn(rowIds)))
        .write(QuarantinedOpsCompanion(resolutionProjectedAt: Value(_now())));
  }

  /// Put on screen what a take upstream decided and never reached.
  ///
  /// A take upstream is work, not a note: the held change is applied to the
  /// reduced state and then projected into the domain store, and only the
  /// second half puts it on the User's screen. A projection that fails leaves
  /// the change reduced but unseen — and the work does not end there. The
  /// decision was recorded, so the accusation no longer offers the answer, and
  /// the retry that would do the work again excludes the row once the chain
  /// release has re-admitted it.
  ///
  /// So the work is retained until the projection succeeds: the row keeps its
  /// decision and its *lack* of a projection, and every pull walks the rows
  /// that are waiting. A pull that brings nothing new is enough — the recovery
  /// does not need a change to arrive.
  ///
  /// **The recovery projects the whole reduced state, not only the entities
  /// this decision named.** A failed projection takes the whole batch it was
  /// carrying with it, and the batch is not recoverable from the decision
  /// alone: those changes are in the reduced state and nowhere else. This is
  /// the same walk a rebuild from the log takes — `rebuildDomainFromOpLog` —
  /// and it leaves the entities with a local change still in the outbox alone,
  /// because their domain rows are ahead of merge state.
  Future<void> _recoverUnprojectedResolutions() async {
    final projector = this.projector;
    if (projector == null) return;
    final pending = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.resolution.equals(AlarmResolution.tookUpstream.code) &
              row.resolutionProjectedAt.isNull())
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    if (pending.isEmpty) return;
    final affected = <AffectedEntity>{};
    final touchedByRow = <int, Set<AffectedEntity>>{};
    for (final row in pending) {
      // The change is applied again, so the merge sees it and names its
      // entities. A row that no longer re-verifies — a Grant a corrected
      // control branch took away, bytes that cannot be read — applies nothing,
      // and **stays pending**: it is not stamped, so the accusation it holds
      // open is not closed over a change that is not there.
      //
      // **A row the release scan still owes is not applied here either** — it
      // applies nothing and stays pending. The rule lives in
      // [_applyHeldChange], so that every caller of this path keeps it — the
      // rebuild that replays the rows the User took upstream among them.
      final touched = await _applyHeldChange(row);
      if (touched.isEmpty) continue;
      touchedByRow[row.id] = touched;
      affected.addAll(touched);
    }
    if (touchedByRow.isEmpty) return;
    // The whole reduced state, so the changes that were in the batch the
    // failed projection was carrying reach the screen too.
    affected.addAll({
      for (final entity in await _reducedEntities())
        if (ownsCollection(entity.collection)) entity,
    });
    final touched = await projector.project(
      affected,
      leaveEntitiesAwaitingMerge: true,
    );
    await _reconcileProjected(touched);
    // An entity with a local change still in the outbox is left alone by this
    // walk, so a row whose change touched one has not reached the screen yet:
    // it stays pending until the outbox drain has merged and projected it.
    final awaitingMerge = await projector.entitiesAwaitingMerge();
    final projected = [
      for (final entry in touchedByRow.entries)
        if (!entry.value.any(awaitingMerge.contains)) entry.key,
    ];
    if (projected.isEmpty) return;
    final authors = {
      for (final row in pending)
        if (projected.contains(row.id)) row.authorMemberId,
    };
    // The marker and the settlement commit together, so an app stopped between
    // them cannot leave an open accusation that no later pull looks at.
    await _db.transaction(() async {
      await _stampResolutionsProjected(projected);
      for (final author in authors) {
        if (author == null) continue;
        await _settleAuthorAlarms(author, _now());
      }
    });
  }

  /// Settle the accusations this author's take upstream answered.
  ///
  /// The gap alarm the decision was about, and the fork it was holding open.
  /// Both are settled only when nothing they cover is left undecided.
  Future<void> _settleAuthorAlarms(
    String? author,
    DateTime now, {
    int? gapAlarmId,
  }) async {
    await _db.transaction(() async {
      // A take upstream that has not reached the domain store is work still to
      // do: the accusation stands until it has.
      if (author != null && await _hasUnprojectedTakeUpstream(author)) return;
      // The release scan may already have closed the gap alarm; the decision
      // still has to be recorded on it, so it is addressed by id then.
      final gap = gapAlarmId == null
          ? await _standingAlarm(IntegrityAlarmKind.authorChainGap, author)
          : await _alarmRow(gapAlarmId);
      if (gap != null) {
        await _settleWhenNothingUndecided(
          alarm: gap,
          kind: IntegrityAlarmKind.authorChainGap,
          resolution: AlarmResolution.tookUpstream,
          now: now,
          requireStanding: gapAlarmId == null,
        );
      }
      final fork = await _standingAlarm(
        IntegrityAlarmKind.authorChainFork,
        author,
      );
      // A fork over a dropped change is the only notice of it, so it waits
      // for the User, whichever pull or answer is settling.
      if (fork != null && (await _droppedChanges(author)).isEmpty) {
        await _settleWhenNothingUndecided(
          alarm: fork,
          kind: IntegrityAlarmKind.authorChainFork,
          resolution: AlarmResolution.tookUpstream,
          now: now,
          forkHeadSeq: author == null
              ? null
              : await effectiveChainHeadSeq(author),
        );
      }
    });
  }

  /// The changes of [author] taken upstream that were released while the log
  /// holds another change at their position, and that the User has not yet
  /// refused. Rejecting the fork is what refuses them. One that was merged
  /// without being logged counts: a rebuild no longer replays it.
  Future<List<QuarantineRow>> _droppedChanges(String? author) async {
    if (author == null) return const [];
    final rows = await (_db.select(_db.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(author) &
              row.resolution.equals(AlarmResolution.tookUpstream.code) &
              row.releasedAt.isNotNull()))
        .get();
    return [
      for (final row in rows)
        if (await _storedAtAuthorSeq(author, row.authorSeq!) case final stored?
            when !sameBytes(stored.envelope, row.envelope))
          row,
    ];
  }

  /// Keep this device's own writes: mark them unsent again, so the next flush
  /// puts them back.
  ///
  /// The server had lost writes it had acknowledged, and the User has said
  /// this device's version is the one to keep. The work is to re-post those
  /// writes, and **the bytes are already signed**: the outbox rows from the
  /// position the server expects are marked unsent, so the next flush posts
  /// the very same envelopes. Nothing is rebuilt, re-signed or re-numbered —
  /// re-numbering this device's own chain is the one thing a rollback must
  /// never do.
  ///
  /// The decision is recorded and **the accusation stays standing**: the
  /// upload is still in flight, so the alarm is decided but unresolved, and
  /// the flush resolves it when the server acknowledges the re-send. That is
  /// the whole of "in progress" here — the bytes are queued, not the alarm
  /// quietly closed.
  ///
  /// **The answer is checked against the accusation inside the transaction,
  /// and the decision is stamped before the range is queued.** A flush can
  /// re-raise the accusation in the window between reading it and writing the
  /// answer, and the re-raise is a new question: it clears the decision and
  /// moves the agreed position. An answer about the older accusation must not
  /// queue the old position's range, and must not stamp the new accusation as
  /// decided. So the stamp is guarded by everything that makes this answer
  /// about the accusation as it stands — and a stamp that matches nothing
  /// leaves both the new accusation and the outbox exactly as they were.
  Future<void> _keepOurs(IntegrityAlarmRow alarm) async {
    final from = alarm.repostFromAuthorSeq;
    if (from == null) {
      throw StateError(
        'a rollback alarm with no agreed position offers no way to keep ours',
      );
    }
    final now = _now();
    var stale = false;
    await _db.transaction(() async {
      // The accusation must still be the one the User answered: a refusal that
      // arrived while they were answering is a new question, not this one —
      // and it may have moved the position the answer is about.
      final current = await _alarmRow(alarm.id);
      if (current == null ||
          current.occurrenceCount != alarm.occurrenceCount ||
          current.resolution != null ||
          current.repostFromAuthorSeq != from) {
        stale = true;
        return;
      }
      // The decision is stamped first, and the stamp is guarded by the same
      // facts: a re-raise that lands while this statement is being written
      // clears the decision and moves the position, and then the guard matches
      // nothing. Nothing is written, so the new accusation stands unanswered.
      final stamped = await (_db.update(_db.integrityAlarms)
            ..where((row) =>
                row.id.equals(alarm.id) &
                row.occurrenceCount.equals(alarm.occurrenceCount) &
                row.resolution.isNull() &
                row.repostFromAuthorSeq.equals(from)))
          .write(IntegrityAlarmsCompanion(
        resolution: Value(AlarmResolution.keptOurs.code),
        resolutionDecidedAt: Value(now),
      ));
      if (stamped == 0) {
        stale = true;
        return;
      }
      // Only now is the range queued: the bytes are this device's own, and
      // they go back out from the position the server and this device agreed
      // on — the position the answer was about.
      await (_db.update(_db.outbox)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.authorSeq.isBiggerOrEqualValue(from) &
                // Only this device's own key's rows: the re-send is this
                // Member's history going back out, and another Member's rows
                // are not part of it.
                row.authorMemberId.equals(identity.memberId)))
          .write(OutboxCompanion(sentAt: const Value<DateTime?>(null)));
      // Flushes already in flight read the old queue; their acknowledgements
      // must not mark the rows re-queued here.
      _outboxQueueGeneration++;
    });
    if (stale) {
      throw StateError(
        'the accusation changed while the answer was being recorded',
      );
    }
  }

  /// Record the user's decision on an integrity alarm.
  ///
  /// The decision is written twice, in one transaction: on every refused change
  /// the accusation covers, and on the alarm itself. The refused rows are the
  /// durable history — never cleared, never deleted — and the alarm's row says
  /// what the answer is *now*. **Nothing is deleted and no envelope is
  /// touched**: refusing a change for good is a statement about it, not an
  /// erasure of it.
  ///
  /// [resolution] must be one the alarm's kind offers
  /// ([resolutionsOfferedForAlarmRow]). Anything else throws [StateError]
  /// without writing a row, and so does an alarm belonging to another
  /// Workspace — a client answers only for its own Workspace.
  ///
  /// A decision this build cannot carry out yet throws [UnsupportedError], also
  /// without writing. Which ones those are changes as the rest of #575 lands,
  /// so the error names the decision rather than failing quietly.
  ///
  /// **Taking upstream is the exception**: it has its own path
  /// ([_takeUpstream]), because it applies the held changes rather than only
  /// writing a decision about them. **Keeping ours on a rollback has one too**
  /// ([_keepOurs]), because its work is an upload rather than a note.
  Future<void> resolveAlarm(
    int alarmRowId,
    AlarmResolution resolution, {
    int? expectedOccurrenceCount,
  }) async {
    final alarm = await (_db.select(_db.integrityAlarms)
          ..where((row) => row.id.equals(alarmRowId)))
        .getSingleOrNull();
    if (alarm == null) {
      throw StateError('no integrity alarm with row id $alarmRowId');
    }
    if (alarm.workspaceId != workspaceId) {
      throw StateError(
        'integrity alarm $alarmRowId belongs to another Workspace',
      );
    }
    // The answer is about the accusation the User was shown. One raised again
    // since then — at another position, with more behind it — is a new
    // question, and nothing is queued or stamped for it.
    if (expectedOccurrenceCount != null &&
        alarm.occurrenceCount != expectedOccurrenceCount) {
      throw StateError(
        'the accusation changed after it was shown; ask again',
      );
    }
    final kind = integrityAlarmKindByCodeOrNull(alarm.kind);
    if (kind == null) {
      // A store written by a newer build can hold a code this one has never
      // heard of. It offers no decision, and asking about it is a mistake.
      throw StateError('an unknown alarm kind ${alarm.kind} offers no resolution');
    }
    if (!resolutionsOfferedForAlarmRow(alarm).contains(resolution)) {
      throw StateError(
        'a ${alarm.kind} alarm offers no ${resolution.code} resolution',
      );
    }
    switch (resolution) {
      case AlarmResolution.tookUpstream:
        // The one decision that relaxes a rule: the held changes are applied
        // without their chain position being verified.
        await _takeUpstream(alarm);
        return;
      case AlarmResolution.keptOurs:
        if (kind == IntegrityAlarmKind.ownWritesRollback) {
          // The one resolution whose work is an upload: this device's own
          // writes are marked unsent again, so the next flush re-posts them.
          await _keepOurs(alarm);
          return;
        }
        if (kind != IntegrityAlarmKind.ownWritesDivergence) {
          throw UnsupportedError(
            'keeping ours on a ${alarm.kind} alarm is not implemented yet (#575)',
          );
        }
        break;
      case AlarmResolution.reEnrolled:
        // **The work is an enrolment, not a note.** A client cannot enrol a
        // device: the ceremony needs the passphrase, a second stack over a
        // staging key store and a fresh key. The decision is recorded on the
        // row by the re-enrolment itself (`recordReEnrolmentDecision`), and
        // withdrawn again if the enrolment fails.
        throw UnsupportedError(
          're-enrolling this device is not a decision a client can record; '
          'run reEnrolDevice, which enrols the device again under a new key',
        );
      case AlarmResolution.rejectedPermanently:
        break;
    }
    final now = _now();
    await _db.transaction(() async {
      // The accusation must still be the one the User answered: a refusal that
      // arrived while they were answering is a new question, not this one.
      final current = await _alarmRow(alarm.id);
      if (current == null || current.occurrenceCount != alarm.occurrenceCount) {
        return;
      }
      // The snapshot is taken inside the transaction, so the rows it stamps and
      // the rows the settlement asks about are the same rows.
      final covered = [
        ...await _rowsCoveredByAlarm(current, kind),
        if (kind == IntegrityAlarmKind.authorChainFork)
          ...await _droppedChanges(current.authorMemberId),
      ];
      for (final row in covered) {
        await (_db.update(_db.quarantinedOps)
              ..where((r) => r.id.equals(row.id)))
            .write(QuarantinedOpsCompanion(
          resolution: Value(resolution.code),
          resolutionDecidedAt: Value(now),
        ));
      }
      await _settleWhenNothingUndecided(
        alarm: current,
        kind: kind,
        resolution: resolution,
        now: now,
        forkHeadSeq: kind == IntegrityAlarmKind.authorChainFork &&
                current.authorMemberId != null
            ? await effectiveChainHeadSeq(current.authorMemberId!)
            : null,
      );
      if (kind == IntegrityAlarmKind.authorChainFork) {
        await _settleGapAlarmOf(current, resolution, now);
      }
    });
  }

  /// Record the user's decision on one refused change.
  ///
  /// A refusal that escalates to an alarm is settled on that alarm, not here —
  /// the alarm is what the screen shows and what the user answers. What arrives
  /// here is a refusal that stands on its own: a codec that will not read, a
  /// certificate that will not verify. The decision goes on the row, and the
  /// row is kept.
  ///
  /// The same rules as [resolveAlarm]: a decision the reason does not offer
  /// throws [StateError], another Workspace's row throws [StateError], and
  /// nothing is written either way.
  ///
  /// **A change the log has since applied is not offered a decision, and does
  /// not take one.** The refusal stamp is gone by then, so no later rebuild
  /// checks the decision: recording it would be recording a refusal of
  /// something that is already in, and the row would drop out of the screen
  /// saying the user had answered it. The same rule the rebuild follows when it
  /// admits a change the log had refused — an applied change has nothing left
  /// to decide ([_retireAdmittedRefusal]).
  ///
  /// The decision and the admission read each other's state inside one
  /// transaction, so the two are serialized: a decision recorded first keeps
  /// the change refused (the admission reads the decision, and skips the row),
  /// and an admission that lands first leaves the decision with nothing to
  /// decide (this method reads the admission, and refuses).
  Future<void> resolveRefusedItem(
    int quarantineRowId,
    AlarmResolution resolution,
  ) async {
    await _db.transaction(() async {
      final row = await (_db.select(_db.quarantinedOps)
            ..where((r) => r.id.equals(quarantineRowId)))
          .getSingleOrNull();
      if (row == null) {
        throw StateError('no refused change with row id $quarantineRowId');
      }
      if (row.workspaceId != workspaceId) {
        throw StateError(
          'refused change $quarantineRowId belongs to another Workspace',
        );
      }
      if (!resolutionsForRefusalCode(row.reason).contains(resolution)) {
        throw StateError(
          'a ${row.reason} refusal offers no ${resolution.code} resolution',
        );
      }
      if (await _refusalApplied(row)) {
        throw StateError(
          'refused change $quarantineRowId has been applied; there is nothing '
          'left to refuse',
        );
      }
      await (_db.update(_db.quarantinedOps)
            ..where((r) => r.id.equals(row.id)))
          .write(QuarantinedOpsCompanion(
        resolution: Value(resolution.code),
        resolutionDecidedAt: Value(_now()),
      ));
    });
  }

  /// Whether the change a refused row holds has since been applied.
  ///
  /// The bytes are compared, not just the transport `seq`: a server that hands
  /// the same `seq` out twice leaves two ops at one position, and a decision
  /// about one of them is not a decision about the other.
  Future<bool> _refusalApplied(QuarantineRow row) async {
    final seq = row.seq;
    if (seq == null) return false;
    final op = await _opLogRowAt(seq);
    if (op == null || op.appliedAt == null) return false;
    return sameBytes(op.envelope, row.envelope);
  }

  /// The refused changes an alarm covers.
  ///
  /// **Same Workspace, same author, unreleased, undecided, and refusing for
  /// this kind of reason** — the escalation the accusation was raised for. A
  /// row the user has already answered is not covered again, and a released row
  /// is out of it entirely: it was re-admitted, so there is nothing left to
  /// decide about it.
  ///
  /// A fork is the one kind with no reason of its own. Its rows are the
  /// author's gap rows at or below the effective chain head — the continuations
  /// that lost their position — because a fork is not a refusal but the choice
  /// between two of them.
  Future<List<QuarantineRow>> _rowsCoveredByAlarm(
    IntegrityAlarmRow alarm,
    IntegrityAlarmKind kind,
  ) async {
    final forkHeadSeq = kind == IntegrityAlarmKind.authorChainFork &&
            alarm.authorMemberId != null
        ? await effectiveChainHeadSeq(alarm.authorMemberId!)
        : null;
    final forkClaimSeq = kind == IntegrityAlarmKind.authorChainFork
        ? await _forkClaimSeq(alarm)
        : null;
    return (_db.select(_db.quarantinedOps)
          ..where((t) => _coveredRows(
                t,
                kind: kind,
                authorMemberId: alarm.authorMemberId,
                forkHeadSeq: forkHeadSeq,
                forkClaimSeq: forkClaimSeq,
                namedRowId: alarm.quarantineOpRowId,
              ))
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
  }

  /// The author's chain position the accused claimant holds.
  ///
  /// A fork is proven one position at a time: the release scan finds every
  /// claimant at head + 1 and shows that none of them chains to the head. Two
  /// envelopes can claim that one position, and both are then proven against
  /// the same head — so the answer covers both, not only the one the
  /// accusation happens to name.
  Future<int?> _forkClaimSeq(IntegrityAlarmRow alarm) async {
    final namedRowId = alarm.quarantineOpRowId;
    if (namedRowId == null) return null;
    final row = await (_db.select(_db.quarantinedOps)
          ..where((row) => row.id.equals(namedRowId)))
        .getSingleOrNull();
    return row?.authorSeq;
  }

  /// The refused changes an accusation covers, as one predicate.
  ///
  /// **Same Workspace, same author, unreleased, undecided, and refusing for
  /// this kind of reason** — the escalation the accusation was raised for. A
  /// row the user has already answered is not covered again, and a released row
  /// is out of it entirely: it was re-admitted, so there is nothing left to
  /// decide about it.
  ///
  /// A fork is the one kind with no reason of its own. Its rows are the
  /// author's gap rows at or below the effective chain head — the continuations
  /// that lost their position — because a fork is not a refusal but the choice
  /// between two of them.
  ///
  /// **One definition, two questions.** The snapshot asks it for the rows to
  /// stamp; the settlement asks it for the rows still undecided. Both must
  /// mean the same thing, or the settlement can close an accusation over a
  /// refusal it never covered.
  Expression<bool> _coveredRows(
    $QuarantinedOpsTable table, {
    required IntegrityAlarmKind kind,
    required String? authorMemberId,
    int? forkHeadSeq,
    int? forkClaimSeq,
    int? namedRowId,
  }) {
    final sameAuthor = authorMemberId == null
        ? table.authorMemberId.isNull()
        : table.authorMemberId.equals(authorMemberId);
    final unanswered = table.releasedAt.isNull() & table.resolution.isNull();
    if (kind == IntegrityAlarmKind.authorChainFork) {
      // A fork is not a refusal but the choice between two continuations: the
      // author's gap rows at or below the effective chain head.
      if (forkHeadSeq == null) return const Constant(false);
      // **And the position the accused claimant holds.** The release scan
      // proves a mismatch at head + 1 and does not advance the head, so the
      // claimant it accused sits *above* the head — outside the range above.
      // Leaving it out would let a rejection close the fork while the gap the
      // fork holds open stays undecided, and the User would be asked about a
      // gap they had already answered.
      final withinHead = table.authorSeq.isSmallerOrEqualValue(forkHeadSeq);
      // **Every claimant at that position**, not only the one the accusation
      // names: the alarm is keyed by `(workspace, kind, author)` and keeps the
      // first row it saw, so the row it names is one of several proven
      // mismatches. Naming one of them and answering only that one would
      // settle the fork over a mismatch that is still undecided, and leave the
      // rest of the position a question nobody was asked. A gap at another
      // position is a gap of its own, and stays out of it.
      final atClaimedPosition = forkClaimSeq == null
          ? const Constant(false)
          : table.authorSeq.equals(forkClaimSeq);
      final named = namedRowId == null
          ? const Constant(false)
          : table.id.equals(namedRowId);
      return table.workspaceId.equals(workspaceId) &
          unanswered &
          sameAuthor &
          table.reason.equals(SyncRejectionReason.authorChainGap.code) &
          (withinHead | atClaimedPosition | named);
    }
    final reasons = _reasonCodesEscalatingTo(kind);
    if (reasons.isEmpty) return const Constant(false);
    return table.workspaceId.equals(workspaceId) &
        unanswered &
        sameAuthor &
        table.reason.isIn(reasons);
  }

  /// The held changes a take upstream is about.
  ///
  /// Two sets, and the second one is the work a decision left behind:
  ///
  /// * the author's gap rows that are **still held and still undecided** — the
  ///   work the decision is about; and
  /// * the rows already decided as *taken upstream* whose **projection has not
  ///   reached the domain store yet** — the work of a take upstream that did
  ///   not finish. The decision was recorded on them, and the change is done
  ///   again so the projection sees it: a take upstream that is answered twice
  ///   must reach the domain store both times.
  ///
  /// The second set deliberately ignores [QuarantinedOps.releasedAt]. A chain
  /// release re-admits the row and the change goes into the log, but it does
  /// not put the change on the User's screen — so a released row whose
  /// projection never succeeded is still work, and excluding it would let a
  /// retry answer the accusation over work it never did.
  Expression<bool> _takenUpstreamRows(
    $QuarantinedOpsTable table, {
    required String? authorMemberId,
  }) {
    final sameAuthor = authorMemberId == null
        ? table.authorMemberId.isNull()
        : table.authorMemberId.equals(authorMemberId);
    final reasons = _reasonCodesEscalatingTo(IntegrityAlarmKind.authorChainGap);
    return table.workspaceId.equals(workspaceId) &
        sameAuthor &
        table.reason.isIn(reasons) &
        ((table.releasedAt.isNull() & table.resolution.isNull()) |
            (table.resolution.equals(AlarmResolution.tookUpstream.code) &
                table.resolutionProjectedAt.isNull()));
  }

  /// The refusal reasons that escalate to this kind of accusation.
  ///
  /// An unknown reason code escalates to nothing: it cannot name a kind, and a
  /// store written by a newer build must not make a decision cover a row this
  /// build cannot classify.
  static List<String> _reasonCodesEscalatingTo(IntegrityAlarmKind kind) => [
        for (final reason in SyncRejectionReason.values)
          if (alarmForRejection(reason) == kind) reason.code,
      ];

  /// No refused change the accusation covers is still undecided.
  Expression<bool> _noUndecidedCoveredRow({
    required IntegrityAlarmKind kind,
    required String? authorMemberId,
    int? forkHeadSeq,
    int? forkClaimSeq,
    int? namedRowId,
  }) =>
      notExistsQuery(
        _db.select(_db.quarantinedOps)
          ..where((t) => _coveredRows(
                t,
                kind: kind,
                authorMemberId: authorMemberId,
                forkHeadSeq: forkHeadSeq,
                forkClaimSeq: forkClaimSeq,
                namedRowId: namedRowId,
              )),
      );

  /// Settle an accusation, if it is still the accusation that was answered and
  /// nothing it covers is left undecided.
  ///
  /// **The check and the write are one statement.** A refusal that arrives
  /// while the answer is being recorded is not covered by that answer: the
  /// check sees it and the accusation stands, or the refusal's own re-raise
  /// re-opens it. Either way the accusation is not closed over something the
  /// User was never shown.
  ///
  /// The occurrence count is the other half of the same guard: a re-raise
  /// behind the answer's back means the accusation has grown since the User
  /// was asked, and their answer was about the smaller one.
  Future<void> _settleWhenNothingUndecided({
    required IntegrityAlarmRow alarm,
    required IntegrityAlarmKind kind,
    required AlarmResolution resolution,
    required DateTime now,
    int? forkHeadSeq,
    bool requireStanding = true,
  }) async {
    // The position the accused claimant holds, read here so the settlement
    // asks about exactly the rows the snapshot stamped — one definition, two
    // questions.
    final forkClaimSeq = kind == IntegrityAlarmKind.authorChainFork
        ? await _forkClaimSeq(alarm)
        : null;
    await (_db.update(_db.integrityAlarms)
          ..where((row) =>
              row.id.equals(alarm.id) &
              (requireStanding ? row.resolvedAt.isNull() : const Constant(true)) &
              row.occurrenceCount.equals(alarm.occurrenceCount) &
              _noUndecidedCoveredRow(
                kind: kind,
                authorMemberId: alarm.authorMemberId,
                forkHeadSeq: forkHeadSeq,
                forkClaimSeq: forkClaimSeq,
                namedRowId: alarm.quarantineOpRowId,
              )))
        .write(IntegrityAlarmsCompanion(
      resolution: Value(resolution.code),
      resolutionDecidedAt: Value(now),
      resolvedAt: Value(now),
    ));
  }

  /// The accusation with this row id, if it is still there.
  Future<IntegrityAlarmRow?> _alarmRow(int id) =>
      (_db.select(_db.integrityAlarms)..where((row) => row.id.equals(id)))
          .getSingleOrNull();

  /// The standing accusation of this kind against this author, if there is one.
  Future<IntegrityAlarmRow?> _standingAlarm(
    IntegrityAlarmKind kind,
    String? authorMemberId,
  ) =>
      (_db.select(_db.integrityAlarms)
            ..where((row) =>
                row.workspaceId.equals(workspaceId) &
                row.kind.equals(kind.code) &
                row.resolvedAt.isNull() &
                (authorMemberId == null
                    ? row.authorMemberId.isNull()
                    : row.authorMemberId.equals(authorMemberId))))
          .getSingleOrNull();

  /// Settle the author's gap alarm with a fork's decision, once no unreleased,
  /// undecided gap row is left for that author.
  ///
  /// The gap alarm stands because a refused change of that author is still
  /// waiting; once the fork's decision has stamped every one of those rows the
  /// wait is over, and the alarm goes with it. **Undecided** is what counts: a
  /// row the user has already answered is not a reason to keep asking.
  ///
  /// Only a standing alarm is stamped. One that no longer stands has nothing
  /// left to settle, and a decision written on it would be a claim about an
  /// accusation that has already been answered by the world.
  Future<void> _settleGapAlarmOf(
    IntegrityAlarmRow fork,
    AlarmResolution resolution,
    DateTime now,
  ) async {
    final author = fork.authorMemberId;
    if (author == null) return;
    final gap = await _standingAlarm(IntegrityAlarmKind.authorChainGap, author);
    if (gap == null) return;
    // A row taken upstream that has not reached the domain store is still
    // work: rejecting the fork does not answer it.
    if (await _hasUnprojectedTakeUpstream(author)) return;
    await _settleWhenNothingUndecided(
      alarm: gap,
      kind: IntegrityAlarmKind.authorChainGap,
      resolution: resolution,
      now: now,
    );
  }

  Future<int> _cursor() async {
    final row = await (_db.select(_db.syncCursors)
          ..where((r) => r.workspaceId.equals(workspaceId)))
        .getSingleOrNull();
    return row?.lastSeq ?? 0;
  }

  /// Record that a rebuild from the op log is owed, on this Workspace's cursor
  /// row. Touches only the marker, never the cursor.
  Future<void> _requireRebuild() async {
    await _db.into(_db.syncCursors).insert(
          SyncCursorsCompanion.insert(
            workspaceId: workspaceId,
            lastSeq: 0,
            rebuildRequiredAt: Value(_now()),
          ),
          onConflict: DoUpdate(
            (_) => SyncCursorsCompanion(rebuildRequiredAt: Value(_now())),
          ),
        );
  }

  /// When a rebuild became owed, or null when none is.
  Future<DateTime?> _rebuildRequiredSince() async {
    final row = await (_db.select(_db.syncCursors)
          ..where((r) => r.workspaceId.equals(workspaceId)))
        .getSingleOrNull();
    return row?.rebuildRequiredAt;
  }

  /// Clear the marker [raisedAt] read before the rebuild. The equality guard
  /// leaves a marker raised again while the rebuild ran. Drift keeps a
  /// `DateTime` as ISO-8601 text, so the column keeps milliseconds: two raises
  /// inside the same millisecond are not told apart, and nothing raises the
  /// marker during a rebuild today.
  Future<void> _clearRebuildRequirement(DateTime raisedAt) async {
    await (_db.update(_db.syncCursors)
          ..where((r) =>
              r.workspaceId.equals(workspaceId) &
              r.rebuildRequiredAt.equals(raisedAt)))
        .write(const SyncCursorsCompanion(rebuildRequiredAt: Value(null)));
  }

  Future<void> _saveCursor(int seq) async {
    await _db.into(_db.syncCursors).insertOnConflictUpdate(
          SyncCursorsCompanion.insert(workspaceId: workspaceId, lastSeq: seq),
        );
  }

  /// Rewind the pull cursor so the next [pull] replays the whole log.
  ///
  /// Replay is not a special mode: a bootstrap *is* a pull from zero, and an
  /// already-populated device replaying is how the idempotence of reduction is
  /// checked. Nothing is cleared — re-applying an op whose HLC equals the
  /// stored one is a no-op, and tombstones cannot un-tombstone.
  Future<void> resetCursorForReplay() async {
    await (_db.update(_db.syncCursors)
          ..where((row) => row.workspaceId.equals(workspaceId)))
        .write(const SyncCursorsCompanion(lastSeq: Value(0)));
  }

  /// Stamped on pull completion, independent of flush state (see [SyncHealth]).
  Future<void> _stampPullCompleted() async {
    await _db.into(_db.syncCursors).insertOnConflictUpdate(
          SyncCursorsCompanion.insert(
            workspaceId: workspaceId,
            lastSeq: await _cursor(),
            lastSyncCompletedAt: Value(_now()),
          ),
        );
  }

  // --- Health ----------------------------------------------------------------

  /// SQL behind both [health] and [watchSyncHealth], so the one-shot and the
  /// stream cannot report different numbers.
  ///
  /// The two counts that ask the User for something — `actionable_alarm_count`
  /// and `reportable_quarantine_count` — also skip the rows the User has
  /// already answered (`resolution IS NULL`). A decided condition is still
  /// *unresolved*: it happened, and the User should still be told it happened.
  /// It is just no longer something to be asked about, so it does not drive
  /// the indicator. `unresolved_alarm_count` and `quarantine_count` keep
  /// counting every row.
  ///
  /// The two class-filtered counts inline their code lists rather than binding
  /// them, and the lists are **generated from the classification itself**
  /// (`sync_condition_class.dart`) rather than written out here: a hand-written
  /// `IN (…)` beside an enum is a second copy of the decision, free to drift the
  /// first time a kind is added. The interpolated values are our own enum codes,
  /// never anything a server or a user supplied.
  static final String _healthSql = '''
SELECT
  (SELECT COUNT(*) FROM outbox
    WHERE workspace_id = ? AND sent_at IS NULL
      AND (author_member_id = ? OR carried_over_at IS NULL)) AS pending_op_count,
  (SELECT COUNT(*) FROM quarantined_ops
    WHERE workspace_id = ? AND released_at IS NULL) AS quarantine_count,
  (SELECT COUNT(*) FROM quarantined_ops
    WHERE workspace_id = ? AND released_at IS NULL
      AND reason NOT IN (${_sqlCodeList(transientRefusalCodes)})
      AND resolution IS NULL)
    AS reportable_quarantine_count,
  (SELECT COUNT(*) FROM integrity_alarms
    WHERE workspace_id = ? AND resolved_at IS NULL) AS unresolved_alarm_count,
  (SELECT COUNT(*) FROM integrity_alarms
    WHERE workspace_id = ? AND resolved_at IS NULL
      AND kind IN (${_sqlCodeList(actionableAlarmCodes)})
      AND resolution IS NULL)
    AS actionable_alarm_count,
  (SELECT group_concat(DISTINCT kind) FROM integrity_alarms
    WHERE workspace_id = ? AND resolved_at IS NULL) AS alarm_kinds,
  (SELECT last_sync_completed_at FROM sync_cursors
    WHERE workspace_id = ?) AS last_synced_at
''';

  /// Enum codes as a SQL literal list. They are `[a-z_]` identifiers declared in
  /// this repo's own source; the assertion says so out loud rather than trusting
  /// a reader to check.
  static String _sqlCodeList(List<String> codes) {
    assert(
      codes.every((code) => RegExp(r'^[a-z0-9_]+$').hasMatch(code)),
      'a condition code that is not a bare identifier cannot be inlined',
    );
    // An empty class would inline as `IN ()` / `NOT IN ()`, which SQLite rejects
    // outright — and there is no literal that is right for both callers, since
    // an empty class means "match nothing" under `IN` and "match everything"
    // under `NOT IN`. It cannot happen: both lists are derived from exhaustive
    // switches over non-empty enums. Say so at the point of construction rather
    // than let the health query fail later as a syntax error, or — worse — hand
    // one of the two callers a silently wrong count.
    if (codes.isEmpty) {
      throw StateError('a condition class with no codes cannot be inlined');
    }
    return codes.map((code) => "'$code'").join(', ');
  }

  Selectable<QueryRow> _healthQuery() => _db.customSelect(
        _healthSql,
        variables: [
          Variable<String>(workspaceId),
          // The member id the pending count is scoped by: this device's own
          // key's unsent rows, plus any former key's unsent row that has not
          // been carried over yet. A former key's row stops being pending the
          // moment its write has been authored again under this key.
          Variable<String>(identity.memberId),
          Variable<String>(workspaceId),
          Variable<String>(workspaceId),
          Variable<String>(workspaceId),
          Variable<String>(workspaceId),
          Variable<String>(workspaceId),
          Variable<String>(workspaceId),
        ],
        readsFrom: {
          _db.outbox,
          _db.quarantinedOps,
          _db.integrityAlarms,
          _db.syncCursors,
        },
      );

  static SyncHealth _readHealth(QueryRow row) {
    final kinds = row.read<String?>('alarm_kinds');
    return SyncHealth(
      pendingOpCount: row.read<int>('pending_op_count'),
      quarantineCount: row.read<int>('quarantine_count'),
      reportableQuarantineCount: row.read<int>('reportable_quarantine_count'),
      unresolvedAlarmCount: row.read<int>('unresolved_alarm_count'),
      actionableAlarmCount: row.read<int>('actionable_alarm_count'),
      alarmKinds: kinds == null || kinds.isEmpty ? const <String>{} : kinds.split(',').toSet(),
      lastSyncedAt: row.read<DateTime?>('last_synced_at'),
    );
  }

  Future<SyncHealth> health() async => _readHealth(await _healthQuery().getSingle());

  Stream<SyncHealth> watchSyncHealth() =>
      _healthQuery().watchSingle().map(_readHealth);

  // --- Quarantine and alarm surface ------------------------------------------

  /// Every refused envelope this device holds, oldest first.
  ///
  /// Released rows are included by default: a reorder that healed is still
  /// something the user gets to look at, and hiding it would make the
  /// distinction between "healed" and "never happened" invisible.
  Future<List<QuarantineRow>> quarantined({bool includeReleased = true}) =>
      _quarantineQuery(includeReleased: includeReleased).get();

  /// The same rows, live — what the sync-health screen renders.
  ///
  /// The sibling of [watchIntegrityAlarms], and released rows are included for
  /// the same reason [quarantined] includes them: a reorder that healed is what
  /// separates "withheld and still missing" from "arrived out of order", and the
  /// screen marks it re-admitted rather than hiding it.
  Stream<List<QuarantineRow>> watchQuarantined() => _quarantineQuery().watch();

  Selectable<QuarantineRow> _quarantineQuery({bool includeReleased = true}) =>
      _db.select(_db.quarantinedOps)
        ..where((row) => includeReleased
            ? row.workspaceId.equals(workspaceId)
            : row.workspaceId.equals(workspaceId) & row.releasedAt.isNull())
        ..orderBy([(row) => OrderingTerm(expression: row.id)]);

  /// The still-unreleased refused rows whose change the log has since applied.
  ///
  /// A refusal the log has since applied has nothing left to decide — the
  /// change is in, the refusal stamp is gone, and no later rebuild checks a
  /// decision about it (see [resolveRefusedItem]). The row stays: it is the
  /// evidence that the change arrived out of order. What goes is the offer.
  /// A released row offers no decision whatever the log says, so it is not read.
  ///
  /// The join is on the transport `seq`, which a server that hands the same
  /// `seq` out twice repeats, and the bytes are compared here rather than in
  /// the query: one op's application is never read as another's.
  Stream<Set<int>> watchAppliedRefusalRowIds() {
    final query = _db.select(_db.quarantinedOps).join([
      innerJoin(
        _db.opLog,
        _db.opLog.seq.equalsExp(_db.quarantinedOps.seq) &
            _db.opLog.workspaceId.equalsExp(_db.quarantinedOps.workspaceId),
      ),
    ])
      ..where(_db.quarantinedOps.workspaceId.equals(workspaceId) &
          _db.quarantinedOps.releasedAt.isNull() &
          _db.opLog.appliedAt.isNotNull());
    return query.watch().map((rows) {
      final ids = <int>{};
      for (final row in rows) {
        final refusal = row.readTable(_db.quarantinedOps);
        final op = row.readTable(_db.opLog);
        if (sameBytes(refusal.envelope, op.envelope)) ids.add(refusal.id);
      }
      return ids;
    });
  }

  /// The released refusals whose change lost its place in the log to other
  /// bytes, so it was never applied and never can be.
  ///
  /// Holding other bytes means the log has a row at the refusal's transport
  /// `seq` or at its author's chain position, and none at that position with
  /// the refused bytes: the same change served twice is logged once.
  ///
  /// Selects ids only, never envelopes. It reads `quarantined_ops` alone for
  /// updates: the place is taken before the row is released, so the release
  /// re-runs it and log writes do not.
  Stream<Set<int>> watchDisplacedRefusalRowIds() => _db
      .customSelect(
        'SELECT q.id AS id FROM quarantined_ops q '
        'WHERE q.workspace_id = ?1 AND q.released_at IS NOT NULL '
        'AND NOT EXISTS (SELECT 1 FROM op_log o '
        'WHERE o.workspace_id = q.workspace_id '
        'AND o.author_member_id = q.author_member_id '
        'AND o.author_seq = q.author_seq AND o.envelope = q.envelope) '
        'AND (EXISTS (SELECT 1 FROM op_log o '
        'WHERE o.workspace_id = q.workspace_id AND o.seq = q.seq) '
        'OR EXISTS (SELECT 1 FROM op_log o '
        'WHERE o.workspace_id = q.workspace_id '
        'AND o.author_member_id = q.author_member_id '
        'AND o.author_seq = q.author_seq))',
        variables: [Variable<String>(workspaceId)],
        readsFrom: {_db.quarantinedOps},
      )
      .watch()
      .map((rows) => {for (final row in rows) row.read<int>('id')});

  /// Watchable so the UI can surface "something arrived that we refused" rather
  /// than swallowing it. Counts what still stands refused.
  Stream<int> watchQuarantineCount() => (_db.selectOnly(_db.quarantinedOps)
        ..addColumns([_db.quarantinedOps.id.count()])
        ..where(_db.quarantinedOps.workspaceId.equals(workspaceId) &
            _db.quarantinedOps.releasedAt.isNull()))
      .map((row) => row.read(_db.quarantinedOps.id.count()) ?? 0)
      .watchSingle();

  /// Every accusation this device has recorded, oldest first — including
  /// resolved ones, which are the record that a reorder healed rather than a
  /// drop having never happened.
  Future<List<IntegrityAlarmRow>> integrityAlarms() => _alarmQuery().get();

  /// The surfacing seam #553's sync indicator consumes. This slice ships the
  /// stream and no widget.
  Stream<List<IntegrityAlarmRow>> watchIntegrityAlarms() => _alarmQuery().watch();

  Selectable<IntegrityAlarmRow> _alarmQuery() => _db.select(_db.integrityAlarms)
    ..where((row) => row.workspaceId.equals(workspaceId))
    ..orderBy([(row) => OrderingTerm(expression: row.id)]);

  /// Every envelope this device authored, in author order — the replay source
  /// for the idempotency test and #551's chain-verification substrate.
  ///
  /// **This Member's envelopes.** A device that enrolled again under a new key
  /// holds the former key's envelopes too, and they are another Member's
  /// history: mixing the two would hand a verifier a chain that never existed.
  Future<List<Uint8List>> authoredEnvelopes() async {
    final rows = await (_db.select(_db.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(identity.memberId))
          ..orderBy([(row) => OrderingTerm(expression: row.authorSeq)]))
        .get();
    return [for (final row in rows) row.envelope];
  }
}

String _hex(Uint8List bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
