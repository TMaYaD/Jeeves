/// One simulated phone, assembled the way production assembles one.
///
/// Where [SimDevice] hand-builds its clients so the convergence suites can reach
/// inside them, this builds a real [SyncStack] over the harness's platform
/// doubles — the store, the key store, the User transport and the clock — and
/// nothing else. Everything between is production code: identity, HLC, the two
/// Workspace clients, the memoising factory *including* its member-transport
/// propagation, the projector attachment, and `EnrolmentService`.
///
/// That matters for #591 specifically. The whole slice is about a device that is
/// **not yet enrolled** and later becomes enrolled, and the propagation of a
/// member credential from the default Workspace's client onto the preferences
/// one is exactly the wiring a `SimDevice` cannot exercise (it hands every client
/// the same omnipresent [DeviceLink] up front).
///
/// Enrolment is deliberately *not* run at construction: [enrolAsFirstDevice] and
/// [enrolWithPassphrase] are separate steps, so a test can write domain rows into
/// a genuinely un-enrolled device first.
library;

import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/device_re_enrolment.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/enrolment.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/hosted_capture.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/sync_client.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_lifecycle.dart';
import 'package:jeeves/sync/sync_stack.dart';
import 'package:jeeves/sync/pending_rotation_store.dart';
import 'package:jeeves/sync/sync_transport.dart';
import 'package:jeeves/sync/workspace_key_store.dart';

import 'fake_sync_server.dart';
import 'sim_device.dart';

/// Builds a hosted phone's sync host, so a test can put a subclass of the
/// production one in its place to interrupt or fail a read.
typedef SyncHostFactory = SyncHostService Function({
  required SyncDatabase sync,
  required GtdDatabase domain,
  required HlcClock clock,
});

/// What [StackPhone.addAccount] builds.
class SecondAccount {
  SecondAccount(this.stack, this.link, this.lifecycle);

  final SyncStack stack;
  final DeviceLink link;
  final SyncLifecycle lifecycle;
}

class StackPhone {
  StackPhone._({
    required this.label,
    required this.stack,
    required this.domain,
    required this.capture,
    required this.link,
    required this.userTransport,
    required this.keyStore,
    required this.workspaceKeys,
    required this.pendingRotations,
    required this.syncStore,
    required this.storeDirectory,
    required this.clock,
    required this.lifecycle,
    this.host,
    this.hostedCapture,
    this.deviceClock,
  });

