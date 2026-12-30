/// The client-owned sync store.
///
/// ADR-0026 requires the received log to be *the client's*, immutable evidence:
/// per-author chains only make server truncation and rollback detectable if the
/// client keeps what it received. So [OpLog] holds full envelope bytes, and
/// `chain_verifier.dart` reads them back to derive each author's verified head.
///
/// This database is deliberately separate from `lib/database/gtd_database.dart`
/// and shares nothing with it: the substrate is collection-generic and is what
/// "byte-identical" is measured over, while the domain read model is a typed
/// projection of it (`sync/domain_projector.dart`). Two files, so the domain
/// store can be rebuilt from the log without the log being at risk.
library;

import 'package:drift/drift.dart';

import '../database/store_refusal_error.dart';
import 'envelope.dart';

part 'sync_database.g.dart';

/// Every envelope this device has received, byte for byte, in arrival order.
///
/// The unique index over `(workspace, author, author_seq)` mirrors the server's
/// own per-author constraint, and it is deliberately a *constraint* rather than
/// a convenience: one slot of an author's chain holds one op, so a bug that
/// double-logs a position throws instead of quietly corrupting the evidence the
/// chain verdict is derived from. The `(workspace, author, op_id)` index is what
/// makes the divergent-duplicate check (F13) a lookup rather than a scan.
@TableIndex(
  name: 'op_log_author_chain',
  columns: {#workspaceId, #authorMemberId, #authorSeq},
  unique: true,
)
@TableIndex(name: 'op_log_author_op_id', columns: {#workspaceId, #authorMemberId, #opId})
@DataClassName('OpLogRow')
class OpLog extends Table {
  /// The server's transport cursor. Never causality, never a merge input.
  IntColumn get seq => integer()();
  TextColumn get workspaceId => text()();
  BlobColumn get envelope => blob()();
  TextColumn get opId => text()();
  TextColumn get authorMemberId => text()();
  IntColumn get authorSeq => integer()();
  DateTimeColumn get receivedAt => dateTime()();

  /// When the reducer applied this op. Null means "logged as chain evidence and
  /// never applied" — see [refusedReason]. Exactly one of the two is set.
  DateTimeColumn get appliedAt => dateTime().nullable()();

  /// The `SyncRejectionReason.code` of the reducer guard that refused this op.
  ///
  /// A signature-or-chain-valid envelope is logged even when a reducer guard
  /// then refuses its payload, because withholding it would make the author's
  /// *next* op look like a chain gap. Recording *which* guard fired is what
  /// keeps a later replay (#555) from re-evaluating a time-dependent rule like
  /// `hlc_in_the_future` hours later and reaching a different answer.
  TextColumn get refusedReason => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId, seq};
}

/// Envelopes built and signed at capture time, waiting for a successful POST.
///
/// Signing at capture rather than at send is what makes `author_seq` and
/// `prev_author_hash` a real chain: the order the device authored in is the
/// order the chain records, whatever the network does afterwards. It is also
/// the offline queue — a failed POST leaves these rows untouched.
@DataClassName('OutboxRow')
class Outbox extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get workspaceId => text()();
  TextColumn get opId => text()();
  IntColumn get authorSeq => integer()();
  BlobColumn get envelope => blob()();
  DateTimeColumn get capturedAt => dateTime()();

  /// Set once the server has acknowledged the op (including as a duplicate).
  /// Acknowledged rows are kept rather than deleted: they are this device's
  /// record of what it *authored*, and comparing them against what the server
  /// later serves back is the whole own-writes divergence check.
  DateTimeColumn get sentAt => dateTime().nullable()();

  /// Which device key signed this row.
  ///
  /// The outbox used to assume one author per Workspace, and every read of it
  /// was scoped by Workspace alone. A device that enrols again under a new key
  /// holds two authors' rows in one outbox: the rows the old key signed and
  /// the rows the new one did. They must not be flushed against each other or
  /// compared with each other, and this column is what says which is which.
  ///
  /// Null is "not known": a row written before this column existed whose
  /// envelope does not parse. Such a row is unreadable anyway, and a guess
  /// would be worse than an admission.
  TextColumn get authorMemberId => text().nullable()();

  /// When this row's write was authored again under a later key.
  ///
  /// Stamped on the **source** row — the one the former key signed — when its
  /// write is carried over, so a carry-over happens once rather than on every
  /// activation. Null means "never carried over".
  DateTimeColumn get carriedOverAt => dateTime().nullable()();
}

/// This device's own position in its per-author chain, per workspace.
@DataClassName('AuthorStateRow')
class AuthorState extends Table {
  TextColumn get workspaceId => text()();
  TextColumn get memberId => text()();
  IntColumn get nextAuthorSeq => integer()();
  BlobColumn get lastEnvelopeHash => blob()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId, memberId};
}

/// The pull cursor. Client-held: the server persists none (review F17).
@DataClassName('SyncCursorRow')
class SyncCursors extends Table {
  TextColumn get workspaceId => text()();
  IntColumn get lastSeq => integer()();

  /// When the last pull completed, independent of flush state — the
  /// `SyncHealth.lastSyncedAt` source. Deliberately not "last successful sync":
  /// a wedged outbox is reported through `pendingOpCount`, never by withholding
  /// a timestamp that would make a receiving device look unreachable.
  DateTimeColumn get lastSyncCompletedAt => dateTime().nullable()();

  /// Set when a late control op or a newly learned epoch key may have changed a
  /// grant verdict already judged; cleared by the pull tail once the rebuild and
  /// its projection have both completed. Null = nothing owed (#1032).
  DateTimeColumn get rebuildRequiredAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId};
}

/// What the sync-health surfaces read of a refused item. The envelope is left
/// out on purpose: it can be megabytes, and none of them shows it.
abstract interface class RefusedItem {
  int get id;
  String get reason;
  String get detail;
  DateTime get detectedAt;
  String? get authorMemberId;
  DateTime? get releasedAt;
  String? get resolution;
}

