/// A store of a known size, seeded the way a phone that has used Jeeves for a
/// while is seeded — through the real DAOs, so every row carries the shape the
/// merge state and the projector will see.
///
/// The profile is shared by the measurement (which needs stores of 500, 2 000
/// and 8 000 Outcomes) and by the launch journey (which needs one store small
/// enough to fit the suite's 60 s budget), so it lives here rather than in
/// either of them.
///
/// **Seeded through the DAOs, not through raw SQL.** The point of the
/// measurement is the cost of the work the app does after an update, and the
/// work is measured on the rows the app's own writers produce. A row inserted
/// by hand can differ from one the DAOs produce in a way that matters to the
/// merge state (an op the projector has to author, a column the codec reads),
/// and then the measurement would describe a store the app never has.
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:drift_sqlite_async/drift_sqlite_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite_async/sqlite_async.dart' show SqliteDatabase;

import 'package:jeeves/database/domain_store.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/user_constants.dart';
import 'package:jeeves/sync/sync_database.dart';

/// How many Tags the pool holds. A phone does not have a thousand distinct
/// Tags; it has a pool it draws from, and the pool size is what the merge
/// state's Tag entities look like.
const int _tagPoolSize = 100;

/// The marker a row carries while it has not been re-projected yet.
///
/// The re-projection writes merge state's values over the read model's, so a
/// row that still carries this marker is one the walk has not reached. It is
/// what makes the walk's progress visible from outside the writer's queue.
const String driftedRowMarker = 'drifted from merge state';

/// How many TimeLogs each Outcome carries.
const int _timeLogsPerOutcome = 3;

/// One Capture per this many Outcomes.
const int _outcomesPerCapture = 2;

/// The seeded store, and what it holds.
class StoreProfile {
  const StoreProfile({
    required this.directory,
    required this.outcomeCount,
    required this.actionCount,
    required this.tagCount,
    required this.tagAssignmentCount,
    required this.timeLogCount,
    required this.captureCount,
  });

  /// The directory the two store files live in.
  final Directory directory;

  final int outcomeCount;
  final int actionCount;
  final int tagCount;
  final int tagAssignmentCount;
  final int timeLogCount;
  final int captureCount;

  /// The ids of the Outcomes a probe write may use.
  List<String> get probeOutcomeIds => [
        for (var index = 0; index < outcomeCount; index++) 'outcome-$index',
      ];
}

/// Seed a store of [outcomeCount] Outcomes into [directory].
///
/// The store is seeded in two steps, because the app has two stores and the
/// merge state that the upgrade re-projection walks lives in the second one:
///
/// 1. The read model is filled through the DAOs, and the replay marker is
///    written, so a later launch re-projects because of an upgrade and for no
///    other reason.
/// 2. Merge state is seeded from those rows, so a later launch has a merge
///    state that holds the whole local dataset — which is what a device that
///    has been through the sync cutover has.
///
/// Returns the profile, so the caller can report what it seeded.
Future<StoreProfile> seedStoreProfile(
  Directory directory, {
  required int outcomeCount,
}) async {
  final opening = await openDomainStoreIn(directory.path);
  var actionCount = 0;
  var tagAssignmentCount = 0;
  var timeLogCount = 0;
  var captureCount = 0;
  try {
    final db = GtdDatabase(SqliteAsyncDriftConnection(opening.database));
    try {
      final base = DateTime.utc(2026, 1, 1);
      final tagIds = <String>[];
      for (var index = 0; index < _tagPoolSize; index++) {
        tagIds.add(await db.tagDao.findOrCreateTag(
          'Tag $index',
          'area',
          kLocalUserId,
        ));
      }
      for (var index = 0; index < outcomeCount; index++) {
        final outcomeId = 'outcome-$index';
        await db.todoDao.insertOutcome(
          id: outcomeId,
          title: 'Outcome $index',
          userId: kLocalUserId,
          now: base,
        );
        await db.actionDao.setCurrentAction(
          outcomeId,
          'Action $index',
          now: base,
        );
        actionCount++;
        for (var tag = 0; tag < 2; tag++) {
          await db.tagDao.assignTag(
            outcomeId,
            tagIds[(index + tag) % tagIds.length],
            kLocalUserId,
          );
          tagAssignmentCount++;
        }
        for (var log = 0; log < _timeLogsPerOutcome; log++) {
          await db.timeLogDao.openLog(
            taskId: outcomeId,
            userId: kLocalUserId,
            now: base.add(Duration(minutes: log * 30)),
          );
          await db.timeLogDao.closeLog(
            taskId: outcomeId,
            now: base.add(Duration(minutes: log * 30 + 10)),
          );
          timeLogCount++;
        }
        if (index % _outcomesPerCapture == 0) {
          await db.captureDao.insertCapture(CapturesCompanion(
            title: Value('Capture $index'),
            userId: Value(kLocalUserId),
            createdAt: Value(base),
            updatedAt: Value(base),
          ));
          captureCount++;
        }
      }
      // The replay marker: a later launch re-projects because of a schema
      // upgrade and for no other reason.
      opening.markRebuilt();
    } finally {
      await db.close();
    }
  } finally {
    await opening.database.close();
  }

  await _seedMergeState(directory);

  return StoreProfile(
    directory: directory,
    outcomeCount: outcomeCount,
    actionCount: actionCount,
    tagCount: _tagPoolSize,
    tagAssignmentCount: tagAssignmentCount,
    timeLogCount: timeLogCount,
    captureCount: captureCount,
  );
}

