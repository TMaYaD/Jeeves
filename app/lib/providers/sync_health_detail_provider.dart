/// The rows behind the sync-health screen, folded across both Workspaces.
///
/// It **derives no status.** The indicator reads `syncStatusProvider` and nothing
/// else, so this provider cannot become a second opinion about whether sync is
/// healthy — it only says what happened, and the one adapter licensed to source
/// sync state stays the one adapter (docs/ARCHITECTURE.md § the two-stage
/// boundary).
///
/// The fold itself is `syncHealthConditionsFor`, a pure function over the two
/// tables' rows: this provider is the subscription plumbing and nothing more, so
/// the mapping the screen depends on is testable without a live Drift `watch()`
/// under a widget (docs/TESTING.md).
///
/// The other half of this file is the seam the other way: [syncAlarmResolverProvider]
/// carries the user's decision back to the row behind a condition.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jeeves/sync/sync_database.dart';

import '../sync/alarm_resolution.dart';
import '../sync/device_re_enrolment.dart';
import '../sync/outbox_refusals.dart';
import '../sync/sync_health_detail.dart';
import '../sync/sync_health_devices.dart';
import '../sync/sync_stack.dart';
import 'auth_provider.dart';
import 'database_provider.dart';
import 'device_names_provider.dart';
import 'folder_sync_provider.dart';
import 'sync_lifecycle_provider.dart';
import 'sync_stack_provider.dart';
import 'user_constants.dart';

/// Settles one condition: records the user's decision on the row behind it.
///
/// The one seam between the screen and the store. The screen decides *which*
/// decision the user made — it knows the kind and the row — and this function
/// carries it to the Workspace that holds the row. An accusation is settled on
/// the alarm; a refused change that stands on its own is settled on the change.
///
/// **Keeping ours is the one decision with work left to do.** On a rollback the
/// changes have to go back out, and the user should not have to wait for
/// something else to trigger the upload — so the flush is asked for here. On a
/// divergence this device's copy is already on the log and the flush is a
/// no-op, which is why the decision rather than the kind is what is asked
/// about.
typedef SyncAlarmResolver = Future<void> Function(
  SyncHealthCondition condition,
  AlarmResolution resolution,
);

/// Records the user's decision on the condition behind a row.
///
/// The stack and the lifecycle are read when the decision is made rather than
/// when the provider is built: a screen that is open but idle must not hold a
/// Workspace client, and a device with no account has no stack to ask.
final syncAlarmResolverProvider = Provider<SyncAlarmResolver>((ref) {
  return (condition, resolution) async {
    final stack = await ref.read(syncStackProvider.future);
    final client = await stack.workspaceClientFactory(condition.workspaceId);
    switch (condition.source) {
      case SyncConditionSource.standingCondition:
        await client.resolveAlarm(
          condition.rowId,
          resolution,
          // The accusation the User was shown, so one raised again since is
          // refused as a stale answer rather than answered by mistake.
          expectedOccurrenceCount: condition.occurrenceCount,
        );
      case SyncConditionSource.refusedItem:
        await client.resolveRefusedItem(condition.rowId, resolution);
    }
    if (resolution == AlarmResolution.keptOurs) {
      final lifecycle = await ref.read(syncLifecycleProvider.future);
      await lifecycle?.flushOutboxNow();
    }
  };
});

/// Sets this device up again under a new key, to settle a rollback alarm where
/// the server holds a position this device never wrote.
///
/// **The one resolution whose work is an enrolment rather than a note.** It
/// needs the passphrase, a second stack over a staging key store, and a fresh
/// key — none of which a client can do on its own. The screen asks for the
/// passphrase and hands it here; everything below the passphrase is this
/// provider's business.
typedef SyncDeviceReEnroller = Future<void> Function(String passphrase);