/// Ops that failed a fail-closed rule: never applied, always surfaced.
///
/// [authorMemberId] and [authorSeq] are populated for chain refusals so the
/// release scan can look up the one row that could now be chain-valid — the op
/// at the author's head + 1 — instead of walking the table on every accepted op.
@TableIndex(
  name: 'quarantined_ops_author_chain',
  columns: {#workspaceId, #authorMemberId, #authorSeq},
)
@DataClassName('QuarantineRow', implementing: [RefusedItem])
class QuarantinedOps extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get workspaceId => text()();
  IntColumn get seq => integer().nullable()();
  TextColumn get reason => text()();
  TextColumn get detail => text()();
  BlobColumn get envelope => blob()();
  DateTimeColumn get detectedAt => dateTime()();

  /// The refused envelope's author, when its header parsed. Null for bytes so
  /// malformed that there was no author to record.
  TextColumn get authorMemberId => text().nullable()();
  IntColumn get authorSeq => integer().nullable()();

  /// When a quarantined op became chain-valid and was re-admitted, or when an
  /// answered release was closed because the row's position had been taken.
  ///
  /// Rows are kept rather than deleted: a hostile reorder that healed is still
  /// something the user gets to inspect, and the timestamp is what separates
  /// "reordered and converged" from "withheld and still missing".
  DateTimeColumn get releasedAt => dateTime().nullable()();

  /// When a chain-successor release began for the row picked as the winner —
  /// stamped by `_releaseChainSuccessors` as its own committed statement just
  /// before it re-receives the winner (#620).
  ///
  /// The re-arm marker for an interrupted replay. A storage fault mid-replay
  /// rolls [releasedAt] back to null but leaves this timestamp standing, so the
  /// row reads `released_at IS NULL AND release_started_at IS NOT NULL` — "a
  /// release started that never finished" — and the next pull retries it. Only
  /// ever set on a winner (a fork/mismatch claimant is never selected as one),
  /// so the re-arm predicate matches interrupted replays alone, never a
  /// permanently standing fork.
  DateTimeColumn get releaseStartedAt => dateTime().nullable()();

  /// The decision the user recorded about this refused op, as an
  /// `AlarmResolution.code` — see `alarm_resolution.dart`. Null until a
  /// decision is made.
  ///
  /// A decided row is no longer *reportable*: the user has already answered
  /// it, so it must not ask again. The row itself is kept — the refusal
  /// happened, and hiding it would lose the record.
  TextColumn get resolution => text().nullable()();

  /// When the user recorded [resolution].
  DateTimeColumn get resolutionDecidedAt => dateTime().nullable()();

  /// When a *take upstream* decision reached the domain store.
  ///
  /// A take upstream is work, not a note: the held change is applied to the
  /// reduced state and then projected into the domain store, and only the
  /// second half puts it on the User's screen. A projection that fails leaves
  /// the change reduced but unseen — the decision is recorded and the work is
  /// still to be done.
  ///
  /// So this timestamp is null until the projection has succeeded, and a null
  /// one on a taken-upstream row is what the recovery walks. It is null for
  /// every other decision: nothing else has a projection to wait for.
  DateTimeColumn get resolutionProjectedAt => dateTime().nullable()();
}

/// What the server or an author stands accused of — the per-event vocabulary,
/// distinct from [QuarantinedOps]' per-op refusal reasons.
///
/// The two are not 1:1 in either direction. `own_writes_rollback` is detected on
/// a POST refusal and has no received envelope to quarantine at all; one chain
/// gap covers however many successors the gap refused. Rows are upserted by
/// `(workspaceId, kind, authorMemberId)` so a server re-serving the same evil on
/// every sync bumps [occurrenceCount] instead of flooding the table.
///
/// [resolvedAt] marks an accusation that no longer stands — a gap alarm whose
/// every refused row was later released. `SyncHealth.unresolvedAlarmCount`
/// counts the rows where it is null, which is why a heal has to clear it rather
/// than merely add a second row.
///
/// The unique index makes that upsert key a real constraint rather than a
/// convention `_raiseAlarm` happens to honour. It does not cover the
/// server-only alarms: SQLite reads distinct NULLs as distinct, so a null
/// [authorMemberId] is unconstrained and `_raiseAlarm`'s select-then-write stays
/// the mechanism for those. A sentinel author id would buy the constraint at the
/// cost of making "accused of nothing in particular" a member id, which is a
/// worse trade in a table whose whole content is an accusation about a member.
@TableIndex(
  name: 'integrity_alarms_key',
  columns: {#workspaceId, #kind, #authorMemberId},
  unique: true,
)
@DataClassName('IntegrityAlarmRow')
class IntegrityAlarms extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get workspaceId => text()();

  /// An `IntegrityAlarmKind.code` — see `chain_verifier.dart`.
  TextColumn get kind => text()();

  /// The author whose stream the alarm is about. Null when the accusation is
  /// against the server alone.
  TextColumn get authorMemberId => text().nullable()();
  TextColumn get detail => text()();

  /// The [QuarantinedOps] row this alarm was first raised for, when there was
  /// one. Null for alarms with no received envelope behind them.
  IntColumn get quarantineOpRowId => integer().nullable()();
  IntColumn get occurrenceCount => integer()();
  DateTimeColumn get firstDetectedAt => dateTime()();
  DateTimeColumn get lastDetectedAt => dateTime()();
  DateTimeColumn get resolvedAt => dateTime().nullable()();

  /// The decision the user recorded about this accusation, as an
  /// `AlarmResolution.code` — see `alarm_resolution.dart`. Null until a
  /// decision is made.
  ///
  /// A decision and a heal are different things. [resolvedAt] says the
  /// accusation no longer stands (the gap closed, the rows were released);
  /// [resolution] says the user answered it — took upstream, kept ours, or
  /// rejected it for good. A decided alarm stops being *actionable* while it
  /// stays *unresolved*, because the user still has to know it happened.
  TextColumn get resolution => text().nullable()();

  /// When the user recorded [resolution].
  DateTimeColumn get resolutionDecidedAt => dateTime().nullable()();

  /// The author's chain position this device's writes were reposted from, when
  /// the alarm is one the user can answer by keeping its own work.
  ///
  /// Set when the server was found to have lost writes it had already
  /// acknowledged: the client's own ops are still in the outbox, and keeping
  /// them means reposting from the last position the server and this device
  /// agreed on. Null for every other alarm, and null for the rollback alarm
  /// raised when the server holds a position this device never wrote — there
  /// is no agreed position to repost from.
  IntColumn get repostFromAuthorSeq => integer().nullable()();
}

/// The reduced value of one field of one entity. Visibility is decided at read
/// time against [RowTombstones]; nothing here is ever deleted by a tombstone.
@DataClassName('ReducedFieldRow')
class ReducedFields extends Table {
  TextColumn get collection => text()();
  TextColumn get entityId => text()();
  TextColumn get field => text()();
  TextColumn get valueJson => text()();

  @override
  Set<Column<Object>> get primaryKey => {collection, entityId, field};
}

