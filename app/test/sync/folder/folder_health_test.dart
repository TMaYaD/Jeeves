/// What the indicator and the sync-health screen say for a signed-out device that
/// syncs through a folder: the folder's own alarms, refusals and queue, read from
/// the sync store and keyed by the folder id.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/folder_sync_provider.dart';
import 'package:jeeves/providers/sync_health_detail_provider.dart';
import 'package:jeeves/providers/sync_status_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/folder/folder_alarms.dart';
import 'package:jeeves/sync/folder/folder_health.dart';
import 'package:jeeves/sync/folder/folder_platform.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';
import 'package:jeeves/sync/outbox_refusals.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_health_detail.dart';
import 'package:jeeves/sync/sync_rejection.dart';

import '../../test_helpers.dart';

const String _folderId = '0b8f2c1e-7a44-4d3e-9f10-5a6b7c8d9e0f';
const String _member = '7c1d9a52-3e0b-4f6a-8d21-94b0c5e7f1a3';

class _AvailablePlatform implements FolderPlatform {
  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() async => null;

  @override
  SegmentFolder open(String location) => throw UnsupportedError('not used');
}

/// Records every select the store is asked to run.
class _RecordedSelects extends QueryInterceptor {
  final statements = <String>[];

  /// While set, a read of the alarms waits for it: the folder's health stays
  /// unloaded and the binding can still be read.
  Completer<void>? alarmsGate;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) async {
    statements.add(statement);
    if (statement.contains('integrity_alarms')) await alarmsGate?.future;
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late SyncDatabase database;
  late ProviderContainer container;
  late _RecordedSelects selects;

  /// The app's providers over [database], with folder sync in the run state
  /// [runState] reports. [opening] delays the opening of the store.
  ProviderContainer containerWith(Stream<FolderSyncRunState> Function() runState,
          {Future<SyncDatabase>? opening}) =>
      ProviderContainer(overrides: [
        syncDatabaseProvider.overrideWith((ref) => opening ?? Future.value(database)),
        folderPlatformProvider.overrideWithValue(_AvailablePlatform()),
        folderSyncRunStateProvider.overrideWith((ref) => runState()),
      ]);

  setUp(() {
    selects = _RecordedSelects();
    database = SyncDatabase(NativeDatabase.memory().interceptWith(selects));
    container = containerWith(() => Stream.value(FolderSyncRunState.running));
  });

  tearDown(() async {
    container.dispose();
    await database.close();
  });

  Future<void> bindFolder({bool active = true}) => database.into(database.folderSyncBindings).insert(
        FolderSyncBindingsCompanion.insert(
          folderId: _folderId,
          folderLocation: Directory.systemTemp.path,
          memberId: _member,
          deviceLabel: 'Device',
          isActive: active,
          snapshotEnqueued: true,
          nextAuthorSeq: 1,
          segmentNumber: firstSegmentNumber,
          segmentLengthBytes: 0,
          lastEnqueuedSequence: 0,
        ),
      );

  Future<int> raise(IntegrityAlarmKind kind) => database.into(database.integrityAlarms).insert(
        IntegrityAlarmsCompanion.insert(
          workspaceId: folderAlarmScopeId(_folderId),
          kind: kind.code,
          authorMemberId: const Value(_member),
          detail: 'detail',
          occurrenceCount: 1,
          firstDetectedAt: DateTime.utc(2026, 12, 1),
          lastDetectedAt: DateTime.utc(2026, 12, 1),
        ),
      );

  Future<void> refuseLocalChange() => recordOutboxRefusal(
        database,
        changeJson: '{}',
        rejection: const SyncRejection(
            SyncRejectionReason.preferenceValueWithoutKey, 'no key'),
        detectedAtUtc: DateTime.utc(2026, 12, 1),
      );

  /// The indicator once it says [status] — and, when [reportable], once there is
  /// something behind it to open. The provider rebuilds as the folder's rows
  /// arrive, so this listens until the value it is waiting for shows up rather
  /// than reading the first one.
  Future<SyncIndication> indication(
      [SyncStatus? status, bool reportable = false]) async {
    final completer = Completer<SyncIndication>();
    final subscription = container.listen<AsyncValue<SyncIndication>>(
      syncStatusProvider,
      (_, next) {
        final value = next.value;
        if (value != null &&
            (status == null || value.status == status) &&
            (!reportable || value.hasSomethingToReport) &&
            !completer.isCompleted) {
          completer.complete(value);
        }
      },
      fireImmediately: true,
    );
    try {
      return await completer.future.timeout(const Duration(seconds: 10));
    } finally {
      subscription.close();
    }
  }

  Future<List<SyncHealthCondition>> conditions(bool Function(List<SyncHealthCondition>) done) async {
    final completer = Completer<List<SyncHealthCondition>>();
    final subscription = container.listen<AsyncValue<List<SyncHealthCondition>>>(
      syncHealthDetailProvider,
      (_, next) {
        final value = next.value;
        if (value != null && done(value) && !completer.isCompleted) completer.complete(value);
      },
      fireImmediately: true,
    );
    try {
      return await completer.future.timeout(const Duration(seconds: 10));
    } finally {
      subscription.close();
    }
  }

  test('a device with folder sync off says local only', () async {
    expect((await indication(SyncStatus.localOnly)).status, SyncStatus.localOnly);
    expect(await conditions((_) => true), isEmpty);
  });

  test('a folder with nothing wrong says it is syncing through a folder', () async {
    await bindFolder();
    final result = await indication(SyncStatus.syncingThroughFolder);
    expect(result.hasSomethingToReport, isFalse);
  });

  test('a run state that cannot be had is an error', () async {
    container.dispose();
    container = containerWith(() => Stream.error(StateError('no controller')));
    await bindFolder();
    await indication(SyncStatus.error);
  });

  test('a rolled-back segment makes the indicator an error, and the screen has a row for it',
      () async {
    await bindFolder();
    await raise(IntegrityAlarmKind.segmentRolledBack);

    final result = await indication(SyncStatus.error);
    expect(result.hasSomethingToReport, isTrue);

    final rows = await conditions((list) => list.isNotEmpty);
    expect(rows.single.code, IntegrityAlarmKind.segmentRolledBack.code);
    expect(rows.single.workspaceId, _folderId);
  });

  test('a queue of records waiting for the file says syncing', () async {
    await bindFolder();
    await database.into(database.folderPendingAppends).insert(
          FolderPendingAppendsCompanion.insert(
            folderId: _folderId,
            opId: 'op-1',
            authorSeq: 1,
            record: Uint8List.fromList(List<int>.filled(8, 1)),
          ),
        );
    await indication(SyncStatus.syncing);
  });

  test('an alarm of another folder is not this folder\'s', () async {
    await bindFolder();
    await database.into(database.integrityAlarms).insert(
          IntegrityAlarmsCompanion.insert(
            workspaceId: '11111111-2222-4333-8444-555555555555',
            kind: IntegrityAlarmKind.segmentRolledBack.code,
            detail: 'elsewhere',
            occurrenceCount: 1,
            firstDetectedAt: DateTime.utc(2026, 12, 1),
            lastDetectedAt: DateTime.utc(2026, 12, 1),
          ),
        );
    await indication(SyncStatus.syncingThroughFolder);
  });

  test('changes too large for the folder show as a row, not only as an indicator', () async {
    await bindFolder();
    await (database.update(database.folderSyncBindings))
        .write(const FolderSyncBindingsCompanion(oversizeSkippedCount: Value(2)));

    final result = await indication(SyncStatus.worthKnowing);
    expect(result.hasSomethingToReport, isTrue);

    final rows = await conditions((list) => list.isNotEmpty);
    expect(rows.single.code, kFolderOversizeSkippedCode);
    expect(rows.single.occurrenceCount, 2);
    expect(rows.single.workspaceId, _folderId);
  });

  test('a folder\'s conditions offer no decision the op-log client would carry out', () async {
    await bindFolder();
    await raise(IntegrityAlarmKind.authorChainRewrite);
    final rows = await conditions((list) => list.isNotEmpty);
    expect(rows.single.resolutions, isEmpty);
  });

  test('a turned-off binding says local only again', () async {
    await bindFolder(active: false);
    await raise(IntegrityAlarmKind.segmentRolledBack);
    // Folder health has resolved before `localOnly` is accepted, so an inactive
    // binding wrongly counted would show as an error rather than the loading
    // fallback.
    final keepAlive = container.listen(folderSyncRowsProvider, (_, _) {});
    addTearDown(keepAlive.close);
    expect(await container.read(folderSyncRowsProvider.future), isNull);
    await indication(SyncStatus.localOnly);
  });

  for (final folderBound in [false, true]) {
    test('a refused local change is listed with no decision, '
        '${folderBound ? 'with' : 'without'} a folder', () async {
      if (folderBound) await bindFolder();
      await refuseLocalChange();

      final rows = await conditions((list) => list.isNotEmpty);
      expect(rows.single.workspaceId, outboxRefusalScopeId);
      expect(rows.single.code,
          SyncRejectionReason.preferenceValueWithoutKey.code);
      expect(rows.single.resolutions, isEmpty);
    });
  }

  test('a refused local change makes a local-only indicator open sync health',
      () async {
    await refuseLocalChange();
    final result = await indication(SyncStatus.localOnly, true);
    expect(result.hasSomethingToReport, isTrue);
  });

  test('a refused local change is worth knowing on a device that syncs a folder',
      () async {
    await bindFolder();
    await refuseLocalChange();
    await indication(SyncStatus.worthKnowing, true);
  });

  test('the indicator and the screen show refusals without reading their envelopes',
      () async {
    await bindFolder();
    for (final (detail, releasedAt) in [
      ('still held', null),
      ('applied later', DateTime.utc(2026, 12, 2)),
    ]) {
      await database.into(database.quarantinedOps).insert(
            QuarantinedOpsCompanion.insert(
              workspaceId: folderAlarmScopeId(_folderId),
              reason: SyncRejectionReason.hlcInTheFuture.code,
              detail: detail,
              envelope: Uint8List(64 * 1024),
              detectedAt: DateTime.utc(2026, 12, 1),
              releasedAt: Value(releasedAt),
            ),
          );
    }
    await refuseLocalChange();
    // Recording a local refusal compares envelopes on purpose.
    selects.statements.clear();

    await indication(SyncStatus.worthKnowing, true);
    final rows = await conditions((list) => list.length == 3);
    expect(
      [for (final row in rows) (row.code, row.detail, row.reAdmitted)],
      [
        (SyncRejectionReason.hlcInTheFuture.code, 'still held', false),
        (SyncRejectionReason.hlcInTheFuture.code, 'applied later', true),
        (SyncRejectionReason.preferenceValueWithoutKey.code, 'no key', false),
      ],
    );

    // What each edit causes: the folder's queue changes and the rows are read
    // again.
    await database.into(database.folderPendingAppends).insert(
          FolderPendingAppendsCompanion.insert(
            folderId: _folderId,
            opId: 'op-1',
            authorSeq: 1,
            record: Uint8List.fromList(List<int>.filled(8, 1)),
          ),
        );
    await indication(SyncStatus.syncing);

    final refusalReads = [
      for (final statement in selects.statements)
        if (statement.contains('quarantined_ops')) statement,
    ];
    expect(refusalReads, isNotEmpty);
    expect(
      refusalReads,
      everyElement(isNot(anyOf(contains('envelope'), contains('*')))),
    );
  });

  group('before the folder\'s state has been read', () {
    /// Every status the indicator emits, from the first one.
    List<SyncStatus> record() {
      final shown = <SyncStatus>[];
      final subscription = container.listen<AsyncValue<SyncIndication>>(
        syncStatusProvider,
        (_, next) {
          final value = next.value;
          if (value != null) shown.add(value.status);
        },
        fireImmediately: true,
      );
      addTearDown(subscription.close);
      return shown;
    }

    Completer<void> holdAlarms() {
      final gate = selects.alarmsGate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      return gate;
    }

    Completer<SyncDatabase> holdStore(
        [FolderSyncRunState runState = FolderSyncRunState.running]) {
      final opening = Completer<SyncDatabase>();
      container.dispose();
      container = containerWith(() => Stream.value(runState), opening: opening.future);
      addTearDown(() {
        if (!opening.isCompleted) opening.complete(database);
      });
      return opening;
    }

    test('a folder that is on says connecting until its alarms are read', () async {
      await bindFolder();
      final alarms = holdAlarms();
      final shown = record();

      await indication(SyncStatus.connecting);
      await pumpEventQueue();
      expect(shown, everyElement(SyncStatus.connecting));

      alarms.complete();
      await indication(SyncStatus.syncingThroughFolder);
      expect(shown, isNot(contains(SyncStatus.localOnly)));
    });

    test('a failing folder says error before its alarms are read', () async {
      container.dispose();
      container = containerWith(() => Stream.value(FolderSyncRunState.failing));
      await bindFolder();
      holdAlarms();
      final shown = record();

      await indication(SyncStatus.error);
      expect(shown, isNot(contains(SyncStatus.localOnly)));
    });

    test('nothing is said while the store is opening, folder on', () async {
      await bindFolder();
      final opening = holdStore();
      final shown = record();

      await pumpEventQueue();
      expect(shown, isEmpty);

      opening.complete(database);
      await indication(SyncStatus.syncingThroughFolder);
      expect(shown, isNot(contains(SyncStatus.localOnly)));
    });

    test('nothing is said while the store is opening, folder off', () async {
      final opening = holdStore();
      final shown = record();

      await pumpEventQueue();
      expect(shown, isEmpty);

      opening.complete(database);
      await indication(SyncStatus.localOnly);
      expect(shown.first, SyncStatus.localOnly);
    });
  });

  group('the fold over a folder\'s rows', () {
    test('counts what stands, and counts the refusals the person can do something about',
        () async {
      await bindFolder();
      await raise(IntegrityAlarmKind.segmentRolledBack);
      await raise(IntegrityAlarmKind.authorChainRewrite);
      await database.into(database.quarantinedOps).insert(
            QuarantinedOpsCompanion.insert(
              workspaceId: folderAlarmScopeId(_folderId),
              reason: SyncRejectionReason.hlcInTheFuture.code,
              detail: 'too far ahead',
              envelope: Uint8List.fromList(List<int>.filled(4, 2)),
              detectedAt: DateTime.utc(2026, 12, 1),
            ),
          );
      final rows = await readFolderSyncRows(database, _folderId);
      final health = folderHealthOf(rows);
      expect(health.unresolvedAlarmCount, 2);
      expect(health.actionableAlarmCount, 1);
      expect(health.quarantineCount, 1);
      expect(health.pendingOpCount, 0);
    });

    test('an oversize count is carried from the binding', () async {
      await bindFolder();
      await (database.update(database.folderSyncBindings))
          .write(const FolderSyncBindingsCompanion(oversizeSkippedCount: Value(3)));
      expect((await readFolderSyncRows(database, _folderId)).oversizeSkippedCount, 3);
    });
  });
}