/// The seam the sync-health screen reaches the re-enrolment through.
///
/// The lifecycle is stopped first: two stacks over one store, one of them
/// still flushing under the old key, is the very collision the re-enrolment
/// is recovering from. The stack is rebuilt from the key store afterwards,
/// because the stack holds the identity and the identity has changed — and the
/// lifecycle watches the stack, so it is rebuilt and activated under whichever
/// key the store holds.
///
/// **One attempt at a time.** The re-enrolment writes the device's key store,
/// so two attempts at once would leave the last write standing and the other
/// identity registered on the server with no key to answer for it. The gate is
/// here rather than on the button, because the button belongs to a row and the
/// attempt belongs to the device: a second Workspace's row offers the same
/// choice, and a caller that is not the screen at all is covered too.
final syncDeviceReEnrolProvider = Provider<SyncDeviceReEnroller>((ref) {
  final gate = ReEnrolmentGate();
  return (passphrase) => gate.run(() async {
        final stack = await ref.read(syncStackProvider.future);
        final lifecycle = await ref.read(syncLifecycleProvider.future);
        await lifecycle?.deactivate();
        try {
          await reEnrolDevice(
            current: stack,
            passphrase: passphrase,
            keyStore: ref.read(deviceKeyStoreProvider),
            // The same wiring `syncStackProvider` builds, over the staging key
            // store instead of the device's own.
            assembleWith: (stagingKeyStore) async => SyncStack.assemble(
              userId: stack.userId,
              database: await ref.read(syncDatabaseProvider.future),
              keyStore: stagingKeyStore,
              userTransport: ref.read(userTransportProvider),
              domain: ref.read(databaseProvider),
              host: await ref.read(syncHostProvider.future),
              nowMs: () => DateTime.now().millisecondsSinceEpoch,
            ),
          );
        } finally {
          ref.invalidate(syncStackProvider);
        }
      });
});

/// The local changes the merge refused on this device, live.
final outboxRefusalsProvider =
    StreamProvider<List<RefusedItem>>((ref) async* {
  final database = await ref.watch(syncDatabaseProvider.future);
  yield* watchOutboxRefusals(database);
});

/// Those rows as conditions. No decision is offered: a decision is carried out
/// by a Workspace client, and these rows belong to no Workspace.
List<SyncHealthCondition> _outboxRefusalConditions(List<RefusedItem> rows) =>
    syncHealthConditionsFor(
      workspaceId: outboxRefusalScopeId,
      alarms: const [],
      refusals: rows,
      offerResolutions: false,
    );