/// The winning HLC behind each reduced field — the LWW comparison input.
@DataClassName('FieldClockRow')
class FieldClocks extends Table {
  TextColumn get collection => text()();
  TextColumn get entityId => text()();
  TextColumn get field => text()();
  IntColumn get wallMs => integer()();
  IntColumn get counter => integer()();
  TextColumn get memberIdHex => text()();

  @override
  Set<Column<Object>> get primaryKey => {collection, entityId, field};
}

/// Entity deletions. A field whose clock is newer than the tombstone's is
/// visible again — resurrection falls out of comparing at read time rather than
/// deleting rows, which also makes reduction order-independent.
@DataClassName('RowTombstoneRow')
class RowTombstones extends Table {
  TextColumn get collection => text()();
  TextColumn get entityId => text()();
  IntColumn get wallMs => integer()();
  IntColumn get counter => integer()();
  TextColumn get memberIdHex => text()();

  @override
  Set<Column<Object>> get primaryKey => {collection, entityId};
}

/// The Root this device pinned for one `(workspace, user)` escrow slot.
///
/// Trust on first successful unwrap, against the *passphrase* and not against
/// the server (ADR-0028): once [rootPk] is here, an escrow record signed by
/// anything else is a server-integrity alarm rather than a prompt.
///
/// [highestEscrowVersionSeen] is a per-slot high-water mark, and the scoping is
/// load-bearing: one shared across workspaces would let a busy slot's version
/// numbers mask a rollback in a quiet one.
@DataClassName('RootPinRow')
class RootPins extends Table {
  TextColumn get workspaceId => text()();
  TextColumn get userId => text()();

  /// Raw 32-byte Ed25519 Root public key.
  BlobColumn get rootPk => blob()();
  IntColumn get highestEscrowVersionSeen => integer()();
  DateTimeColumn get pinnedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId, userId};
}

/// The head of the cross-author control chain this device has *applied*.
///
/// [lastControlPayloadHash] is SHA-256 over the payload bytes of the last
/// control op that passed verification, which is what the next one must name.
/// [appliedCount] is what makes the zero-hash rule decidable: an all-zero
/// `prev_control_hash` is legal only while no control op has been applied, and
/// a zero hash arriving after that is a fork candidate, never a fresh start.
@DataClassName('ControlChainRow')
class ControlChainState extends Table {
  TextColumn get workspaceId => text()();
  BlobColumn get lastControlPayloadHash => blob()();
  IntColumn get appliedCount => integer()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId};
}

/// Every control op this device has **applied**, in seq order.
///
/// The recompute substrate for the grants view (#549). Grants and roles are
/// derived from these rows at read time rather than cached: control ops are few,
/// so there is nothing here worth a copy — and per the naming rule, a stored copy
/// would have to say so in its name and could then go stale. `controlChainState`
/// remains the fast head pointer over the same facts.
///
/// [certHlc] fields are the *certificate's* clock, not the op's: the fork
/// tie-break is "earliest cert HLC, then lowest author member id", and an op-level
/// clock would let a forking author move the tie by re-signing an envelope.
/// No secondary index: the `(workspaceId, seq)` primary key below already covers
/// the one read here — `WHERE workspace_id = ? AND quarantined_at IS NULL ORDER BY
/// seq` — and a declared index over the same two columns would only add a write
/// per control op.
@DataClassName('AppliedControlRow')
class AppliedControlLog extends Table {
  TextColumn get workspaceId => text()();

  /// The server's transport cursor for this op. The authorization verdict is
  /// positional against these numbers, which is why they are stored.
  IntColumn get seq => integer()();

  /// One of `control_payload.dart`'s served control types.
  TextColumn get controlType => text()();

  /// The unframed payload bytes, kept verbatim so the chain link — SHA-256 over
  /// exactly these bytes — is recomputable rather than remembered.
  BlobColumn get payloadBytes => blob()();
  BlobColumn get payloadHash => blob()();

  /// What this op named as its predecessor. Two rows sharing one value are a
  /// fork, which is the whole detection rule.
  BlobColumn get prevControlHash => blob()();
  TextColumn get authorMemberId => text()();

  /// The certificate's own HLC, flattened for ordering: `wall_ms`, then
  /// `counter`. The tie-break's first key.
  IntColumn get certWallMs => integer()();
  IntColumn get certCounter => integer()();
  DateTimeColumn get appliedAt => dateTime()();

  /// Set when a fork resolution put this op on the losing branch. Rows are kept
  /// rather than deleted: the log is evidence, and a quarantined branch is
  /// something the user gets to inspect.
  DateTimeColumn get quarantinedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId, seq};
}

/// The monotone `key_epoch` floor for one Workspace.
///
/// Raise-only, and consulted when **authoring**: a device refuses to build an
/// envelope below the floor, which is what makes a rotation stick rather than
/// being undone by the next offline write. Fixed at 0 by genesis; #554's verified
/// `rotate` control op is the only thing that will ever raise it in anger, and
/// until then the floor is exercised through the API and across restart.
///
/// Not named `cached_*` deliberately: this is not derived from anything. It is
/// the persisted high-water mark itself, and the raise-only API is its contract.
@DataClassName('EpochFloorRow')
class EpochFloors extends Table {
  TextColumn get workspaceId => text()();
  IntColumn get keyEpochFloor => integer()();
  DateTimeColumn get raisedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId};
}

/// This device's enrolment in a Workspace has not finished its **key plane**.
///
/// The ceremony registers the device in a Workspace and *then* adopts that
/// Workspace's epoch keys, so there is a window between the two in which the
/// device is registered and holds no key for a Workspace that may well be
/// encrypted. A row here says that window was entered and not left.
///
/// **Recorded rather than derived.** Nothing local says a Workspace is
/// encrypted when this device holds no key for it: epoch 0 has no control op,
/// and an encrypted Workspace with no content yet has nothing quarantined to
/// notice. The absence of a key is therefore not evidence of anything, and the
/// fact has to be written down to survive a crash.
///
/// Not named `cached_*` deliberately: this is not derived from anything. It is
/// the record of an unfinished ceremony, and its presence is the contract.
///
/// **Per device key, not per store.** The ceremony that writes the record is
/// the ceremony of *one* device key: the key it registers, and the key that
/// would hold the Workspace's epoch keys. A device that is set up again under
/// a new key runs a second ceremony over the same store, and the new key's
/// unfinished window is not the old key's window — the old key is enrolled and
/// holds its keys. A record that named only the Workspace would leave the old
/// device reading as half-enrolled after an attempt that failed, which is
/// exactly the state the ceremony writes the record to make visible.
///
/// Null is "not known": a row written before this column existed. Such a row
/// belongs to the device that owns this store, which is the only device that
/// could have written it.
@DataClassName('PendingKeyAdoptionRow')
class PendingKeyAdoptions extends Table {
  TextColumn get workspaceId => text()();
  TextColumn get userId => text()();

