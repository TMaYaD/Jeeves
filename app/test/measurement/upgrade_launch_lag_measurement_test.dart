/// Measure how long a write waits on the first launch after an update, and
/// which step causes the wait.
///
/// **This is a measurement, not a test of behaviour.** It runs on purpose, on
/// the builder, and never in CI: `dart_test.yaml` skips the `measurement` tag,
/// so the suite this lives beside never sees it. It exists because "the app
/// feels slow after an update" is a report, not a measurement, and the fix
/// depends on which step is slow.
///
/// **What it measures, per launch.** The app's own start-up order (`main.dart`
/// watches the sync host, then the rebuild, then the two conversions, and
/// awaits none of them), over real store files, with a probe write every
/// 100 ms. For each probe the time from the call to the row being in the
/// store is recorded: that is the wait the user feels.
///
/// **What it prints.** One Markdown table per store size, with the median of
/// three runs per scenario, so the finding can be pasted onto the issue.
///
/// The builder is an x86 VM, not a phone: the numbers compare steps by ratio,
/// not by absolute phone time.
@TestOn('!browser')
@Tags(['measurement'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:drift_sqlite_async/drift_sqlite_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite_async/sqlite_async.dart' show SqliteDatabase;

import 'package:jeeves/database/domain_store.dart';
import 'package:jeeves/database/gtd_database.dart' hide Tags;
import 'package:jeeves/database/time_context_tag_conversion.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/tags_provider.dart' show labelTagTypeFoldProvider;
import 'package:jeeves/providers/time_context_provider.dart'
    show timeContextTagConversionProvider;
import 'package:jeeves/sync/domain_projector.dart';
import 'package:jeeves/sync/domain_reconciler.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/merge_core.dart';
import 'package:jeeves/sync/host/merge_state.dart';
import 'package:jeeves/sync/sync_database.dart';

import '../test_helpers.dart';

import 'store_profile.dart';

/// The store sizes the finding reports by default. A year of steady use is
/// about 2 000 Outcomes; 8 000 is the heavy tail, and seeding one takes the
/// builder over 40 minutes, so it is opt-in through
/// `JEEVES_MEASUREMENT_SIZES`.
const List<int> _defaultSizes = [500, 2000];

/// How many runs each scenario is measured over. The median is reported, so
/// one slow run does not decide the finding.
const int _defaultRunsPerScenario = 3;

/// How often a probe write is made while the launch does its work.
const Duration _probeInterval = Duration(milliseconds: 100);

/// How long the probes keep going after the work is over, so the wait after
/// the work is measured too.
const Duration _tailAfterWork = Duration(seconds: 1);

/// How long the clean-up waits for the probe loop to settle before it closes
/// the stores under it.
const Duration _probeSettleTimeout = Duration(seconds: 5);

/// The sizes to measure, overridable so a quick run can use one size.
///
/// `JEEVES_MEASUREMENT_SIZES=8000` measures the heavy tail; the default is
/// the two sizes that fit the tag's timeout.
List<int> _sizes() {
  final override = Platform.environment['JEEVES_MEASUREMENT_SIZES'];
  if (override == null || override.isEmpty) return _defaultSizes;
  return override
      .split(',')
      .map((part) => int.tryParse(part.trim()))
      .whereType<int>()
      .toList();
}

/// How many runs each scenario is measured over, overridable so the heavy-tail
/// size can be measured once when three runs would not fit the budget.
///
/// `JEEVES_MEASUREMENT_RUNS=1` measures one run instead of three.
int _runsPerScenario() {
  final override = Platform.environment['JEEVES_MEASUREMENT_RUNS'];
  final parsed = int.tryParse(override ?? '');
  if (parsed == null || parsed < 1) return _defaultRunsPerScenario;
  return parsed;
}

/// One measured launch.
class LaunchMetrics {
  const LaunchMetrics({
    required this.domainMigrationMs,
    required this.syncOpenMs,
    required this.reprojectionMs,
    required this.conversionsMs,
    required this.upgradeWorkMs,
    required this.firstWriteReadyMs,
    required this.firstWriteOwnWaitMs,
    required this.writeWaitsMs,
    required this.mergeStateEntities,
    required this.reprojectedEntityCount,
    required this.idleWriteWithDrainMs,
    required this.idleWriteWithoutDrainMs,
    required this.retypeMs,
    required this.foldMs,
    required this.timeContextConversionMs,
  });

  /// Until the domain store's migration finished.
  final int domainMigrationMs;

  /// Until the sync host was up (the op log's migration is inside it).
  final int syncOpenMs;

  /// Until the upgrade re-projection finished.
  final int reprojectionMs;

  /// How long the two conversions took, from the end of the re-projection.
  final int conversionsMs;

  /// Until every piece of the launch's work was done: the later of the sync
  /// host and the conversions.
  final int upgradeWorkMs;

  /// Until the first probe write was in the store.
  final int firstWriteReadyMs;

  /// The first probe write's own wait: the time from the call to the row
  /// being in the store, with the launch's work queued in front of it.
  ///
  /// This is the wait of that one write. [firstWriteReadyMs] is where the
  /// write landed on the launch's clock; this is how long the write itself
  /// took to get there.
  final int firstWriteOwnWaitMs;

  /// The wait of every probe write, in order.
  final List<int> writeWaitsMs;

  /// How many entities the merge state holds.
  final int mergeStateEntities;

  /// How many entities the re-projection projected.
  final int reprojectedEntityCount;

  /// The median wait of a write on an idle store, with the host attached.
  final int idleWriteWithDrainMs;

  /// The median wait of a write on an idle store, without the host's drain.
  final int idleWriteWithoutDrainMs;

  /// The retype of the retired `'label'` type, on its own.
  final int retypeMs;

  /// The fold of duplicate Tags, on its own.
  final int foldMs;

  /// The conversion of time-named context Tags, on its own.
  final int timeContextConversionMs;

  /// The worst wait during the work.
  int get maxWriteWaitMs => writeWaitsMs.isEmpty ? 0 : writeWaitsMs.reduce(max);

  /// The wait at the given percentile, over the sorted waits.
  int writeWaitAt(double percentile) {
    if (writeWaitsMs.isEmpty) return 0;
    final sorted = [...writeWaitsMs]..sort();
    final index = (percentile * (sorted.length - 1)).round();
    return sorted[index];
  }
}

int max(int a, int b) => a > b ? a : b;

/// The re-projection split into its three steps, on a copy of the store.
class RebuildBreakdown {
  const RebuildBreakdown({
    required this.reduceMs,
    required this.projectMs,
    required this.reconcileMs,
    required this.entityCount,
  });

  final int reduceMs;
  final int projectMs;
  final int reconcileMs;
  final int entityCount;
}

/// Measure one launch over the store files in [directory].
Future<LaunchMetrics> measureLaunch({
  required Directory directory,
  required List<String> probeOutcomeIds,
}) async {
  // **Every resource this measurement opens is released by the `finally`
  // below, whether the measurement finished or failed.** The caller
  // deletes the store files as soon as this returns, so a failure must
  // not leave a store open behind it, and the probe loop must not still
  // be writing into a store that is being closed under it.
  SqliteDatabase? domainFile;
  SyncDatabase? sync;
  GtdDatabase? openedDomain;
  Future<void>? probeFuture;
  // The probe loop's stop flag, out here so the `finally` can stop it.
  var probing = true;
  final container = ProviderContainer(overrides: [
    domainStoreProvider.overrideWith((ref) async {
      final opening = await openDomainStoreIn(directory.path);
      domainFile = opening.database;
      return opening;
    }),
    syncDatabaseProvider.overrideWith((ref) async {
      return sync = SyncDatabase(
        NativeDatabase(File(p.join(directory.path, 'jeeves_sync.sqlite'))),
      );
    }),
  ]);
  // **The store files are flushed to disk before the clock starts.** A copy
  // made a moment ago is still dirty in the operating system's cache, so the
  // launch's first `fsync` would write out the whole copy and the first
  // write would pay for it. A device's store files have been on disk since
  // the last run, so the measurement has to measure that.
  flushStoreFilesToDisk(directory);
  final t0 = DateTime.now();
  try {
    // The app's own start-up order (`main.dart`). None of it is awaited: the
    // first frame comes at once, and the work runs behind it.
    final hostFuture = container.read(syncHostProvider.future);
    final rebuildFuture = container.read(domainStoreRebuildProvider.future);
    final conversionFuture =
        container.read(timeContextTagConversionProvider.future);
    final foldFuture = container.read(labelTagTypeFoldProvider.future);

    // The moment each piece of work finished, taken from its own future.
    final hostDone = _settledAt(hostFuture);
    final rebuildDone = _settledAt(rebuildFuture);
    final conversionsDone = _settledAt(
      Future.wait([conversionFuture, foldFuture]),
    );
    // **The measurement's own background work.** Each of these is awaited
    // below, so its failure is the measurement's own failure. The handler
    // is there for the other case: a failure that arrives while the
    // measurement is already failing, which must not arrive as an
    // unhandled error and take the place of the failure that stopped it.
    _handleFailure(hostDone);
    _handleFailure(rebuildDone);
    _handleFailure(conversionsDone);

    // The domain store's own open, which carries the migration. The migration
    // runs on the first query, so the first query's own time is the migration's
    // time.
    final domain = container.read(databaseProvider);
    openedDomain = domain;
    final firstQuery = domain.customSelect('SELECT 1').getSingle();
    _handleFailure(firstQuery);

    // Probe writes, from the launch's first moment.
    final waits = <int>[];
    int? firstWriteReadyMs;
    var probe = 0;
    Future<void> probeLoop() async {
      while (probing) {
        final outcomeId = probeOutcomeIds[probe % probeOutcomeIds.length];
        final title = 'probe $probe';
        probe++;
        final calledAt = DateTime.now();
        final landed = await container
            .read(taskDetailNotifierProvider(outcomeId))
            .updateTitle(title);
        final wait = DateTime.now().difference(calledAt).inMilliseconds;
        if (!landed) {
          throw StateError('the probe write did not land on $outcomeId');
        }
        waits.add(wait);
        firstWriteReadyMs ??=
            DateTime.now().difference(t0).inMilliseconds;
        await Future.delayed(_probeInterval);
      }
    }

    final probes = probeLoop();
    // The probe loop's own failure must not become an unhandled async
    // error while the rest of the measurement is still running: it is
    // settled in the `finally` below, and the failure that matters is the
    // one that stopped the measurement. The error handler on the copy is
    // what marks the loop's failure as dealt with; the loop's own future
    // still fails where the measurement awaits it.
    probeFuture = probes.then<void>((_) {}, onError: (Object _) {});

    await firstQuery;
    final domainMigrationMs = DateTime.now().difference(t0).inMilliseconds;

    // **Each step's completion is stamped when its own future settles.** The
    // steps do not finish in the order they are awaited in, so a step that
    // settled early would otherwise be timed as if it had finished when the
    // observer got round to it.
    final hostDoneAt = await hostDone;
    final syncOpenMs = hostDoneAt.difference(t0).inMilliseconds;
    final projected = await rebuildFuture;
    final rebuildDoneAt = await rebuildDone;
    final reprojectionMs = rebuildDoneAt.difference(t0).inMilliseconds;
    // The conversions run after the re-projection, so their own time is what
    // they add to it.
    final conversionsDoneAt = await conversionsDone;
    final conversionsMs = conversionsDoneAt.difference(rebuildDoneAt).inMilliseconds;
    // **All the work is the last step to finish.** The sync host settles on its
    // own — it awaits the op log's store and `host.start()` — and the
    // re-projection returns early on a launch with no upgrade, so the host can
    // be the last thing to settle. "All the work" is therefore the later of the
    // host and the conversions, so the figure never sits below the host's own
    // open.
    final workDoneAt = hostDoneAt.isAfter(conversionsDoneAt)
        ? hostDoneAt
        : conversionsDoneAt;
    final upgradeWorkMs = workDoneAt.difference(t0).inMilliseconds;

    // The waits after the work is over.
    await Future.delayed(_tailAfterWork);
    probing = false;
    await probes;

    // **The write's own cost, on an idle store.** A write on this path waits for
    // the host's drain (the change is merged into merge state, projected and
    // reconciled before the write returns). Measured twice: once with the host
    // attached, and once with the capture detached, so the drain's share of the
    // wait is visible. What the launch's work adds on top of this is the queueing
    // the probe waits above.
    final idleWithDrain =
        await _timeIdleWrites(container, probeOutcomeIds, count: 5);

    // **What the two per-launch conversions cost on their own.** They run on
    // every launch, and the launch waits for them, so their own cost is what
    // separates "the conversions are slow" from "the conversions were waiting for
    // the first write".
    final db = container.read(databaseProvider);
    final retypeStop = Stopwatch()..start();
    await db.tagDao.retypeRetiredLabelTags();
    final retypeMs = retypeStop.elapsedMilliseconds;
    final foldStop = Stopwatch()..start();
    await db.tagDao.foldDuplicateTags();
    final foldMs = foldStop.elapsedMilliseconds;
    final conversionStop = Stopwatch()..start();
    await convertTimeNamedContextTags(db);
    final timeContextConversionMs = conversionStop.elapsedMilliseconds;

    container.read(hostedDomainOpCaptureProvider).detach();
    final idleWithoutDrain =
        await _timeIdleWrites(container, probeOutcomeIds, count: 5);

    final entities = await reducedEntities(sync!);
    final mergeStateEntities = entities.length;

    return LaunchMetrics(
      domainMigrationMs: domainMigrationMs,
      syncOpenMs: syncOpenMs,
      reprojectionMs: reprojectionMs,
      conversionsMs: conversionsMs,
      upgradeWorkMs: upgradeWorkMs,
      firstWriteReadyMs: firstWriteReadyMs ?? upgradeWorkMs,
      firstWriteOwnWaitMs: waits.isEmpty ? 0 : waits.first,
      writeWaitsMs: waits,
      mergeStateEntities: mergeStateEntities,
      reprojectedEntityCount: projected,
      idleWriteWithDrainMs: median(idleWithDrain),
      idleWriteWithoutDrainMs: median(idleWithoutDrain),
      retypeMs: retypeMs,
      foldMs: foldMs,
      timeContextConversionMs: timeContextConversionMs,
    );
  } finally {
    // **The measurement's own clean-up, on failure as well as on
    // success.** The caller deletes the store files as soon as this
    // returns, so the probes have to be stopped and the stores closed
    // even when the measurement threw.
    probing = false;
    final running = probeFuture;
    if (running != null) {
      // Settle the probe loop before the stores go away, so a probe
      // cannot fail on a store that is closing under it. Its own
      // failure is swallowed by the handler it was given, so it cannot
      // replace the failure that is already on its way out.
      //
      // The wait is bounded: a probe write that never completes must not
      // hold the clean-up — and the store close — for ever.
      await running.timeout(_probeSettleTimeout, onTimeout: () {});
    }
    container.read(hostedDomainOpCaptureProvider).detach();
    await openedDomain?.close();
    await sync?.close();
    await domainFile?.close();
    container.dispose();
  }
}

/// The moment [future] settled.
Future<DateTime> _settledAt<T>(Future<T> future) =>
    future.then((_) => DateTime.now());

/// Keeps [future]'s failure from arriving as an unhandled error, without
/// changing what an awaiting caller sees: the failure is still there for
/// the caller that awaits it, and for the caller that does not, it is
/// swallowed rather than reported over the failure that matters.
void _handleFailure(Future<dynamic> future) {
  unawaited(future.then<void>((_) {}, onError: (Object _) {}));
}

/// Time [count] writes on an idle store, one after another.
Future<List<int>> _timeIdleWrites(
  ProviderContainer container,
  List<String> outcomeIds, {
  required int count,
}) async {
  final waits = <int>[];
  for (var index = 0; index < count; index++) {
    final outcomeId = outcomeIds[index % outcomeIds.length];
    final calledAt = DateTime.now();
    await container
        .read(taskDetailNotifierProvider(outcomeId))
        .updateTitle('idle $index');
    waits.add(DateTime.now().difference(calledAt).inMilliseconds);
    await Future.delayed(const Duration(milliseconds: 20));
  }
  return waits;
}

/// The re-projection's three steps, timed on a copy of the store.
Future<RebuildBreakdown> measureRebuildBreakdown(Directory directory) async {
  // The copy's files are flushed first, for the same reason a measured
  // launch's are: a copy that is still dirty in the operating system's cache
  // would charge the first write for the whole store.
  flushStoreFilesToDisk(directory);
  final sync = SyncDatabase(
    NativeDatabase(File(p.join(directory.path, 'jeeves_sync.sqlite'))),
  );
  final opening = await openDomainStoreIn(directory.path);
  final domain = GtdDatabase(SqliteAsyncDriftConnection(opening.database));
  try {
    await domain.customSelect('SELECT 1').getSingle();
    final reduceStart = DateTime.now();
    final entities = await reducedEntities(sync);
    final reduceMs = DateTime.now().difference(reduceStart).inMilliseconds;
    final registry = CollectionRegistry(sync);
    final projectStart = DateTime.now();
    final touched = await DomainProjector(registry: registry, domain: domain)
        .project(entities, leaveEntitiesAwaitingMerge: true);
    final projectMs = DateTime.now().difference(projectStart).inMilliseconds;
    final reconcileStart = DateTime.now();
    await DomainReconciler(registry: registry, domain: domain)
        .reconcile(touched);
    final reconcileMs =
        DateTime.now().difference(reconcileStart).inMilliseconds;
    return RebuildBreakdown(
      reduceMs: reduceMs,
      projectMs: projectMs,
      reconcileMs: reconcileMs,
      entityCount: entities.length,
    );
  } finally {
    await domain.close();
    await opening.database.close();
    await sync.close();
  }
}

/// The steps of one drain, timed.
class DrainRound {
  const DrainRound({
    required this.mergeMs,
    required this.deleteMs,
    required this.projectMs,
  });

  /// The op log's transaction that merged the change into merge state.
  final int mergeMs;

  /// The delete of the outbox row the change came from.
  final int deleteMs;

  /// The projection of the merged entity over the read model.
  final int projectMs;
}

/// The Outcome the drain breakdown writes to: the seeded store's first
/// Outcome, which every store the measurement seeds has.
const String _drainOutcomeId = 'outcome-0';

/// The first two drains' steps, timed, on a copy of the store.
///
/// **The host's own drainer is detached**, so the drains happen when this
/// function says so and each step can be timed on its own.
///
/// [flushed] says whether the copy's files are on disk before the measurement
/// starts: a device's store files are, and a copy that was made a moment ago
/// is not — the copy's pages are still in the operating system's cache, and
/// the first write to the op log has to write them all out. The two variants
/// are the same store, and the difference between them is what a device does
/// not pay.
Future<List<DrainRound>> measureFirstDrainBreakdown(
  Directory directory, {
  required bool flushed,
}) async {
  // Every resource this measurement opens is released by the `finally` below,
  // whether the measurement finished or failed.
  SqliteDatabase? domainFile;
  SyncDatabase? sync;
  GtdDatabase? openedDomain;
  if (flushed) flushStoreFilesToDisk(directory);
  final container = ProviderContainer(overrides: [
    domainStoreProvider.overrideWith((ref) async {
      final opening = await openDomainStoreIn(directory.path);
      domainFile = opening.database;
      return opening;
    }),
    syncDatabaseProvider.overrideWith((ref) async {
      return sync = SyncDatabase(
        NativeDatabase(File(p.join(directory.path, 'jeeves_sync.sqlite'))),
      );
    }),
  ]);
  try {
    final hostFuture = container.read(syncHostProvider.future);
    await container.read(timeContextTagConversionProvider.future);
    await container.read(labelTagTypeFoldProvider.future);
    final host = await hostFuture;
    // The merge state of this store is seeded already, so this returns at
    // once. It is awaited so that nothing else writes to the op log while the
    // steps below are timed.
    await host.ensureMergeStateSeeded();
    // **The host's own drainer is detached.** The write this function makes
    // stages into the outbox and waits there, so the drain it is measured in
    // is the one below.
    container.read(hostedDomainOpCaptureProvider).detach();

    final db = container.read(databaseProvider);
    openedDomain = db;
    final opLog = sync!;
    final rounds = <DrainRound>[];
    for (var round = 0; round < 2; round++) {
      // The write the drain picks up: it stages a change into the outbox and
      // leaves it there.
      final landed = await db.todoDao.writeIfOutcomePresent(
        _drainOutcomeId,
        () => db.todoDao.updateFields(
          _drainOutcomeId,
          title: 'drain $round',
        ),
      );
      if (!landed) {
        throw StateError('the drain write did not land on $_drainOutcomeId');
      }
      final row = await db
          .customSelect(
            'SELECT id, change_json FROM pending_changes ORDER BY id LIMIT 1',
          )
          .getSingle();
      final id = row.read<int>('id');
      final change = Change.fromJson(
        (jsonDecode(row.read<String>('change_json')) as Map)
            .cast<String, Object?>(),
      );
      // The three steps of the drain, each timed on its own: the merge into
      // merge state, the delete of the outbox row, and the projection of the
      // merged entity over the read model.
      final mergeStop = Stopwatch()..start();
      final touched =
          await opLog.transaction(() => MergeCore(opLog).apply(change));
      final mergeMs = mergeStop.elapsedMilliseconds;
      final deleteStop = Stopwatch()..start();
      await db.customStatement('DELETE FROM pending_changes WHERE id = ?', [id]);
      final deleteMs = deleteStop.elapsedMilliseconds;
      final projectStop = Stopwatch()..start();
      await host.projector.project(touched);
      final projectMs = projectStop.elapsedMilliseconds;
      rounds.add(DrainRound(
        mergeMs: mergeMs,
        deleteMs: deleteMs,
        projectMs: projectMs,
      ));
    }
    return rounds;
  } finally {
    container.read(hostedDomainOpCaptureProvider).detach();
    await openedDomain?.close();
    await sync?.close();
    await domainFile?.close();
    container.dispose();
  }
}

/// The median of a list of numbers.
int median(List<int> values) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  if (sorted.length.isOdd) return sorted[middle];
  return ((sorted[middle - 1] + sorted[middle]) / 2).round();
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    // One store per launch, opened and closed over and over: drift's warning
    // about it is noise here.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  for (final size in _sizes()) {
    test('measure the write lag after an update, on $size Outcomes', () async {
    final report = StringBuffer();
    {
      final root =
          Directory.systemTemp.createTempSync('jeeves_measure_${size}_');
      try {
        final profile = await seedStoreProfile(root, outcomeCount: size);
        final probeIds = profile.probeOutcomeIds;

        // The upgrade launch: the read model's file is one version behind, so
        // the migration runs and the re-projection that follows it walks the
        // whole store.
        final upgradeRuns = <LaunchMetrics>[];
        for (var run = 0; run < _runsPerScenario(); run++) {
          final dir = copyStore(root, 'upgrade_$run');
          await leaveDomainStoreOneVersionBehind(dir);
          upgradeRuns.add(await measureLaunch(
            directory: dir,
            probeOutcomeIds: probeIds,
          ));
        }

        // The upgrade launch with the op log one version behind as well, so
        // its migration is timed too: the read model's migration and the op
        // log's are two different pieces of work, and only the first is
        // covered by the scenario above.
        final upgradeWithOpLogBehindRuns = <LaunchMetrics>[];
        for (var run = 0; run < _runsPerScenario(); run++) {
          final dir = copyStore(root, 'upgrade_oplog_$run');
          await leaveDomainStoreOneVersionBehind(dir);
          await leaveSyncStoreOneVersionBehind(dir);
          upgradeWithOpLogBehindRuns.add(await measureLaunch(
            directory: dir,
            probeOutcomeIds: probeIds,
          ));
        }

        // The ordinary launch: the same store, already at this build's
        // versions.
        final ordinaryRuns = <LaunchMetrics>[];
        for (var run = 0; run < _runsPerScenario(); run++) {
          final dir = copyStore(root, 'ordinary_$run');
          ordinaryRuns.add(await measureLaunch(
            directory: dir,
            probeOutcomeIds: probeIds,
          ));
        }

        // The re-projection's own steps, on a copy of the same store.
        final breakdownDir = copyStore(root, 'breakdown');
        final breakdown = await measureRebuildBreakdown(breakdownDir);

        // The first drain's steps, on a copy of the store each time: one copy
        // whose files are on disk, as a device's are, and one that is still in
        // the operating system's cache, as a copy made a moment ago is.
        final flushedDrain = await measureFirstDrainBreakdown(
          copyStore(root, 'drain_flushed'),
          flushed: true,
        );
        final unflushedDrain = await measureFirstDrainBreakdown(
          copyStore(root, 'drain_unflushed'),
          flushed: false,
        );

        report.writeln('### $size Outcomes');
        report.writeln();
        report.writeln('Merge state holds ${profile.outcomeCount} Outcomes, '
            '${profile.actionCount} Actions, ${profile.tagCount} Tags, '
            '${profile.tagAssignmentCount} tag links, '
            '${profile.timeLogCount} TimeLogs and '
            '${profile.captureCount} Captures; '
            '${breakdown.entityCount} entities in all.');
        report.writeln();
        report.writeln('| scenario | step | median ms |');
        report.writeln('| --- | --- | --- |');
        report.writeln('| upgrade | domain migration | '
            '${median(upgradeRuns.map((r) => r.domainMigrationMs).toList())} |');
        report.writeln('| upgrade | sync host open | '
            '${median(upgradeRuns.map((r) => r.syncOpenMs).toList())} |');
        report.writeln('| upgrade | re-projection | '
            '${median(upgradeRuns.map((r) => r.reprojectionMs).toList())} |');
        report.writeln('| upgrade | conversions | '
            '${median(upgradeRuns.map((r) => r.conversionsMs).toList())} |');
        report.writeln('| upgrade | all the work | '
            '${median(upgradeRuns.map((r) => r.upgradeWorkMs).toList())} |');
        report.writeln('| upgrade | first write in the store | '
            '${median(upgradeRuns.map((r) => r.firstWriteReadyMs).toList())} |');
        report.writeln('| upgrade | worst write wait | '
            '${median(upgradeRuns.map((r) => r.maxWriteWaitMs).toList())} |');
        report.writeln('| upgrade | p95 write wait | '
            '${median(upgradeRuns.map((r) => r.writeWaitAt(0.95)).toList())} |');
        report.writeln('| upgrade, op log behind | sync host open | '
            '${median(upgradeWithOpLogBehindRuns.map((r) => r.syncOpenMs).toList())} |');
        report.writeln('| upgrade, op log behind | all the work | '
            '${median(upgradeWithOpLogBehindRuns.map((r) => r.upgradeWorkMs).toList())} |');
        report.writeln('| ordinary | domain migration | '
            '${median(ordinaryRuns.map((r) => r.domainMigrationMs).toList())} |');
        report.writeln('| ordinary | sync host open | '
            '${median(ordinaryRuns.map((r) => r.syncOpenMs).toList())} |');
        report.writeln('| ordinary | re-projection | '
            '${median(ordinaryRuns.map((r) => r.reprojectionMs).toList())} |');
        report.writeln('| ordinary | conversions | '
            '${median(ordinaryRuns.map((r) => r.conversionsMs).toList())} |');
        report.writeln('| ordinary | all the work | '
            '${median(ordinaryRuns.map((r) => r.upgradeWorkMs).toList())} |');
        report.writeln('| ordinary | first write in the store | '
            '${median(ordinaryRuns.map((r) => r.firstWriteReadyMs).toList())} |');
        report.writeln('| ordinary | first write, its own wait | '
            '${median(ordinaryRuns.map((r) => r.firstWriteOwnWaitMs).toList())} |');
        report.writeln('| ordinary | worst write wait | '
            '${median(ordinaryRuns.map((r) => r.maxWriteWaitMs).toList())} |');
        report.writeln('| ordinary | idle write, host attached | '
            '${median(ordinaryRuns.map((r) => r.idleWriteWithDrainMs).toList())} |');
        report.writeln('| ordinary | idle write, no drain | '
            '${median(ordinaryRuns.map((r) => r.idleWriteWithoutDrainMs).toList())} |');
        report.writeln('| upgrade | idle write, host attached | '
            '${median(upgradeRuns.map((r) => r.idleWriteWithDrainMs).toList())} |');
        report.writeln('| upgrade | idle write, no drain | '
            '${median(upgradeRuns.map((r) => r.idleWriteWithoutDrainMs).toList())} |');
        report.writeln('| upgrade | retired-label retype, on its own | '
            '${median(upgradeRuns.map((r) => r.retypeMs).toList())} |');
        report.writeln('| upgrade | duplicate-tag fold, on its own | '
            '${median(upgradeRuns.map((r) => r.foldMs).toList())} |');
        report.writeln('| upgrade | time-context conversion, on its own | '
            '${median(upgradeRuns.map((r) => r.timeContextConversionMs).toList())} |');
        report.writeln();
        report.writeln('The re-projection, split: reduce '
            '${breakdown.reduceMs} ms, project ${breakdown.projectMs} ms, '
            'reconcile ${breakdown.reconcileMs} ms.');
        report.writeln();
        report.writeln('The first drain, on store files already on disk:');
        report.writeln();
        report.writeln('| step | first | second |');
        report.writeln('| --- | --- | --- |');
        report.writeln('| merge transaction | '
            '${flushedDrain[0].mergeMs} | ${flushedDrain[1].mergeMs} |');
        report.writeln('| delete the outbox row | '
            '${flushedDrain[0].deleteMs} | ${flushedDrain[1].deleteMs} |');
        report.writeln('| project the entity | '
            '${flushedDrain[0].projectMs} | ${flushedDrain[1].projectMs} |');
        report.writeln();
        report.writeln('The first drain, on store files still in the operating '
            "system's cache:");
        report.writeln();
        report.writeln('| step | first | second |');
        report.writeln('| --- | --- | --- |');
        report.writeln('| merge transaction | '
            '${unflushedDrain[0].mergeMs} | ${unflushedDrain[1].mergeMs} |');
        report.writeln('| delete the outbox row | '
            '${unflushedDrain[0].deleteMs} | ${unflushedDrain[1].deleteMs} |');
        report.writeln('| project the entity | '
            '${unflushedDrain[0].projectMs} | ${unflushedDrain[1].projectMs} |');
        report.writeln();
      } finally {
        try {
          root.deleteSync(recursive: true);
        } on FileSystemException {
          // best-effort
        }
      }
    }
    // ignore: avoid_print
    print(report.toString());
    });
  }
}
