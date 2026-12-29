/// What "sync starts at enrolment" is, in code: one closure, two callers.
///
/// [SyncLifecycle.activate] is both the post-enrolment hook and the
/// on-activation resume, because the acceptance criteria demand both. An
/// interrupted initial upload must complete on the *next sync*, including after a
/// process death — and the member credential is memory-only by design
/// (`SyncStack`'s docstring: it is minted by a proof-of-possession exchange and
/// held in memory only), so "the next sync" on a relaunched device begins by
/// re-minting that credential. There is therefore no separate resume path to
/// keep in step with the enrolment path; there is one path, called twice.
///
/// A plain class, every dependency injected, so the closure the harness drives is
/// the closure production runs — the same discipline `SyncStack` and
/// `SignalListener` are built under. `providers/sync_lifecycle_provider.dart` is
/// the only production caller.
///
/// ## The order is load-bearing
///
/// 1. **Derive enrolment state from the store, no network.** `notEnrolled` or
///    `foundingIncomplete` and nothing happens beyond *settling capture silent*:
///    an un-enrolled device keeps working fully offline and authors nothing, and
///    a half-founded one must not walk or attach either — its log is not the log
///    its next ceremony will continue. The settle is a decision, not an absence
///    of one: the seam buffers from construction, so "author nothing" has to be
///    *said*, or its buffer grows for the session.
/// 2. **Bind capture, from the local reads alone.** From here new domain writes
///    author ops. Moved ahead of every network step on purpose: the seam buffers
///    each write made since construction, and binding drains that buffer, so the
///    decision must not wait on the proof-of-possession round trip below. The
///    preferences client `bind` takes is built locally — the member transport
///    propagates per factory call, so one built before the attach tolerates none
///    existing yet.
/// 3. **Re-attach the member transport if absent** (the relaunch case), by
///    proof-of-possession over the *stored* keys. Nothing is persisted: a
///    per-launch PoP is self-refreshing and leaves no credential at rest. This is
///    also the recovery from `SignalListenerState.authParked`. It sits inside the
///    same `try` as step 4, so an offline relaunch's failure to mint a credential
///    returns `syncFailed` — capture already bound, writes queuing — rather than
///    escaping unclassified and leaving the whole session silent.
/// 4. **Sync both Workspace clients.** Pull-before-authoring narrows to the
///    initial upload's diff skip: a device that *walked* before pulling would
///    re-author a store the log already holds. DAO ops authored between bind and
///    this pull are already reality, and correct — they queue and post. A failure
///    here stops the activation — the next one retries — and specifically leaves
///    the marker alone. The preferences client is re-fetched from the factory
///    *after* the attach, so it carries the member transport the pre-attach one
///    could not.
/// 5. **Initial upload, if the marker is unset.** On a completed pass the marker
///    is set with the report. A transport failure mid-walk propagates, the marker
///    stays unset, and the next activation resumes through the diff skip. A
///    sign-out stops the walk and leaves the marker unset too. The walk sends only
///    rows that exist, so before the marker is set, deletions made under the
///    device node id since enrolment are sent. With the
///    marker set, the signed-out upload authors what the device wrote under its own
///    node id since that pass completed — creates, edits and deletes — and then
///    the unsent Capture upload sends the Captures no op ever created (#1597).
/// 6. **Start the signal listeners and the debounced outbox flusher.** Without
///    step 6 a DAO-authored op would sit in the outbox until the next cold start,
///    and "sync starts at enrolment" would name a one-shot upload rather than
///    sync. This is the minimal ongoing loop; app-lifecycle and connectivity
///    refinement can follow without changing the shape.
///
/// **Refusals do not hold the marker open.** An entity `capture()` refused (#573)
/// is a permanent data anomaly, not retryable transport state, so retrying it for
/// ever would mean never setting the marker on a store that contains one. It is
/// counted in the report the marker row carries. A refused *removal* since
/// enrolment is the exception and leaves the marker unset: the walk never sends
/// removals, and the marker's cut-off would be later than this one.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:drift/drift.dart';