  /// The device key whose enrolment is unfinished here.
  TextColumn get deviceMemberId => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId, userId};
}

/// What this device's founding asked for.
///
/// A founding is a decision, and the decision is "encrypt every Workspace this
/// ceremony founds, from epoch 0" or "encrypt none of them". It used to be a
/// function argument, which meant it lived for exactly as long as the call: a
/// ceremony that stopped half-way and was resumed with the passphrase ran the
/// ceremony again with no argument to carry, and founded its Workspaces
/// unencrypted whatever the first attempt had asked for.
///
/// The row is written **before** the founding's escrow write, because the
/// window between the two is one of the windows a resume has to survive.
///
/// [rootPk] is the Root this device minted for the founding, and it is what
/// makes the row safe to keep. A founding that failed before its escrow landed
/// leaves a row naming a Root nobody escrowed; another device then founds the
/// account, and this device's row must not be read as a statement about an
/// account it never founded. So the row is honoured only when the Root
/// recovered from the escrow is the Root it names.
///
/// **One row per Root, and that is what keeps a choice from being lost.** A
/// founding that lands its escrow and then dies — before it pins the Root —
/// leaves this device reading `notEnrolled`, so a second founding is allowed to
/// start; its own escrow write is refused, but its row would otherwise
/// replace the row of the founding that did land, and the choice that founding
/// made would be gone. Keyed by the Root, both rows stand, and the escrow
/// picks the one that counts. The stale one is inert: a row is read only for
/// the Root in hand.
///
/// **No secret here.** A Root public key and a boolean are not key material,
/// so losing the row costs the choice and nothing else.
///
/// Not named `cached_*` deliberately: this is not derived from anything. It is
/// the record of a decision, and its absence is what a device that predates it
/// reads as "no choice was recorded".
@DataClassName('FoundingIntentRow')
class FoundingIntents extends Table {
  TextColumn get userId => text()();

  /// The Root public key this device minted for the founding.
  BlobColumn get rootPk => blob()();

  /// Whether the founding asked for every Workspace it founds to be encrypted
  /// from epoch 0.
  BoolColumn get encryptFromGenesis => boolean()();

  DateTimeColumn get recordedAt => dateTime()();

  /// The user and the Root the founding minted.
  ///
  /// The Root is part of the key rather than a column that merely travels with
  /// it, because a founding is identified by the Root it minted: two foundings
  /// are two rows, and neither may overwrite the other.
  @override
  Set<Column<Object>> get primaryKey => {userId, rootPk};
}

/// Whether this device has finished authoring its pre-enrolment domain store
/// into the log, per account.
///
/// Keyed by **user id**, not by device: a device re-enrolled under a different
/// account holds a store that account's log has never seen, so it walks again.
/// The row exists only once a pass *completed* — a mid-walk transport failure
/// leaves it absent, and the next sync resumes through the diff skip. An empty
/// store's walk is a trivially complete pass, so no `hasLocalData` gate is
/// needed and none exists.
///
/// [lastReportJson] is the completed pass's report, kept so a refusal
/// (`capture()` guards, #573) or an excluded row stays inspectable long after
/// the walk: refusals are permanent data anomalies rather than retryable
/// transport state, so they do **not** hold the marker open, and this row is the
/// only record that they happened.
///
/// Not named `cached_*`: the row is not derived from anything. It is the record
/// that an event happened, and its absence is the retry condition.
@DataClassName('InitialUploadStateRow')
class InitialUploadState extends Table {
  TextColumn get userId => text()();

  /// When the completed pass finished, epoch milliseconds UTC — the same grain
  /// the stack's injected `nowMs` reads, so nothing converts.
  IntColumn get completedAtUtcMs => integer()();

  TextColumn get lastReportJson => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {userId};
}

/// One position a verified prune op attested, and the hash it attested there.
///
/// The evidence that lets a device chain *past* history it never received. Plain
/// inserts, never edited — the same rule `op_log` follows, and for the same reason:
/// an attestation is something a signed op said, and what it said does not change.
///
/// Unique on `(workspace, author, author_seq)` because a chain position holds one
/// op: two prunes attesting one position with different hashes is exactly the
/// divergence `prune_attestation_divergence` accuses, and the constraint makes the
/// upsert key a real rule rather than a convention.
///
/// [pruneSeq] is kept so a row can always be traced back to the op that produced
/// it, the way `grants.granted_seq` is.
///
/// No `@TableIndex` over the position: the composite primary key
/// `{workspaceId, authorMemberId, authorSeq}` already enforces that uniqueness, so a
/// second index over the same columns in the same order would only add a B-tree and
/// a write per insert without adding a rule.
@DataClassName('PrunedAttestationRow')
class PrunedAttestations extends Table {
  TextColumn get workspaceId => text()();
  TextColumn get authorMemberId => text()();
  IntColumn get authorSeq => integer()();

  /// SHA-256 over the whole envelope that used to sit at this position — what a
  /// survivor's `prev_author_hash` is checked against once the op itself is gone.
  BlobColumn get envelopeHash => blob()();

  /// The transport seq of the prune op that attested this position.
  IntColumn get pruneSeq => integer()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId, authorMemberId, authorSeq};
}

/// The sync host's durable, ordered record of every change it has merged — local
/// writes and plugins' changes alike. A plugin's `deliver` reads the entries after
/// its cursor ([PluginCursors]); entries every cursor has passed are pruned.
///
/// `AUTOINCREMENT` so a sequence number is never reused after pruning. `change_id`
/// is unique: a crash between the merge commit and the outbox delete replays the
/// same change, and the unique key turns that into a single entry.
@DataClassName('ChangeSequenceRow')
class ChangeSequence extends Table {
  IntColumn get sequence => integer().autoIncrement()();

  TextColumn get changeId => text().unique()();

  /// `local`, or the id of the plugin that delivered it — so delivery never sends
  /// a change back to its own source.
  TextColumn get source => text()();

  TextColumn get changeJson => text()();
}

/// Plugin id → the highest sequence number its `deliver` has acknowledged.
@DataClassName('PluginCursorRow')
class PluginCursors extends Table {
  TextColumn get pluginId => text()();
  IntColumn get acknowledgedSequence => integer()();

