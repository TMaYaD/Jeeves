/// The columns the sync store gained, and how to take them away again.
///
/// A migration fixture rewinds a store to an older version by opening it at
/// the current schema and removing the parts that version did not have. For a
/// table that is a `DROP TABLE`; for a column it is a `DROP COLUMN`, which
/// SQLite has understood since 3.35.
///
/// The rows stay. A store that predates the decision holds no decision, and
/// the columns read null there anyway — the migration's job is to give it the
/// columns, not to decide anything.
library;

import 'package:jeeves/sync/sync_database.dart';

/// The columns each schema version added, as `(table, column)` pairs.
///
/// Keyed by the version that added them, so a fixture rewound to [version]
/// drops every column a later version brought and keeps the ones it had.
/// Adding a version here is what keeps the fixtures honest: without it the
/// fixture keeps a column the migration is about to add, and the upgrade
/// fails on a duplicate column rather than on the thing it was meant to test.
const Map<int, List<(String, String)>> columnsAddedAt = {
  14: [
    ('integrity_alarms', 'resolution'),
    ('integrity_alarms', 'resolution_decided_at'),
    ('integrity_alarms', 'repost_from_author_seq'),
    ('quarantined_ops', 'resolution'),
    ('quarantined_ops', 'resolution_decided_at'),
  ],
  15: [
    ('quarantined_ops', 'resolution_projected_at'),
  ],
  17: [
    ('sync_cursors', 'rebuild_required_at'),
  ],
  21: [
    ('outbox', 'author_member_id'),
    ('outbox', 'carried_over_at'),
  ],
  22: [
    ('pending_key_adoptions', 'device_member_id'),
  ],
};

/// Take out of [database] every column that a store at [version] did not have,
/// so the store it holds is the shape a device from before [version] would
/// have.
///
/// Shared later tables are removed here too. Each fixture removes any other
/// tables absent from its target version before it opens the store again.
Future<void> dropColumnsAddedAfter(SyncDatabase database, int version) async {
  // v13 added the vault's table; a store from before it does not hold it.
  if (version < 13) {
    await database.customStatement('DROP TABLE IF EXISTS vault_page_bases');
  }
  // v16 added the record of reduced entities that still need projecting; a
  // store from before it does not hold it.
  if (version < 16) {
    await database.customStatement(
      'DROP TABLE IF EXISTS entities_awaiting_projection',
    );
  }
  // v18 added the accepted chain holes; a store from before it does not hold
  // them, and the upgrade would fail on a table that already exists.
  if (version < 18) {
    await database.customStatement('DROP TABLE IF EXISTS accepted_chain_holes');
  }
  for (final entry in columnsAddedAt.entries) {
    if (entry.key <= version) continue;
    for (final (table, column) in entry.value) {
      await database.customStatement('ALTER TABLE $table DROP COLUMN $column');
    }
  }
  // v19 added the enrolment's pending key-adoption record, and it is dropped
  // **after** the columns above: the table holds a column a later version
  // added, and a table that is not there cannot have a column taken from it.
  if (version < 19) {
    await database.customStatement('DROP TABLE IF EXISTS pending_key_adoptions');
  }
  // v20 added the record of what a founding asked for; a store from before it
  // does not hold it, and the upgrade would fail on a table that already
  // exists.
  if (version < 20) {
    await database.customStatement('DROP TABLE IF EXISTS founding_intents');
  }
  // v23 added the op-log folder plugin's three tables; a store from before it
  // does not hold them, and the upgrade would fail on tables that already exist.
  if (version < 23) {
    await database.customStatement('DROP TABLE IF EXISTS folder_sync_bindings');
    await database.customStatement('DROP TABLE IF EXISTS folder_pending_appends');
    await database.customStatement('DROP TABLE IF EXISTS folder_peers');
  }
}
