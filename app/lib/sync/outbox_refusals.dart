/// Local pending changes the merge refused, filed in `quarantined_ops` so the
/// user can see what did not sync.
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import 'sync_condition_class.dart';
import 'sync_database.dart';
import 'sync_health.dart';
import 'sync_rejection.dart';

/// The `quarantined_ops.workspace_id` under which a local pending change the
/// merge refused is filed. Not a UUID, so it is never a Workspace or folder id.
/// `envelope` holds the change's stored JSON, not a signed op.
const String outboxRefusalScopeId = 'this-device';

/// Record, once, the refusal of the pending change stored as [changeJson].
/// Throws on a storage error.
///
/// The outbox and this store are two databases, so a process killed between the
/// record and the outbox delete sees the change refused again: the same bytes
/// add no second row. A change's JSON carries its clocks, so two different
/// changes never share bytes.
Future<void> recordOutboxRefusal(
  SyncDatabase database, {
  required String changeJson,
  required SyncRejection rejection,
  required DateTime detectedAtUtc,
}) {
  final envelope = utf8.encode(changeJson);
  return database.transaction(() async {
    final recorded = await (database.select(database.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(outboxRefusalScopeId) &
              row.envelope.equals(envelope))
          ..limit(1))
        .get();
    if (recorded.isNotEmpty) return;
    await database.into(database.quarantinedOps).insert(
          QuarantinedOpsCompanion.insert(
            workspaceId: outboxRefusalScopeId,
            reason: rejection.reason.code,
            detail: rejection.message,
            envelope: envelope,
            detectedAt: detectedAtUtc,
          ),
        );
  });
}

/// Every local refusal, oldest first, live.
Stream<List<QuarantineRow>> watchOutboxRefusals(SyncDatabase database) =>
    (database.select(database.quarantinedOps)
          ..where((row) => row.workspaceId.equals(outboxRefusalScopeId))
          ..orderBy([(row) => OrderingTerm.asc(row.id)]))
        .watch();

/// What those rows add to the sync indicator.
SyncHealth outboxRefusalHealthOf(List<QuarantineRow> rows) {
  final refused = [
    for (final row in rows)
      if (row.releasedAt == null) row,
  ];
  return SyncHealth(
    pendingOpCount: 0,
    unresolvedAlarmCount: 0,
    actionableAlarmCount: 0,
    quarantineCount: refused.length,
    reportableQuarantineCount: refused
        .where((row) =>
            classOfRefusalCode(row.reason) != SyncConditionClass.transient)
        .length,
    alarmKinds: const {},
  );
}