  @override
  Set<Column<Object>> get primaryKey => {pluginId};
}

/// The text of the last version of each vault page this device saw, keyed by its
/// path inside the vault — the base a hand edit is read against. Private to the
/// device and never synced; clearing it loses nothing (the next start reads the
/// folder again).
class VaultPageBases extends Table {
  TextColumn get pagePath => text()();
  TextColumn get pageText => text()();

  @override
  Set<Column<Object>> get primaryKey => {pagePath};
}

/// A folder this device syncs through, and this device's author state in it.
///
/// One row per folder; the folder id is the one `folder.json` names. The author
/// state (next `author_seq`, last envelope hash, the segment being written) is the
/// truth about this device's own chain in the folder — never a cache — so a row
/// is never recomputed from the files.
@DataClassName('FolderSyncBindingRow')
class FolderSyncBindings extends Table {
  TextColumn get folderId => text()();

  /// Where the folder is: a path, or a persisted storage-access URI on Android.
  TextColumn get folderLocation => text()();

  /// This device's member directory name: its device node id as a canonical UUID.
  TextColumn get memberId => text()();
  TextColumn get deviceLabel => text()();
  BoolColumn get isActive => boolean()();

  /// Set in the transaction that enqueues the first upload, so it runs once.
  BoolColumn get snapshotEnqueued => boolean()();
  IntColumn get nextAuthorSeq => integer()();
  BlobColumn get lastEnvelopeHash => blob().nullable()();

  /// The segment file being appended to, how long it is as far as this device
  /// has recorded, and when its first record was written (epoch ms UTC).
  IntColumn get segmentNumber => integer()();
  IntColumn get segmentLengthBytes => integer()();
  IntColumn get segmentStartedAtMs => integer().nullable()();

  /// The highest host change-sequence number turned into a pending record.
  IntColumn get lastEnqueuedSequence => integer()();

  /// Changes skipped because their op was larger than a record may be. A
  /// count of what never reached the folder, shown in the plugin's health.
  IntColumn get oversizeSkippedCount => integer().withDefault(const Constant(0))();

  @override
  Set<Column<Object>> get primaryKey => {folderId};
}

/// Signed records waiting to reach the segment file. The local queue is the
/// durable hand-off; a row is deleted only after its bytes are on disk.
@DataClassName('FolderPendingAppendRow')
class FolderPendingAppends extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get folderId => text()();

  /// Unique, so a redelivered change cannot be queued twice.
  TextColumn get opId => text().unique()();
  IntColumn get authorSeq => integer()();

  /// The framed record (length prefix, envelope, checksum), ready to append.
  BlobColumn get record => blob()();
}

/// A member of a folder this device has paired with, and how far it has read them.
@DataClassName('FolderPeerRow')
class FolderPeers extends Table {
  TextColumn get folderId => text()();
  TextColumn get memberId => text()();
  BlobColumn get signPublicKey => blob()();
  TextColumn get deviceLabel => text()();
  IntColumn get pairedAtMs => integer()();

  /// The read cursor: the segment and byte offset just past the last record
  /// applied, and the chain head reached there.
  IntColumn get cursorSegment => integer()();
  IntColumn get cursorOffsetBytes => integer()();
  IntColumn get headAuthorSeq => integer()();
  BlobColumn get headEnvelopeHash => blob().nullable()();

  /// The hash of the frame that ends at the byte cursor. It differs from the chain
  /// head when the last frame was refused and skipped, and it is what a restored
  /// file must hold again to clear a rollback alarm. Null until a frame is read.
  BlobColumn get cursorFrameHash => blob().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {folderId, memberId};
}

/// Whether this device has walked its pre-existing domain rows into merge state.
///
/// A single row (`id = 1`), written after the last collection of the walk. Its
/// absence is the retry condition: a killed or failed walk leaves it unset and
/// the next start walks again, inserting only what is still missing. It lives in
/// the sync store beside the merge state it describes, so a recreated sync store
/// walks again while a rebuilt domain store (reprojected from merge state) does
/// not.
///
/// Not named `cached_*`: the row records that an event happened; nothing is
/// derived from it.
@DataClassName('MergeStateSeedingRow')
class MergeStateSeeding extends Table {
  IntColumn get id => integer()();

  /// When the walk finished, epoch milliseconds UTC.
  IntColumn get completedAtUtcMs => integer()();

  /// The completed walk's report: entities and fields inserted, rows excluded.
  TextColumn get reportJson => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// A change the host merged that still needs an op.
///
/// A local write made while the device was signed in carries the member id of
/// that session. The op-log bridge authors it into the log, and until it has,
/// the change lives only in merge state — so a process killed in that window
/// loses it: the next launch finds no trace of a change that still needs an op.
///
/// The row leaves when the bridge has authored the change or handed it back.
/// The record and the merge that caused it commit together, so no clock can
/// name a member without either an op or a record.
///
/// Not named `cached_*`: this is not derived from anything. It is the record
/// that a change still needs an op.
@DataClassName('UnauthoredChangeRow')
class UnauthoredChanges extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// The outbox row's own `change_id`. Unique, so a crash between the merge
  /// commit and the outbox delete replays the change into one record rather
  /// than two.
  TextColumn get changeId => text().unique()();

  TextColumn get collection => text()();
  TextColumn get entityId => text()();

  /// The member the change's clock names — the session that made it.
  TextColumn get memberIdHex => text()();

  /// The clock the change was merged at.
  IntColumn get wallMs => integer()();
  IntColumn get counter => integer()();

  /// The change itself, as the bridge will hand it over.
  TextColumn get changeJson => text()();
}

/// A range of one author's chain the User accepted as missing (#975).
///
/// The record of a decision: *for this device, positions *m*…*n* of this
/// author's chain never arrived, the User accepted that, and the change after
/// the hole named this hash as its predecessor*. Chain verification then
/// resumes on the far side of the hole instead of stopping at it.
///
/// Plain inserts, never edited and never deleted — the same rule
/// `pruned_attestations` follows, and for the same reason. A hole is
/// something a User agreed to, and what they agreed to does not change.
///
/// [lastMissingEnvelopeHash] is the hash of the envelope that used to sit at
/// [lastMissingAuthorSeq]. It is known only because the change *after* the hole
/// names it in its own signed header: the positions before it in the range are
/// gone, and their hashes with them. That is the whole of what is given up
/// across the hole, and it is why the range is recorded rather than just its
/// end.
@DataClassName('AcceptedChainHoleRow')
class AcceptedChainHoles extends Table {
  TextColumn get workspaceId => text()();
  TextColumn get authorMemberId => text()();