  /// Build the phone. Un-enrolled: no keys, no pinned Root, no member credential.
  ///
  /// [userTransport] lets a test wrap [link] in a decorator so a fault is
  /// injected into the *production* path rather than described in a comment.
  /// [fileBacked] gives the sync store a real file so [relaunch] can prove that
  /// what survives a process death is what the store held.
  static Future<StackPhone> create({
    required String label,
    required String userId,
    required FakeSyncServer server,
    required FakeClock clock,
    UserTransport Function(DeviceLink)? userTransport,
    PendingRotationStore Function(PendingRotationStore)? pendingRotationStore,
    bool fileBacked = false,
    bool hosted = false,
    SyncHostFactory hostFactory = SyncHostService.new,
    InMemoryWorkspaceKeyStore? keyStoreForWorkspaces,
  }) async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final storeDirectory =
        fileBacked ? Directory.systemTemp.createTempSync('jeeves-stack-phone-') : null;
    final syncStore = SyncDatabase(
      storeDirectory == null
          ? NativeDatabase.memory()
          : NativeDatabase(File('${storeDirectory.path}/sync.sqlite')),
    );
    final keyStore = InMemoryDeviceKeyStore();
    // Held by the phone, not minted per assembly: the production store is the
    // platform keychain, which survives a process death, so [relaunch] must hand
    // the fresh stack the same instance or every relaunch test would read its
    // `aead_v1` history as a delivery gap instead of decrypting it.
    final workspaceKeys = keyStoreForWorkspaces ?? InMemoryWorkspaceKeyStore();
    // Held by the phone for the same reason `workspaceKeys` is: the production store
    // is the platform keychain, which survives a process death, so [relaunch] must
    // hand the fresh stack the same instance — otherwise the record that the resume
    // must survive the crash to publish would vanish on the very crash under test.
    // Wrapped once and kept, exactly as [userTransport] is: the decorator *is* the
    // injected fault, and a relaunch is a process death, not an unwrapping.
    final pendingRotations =
        pendingRotationStore?.call(InMemoryPendingRotationStore()) ??
            InMemoryPendingRotationStore();
    final link = DeviceLink(server.connectAsUser(userId));
    // The capture seam exists before the store it writes through, and is bound to
    // nothing: this is the pre-enrolment state a real process starts in.
    final capture = WorkspaceRoutingOpCapture();
    // With [hosted] the domain store is wired the way production wires it: writes
    // stage into the outbox and the sync host drains them, handing each merged
    // change to [capture] — which is then only the op-log bridge.
    final deviceClock = hosted
        ? HlcClock(memberIdHex: '0' * 32, nowMs: () => clock.nowMs)
        : null;
    final hostedCapture =
        hosted ? HostedDomainOpCapture(clock: deviceClock!) : null;
    final domain = GtdDatabase(NativeDatabase.memory(),
        opCapture: hostedCapture ?? capture);
    final host = hosted
        ? (hostFactory(sync: syncStore, domain: domain, clock: deviceClock!)
          ..localChangeListener = capture.onLocalChanges)
        : null;
    if (host != null) {
      // A change the bridge will never author is handed back to the host, so
      // its clock can be taken back under the device node id.
      capture.onChangesLeftUnauthored = host.restampUnauthoredClocksAsDevice;
      // A change the bridge has authored, or had refused for good, is settled:
      // the host forgets that it still needs an op.
      capture.onChangeAuthoredOrRefused = host.forgetUnauthored;
      await host.start();
      hostedCapture!.attach(host);
    }
    // Decorated once and kept: the wrapper is the injected fault, and a relaunch
    // is a process death, not an unwrapping.
    final decorated = userTransport?.call(link) ?? link;
    return StackPhone._(
      label: label,
      stack: await _assemble(
        userId: userId,
        syncStore: syncStore,
        keyStore: keyStore,
        workspaceKeys: workspaceKeys,
        pendingRotations: pendingRotations,
        userTransport: decorated,
        domain: domain,
        clock: clock,
        host: host,
      ),
      domain: domain,
      capture: capture,
      host: host,
      hostedCapture: hostedCapture,
      link: link,
      userTransport: decorated,
      keyStore: keyStore,
      workspaceKeys: workspaceKeys,
      pendingRotations: pendingRotations,
      syncStore: syncStore,
      storeDirectory: storeDirectory,
      clock: clock,
      lifecycle: null,
      deviceClock: deviceClock,
    );
  }

  static Future<SyncStack> _assemble({
    required String userId,
    required SyncDatabase syncStore,
    required DeviceKeyStore keyStore,
    required WorkspaceKeyStore workspaceKeys,
    required PendingRotationStore pendingRotations,
    required UserTransport userTransport,
    required GtdDatabase domain,
    required FakeClock clock,
    SyncHostService? host,
  }) =>
      // Assembled exactly as `syncStackProvider` assembles it, with the platform
      // parts swapped for the harness's. Both KDF arguments so the floor check
      // still runs on the production path, at a cost a test suite can afford.
      SyncStack.assemble(
        userId: userId,
        database: syncStore,
        keyStore: keyStore,
        userTransport: userTransport,
        domain: domain,
        host: host,
        nowMs: () => clock.nowMs,
        // The platform keychain is unreachable in a unit test; the phone-held
        // in-memory store is the same swap `sim_device` makes, so a plaintext_v1
        // capture's key lookup returns "no key" instead of throwing on the
        // missing channel — and a relaunch reuses it, as a keychain would.
        workspaceKeys: workspaceKeys,
        pendingRotations: pendingRotations,
        kdfParameters: harnessKdfParameters,
        kdfFloor: harnessKdfParameters,
      );

  final String label;
  final GtdDatabase domain;

  /// The op-log bridge. Replaced by [relaunchAfterKillWhileSignedIn] and by
  /// [relaunchAfterKill], because a process that starts over builds a fresh one
  /// — bound to nothing, and undecided until the app decides.
  WorkspaceRoutingOpCapture capture;

  /// The sync host and the capture binding that feeds it, when built `hosted`.
  ///
  /// Replaced by [relaunchAfterKill]: a process that starts over builds a fresh
  /// host over the same stores.
  SyncHostService? host;
  final HostedDomainOpCapture? hostedCapture;

  /// The device's one clock, when built `hosted`: the HLC state the host, the
  /// domain capture and the op-log client all mint from.
  ///
  /// Held by the phone so a relaunch can build a fresh host over the *same*
  /// clock state — a new clock would restart the counter and mint a
  /// `(wall_ms, counter)` a clock already issued.
  final HlcClock? deviceClock;
  final DeviceLink link;

  /// The transport the stack is assembled over: [link] itself, or the decorator a
  /// test wrapped it in. Reused across [relaunch] so an injected fault survives a
  /// process death the way a real server-side fault would.
  final UserTransport userTransport;

  final InMemoryDeviceKeyStore keyStore;

  /// The epoch-key store, playing the platform keychain: it outlives [relaunch].
  final InMemoryWorkspaceKeyStore workspaceKeys;

  /// The pending-rotation store, on the same keychain tier: it outlives [relaunch]
  /// too, which is what lets a rotation stranded before its process death be
  /// resumed after it.
  ///
  /// Typed as the abstract store rather than the in-memory one so a test can wrap it
  /// in a decorator ([create]'s `pendingRotationStore`) and make a keychain write
  /// fail during a resume pass — the AC-5 fault, injected into the production path.
  final PendingRotationStore pendingRotations;
  final Directory? storeDirectory;
  final FakeClock clock;

  SyncStack stack;
  SyncDatabase syncStore;
  SyncLifecycle? lifecycle;

  Future<SyncClient> get preferencesClient =>
      stack.workspaceClientFactory(userPreferencesWorkspaceId(stack.userId));

  Future<EnrolmentOutcome> enrolAsFirstDevice({String? passphrase}) =>
      stack.enrolment.enrolFirstDevice(passphrase: passphrase);

  Future<EnrolmentOutcome> enrolWithPassphrase(String passphrase) =>
      stack.enrolment.enrolWithPassphrase(passphrase);

  /// Build (once) and run the lifecycle — what the app does at launch and after
  /// an enrolment completes.
  ///
  /// The signal listeners run over the harness's timer wheel so no test waits on
  /// a real backoff. [signalTransport] replaces [link] as the socket side only —
  /// what a test wraps to make subscribing itself fail.
  /// [onActivationFinished] is the production lifecycle's after-activation hook:
  /// what production does once an activation has finished, run here so a test
  /// can prove it.
  Future<SyncActivation> activate({
    Duration flushDebounce = const Duration(seconds: 3),
    String Function()? mintTagId,
    SyncTransport? signalTransport,
    Future<void> Function()? onActivationFinished,
  }) {
    final existing = lifecycle ??= SyncLifecycle(
      stack: stack,
      domain: domain,
      capture: capture,
      host: host,
      signalTransport: signalTransport ?? link,
      timerFactory: link.timers.create,
      listenerDelay: link.timers.delay,
      flushDebounce: flushDebounce,
      mintTagId: mintTagId ?? initialUploadTagIdSequence(label),
      onActivationFinished: onActivationFinished,
    );
    return existing.activate();
  }

  /// A second account signed in on this same device, as a user switch does it:
  /// a new stack and lifecycle over this phone's one sync store, key stores,
  /// domain store, host and capture seam, with its own link to the server.
  ///
  /// Not enrolled — the caller enrols it through the returned stack, as with
  /// the phone's own account.
  Future<SecondAccount> addAccount({
    required String userId,
    required FakeSyncServer server,
    Duration flushDebounce = const Duration(seconds: 3),
  }) async {
    final secondLink = DeviceLink(server.connectAsUser(userId));
    final secondStack = await _assemble(
      userId: userId,
      syncStore: syncStore,
      keyStore: keyStore,
      workspaceKeys: workspaceKeys,
      pendingRotations: pendingRotations,
      userTransport: secondLink,
      domain: domain,
      clock: clock,
      host: host,
    );
    final secondLifecycle = SyncLifecycle(
      stack: secondStack,
      domain: domain,
      capture: capture,
      host: host,
      signalTransport: secondLink,
      timerFactory: secondLink.timers.create,
      listenerDelay: secondLink.timers.delay,
      flushDebounce: flushDebounce,
      mintTagId: initialUploadTagIdSequence('$label-$userId'),
    );
    return SecondAccount(secondStack, secondLink, secondLifecycle);
  }

  /// Process death: drop the lifecycle, close the sync store and reopen it over
  /// the same file, then assemble a fresh stack from the key store — which is
  /// what a relaunch does. No member credential survives, by design.
  Future<void> relaunch() async {
    final directory = storeDirectory;
    if (directory == null) {
      throw StateError('a memory-backed phone has no file to reopen');
    }
    await lifecycle?.deactivate();
    lifecycle = null;
    await syncStore.close();
    syncStore = SyncDatabase(NativeDatabase(File('${directory.path}/sync.sqlite')));
    stack = await _assemble(
      userId: stack.userId,
      syncStore: syncStore,
      keyStore: keyStore,
      workspaceKeys: workspaceKeys,
      pendingRotations: pendingRotations,
      userTransport: userTransport,
      domain: domain,
      clock: clock,
      host: host,
    );
  }

  /// What a process killed while signed in leaves for its next launch: no
  /// lifecycle, a fresh undecided bridge, and the member id still stored.
  Future<void> relaunchAfterKillWhileSignedIn() async {
    final memberIdHex = stack.identity.memberIdHex;
    await lifecycle?.deactivate(); // stops the sockets a dead process would not hold
    lifecycle = null;
    capture = WorkspaceRoutingOpCapture();
    host!.localChangeListener = capture.onLocalChanges;
    // The fresh bridge reports to the same host the dead process left behind.
    capture.onChangesLeftUnauthored = host!.restampUnauthoredClocksAsDevice;
    capture.onChangeAuthoredOrRefused = host!.forgetUnauthored;
    await host!.setEnrolledMember(memberIdHex);
  }

  /// A process killed while signed in, then launched again: a fresh undecided
  /// bridge and a fresh host over the same stores. The old bridge is dropped
  /// without being drained, and the stored member id is left as it was.
  ///
  /// Not [relaunchAfterKillWhileSignedIn]: that one keeps the host the dead
  /// process left behind, and this one replaces it — a process that starts over
  /// builds its own host, over the same stores and the same clock state.
  Future<void> relaunchAfterKill() async {
    final memberIdHex = stack.identity.memberIdHex;
    // A dead process hands nothing back: cut the old bridge off from the host
    // before `deactivate()` unbinds it, or its buffer would be re-stamped.
    capture.onChangesLeftUnauthored = null;
    hostedCapture!.detach();
    await lifecycle?.deactivate(); // stops the sockets a dead process would not hold
    lifecycle = null;
    capture = WorkspaceRoutingOpCapture();
    final fresh = SyncHostService(sync: syncStore, domain: domain, clock: deviceClock!)
      ..localChangeListener = capture.onLocalChanges;
    capture.onChangesLeftUnauthored = fresh.restampUnauthoredClocksAsDevice;
    capture.onChangeAuthoredOrRefused = fresh.forgetUnauthored;
    await fresh.setEnrolledMember(memberIdHex); // `deactivate()` cleared it
    await fresh.start();
    hostedCapture!.attach(fresh);
    host = fresh;
    stack = await _assemble(
      userId: stack.userId,
      syncStore: syncStore,
      keyStore: keyStore,
      workspaceKeys: workspaceKeys,
      pendingRotations: pendingRotations,
      userTransport: userTransport,
      domain: domain,
      clock: clock,
      host: fresh,
    );
  }

  /// Set this phone up again under a new key, the way the sync-health screen
  /// does.
  ///
  /// **The lifecycle is stopped first and the stack is rebuilt after**, because
  /// the stack holds the identity and the identity is what changes. The rebuild
  /// happens whatever the outcome: after a failure the key store still holds
  /// the old key, so the rebuilt stack is the same Member it was, and the
  /// phone is usable again.
  ///
  /// [commitKeyStore] is where the commit is written, when a test needs it to
  /// be somewhere other than the phone's own store — to fail, for one. The
  /// phone's own store is still what the stack is rebuilt from, so the device
  /// is still the Member its own store says it is.
  Future<void> reEnrol(
    String passphrase, {
    DeviceKeyStore? commitKeyStore,
  }) async {
    await lifecycle?.deactivate();
    try {
      await reEnrolDevice(
        current: stack,
        passphrase: passphrase,
        keyStore: commitKeyStore ?? keyStore,
        assembleWith: (stagingKeyStore) => _assemble(
          userId: stack.userId,
          syncStore: syncStore,
          keyStore: stagingKeyStore,
          workspaceKeys: workspaceKeys,
          pendingRotations: pendingRotations,
          userTransport: userTransport,
          domain: domain,
          clock: clock,
          host: host,
        ),
      );
    } finally {
      lifecycle = null;
      stack = await _assemble(
        userId: stack.userId,
        syncStore: syncStore,
        keyStore: keyStore,
        workspaceKeys: workspaceKeys,
        pendingRotations: pendingRotations,
        userTransport: userTransport,
        domain: domain,
        clock: clock,
        host: host,
      );
    }
  }

  void goOffline() {
    link.online = false;
    link.dropSignals();
  }

  void goOnline() => link.online = true;

  Future<void> close() async {
    await lifecycle?.deactivate();
    await domain.close();
    await syncStore.close();
    storeDirectory?.deleteSync(recursive: true);
  }
}

/// Deterministic Tag ids for a minted ADR-0025 Label, so a plan built twice on
/// one device mints the same id and two devices cannot collide.
///
/// Production mints a random UUIDv4 (`ids.dart`: only junctions and preferences
/// get deterministic ids); a test needs the id to be predictable to assert on it.
String Function() initialUploadTagIdSequence(String label) {
  var next = 0;
  return () {
    next++;
    // A canonical UUID shape, because `capture()` refuses a non-canonical entity
    // id at the author's own call site (#573).
    final tail = next.toString().padLeft(12, '0');
    final head = label.codeUnits.first.toRadixString(16).padLeft(8, '0');
    return '$head-0000-4000-8000-$tail';
  };
}