import '../database/gtd_database.dart';
import 'collection_codecs.dart' show vaultOnlyCollections;
import 'domain_op_capture.dart';
import 'host/change.dart';
import 'host/hosted_capture.dart' show readClockIdentity;
import 'host/sync_host_service.dart';
import 'enrolment_state.dart';
import 'ids.dart';
import 'initial_upload.dart';
import 'initial_upload_plan.dart';
import 'reducer.dart';
import 'signal_listener.dart';
import 'signed_out_upload.dart';
import 'sync_client.dart';
import 'sync_database.dart';
import 'sync_stack.dart';
import 'sync_transport.dart';
import 'unsent_capture_upload.dart';

/// How long after an authored op the outbox is flushed.
///
/// Not configurable: it trades one round trip against a few seconds of latency
/// on a queue that is already durable, and neither side of that trade is a
/// deployment concern. Long enough that a burst of DAO writes — a clarify pass
/// touching several entities — leaves as one POST rather than one per write;
/// short enough that a user who writes something and closes the app has it on
/// the server.
const Duration outboxFlushDebounce = Duration(seconds: 3);

/// The per-account initial-upload marker, over the sync store.
///
/// A row means "a pass completed for this account". Absence is the retry
/// condition, which is why nothing here writes a partial row.
class InitialUploadMarkerStore {
  InitialUploadMarkerStore(this._db);

  final SyncDatabase _db;

  Future<InitialUploadStateRow?> read(String userId) =>
      (_db.select(_db.initialUploadState)
            ..where((row) => row.userId.equals(userId)))
          .getSingleOrNull();

  Future<bool> isComplete(String userId) async => await read(userId) != null;

  /// Record a completed pass. Upsert rather than insert: a device that walks
  /// again — because the marker was cleared, or because a later slice asks it to
  /// — records the newer pass rather than throwing on its own history.
  Future<void> markComplete({
    required String userId,
    required int completedAtUtcMs,
    required InitialUploadReport report,
  }) =>
      _db.into(_db.initialUploadState).insertOnConflictUpdate(
            InitialUploadStateCompanion.insert(
              userId: userId,
              completedAtUtcMs: completedAtUtcMs,
              lastReportJson: Value(jsonEncode(report.toJson())),
            ),
          );
}

/// Where an activation got to. Returned so a caller — and a test — can assert
/// what happened without reading four stores to infer it.
enum SyncActivation {
  /// Step 1 said no: nothing was attached, bound, synced or authored.
  notEnrolled,

  /// Step 1 said the ceremony is unfinished. Same non-effect, different cause.
  foundingIncomplete,

  /// The member transport could not be attached (step 3) or the first sync
  /// failed (step 4) — offline launch, most likely. Capture is *already* bound,
  /// so an offline device queues its writes correctly; the marker is untouched,
  /// and nothing is listening. This is what turns an offline enrolled relaunch
  /// into correct queue-and-retry instead of a full-session silent drop.
  syncFailed,

  /// Step 5 did not finish, so the marker is **unset** and the next activation
  /// resumes through the diff skip. The listeners still start: they are what
  /// makes the retry happen, and a device left un-subscribed because its upload
  /// failed would retry only at the next cold start.
  ///
  /// The failure is not swallowed — the absent marker is the durable evidence,
  /// and this value is how a caller learns of it without reading the store.
  uploadIncomplete,

  /// A [SyncLifecycle.deactivate] landed while the sequence was mid-await — a
  /// sign-out during the proof-of-possession round trip, most likely. Everything
  /// after that point is abandoned: nothing is bound, uploaded or subscribed for
  /// an account nobody is signed into any more.
  deactivated,

  /// The whole sequence ran. Says nothing about whether the upload authored
  /// anything: a completed marker means it had nothing to do.
  active,
}