  /// The first position of the author's chain that never arrived.
  IntColumn get firstMissingAuthorSeq => integer()();

  /// The last position of the author's chain that never arrived, inclusive.
  IntColumn get lastMissingAuthorSeq => integer()();

  /// SHA-256 over the envelope that used to sit at [lastMissingAuthorSeq] — the
  /// predecessor hash the change after the hole names.
  BlobColumn get lastMissingEnvelopeHash => blob()();

  /// The [QuarantinedOps] row whose signed header supplied that hash: the held
  /// change just past the hole, the one the User decided about.
  IntColumn get definingQuarantineOpRowId => integer()();

  /// When the User decided.
  DateTimeColumn get decidedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey =>
      {workspaceId, authorMemberId, firstMissingAuthorSeq};
}

/// The record that a reduced entity still needs projecting into the domain store
/// (#1031).
///
/// The projector writes a different database, so projection cannot join the
/// transaction that reduces an op. Written in that same transaction, a pull that
/// fails — or a process that dies — between the reduction and the projection
/// leaves a row naming the entity, and the next pull projects it. The row leaves
/// only after `project` has returned. Projection is idempotent on reduced state,
/// so a row projected twice is harmless.
///
/// Not named `cached_*`: this is not derived from anything. It is the record that
/// a projection is owed.
@DataClassName('EntityAwaitingProjectionRow')
class EntitiesAwaitingProjection extends Table {
  TextColumn get workspaceId => text()();
  TextColumn get collection => text()();
  TextColumn get entityId => text()();

  @override
  Set<Column<Object>> get primaryKey => {workspaceId, collection, entityId};
}

@DriftDatabase(
  tables: [
    OpLog,
    Outbox,
    AuthorState,
    SyncCursors,
    QuarantinedOps,
    IntegrityAlarms,
    ReducedFields,
    FieldClocks,
    RowTombstones,
    RootPins,
    ControlChainState,
    AppliedControlLog,
    EpochFloors,
    InitialUploadState,
    PrunedAttestations,
    ChangeSequence,
    PluginCursors,
    MergeStateSeeding,
    UnauthoredChanges,
    VaultPageBases,
    FolderSyncBindings,
    FolderPendingAppends,
    FolderPeers,
    EntitiesAwaitingProjection,
    AcceptedChainHoles,
    PendingKeyAdoptions,
    FoundingIntents,
  ],
)
class SyncDatabase extends _$SyncDatabase {
  SyncDatabase(super.executor);

  /// v2 adds the pinned-Root and control-chain tables (#548); v3 adds
  /// `sync_cursors.last_sync_completed_at` (#550); v4 adds the integrity-alarm
  /// store, the quarantine and op-log columns the chain verdict needs, and the
  /// three indexes it reads through (#551); v5 adds the applied-control log the
  /// grants view is derived from and the per-Workspace `epoch_floor` (#549);
  /// v6 turns the documented integrity-alarm upsert key into a constraint; v7
  /// adds the per-account initial-upload marker (#591); v8 adds the prune
  /// attestations the verified chain floor is built from (#555); v9 adds
  /// `quarantined_ops.release_started_at`, the interrupted-chain-replay re-arm
  /// marker (#620); v10 adds the sync host's durable change sequence and its
  /// per-plugin cursors; v11 adds the marker that the pre-existing domain rows were
  /// walked into merge state; v12 adds the record of a merged change that still
  /// needs an op; v13 adds the vault plugin's private base copies of pages; v14
  /// adds the columns that record the user's decision on an integrity alarm or
  /// a refused op (#575); v15 adds the column that records whether a take
  /// upstream reached the domain store (#575); v16 adds the record of a reduced
  /// entity that still needs projecting (#1031); v17 adds the marker that a
  /// grant re-check is owed (#1032); v18 adds the accepted chain holes — the
  /// ranges of a chain the user accepted as missing (#975); v19 adds the record
  /// of an enrolment that stopped before it adopted a Workspace's epoch keys
  /// (#993); v20 adds the record of what a founding asked for, so a resumed
  /// founding keeps its choice to encrypt from the start (#1000); v21 adds the
  /// two outbox columns that record which device key signed a row and whether
  /// its write was carried over to a later key (#974); v22 adds the column that
  /// says which device key an enrolment's key adoption is pending for, so a
  /// device that is set up again under a new key does not leave the old one
  /// reading as half-enrolled (#974); v23 adds the three tables the op-log
  /// folder plugin keeps — its folder binding with this device's author state,
  /// the signed records waiting for the file, and the paired devices with their
  /// read cursors (#917); v24 moves a folder's alarms and refused records to the
  /// folder's own key in `workspace_id`.
  @override
  int get schemaVersion => supportedSchemaVersion;

  /// The schema version this build reads and writes.
  ///
  /// The number the store's file carries in `PRAGMA user_version`. A file
  /// carrying a **higher** version was written by a newer build, and this
  /// build refuses it: the op log is the evidence every merge verdict is
  /// derived from, and a build that cannot read it must not relabel it.
  static const int supportedSchemaVersion = 24;

