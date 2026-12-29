/// Raising and resolving a folder's integrity alarms, and recording the ops it
/// refuses.
///
/// The rows live in the sync store's `integrity_alarms` and `quarantined_ops`,
/// whose `workspace_id` holds [folderAlarmScopeId] for a folder. The reader
/// and the writer share this: one alarm per (folder, kind, author), counted on
/// repeat and cleared when the condition goes.
library;

import 'package:drift/drift.dart';

import '../chain_verifier.dart';
import '../sync_database.dart';
import '../sync_rejection.dart';

/// The `workspace_id` a folder's alarms and refused records are filed under.
/// Never a Workspace id, which is a plain UUID.
String folderAlarmScopeId(String folderId) => 'folder:$folderId';

class FolderAlarms {
  FolderAlarms({required this.database, required this.folderId, required this.nowMs});

  final SyncDatabase database;
  final String folderId;
  final int Function() nowMs;

  String get _scopeId => folderAlarmScopeId(folderId);

  DateTime get _now => DateTime.fromMillisecondsSinceEpoch(nowMs(), isUtc: true);

  Future<void> raise(
    IntegrityAlarmKind kind, {
    required String authorMemberId,
    required String detail,
  }) async {
    final now = _now;
    final existing = await (database.select(database.integrityAlarms)
          ..where((row) =>
              row.workspaceId.equals(_scopeId) &
              row.kind.equals(kind.code) &
              row.authorMemberId.equals(authorMemberId))
          ..limit(1))
        .get();
    if (existing.isNotEmpty) {
      final alarm = existing.first;
      await (database.update(database.integrityAlarms)
            ..where((row) => row.id.equals(alarm.id)))
          .write(IntegrityAlarmsCompanion(
        detail: Value(detail),
        occurrenceCount: Value(alarm.occurrenceCount + 1),
        lastDetectedAt: Value(now),
        resolvedAt: const Value(null),
      ));
      return;
    }
    await database.into(database.integrityAlarms).insert(
          IntegrityAlarmsCompanion.insert(
            workspaceId: _scopeId,
            kind: kind.code,
            authorMemberId: Value(authorMemberId),
            detail: detail,
            occurrenceCount: 1,
            firstDetectedAt: now,
            lastDetectedAt: now,
          ),
        );
  }

  Future<void> resolve(IntegrityAlarmKind kind, String authorMemberId) =>
      resolveAll({kind}, authorMemberId);

  Future<void> resolveAll(Set<IntegrityAlarmKind> kinds, String authorMemberId) async {
    await (database.update(database.integrityAlarms)
          ..where((row) =>
              row.workspaceId.equals(_scopeId) &
              row.kind.isIn([for (final kind in kinds) kind.code]) &
              row.authorMemberId.equals(authorMemberId) &
              row.resolvedAt.isNull()))
        .write(IntegrityAlarmsCompanion(resolvedAt: Value(_now)));
  }

  Future<bool> isRaised(IntegrityAlarmKind kind, String authorMemberId) async =>
      (await (database.select(database.integrityAlarms)
                ..where((row) =>
                    row.workspaceId.equals(_scopeId) &
                    row.kind.equals(kind.code) &
                    row.authorMemberId.equals(authorMemberId) &
                    row.resolvedAt.isNull())
                ..limit(1))
              .get())
          .isNotEmpty;

  /// Record an op this device refuses. The same bytes are recorded once, however
  /// often they are read again (a crash between the record and the cursor, or a
  /// cursor reset, reads them a second time).
  Future<void> quarantine(
    String authorMemberId,
    int? authorSeq,
    SyncRejection rejection,
    Uint8List envelope,
  ) async {
    final already = await (database.select(database.quarantinedOps)
          ..where((row) =>
              row.workspaceId.equals(_scopeId) &
              row.authorMemberId.equals(authorMemberId) &
              row.envelope.equals(envelope))
          ..limit(1))
        .get();
    if (already.isNotEmpty) return;
    await database.into(database.quarantinedOps).insert(
          QuarantinedOpsCompanion.insert(
            workspaceId: _scopeId,
            reason: rejection.reason.code,
            detail: rejection.message,
            envelope: envelope,
            detectedAt: _now,
            authorMemberId: Value(authorMemberId),
            authorSeq: Value(authorSeq),
          ),
        );
  }
}