/// Walk the rows the device already holds into merge state, once per device.
///
/// The same walk the sync host does at start-up, taken to completion here so
/// that the launch the measurement times finds merge state already filled.
Future<void> _seedMergeState(Directory directory) async {
  SyncDatabase? sync;
  SqliteDatabase? domainFile;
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
    final host = await container.read(syncHostProvider.future);
    await host.ensureMergeStateSeeded();
  } finally {
    container.read(hostedDomainOpCaptureProvider).detach();
    container.dispose();
    await sync?.close();
    // The read model's own file, opened by the override above. Disposing the
    // container closes the drift wrapper over it, but not the connection
    // under it, so it is closed here.
    await domainFile?.close();
  }
}

/// Copy a seeded store into a fresh directory, so every measured launch starts
/// from the same bytes.
///
/// **The copy lives under the source, not beside it.** The source is a
/// directory of its own, unique to one measurement run; a sibling of it would
/// be a name another run uses as well, and one run's cleanup would delete
/// another's store while it is still in use.
Directory copyStore(Directory source, String name) {
  final copies = Directory(p.join(source.path, 'copies'));
  if (!copies.existsSync()) copies.createSync(recursive: true);
  final target = Directory(p.join(copies.path, name));
  if (target.existsSync()) target.deleteSync(recursive: true);
  target.createSync(recursive: true);
  for (final entity in source.listSync()) {
    if (entity is File) {
      entity.copySync(p.join(target.path, p.basename(entity.path)));
    }
  }
  return target;
}

/// Leave the domain read model's file one schema version behind the build
/// about to launch.
///
/// The upgrade is what makes the launch do work: the store's migration runs,
/// and the re-projection that follows it walks the whole store.
///
/// **The columns v21 added are put back, not just its version number.** The
/// step from v20 to v21 adds two columns to `captures`, and it adds them only
/// when they are absent. A file that still has them and claims to be v20
/// therefore migrates without doing that work, and the migration the
/// measurement times is not the one a real v20 store gets. Dropping them
/// first leaves a file in the shape v20 had.
Future<void> leaveDomainStoreOneVersionBehind(Directory directory) async {
  final path = p.join(directory.path, domainStoreFileName);
  final raw = SqliteDatabase(path: path);
  await raw.initialize();
  try {
    await raw.execute('ALTER TABLE captures DROP COLUMN source_package');
    await raw.execute('ALTER TABLE captures DROP COLUMN source_package_label');
    final version = (await raw.get('PRAGMA user_version')).values.first! as int;
    await raw.execute('PRAGMA user_version = ${version - 1}');
  } finally {
    await raw.close();
  }
}

/// Make every row of the read model differ from merge state, so the upgrade
/// re-projection's progress is visible from outside: a row still carrying
/// [driftedRowMarker] is one the walk has not reached yet.
///
/// Without this the re-projection writes back the values the rows already
/// hold, and nothing outside the writer's queue can tell how far the walk has
/// got.
Future<void> driftReadModelRows(Directory directory) async {
  final raw = SqliteDatabase(path: p.join(directory.path, domainStoreFileName));
  await raw.initialize();
  try {
    await raw.execute('UPDATE todos SET notes = ?', [driftedRowMarker]);
    await raw.execute('UPDATE actions SET text = ?', [driftedRowMarker]);
  } finally {
    await raw.close();
  }
}

/// Leave the op log's file one schema version behind the build about to
/// launch.
///
/// **The op log's schema at v21 is put back, not just its version number.**
/// The step from v21 to v22 adds one column, so a file that still has the
/// column and claims to be v21 fails to migrate: the column is added twice.
/// Dropping it first leaves a file in the shape v21 had, and the migration
/// then does to it what it does to a real v21 store.
Future<void> leaveSyncStoreOneVersionBehind(Directory directory) async {
  final path = p.join(directory.path, 'jeeves_sync.sqlite');
  final raw = SqliteDatabase(path: path);
  await raw.initialize();
  try {
    await raw.execute(
      'ALTER TABLE pending_key_adoptions DROP COLUMN device_member_id',
    );
    final version = (await raw.get('PRAGMA user_version')).values.first! as int;
    await raw.execute('PRAGMA user_version = ${version - 1}');
  } finally {
    await raw.close();
  }
}