  /// A device that already holds a log keeps every row of it: each step is
  /// `CREATE TABLE`s, an `ADD COLUMN`, a `CREATE INDEX` or a backfill, and v24
  /// re-keys rows. No step deletes one.
  ///
  /// The steps are sequential `if (from < n)` rather than exclusive branches so
  /// that a device upgrading straight from v1 runs all of them, in order.
  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (migrator) => migrator.createAll(),
        onUpgrade: (migrator, from, to) async {
          // A store written by a newer build. Drift calls
          // `onUpgrade` for **any** version difference, a downgrade included,
          // so this is where an older build meets a newer file. Refuse before
          // touching anything: the file keeps its version and every row, and
          // the app says the data belongs to a newer Jeeves instead of
          // relabelling it with a version this build does not understand.
          if (from > to) {
            throw StoreVersionTooNewError(
              storeName: 'op log',
              storedVersion: from,
              supportedVersion: to,
            );
          }
          if (from < 2) {
            await migrator.createTable(rootPins);
            await migrator.createTable(controlChainState);
          }
          if (from < 3) {
            await migrator.addColumn(syncCursors, syncCursors.lastSyncCompletedAt);
          }
          if (from < 4) {
            // The alarm table **as v4 had it**, written out rather than created
            // from the current class.
            //
            // The class carries the columns v12 added, and creating the table
            // from it would give a device upgrading from before v4 a table that
            // already has them — so the v12 step would add them a second time.
            // A duplicate column fails the whole migration, and a store that
            // cannot open is a device that cannot sync.
            //
            // This is the ladder's premise made concrete: each step leaves the
            // schema that version had, so the steps after it can add what they
            // add. The shape below is v4's, and it does not change again.
            await customStatement('''
CREATE TABLE integrity_alarms (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  workspace_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  author_member_id TEXT,
  detail TEXT NOT NULL,
  quarantine_op_row_id INTEGER,
  occurrence_count INTEGER NOT NULL,
  first_detected_at TEXT NOT NULL,
  last_detected_at TEXT NOT NULL,
  resolved_at TEXT
)''');
            await migrator.addColumn(quarantinedOps, quarantinedOps.authorMemberId);
            await migrator.addColumn(quarantinedOps, quarantinedOps.authorSeq);
            await migrator.addColumn(quarantinedOps, quarantinedOps.releasedAt);
            await migrator.addColumn(opLog, opLog.appliedAt);
            await migrator.addColumn(opLog, opLog.refusedReason);
            // Everything logged before v4 was logged *after* a successful
            // apply, so the backfill is exact rather than a guess: leaving
            // `applied_at` null would make every pre-existing row read as
            // "logged, never applied".
            await customStatement(
              'UPDATE op_log SET applied_at = received_at WHERE applied_at IS NULL',
            );
            // Before v4 nothing enforced one op per chain slot, so a server that
            // re-served one author position under two transport seqs left two
            // rows that were both legal under the `(workspace_id, seq)` primary
            // key. Creating the unique index on such a store throws, and because
            // the whole `onUpgrade` is one migration the store then fails to open
            // on every launch — with a bare SQLite message naming only the index.
            await _refuseDuplicateKeysBeforeUniqueIndex(
              table: 'op_log',
              keyColumns: const ['workspace_id', 'author_member_id', 'author_seq'],
              invariant: 'one op per (workspace, author, author_seq) chain slot',
              recovery: 'delete and recreate this sync store',
            );
            await migrator.create(opLogAuthorChain);
            await migrator.create(opLogAuthorOpId);
            await migrator.create(quarantinedOpsAuthorChain);
          }
          if (from < 5) {
            // Two new tables, no index — each carries the primary key its own
            // reads are served by. Nothing is backfilled: a device upgrading here
            // has applied no control op under the #549 rules, and its
            // `epoch_floor` is genuinely unset rather than zero-by-decree — the
            // raise-only API reads an absent row as the 0 floor genesis fixes.
            await migrator.createTable(appliedControlLog);
            await migrator.createTable(epochFloors);
          }
          if (from < 6) {
            // The alarm upsert key was documented from v4 and honoured only by
            // `_raiseAlarm`'s select-then-write, so a store carrying a duplicate
            // is possible even though no code path aims for one.
            await _refuseDuplicateKeysBeforeUniqueIndex(
              table: 'integrity_alarms',
              keyColumns: const ['workspace_id', 'kind', 'author_member_id'],
              invariant: 'one standing accusation per (workspace, kind, author)',
              recovery: 'delete and recreate this sync store',
            );
            await migrator.create(integrityAlarmsKey);
          }
          if (from < 7) {
            // One new table, no backfill. An absent row is exactly the right
            // answer for a device that predates the marker: it has never
            // authored its store into the log, so it walks — and the walk is
            // idempotent, so a device that somehow had would skip everything.
            await migrator.createTable(initialUploadState);
          }
          if (from < 8) {
            // One new table, no index and no backfill: its composite primary key is
            // the uniqueness constraint, and a device upgrading here has received no
            // prune op, so it genuinely has no attestations rather than an empty set
            // by decree. Every byte of its log, quarantine and reduced state
            // survives untouched.
            await migrator.createTable(prunedAttestations);
          }
          if (from < 9) {
            // One nullable column, no backfill: a null reads as "no release was
            // ever interrupted for this row", which is exactly right for every
            // pre-existing quarantine row — the marker only ever names a release
            // this device itself started and a storage fault cut short. Every
            // byte of the existing quarantine survives untouched.
            await migrator.addColumn(
              quarantinedOps,
              quarantinedOps.releaseStartedAt,
            );
          }
          if (from < 10) {
            // The sync host's change sequence and plugin cursors: two new
            // tables, nothing altered or backfilled. Merge state stays exactly
            // where it was.
            await migrator.createTable(changeSequence);
            await migrator.createTable(pluginCursors);
          }
          if (from < 11) {
            // One new table, nothing altered or backfilled. An absent marker is
            // exactly right for a device that predates it: it has not walked.
            await migrator.createTable(mergeStateSeeding);
          }
          if (from < 12) {
            // One new table, nothing altered or backfilled. An empty table is
            // exactly right for a device that predates it: nothing was
            // recorded, because nothing had yet been merged under a member id
            // that no op carried. Every row of the log, the outbox and the
            // merge state survives untouched.
            await migrator.createTable(unauthoredChanges);
          }
          if (from < 13) {
            // One new table: private copies of vault pages, not user data.
            await migrator.createTable(vaultPageBases);
          }
          if (from < 14) {
            // Five new columns, nothing altered or backfilled. Every one of
            // them is null until the user decides something, which is exactly
            // right for a device that predates the decision: nothing has been
            // decided yet.
            await migrator.addColumn(integrityAlarms, integrityAlarms.resolution);
            await migrator.addColumn(
              integrityAlarms,
              integrityAlarms.resolutionDecidedAt,
            );
            await migrator.addColumn(
              integrityAlarms,
              integrityAlarms.repostFromAuthorSeq,
            );
            await migrator.addColumn(quarantinedOps, quarantinedOps.resolution);
            await migrator.addColumn(
              quarantinedOps,
              quarantinedOps.resolutionDecidedAt,
            );
          }
          if (from < 15) {
            // One new nullable column, no backfill. A null reads as "no take
            // upstream has been waiting for a projection", which is exactly
            // right for a device that predates the decision: nothing has been
            // decided yet, so nothing is waiting to reach the domain store.
            await migrator.addColumn(
              quarantinedOps,
              quarantinedOps.resolutionProjectedAt,
            );
          }
          if (from < 16) {
            // One new table, nothing altered or backfilled: a device that
            // predates it owes no projection it could have recorded.
            await migrator.createTable(entitiesAwaitingProjection);
          }
          if (from < 17) {
            // One nullable column, no backfill: null is right for every existing
            // store, because an obligation a previous build held lived in memory
            // and died with its process.
            await migrator.addColumn(syncCursors, syncCursors.rebuildRequiredAt);
          }
          if (from < 18) {
            // One new table, nothing altered or backfilled. A device that
            // predates it has accepted no hole, and an absent hole is exactly
            // right for such a device: its chain floor is still made of prune
            // attestations alone.
            await migrator.createTable(acceptedChainHoles);
          }
          if (from < 19) {
            // Additive only: existing devices have no pending adoption record.
            await migrator.createTable(pendingKeyAdoptions);
          }
          if (from < 20) {
            // One new table, nothing altered or backfilled. A device that
            // predates it recorded no choice, so it resumes as it always did:
            // without a recorded choice there is nothing to honour, and the
            // absence is exactly right for such a device.
            await migrator.createTable(foundingIntents);
          }
          if (from < 21) {
            // Two new columns on the outbox, and a backfill of the first.
            //
            // The backfill is exact rather than a guess: every row that
            // predates this column was signed by exactly one device key, and
            // the row's own envelope names it in the header. A row whose
            // envelope does not parse keeps a null — the row is unreadable
            // anyway, and a guessed author would be a lie the outbox's own
            // comparisons would then act on.
            await migrator.addColumn(outbox, outbox.authorMemberId);
            await migrator.addColumn(outbox, outbox.carriedOverAt);
            await _backfillOutboxAuthorMemberIds();
          }
          if (from < 22) {
            // The column that says whose enrolment is unfinished. A row written
            // before it existed keeps a null, which reads as "this store's own
            // device" — the only device that could have written it.
            //
            // **Only for a store that already had the table.** A store older
            // than v19 gets the table created above, in the shape this build
            // defines — column and all — so adding the column again would
            // fail on a duplicate.
            if (from >= 19) {
              await migrator.addColumn(
                pendingKeyAdoptions,
                pendingKeyAdoptions.deviceMemberId,
              );
            }
          }
          if (from < 23) {
            // Three new tables for the op-log folder plugin. Nothing is
            // altered, backfilled, moved or dropped.
            await migrator.createTable(folderSyncBindings);
            await migrator.createTable(folderPendingAppends);
            await migrator.createTable(folderPeers);
          }
          if (from < 24) {
            await _moveFolderRowsToFolderKey();
          }
        },
      );

  /// Re-key a folder's alarms and refused records from the bare folder id to
  /// `folder:<folder id>`.
  ///
  /// A row is a folder's when it sits under a bound folder's id and names that
  /// folder's own member or one of its paired peers. A folder's refusal also has
  /// no `seq`. The `folder:` prefix is written out here because a migration keeps
  /// the value it shipped with.
  Future<void> _moveFolderRowsToFolderKey() async {
    for (final (table, condition) in <(TableInfo, String)>[
      (integrityAlarms, ''),
      (quarantinedOps, 'seq IS NULL AND '),
    ]) {
      final name = table.actualTableName;
      await customUpdate(
        "UPDATE $name SET workspace_id = 'folder:' || workspace_id "
        'WHERE $condition('
        'EXISTS (SELECT 1 FROM folder_sync_bindings b '
        'WHERE b.folder_id = $name.workspace_id AND b.member_id = $name.author_member_id) '
        'OR EXISTS (SELECT 1 FROM folder_peers p '
        'WHERE p.folder_id = $name.workspace_id AND p.member_id = $name.author_member_id))',
        updates: {table},
      );
    }
  }

  /// Fill `outbox.author_member_id` from each row's own signed header.
  ///
  /// **The header is the only witness there is.** The column is new, so no row
  /// carries it yet, but every row was signed once by one device key and the
  /// signed header names that key. Reading it back is therefore a
  /// reconstruction, not an attribution.
  ///
  /// A row whose envelope does not parse is left null rather than guessed: it
  /// is a row no reader can use, and an invented author would be acted on by
  /// the flush and the own-writes comparison as if it were true.
  Future<void> _backfillOutboxAuthorMemberIds() async {
    final rows = await customSelect(
      'SELECT id, envelope FROM outbox',
      readsFrom: {outbox},
    ).get();
    for (final row in rows) {
      String? memberId;
      try {
        memberId =
            OpHeader.parse(splitEnvelope(row.read<Uint8List>('envelope')).header)
                .authorMemberId;
      } on SyncRejection {
        memberId = null;
      }
      if (memberId == null) continue;
      await customStatement(
        'UPDATE outbox SET author_member_id = ? WHERE id = ?',
        [memberId, row.read<int>('id')],
      );
    }
  }

  /// Fail the migration with the invariant and the recovery spelled out, rather
  /// than letting `CREATE UNIQUE INDEX` fail on rows that predate the rule.
  ///
  /// Failing loud is the deliberate choice over de-duplicating first. ADR-0026
  /// makes the received log *the client's* evidence, and evidence is not edited
  /// to make a schema change succeed — a `DELETE … GROUP BY` here would silently
  /// destroy the very second row that proves the server re-served a spent slot.
  /// The cost is bounded because no store the server has ever seen exists before
  /// the #553 cutover: stores ship empty, and the dev and harness stores that can
  /// hold pre-rule rows are disposable. So the honest answer is to name what is
  /// wrong and stop, not to quietly launder it.
  ///
  /// Rows with a null key column are skipped, matching SQLite's unique-index
  /// semantics — distinct NULLs are distinct there, so grouping them would refuse
  /// a store the index would have accepted.
  Future<void> _refuseDuplicateKeysBeforeUniqueIndex({
    required String table,
    required List<String> keyColumns,
    required String invariant,
    required String recovery,
  }) async {
    final quoted = [for (final column in keyColumns) '"$column"'];
    final notNull = quoted.map((column) => '$column IS NOT NULL').join(' AND ');
    final duplicateKeyRows = await customSelect(
      'SELECT COUNT(*) AS duplicate_key_count FROM ('
      'SELECT 1 FROM "$table" WHERE $notNull '
      'GROUP BY ${quoted.join(', ')} HAVING COUNT(*) > 1)',
    ).get();
    final duplicateKeyCount = duplicateKeyRows.first.read<int>('duplicate_key_count');
    if (duplicateKeyCount == 0) return;
    throw StateError(
      'sync store migration refused: "$table" holds $duplicateKeyCount key(s) '
      'with more than one row, violating the invariant this migration makes a '
      'constraint — $invariant. The rows are evidence and are not de-duplicated '
      'to let the migration through; to recover, $recovery.',
    );
  }
}