class SyncLifecycle {
  SyncLifecycle({
    required SyncStack stack,
    required GtdDatabase domain,
    required WorkspaceRoutingOpCapture capture,
    SyncHostService? host,
    SyncTransport? signalTransport,
    Timer Function(Duration, void Function())? timerFactory,
    Future<void> Function(Duration)? listenerDelay,
    Duration flushDebounce = outboxFlushDebounce,
    String Function() mintTagId = initialUploadRandomTagId,
    Future<void> Function()? onActivationFinished,
  })  : _stack = stack,
        _domain = domain,
        _capture = capture,
        _host = host,
        _signalTransport = signalTransport,
        _timerFactory = timerFactory ?? Timer.new,
        _listenerDelay = listenerDelay,
        _flushDebounce = flushDebounce,
        _mintTagId = mintTagId,
        _onActivationFinished = onActivationFinished,
        _markers = InitialUploadMarkerStore(stack.database),
        _registry = CollectionRegistry(stack.database);

  final SyncStack _stack;
  final GtdDatabase _domain;
  final WorkspaceRoutingOpCapture _capture;

  /// The sync host, when the device has one. The lifecycle tells it whether local
  /// writes are stamped with the member id (enrolled) or the device node id.
  final SyncHostService? _host;

  /// The transport the signal sockets are opened over. Null means "the member
  /// transport this device minted", which is what production wants; the harness
  /// hands in its own link so faults are injectable.
  final SyncTransport? _signalTransport;

  final Timer Function(Duration, void Function()) _timerFactory;
  final Future<void> Function(Duration)? _listenerDelay;
  final Duration _flushDebounce;
  final String Function() _mintTagId;

  /// What the caller wants done once an activation has finished.
  ///
  /// The lifecycle knows nothing about *what* it is: it runs the closure and
  /// forgets it. That keeps the ordering rule — "after the activation" — here,
  /// where the activation is, and leaves the meaning to the caller.
  final Future<void> Function()? _onActivationFinished;

  final InitialUploadMarkerStore _markers;
  final CollectionRegistry _registry;

  final List<SignalListener> _listeners = <SignalListener>[];
  Timer? _pendingFlush;

  /// Single-flight. Two activations can be asked for at once — the enrolment
  /// outcome and the eager provider watch are independent callers — and the
  /// second one has nothing to add: it would re-derive the same state, re-bind
  /// the same clients and walk a store the first is already walking.
  Future<SyncActivation>? _inFlight;

  /// Bumped by [deactivate], and re-read after every await in [_activate].
  ///
  /// Single-flight collapses concurrent *activations*; it says nothing about a
  /// deactivation that lands mid-sequence, and `sync_lifecycle_provider.dart`
  /// starts an activation un-awaited and then disposes on the next sign-out — so
  /// an ordinary sign-out during step 2's network round trip would otherwise let
  /// the abandoned activation bind the process-wide capture seam to the previous
  /// account's clients and open sockets `deactivate` has already stopped tracking.
  int _generation = 0;

  final Completer<void> _firstSyncSettled = Completer<void>();

  /// Completes the first time step 4 succeeds — the spine's "the initial pull is
  /// in" signal.
  ///
  /// No consumer today. Convergence fixups that used to be armed on it are the
  /// `DomainReconciler`'s passes, which hang off *every* pull's tail rather than
  /// off the first one, so they cover a duplicate that arrives on day ten as well
  /// as one that was waiting at sign-in.
  Future<void> get firstSyncSettled => _firstSyncSettled.future;

  /// Run the sequence. Safe to call repeatedly: every step is idempotent, and
  /// concurrent calls collapse onto the one in flight.
  Future<SyncActivation> activate() {
    final running = _inFlight;
    if (running != null) return running;
    final started = _activateAndFinish();
    _inFlight = started;
    return started.whenComplete(() => _inFlight = null);
  }

