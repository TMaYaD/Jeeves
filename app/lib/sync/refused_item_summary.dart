/// The read of `quarantined_ops` behind the indicator and the sync-health
/// screen, which never loads an envelope.
library;

import 'package:drift/drift.dart';

import 'sync_database.dart';

class RefusedItemSummary implements RefusedItem {
  const RefusedItemSummary({
    required this.id,
    required this.reason,
    required this.detail,
    required this.detectedAt,
    required this.authorMemberId,
    required this.releasedAt,
    required this.resolution,
  });

  @override
  final int id;
  @override
  final String reason;
  @override
  final String detail;
  @override
  final DateTime detectedAt;
  @override
  final String? authorMemberId;
  @override
  final DateTime? releasedAt;
  @override
  final String? resolution;
}

/// The refused items filed under [scopeId], oldest first.
Selectable<RefusedItem> refusedItemSummaries(
    SyncDatabase database, String scopeId) {
  final table = database.quarantinedOps;
  final query = database.selectOnly(table)
    ..addColumns([
      table.id,
      table.reason,
      table.detail,
      table.detectedAt,
      table.authorMemberId,
      table.releasedAt,
      table.resolution,
    ])
    ..where(table.workspaceId.equals(scopeId))
    ..orderBy([OrderingTerm.asc(table.id)]);
  return query.map((row) => RefusedItemSummary(
        id: row.read(table.id)!,
        reason: row.read(table.reason)!,
        detail: row.read(table.detail)!,
        detectedAt: row.read(table.detectedAt)!,
        authorMemberId: row.read(table.authorMemberId),
        releasedAt: row.read(table.releasedAt),
        resolution: row.read(table.resolution),
      ));
}