final syncHealthDetailProvider =
    StreamProvider<List<SyncHealthCondition>>((ref) async* {
  final userId = ref.watch(currentUserIdProvider);
  if (userId == kLocalUserId) {
    // A signed-out device syncing through a folder shows the folder's own rows,
    // and every signed-out device the local changes it refused.
    final rows = ref.watch(folderPlatformProvider).isAvailable
        ? ref.watch(folderSyncRowsProvider).value
        : null;
    final localRefusals =
        ref.watch(outboxRefusalsProvider).value ?? const <RefusedItem>[];
    yield [
      if (rows != null)
        ...syncHealthConditionsFor(
          workspaceId: rows.folderId,
          alarms: rows.alarms,
          refusals: rows.refusals,
          offerResolutions: false,
          oversizeSkippedCount: rows.oversizeSkippedCount,
        ),
      ..._outboxRefusalConditions(localRefusals),
    ];
    return;
  }

  final controller = StreamController<List<SyncHealthCondition>>();
  final alarms = <String, List<IntegrityAlarmRow>>{};
  final refusals = <String, List<QuarantineRow>>{};
  /// The Workspace's applied-ID set, once its watch has answered. Absent until
  /// then: the refused rows wait for it, because the set decides whether a row
  /// offers a decision at all.
  final appliedRefusals = <String, Set<int>>{};

  /// The Workspace's displaced-ID set, waited for in the same way: it decides
  /// whether a released row reads as applied later.
  final displacedRefusals = <String, Set<int>>{};
  var localRefusals = const <RefusedItem>[];
  final subscriptions = <StreamSubscription<void>>[];

  // Registered **before the first `await`**. Riverpod does not cancel a
  // suspended async generator on dispose: the body resumes regardless, so a hook
  // registered after the awaits runs against a dead `ref` and throws
  // `UnmountedRefException` instead — leaving the subscriptions the body just
  // opened uncancelled and the controller unclosed. Live Drift watches per
  // Workspace, leaked on every open-and-close of a screen the user did not wait
  // for.
  ref.onDispose(() {
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
    controller.close();
  });

  // Checked after *every* await, not only the last: `ref` is unusable once the
  // element is gone, so a resumed body that reaches the next `ref.watch` throws
  // out of the generator rather than returning quietly.
  await ref.watch(syncLifecycleProvider.future);
  if (!ref.mounted) return;
  final stack = await ref.watch(syncStackProvider.future);
  if (!ref.mounted) return;

  void emit() {
    if (controller.isClosed) return;
    controller.add([
      for (final workspaceId in stack.workspaceIds)
        ...syncHealthConditionsFor(
          workspaceId: workspaceId,
          alarms: alarms[workspaceId] ?? const [],
          refusals: refusals[workspaceId] ?? const [],
          // Null until the Workspace's applied-ID and displaced-ID watches
          // have both answered: the refused rows are held until then, because
          // the sets decide whether a row offers a decision and whether it
          // reads as applied later. A Workspace with no refused rows has
          // nothing to hold, so it does not wait.
          appliedRefusalRowIds: appliedRefusals.containsKey(workspaceId) &&
                  displacedRefusals.containsKey(workspaceId)
              ? appliedRefusals[workspaceId]
              : (refusals[workspaceId] ?? const <QuarantineRow>[]).isEmpty
                  ? const <int>{}
                  : null,
          displacedRefusalRowIds:
              displacedRefusals[workspaceId] ?? const <int>{},
        ),
      ..._outboxRefusalConditions(localRefusals),
    ]);
  }

  void fail(Object error, StackTrace stackTrace) {
    if (!controller.isClosed) controller.addError(error, stackTrace);
  }

  for (final workspaceId in stack.workspaceIds) {
    final client = await stack.workspaceClientFactory(workspaceId);
    // The factory is awaited per Workspace, so dispose can land between two of
    // them: check again rather than open a watch nothing will ever close.
    if (!ref.mounted) return;
    subscriptions.add(client.watchIntegrityAlarms().listen(
      (rows) {
        alarms[workspaceId] = rows;
        emit();
      },
      onError: fail,
    ));
    // Listen to the refused rows before the applied ids: a release removes the
    // row's id, and the released row must arrive first.
    subscriptions.add(client.watchQuarantined().listen(
      (rows) {
        refusals[workspaceId] = rows;
        emit();
      },
      onError: fail,
    ));
    // The refused rows whose change the log has since applied. A row in that
    // set is still listed — it is the evidence that the change arrived out of
    // order — but it offers no decision: the change is in, and no later
    // rebuild would check a decision about it.
    subscriptions.add(client.watchAppliedRefusalRowIds().listen(
      (ids) {
        appliedRefusals[workspaceId] = ids;
        emit();
      },
      onError: fail,
    ));
    subscriptions.add(client.watchDisplacedRefusalRowIds().listen(
      (ids) {
        displacedRefusals[workspaceId] = ids;
        emit();
      },
      onError: fail,
    ));
  }

  // Read from the stack's own store rather than through
  // [outboxRefusalsProvider], so one dispose hook covers every watch here.
  subscriptions.add(watchOutboxRefusals(stack.database).listen(
    (rows) {
      localRefusals = rows;
      emit();
    },
    onError: fail,
  ));

  // Seeded for the same reason the status stream is: the watch streams emit on
  // change, so a screen opened over a settled store would sit in `AsyncLoading`
  // for ever.
  emit();
  yield* controller.stream;
});

/// The device behind each condition, for the screen to name.
///
/// **The names resolve when the conditions change and when the screen opens**,
/// and a rename that arrives while the screen is open shows the next time it
/// is opened. That is accepted rather than built around: the screen is read
/// rarely, and a live re-resolution would mean watching the preferences store
/// for every row.
///
/// A lookup that has not answered yet — or that failed — leaves the map
/// empty, and the screen falls back to today's sentence. **Every state is
/// true**: no id is shown while a name is being looked up, and none is shown
/// after the lookup has failed to find one.
final syncHealthConditionDevicesProvider =
    FutureProvider.autoDispose<Map<String, ConditionDevice>>((ref) async {
  // Read before the first `await`: the account and the resolver are both
  // needed for the lookup, and a screen opened by a signed-out device has
  // neither.
  final userId = ref.watch(currentUserIdProvider);
  final deviceNames = ref.watch(deviceNamesProvider);
  final conditions = await ref.watch(syncHealthDetailProvider.future);
  return conditionDevicesFor(
    deviceNames: deviceNames,
    userId: userId,
    conditions: conditions,
  );
});