  /// The sequence, then the caller's after-activation work.
  ///
  /// The hook runs for every outcome but [SyncActivation.deactivated]: an
  /// abandoned activation belongs to an account nobody is signed into any more,
  /// and the hook would write into it. Every other outcome — including a
  /// failed sync and an incomplete upload — is a state the *device* is in, and
  /// the hook is about the device rather than about the sync.
  ///
  /// The activation result is the caller's answer and is not affected by it:
  /// a device that could not do its after-activation work is still a device
  /// that activated.
  Future<SyncActivation> _activateAndFinish() async {
    final result = await _activate();
    if (result == SyncActivation.deactivated) return result;
    await _runActivationFinished();
    return result;
  }

  /// The caller's after-activation work, logged and swallowed.
  ///
  /// Swallowed on purpose: the activation has already happened, and a failure
  /// here must not turn a started sync into a failed one. Logged rather than
  /// ignored, so a device that repeatedly cannot finish is diagnosable.
  Future<void> _runActivationFinished() async {
    final hook = _onActivationFinished;
    if (hook == null) return;
    try {
      await hook();
    } on Object catch (error, stackTrace) {
      developer.log(
        'the after-activation work failed',
        name: 'jeeves.sync.lifecycle',
        level: 900, // WARNING
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<SyncActivation> _activate() async {
    final generation = _generation;
    bool deactivated() => generation != _generation;

    final status = await _stack.readEnrolmentStatus();
    // Nothing is written or bound yet, so an attempt abandoned during the read
    // owns nothing: it must not run the enrolment-decision clear or unbind
    // against whichever account is signed in by now.
    if (deactivated()) return SyncActivation.deactivated;
    switch (status.state) {
      case EnrolmentState.notEnrolled:
        await _host?.setEnrolledMember(null);
        _capture.unbind();
        return SyncActivation.notEnrolled;
      case EnrolmentState.foundingIncomplete:
        await _host?.setEnrolledMember(null);
        _capture.unbind();
        return SyncActivation.foundingIncomplete;
      case EnrolmentState.enrolled:
        break;
    }

    // Bind capture before any network, from the local reads alone: the enrolment
    // decision is what disposes of the buffered ops, and it must not wait on the
    // proof-of-possession round trip below. `workspaceClientFactory` builds the
    // preferences client locally — the member transport propagates per-call, so
    // one built before the attach tolerates none existing yet. `onOpAuthored` is
    // armed *through* bind, before it drains, so a buffered op schedules the
    // debounced flush rather than sitting in the outbox until the next write.
    final gtdClient = _stack.defaultClient;
    // Persisted before the bind, so a write on the first turn of the next cold
    // start is stamped with the member id too.
    await _host?.setEnrolledMember(_stack.identity.memberIdHex);
    // A sign-out that landed during the write above has already cleared the
    // member id; leave it cleared rather than binding a dead session. Clear
    // only our own id: a newer account may have stored its own since.
    if (deactivated()) {
      await _host?.clearEnrolledMemberIfEquals(_stack.identity.memberIdHex);
      return SyncActivation.deactivated;
    }
    final preferencesClientForBind = await _stack
        .workspaceClientFactory(userPreferencesWorkspaceId(_stack.userId));
    if (deactivated()) {
      await _host?.clearEnrolledMemberIfEquals(_stack.identity.memberIdHex);
      return SyncActivation.deactivated;
    }
    await _capture.bind(
      gtdClient: gtdClient,
      preferencesClient: preferencesClientForBind,
      onOpAuthored: _scheduleOutboxFlush,
    );
    if (deactivated()) return SyncActivation.deactivated;

    // The PoP is now inside the try: an offline enrolled relaunch throws here,
    // and that must classify as `syncFailed` (capture is already bound; writes
    // queue) rather than escape unclassified and leave the session silent.
    late final SyncClient preferencesClient;
    try {
      await _attachMemberTransportIfAbsent();
      // A sign-out that landed while the PoP was parked stops here rather than
      // syncing the old account's log. A bare `return` inside the try is not a
      // throw, so it bypasses the `syncFailed` catch. Capture is already settled
      // silent by `deactivate`'s `unbind`, so no re-bind is needed.
      if (deactivated()) return SyncActivation.deactivated;
      // Re-fetch after the attach: the client built for bind was constructed
      // before the member transport existed, so its own `sync()` would have no
      // transport. The factory memoises and propagates the credential per-call,
      // so this returns the same client now carrying it.
      preferencesClient = await _stack
          .workspaceClientFactory(userPreferencesWorkspaceId(_stack.userId));
      await gtdClient.sync();
      await preferencesClient.sync();
      // The former key's unsent writes, if this device was set up again under a
      // new one. They are authored again under this key, at their own original
      // clocks, and sent; the flush that sends them is what settles the alarm
      // the re-enrolment answered.
      //
      // **After the first sync, not before.** The sync is what tells this
      // device what the server holds, and the carry-over is what answers it.
      await _carryOverFormerKeys(gtdClient);
      await _carryOverFormerKeys(preferencesClient);
    } on Object {
      // Offline launch, most likely. Capture stays bound — writes queue — and
      // the marker stays untouched, so the next activation resumes.
      return SyncActivation.syncFailed;
    }
    if (deactivated()) return SyncActivation.deactivated;
    if (!_firstSyncSettled.isCompleted) _firstSyncSettled.complete();

    // The launch resume of a key rotation stranded by a crash between its flush and
    // its publish (#617). The credential is minted (step 3) and the rotate is
    // materialised — the step-4 pull applied it and raised the floor — so this
    // re-publishes the persisted wrap set and remembers the key. Guarded: a resume
    // that cannot finish now leaves its record for the next pull or the next
    // ceremony, and must not turn a healthy activation into a failure.
    try {
      await _stack.enrolment.resumePendingRotations();
    } on Object catch (error, stackTrace) {
      // Left durable; the pull-tail trigger retries it. Off `syncFailures` on
      // purpose — a healthy activation is not a sync failure — but logged, so a
      // resume that keeps failing (a server persistently refusing the replay) is
      // diagnosable rather than merely silent-and-durable.
      developer.log(
        'launch resume of a pending key rotation failed; left durable for retry',
        name: 'jeeves.sync.rotation_resume',
        level: 900, // WARNING
        error: error,
        stackTrace: stackTrace,
      );
    }
    // Re-read the generation: the resume above is an await like any other, and a
    // sign-out that landed during it must stop the abandoned activation here rather
    // than let it run the initial upload through the previous account's clients.
    if (deactivated()) return SyncActivation.deactivated;

    var uploaded = true;
    try {
      await _uploadWhatTheLogLacks(
        gtdClient: gtdClient,
        preferencesClient: preferencesClient,
        deactivated: deactivated,
      );
    } on Object {
      // `runInitialUpload` propagates a transport failure on purpose — hiding it
      // would leave the user believing the server holds ops it has never seen —
      // and the marker stays unset, which is the durable record. What must not
      // happen is the device ending up un-subscribed because of it.
      uploaded = false;
    }
    if (deactivated()) return SyncActivation.deactivated;
    await _startListeners(gtdClient, preferencesClient);
    if (deactivated()) {
      // Sign-out landed while the sockets were opening. The sign-out already
      // cleared the member id and unbound capture; a newer account may own
      // both now, so dispose only the listeners this attempt just started.
      await _disposeListeners();
      return SyncActivation.deactivated;
    }
    return uploaded ? SyncActivation.active : SyncActivation.uploadIncomplete;
  }

  /// Author this Workspace's former-key writes again under this key, and send
  /// them.
  ///
  /// Nothing to do on a device that has never changed keys: the carry-over
  /// finds no former key's rows and the flush is not asked for. The flush is
  /// asked for **only** when a former key's row was dealt with, so an ordinary
  /// activation does not post anything it would not otherwise post.
  ///
  /// **The flush is asked for even when there was nothing to upload.** A
  /// former key that left only control or prune ops has no write to carry
  /// over, but the alarm it left behind is settled by the upload that follows
  /// — and there is no upload, so the settlement would wait for a later flush
  /// that nothing asks for.
  Future<void> _carryOverFormerKeys(SyncClient client) async {
    if (await client.carryOverWritesOfFormerKeys() > 0) {
      await client.flushOutbox();
    }
  }

  /// Stop listening and stop authoring — sign-out, or provider disposal.
  ///
  /// The marker is deliberately left alone: it records what this device did for
  /// an account, and signing out does not un-author it.
  ///
  /// It does not wait on an activation in flight — that one may be blocked on a
  /// network round trip, and a sign-out cannot hang on the server it is signing
  /// out of. It invalidates it instead: [_generation] is what makes the abandoned
  /// sequence stop at its next step rather than finish binding and subscribing.
  Future<void> deactivate() async {
    _generation++;
    _pendingFlush?.cancel();
    _pendingFlush = null;
    _capture
      ..onOpAuthored = null
      ..unbind();
    try {
      await _host?.setEnrolledMember(null);
    } on Object {
      // A store that is already closing has nothing to clear.
    }
    await _disposeListeners();
  }

  Future<void> _disposeListeners() async {
    final listeners = [..._listeners];
    _listeners.clear();
    for (final listener in listeners) {
      await listener.dispose();
    }
  }

  // --- step 2 ---------------------------------------------------------------

  /// Mint a member credential from the stored keys, unless one is already in
  /// hand.
  ///
  /// Deliberately here and not in `enrolment.dart`: a fresh ceremony already
  /// takes one as step 5, and what is missing is the *relaunch* case, which is a
  /// lifecycle concern rather than an enrolment one. The preferences client picks
  /// the transport up through `SyncStack`'s factory, which attaches on every
  /// call — see its own comment for why that cannot move into construction.
  Future<void> _attachMemberTransportIfAbsent() async {
    if (_stack.defaultClient.isEnrolled) return;
    final identity = _stack.identity;
    final nonce =
        await _stack.userTransport.requestMemberChallenge(identity.memberId);
    _stack.defaultClient.useMemberTransport(
      await _stack.userTransport.completeMemberChallenge(
        memberId: identity.memberId,
        nonce: nonce,
        signature: await identity.signTransportChallenge(nonce),
      ),
    );
  }

  // --- step 5 ---------------------------------------------------------------

  Future<void> _uploadWhatTheLogLacks({
    required SyncClient gtdClient,
    required SyncClient preferencesClient,
    required bool Function() deactivated,
  }) async {
    final marker = await _markers.read(_stack.userId);
    if (marker != null) {
      await _uploadSignedOutChanges(
        gtdClient: gtdClient,
        preferencesClient: preferencesClient,
        afterUtcMs: marker.completedAtUtcMs,
        deactivated: deactivated,
      );
      await _uploadUnsentCaptures(
          gtdClient: gtdClient, deactivated: deactivated);
      return;
    }

    Future<Map<String, Map<String, Object?>>> readReduced(String collection) =>
        _registry.register(collection).readAll();

    final plan = await buildInitialUploadPlan(
      readLegacyRows: _readDomainRows,
      userId: _stack.userId,
      preferencesWorkspaceId: preferencesClient.workspaceId,
      mintTagId: _mintTagId,
      spineLabelTagsByName: await readSpineLabelTags(readReduced),
    );
    final report = await runInitialUpload(
      plan: plan,
      gtdClient: gtdClient,
      preferencesClient: preferencesClient,
      readReducedCollection: readReduced,
      readDeviceStampedEntityIds: _host?.entityIdsStampedByDevice,
      readEffectiveTombstone: _host == null
          ? null
          : (collection, entityId) async =>
              (await _host.mergedEntity(collection, entityId)).tombstone,
      deviceNodeId: (await readClockIdentity(_domain)).deviceNodeId,
      isCancelled: deactivated,
    );
    final everyRemovalTaken = await _uploadRemovalsSinceEnrolment(
      gtdClient: gtdClient,
      preferencesClient: preferencesClient,
      deactivated: deactivated,
    );
    // The marker's time is the cut-off for signed-out changes, so writing it
    // after a sign-out would hide the changes made since.
    // A refused removal is older than that cut-off would be, so only an unset
    // marker gets it sent again.
    if (deactivated() || !everyRemovalTaken) return;
    await _markers.markComplete(
      userId: _stack.userId,
      completedAtUtcMs: _stack.nowMs(),
      report: report,
    );
  }

  /// What the device deleted since it joined the account, before the initial
  /// upload completed. A pass stopped by a sign-out may already have sent a row
  /// that was deleted while signed out, and the resumed walk sends only rows
  /// that exist. Deletions from before enrolment stay off the log.
  ///
  /// False when a removal was refused.
  Future<bool> _uploadRemovalsSinceEnrolment({
    required SyncClient gtdClient,
    required SyncClient preferencesClient,
    required bool Function() deactivated,
  }) async {
    if (_host == null || deactivated()) return true;
    final enrolledAtUtcMs = await gtdClient.firstAuthoredAtUtcMs();
    if (enrolledAtUtcMs == null) return true;
    final report = await _uploadSignedOutChanges(
      gtdClient: gtdClient,
      preferencesClient: preferencesClient,
      afterUtcMs: enrolledAtUtcMs,
      removalsOnly: true,
      deactivated: deactivated,
    );
    return report == null || report.refusedEntityCount == 0;
  }

  /// What the device wrote while nobody was signed in, after [afterUtcMs]. With
  /// [removalsOnly], only what it deleted, with the fields that identify the row.
  ///
  /// A preference is uploaded only when it is the account's own: its key derives
  /// to the entity id the account's preferences Workspace holds. A setting
  /// carried into the account at sign-in is the account's own, and reaches the
  /// account's other devices; a row stored under the signed-out `'local'` id
  /// names an entity that Workspace does not hold, and stays off the log.
  /// Every other collection goes to the default Workspace, as it always has.
  Future<SignedOutUploadReport?> _uploadSignedOutChanges({
    required SyncClient gtdClient,
    required SyncClient preferencesClient,
    required int afterUtcMs,
    required bool Function() deactivated,
    bool removalsOnly = false,
  }) async {
    final host = _host;
    if (host == null) return null;
    Future<List<Change>> readChanges() async {
      final changes = await host.visibleChangesStampedByDeviceAfter(
        afterUtcMs,
        excludedCollections: vaultOnlyCollections,
      );
      if (!removalsOnly) return changes;
      return [
        for (final change in changes)
          if (change.tombstone != null)
            Change(
              collection: change.collection,
              entityId: change.entityId,
              // The fields at the removal's own clock travel inside it.
              fields: {
                for (final field in change.fields.entries)
                  if (field.value.hlc == change.tombstone)
                    field.key: field.value,
              },
              tombstone: change.tombstone,
            ),
      ];
    }

    final report = await runSignedOutUpload(
      readChanges: readChanges,
      mintClock: host.clockForMember(_stack.identity.memberIdHex).send,
      gtdClient: gtdClient,
      preferencesClient: preferencesClient,
      userId: _stack.userId,
      isCancelled: deactivated,
    );
    if (report.authoredOpCount > 0 && !deactivated()) _scheduleOutboxFlush();
    return report;
  }

  /// Captures no op ever created, after this account's initial upload. Without
  /// the marker there is nothing to do here: the initial upload walks every
  /// Capture.
  ///
  /// It authors through [gtdClient] and not the capture seam, which
  /// [deactivate] unbinds, so it has to ask [deactivated] itself.
  Future<void> _uploadUnsentCaptures({
    required SyncClient gtdClient,
    required bool Function() deactivated,
  }) async {
    final host = _host;
    if (host == null || deactivated()) return;
    var foundAny = false;
    try {
      await runUnsentCaptureUpload(
        readUnsentCaptures: () async {
          final captures = await host.unsentCaptures(userId: _stack.userId);
          foundAny = captures.isNotEmpty;
          return captures;
        },
        mintClock: host.clockForMember(_stack.identity.memberIdHex).send,
        gtdClient: gtdClient,
        isCancelled: deactivated,
      );
    } finally {
      // A pass that throws partway has still queued the Captures before it.
      if (foundAny && !deactivated()) _scheduleOutboxFlush();
    }
  }

  /// Unfiltered on purpose (#582's rule): a row stranded at `user_id = 'local'`,
  /// or under a previous account's id, has to reach the plan. The transform
  /// stamps the enrolled account at authoring.
  Future<List<Map<String, Object?>>> _readDomainRows(String table) async {
    final rows = await _domain.customSelect('SELECT * FROM $table').get();
    return [for (final row in rows) Map<String, Object?>.of(row.data)];
  }

  // --- step 6 ---------------------------------------------------------------

  Future<void> _startListeners(
    SyncClient gtdClient,
    SyncClient preferencesClient,
  ) async {
    if (_listeners.isNotEmpty) return;
    // One listener per Workspace, because one socket is per Workspace: a poke on
    // the default Workspace's signal says nothing about the preferences log.
    //
    // Recorded only once *both* are up, because `_listeners` being non-empty is
    // what makes this a no-op next time: retaining a listener whose `start()`
    // threw would spend the retry the header's step 6 promises on a socket that
    // never opened, for the life of this instance.
    final started = <SignalListener>[];
    try {
      for (final client in [gtdClient, preferencesClient]) {
        final listener = SignalListener(
          client: client,
          transport: _signalTransport ?? client.transport,
          delay: _listenerDelay,
          // The pull-tail resume of a stranded rotation (#617), scoped to this
          // listener's own Workspace so a poke on one log does not drive a publish
          // on the other. Guarded inside the listener, so a transient resume failure
          // never registers as a pull failure.
          onSyncComplete: () => _stack.enrolment
              .resumePendingRotations(workspaceId: client.workspaceId),
        );
        await listener.start();
        started.add(listener);
      }
    } on Object {
      for (final listener in started) {
        await listener.dispose();
      }
      rethrow;
    }
    _listeners.addAll(started);
  }

  /// Debounced, and re-armed rather than extended: the first authored op of a
  /// burst decides when the POST goes out, so a steady stream of writes cannot
  /// postpone the flush indefinitely.
  void _scheduleOutboxFlush() {
    if (_pendingFlush?.isActive ?? false) return;
    _pendingFlush = _timerFactory(_flushDebounce, () {
      _pendingFlush = null;
      unawaited(_flushOutboxes());
    });
  }

  Future<void> _flushOutboxes() async {
    if (!_capture.isBound) return;
    try {
      await _stack.defaultClient.flushOutbox();
      final preferencesClient = await _stack
          .workspaceClientFactory(userPreferencesWorkspaceId(_stack.userId));
      await preferencesClient.flushOutbox();
    } on Object {
      // The outbox is durable by contract, so a failed flush is a retry the next
      // authored op or the next poke-driven sync makes. Rethrowing here would
      // land in a timer callback with nobody to catch it.
    }
  }

  /// Flush now rather than on the debounce — what a test uses instead of waiting
  /// out a timer, and what an app-lifecycle "going to background" hook calls when
  /// one lands.
  Future<void> flushOutboxNow() async {
    _pendingFlush?.cancel();
    _pendingFlush = null;
    await _flushOutboxes();
  }
}
