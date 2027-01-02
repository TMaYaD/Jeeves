/// Local-first GTD database backed by Drift.
///
/// Accepts any Drift [QueryExecutor] so the same class serves both production (a
/// `SqliteAsyncDriftConnection` over `jeeves_domain.sqlite`, wrapped in
/// `DatabaseConnection.delayed`) and tests (`NativeDatabase.memory()`).
///
/// **Drift owns the schema, and every table is a real table.** The store is a
/// file of its own, created by [MigrationStrategy.onCreate] — the previous store
/// was PowerSync-managed, its application-visible names were views over
/// `ps_data__*`, and it is deleted rather than converted (see
/// `domain_store_io.dart`). A device whose local op log holds
/// reduced state has it projected into the fresh file at first open; a device
/// without one starts empty.
///
/// Schema changes are ordinary Drift migrations from there: bump [schemaVersion]
/// and add a step to `onUpgrade`. Structural `ALTER TABLE` works again, which it
/// did not while the targets were views. `schema_baseline_test.dart` pins both
/// the shape `onCreate` builds and each `onUpgrade` step's effect.
library;

import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart';
import '../utils/uuid.dart';

import 'daos/action_dao.dart';
import 'daos/capture_dao.dart';
import 'daos/focus_session_dao.dart';
import 'daos/habit_dao.dart';
import 'daos/habit_focus_dao.dart';
import 'daos/place_dao.dart';
import 'daos/project_dao.dart';
import 'daos/search_dao.dart';
import 'daos/starts_after_dao.dart';
import 'daos/tag_dao.dart';
import 'daos/sprint_dao.dart';
import 'daos/time_log_dao.dart';
import 'daos/time_window_dao.dart';
import 'daos/todo_dao.dart';
import 'daos/user_preferences_dao.dart';
import '../sync/domain_op_capture.dart';
import 'store_refusal_error.dart';
import 'tables.dart';

export 'tables.dart';
// The refusal a completion throws when it cannot write the minutes the user
// typed by hand (issue #1347). Exported here so a caller of the database API
// can catch it without reaching into the DAO.
export 'daos/action_dao.dart' show ManualTimeLogRefused;
export 'daos/focus_session_dao.dart'
    show SessionAlreadyClosed, UnfinishedSurfaceRefused;

part 'gtd_database.g.dart';

@DriftDatabase(
  tables: [Todos, Tags, TodoTags, TimeLogs, Sprints, FocusSessions, FocusSessionTasks, FocusSessionDispositions, FocusSessionPlanningBypasses, FocusSessionReschedules, OutcomeBypassDecisions, UserPreferences, Captures, CaptureAttachments, CaptureOutcomes, CaptureTags, Actions, Places, TimeWindows, Projects, OutcomeStartsAfter, LocalMigrationMarkers, PendingChanges, DeviceClockIdentity, Habits, HabitCommitments, HabitCheckIns, HabitInactivePeriods, HabitTags, HabitTimeLogs, HabitSprints],
  daos: [TagDao, TodoDao, TimeLogDao, SprintDao, FocusSessionDao, CaptureDao, ActionDao, HabitDao, HabitFocusDao, PlaceDao, TimeWindowDao, ProjectDao, StartsAfterDao],
)
class GtdDatabase extends _$GtdDatabase {
  GtdDatabase(super.executor, {this.opCapture = const NoopDomainOpCapture()});

  /// The op-log capture seam every DAO write path describes its effect
  /// through. Defaults to the no-op, which is what an un-enrolled device stays
  /// on for ever — it authors nothing. `sync_lifecycle.dart` binds it on
  /// activation.
  final DomainOpCapture opCapture;

  /// The transactional write primitive: a capturing scope **is** one
  /// transaction. Runs [body] inside [transaction] and inside a capture scope,
  /// so scope lifetime and transaction lifetime are the same object's lifetime.
  /// Everything the DAO describes through [opCapture] inside it is buffered,
  /// coalesced per entity, and emitted only once the transaction has
  /// committed — a rolled-back write is never signed and queued, and a
  /// committed write can never lose its op (the two failure directions #598
  /// closed).
  ///
  /// Scopes nest; only the outermost emits, and the inner [transaction] a
  /// nested `capturing` opens is a savepoint that merges into the outer commit
  /// (drift ≥ 2.0 nested transactions). The scope is identified by the token
  /// [DomainOpCapture.beginScope] returns, not by stack position, so two
  /// overlapping un-awaited calls cannot close each other's scope.
  ///
  /// **The scope rides the zone the body runs in** — every effect described
  /// anywhere inside [body], at any nesting depth and across every `await`, is
  /// filed into *this* scope, and a nested `capturing` is this scope's child.
  /// That is not a nicety: this method opens its scope as its first
  /// synchronous statement while [body] waits behind drift's `ensureOpen`, so two
  /// un-awaited calls always both open before either body runs, and "the scope
  /// begun most recently" would attribute the first caller's writes to the
  /// second — signing a rolled-back write, or discarding a committed one's op
  /// when the second rolls back. [DomainOpCapture.beginScope] is called before
  /// the zone is entered, so the parent it records is the *enclosing* scope
  /// rather than an overlapping stranger.
  ///
  /// Every domain write — a single DAO method or a multi-DAO service
  /// composition — runs its whole body (transaction, writes and post-commit
  /// view notifies) through this. Composing writes with a bare [transaction]
  /// instead is refused; see the [transaction] override.
  Future<T> capturing<T>(Future<T> Function() body) async {
    final scope = opCapture.beginScope();
    T result;
    try {
      result = await opCapture.runInScope(
        scope,
        () => _capturedTransaction(() async {
          final bodyResult = await body();
          // Inside the transaction, so the staged effects commit or roll back
          // with the domain rows they describe.
          await opCapture.stageInTransaction(scope, this);
          return bodyResult;
        }),
      );
    } catch (_) {
      opCapture.rollbackScope(scope);
      rethrow;
    }
    await opCapture.commitScope(scope);
    return result;
  }

  /// A transaction for work that must **never** author ops: the one
  /// deliberate un-captured write path, and read-only snapshots.
  ///
  /// Its write-path callers are [DomainProjector], which materialises reduced
  /// state that is already on the op log (re-authoring it would be a feedback
  /// loop), and read-only snapshots that must not straddle a write — a read
  /// that another write commits between would see two states of one row.
  /// Runs [action] inside a
  /// real [transaction] but marks the capturing zone, so nested DAO writes it
  /// makes (the projector's own `customStatement`s never describe effects, but
  /// the marker keeps the [transaction] guard satisfied) do not trip the guard.
  ///
  /// It also **masks** any enclosing capture scope, so "authors nothing" is
  /// enforced rather than incidental: nested inside a [capturing] body, a
  /// described effect throws instead of being filed into that body's scope.
  Future<T> uncapturedTransaction<T>(Future<T> Function() action) =>
      opCapture.runInScope(null, () => _capturedTransaction(action));

  /// Runs [action] inside a real drift [transaction], having first marked the
  /// current zone as a capturing zone so the [transaction] override lets the
  /// nested call through. Shared by [capturing] and [uncapturedTransaction] —
  /// the two, and only two, legitimate ways to open a domain-store transaction.
  Future<T> _capturedTransaction<T>(Future<T> Function() action) => runZoned(
        () => super.transaction(action),
        zoneValues: {_capturingZoneKey: true},
      );

  /// Runs a schema-migration [body] with the [transaction] guard held open,
  /// but — unlike [_capturedTransaction] — WITHOUT opening a transaction of its
  /// own. Drift's `Migrator` recreate steps (e.g. `alterTable`) open their own
  /// `transaction` on this db object, which hits the [transaction] override,
  /// *and* toggle `PRAGMA foreign_keys` immediately outside that transaction —
  /// a sequence sqlite only honours when nothing has already wrapped the
  /// migration in an outer transaction (the pragma is silently a no-op inside
  /// one). So this marks the zone and nothing more: the migrator keeps
  /// ownership of the transaction boundary, and the marker keeps the guard
  /// satisfied while it does. Migrations are the same op-free category as
  /// [uncapturedTransaction] — they run during `onCreate`/`onUpgrade`, before
  /// any DAO write path is live, so nothing describes an effect and nothing is
  /// ever signed or queued. The capture scope is masked for the same reason
  /// [uncapturedTransaction] masks it — nothing a migration does may be filed
  /// into a scope.
  Future<T> _duringMigration<T>(Future<T> Function() body) =>
      opCapture.runInScope(
        null,
        () => runZoned(body, zoneValues: {_capturingZoneKey: true}),
      );

  /// Marks a zone opened by [capturing] / [uncapturedTransaction] / a schema
  /// migration ([_duringMigration]). Present ⇒ a [transaction] call is inside a
  /// sanctioned scope; absent ⇒ refuse.
  static final Object _capturingZoneKey = Object();

  /// Refuses a bare domain-store [transaction] opened outside a capturing zone.
  ///
  /// Post-flip a bare `transaction` composing capturing DAO writes emits each
  /// DAO's ops the moment that DAO returns — while the outer transaction is
  /// still open — so a later rollback leaves the op log asserting a write the
  /// store never kept. Refusing loudly beats corrupting quietly: domain writes
  /// go through [capturing]; writes that must author nothing go through
  /// [uncapturedTransaction].
  ///
  /// **The guard's reach is the db object, honestly.** This override intercepts
  /// only `GtdDatabase.transaction` — calls made on the database object. A DAO
  /// is a `DatabaseAccessor`, so a DAO-internal bare `transaction(...)`
  /// dispatches through `DatabaseConnectionUser.transaction` and bypasses this
  /// override entirely. The invariant "the broken shape cannot be composed
  /// silently" therefore holds at the db-object level — which is where the
  /// service/import compositions that #598 fixed live — and, after the collapse
  /// that leaves no DAO spelling `transaction` at all, in practice everywhere;
  /// but the enforcement itself reaches only db-object callers.
  @override
  Future<T> transaction<T>(Future<T> Function() action,
      {bool requireNew = false}) {
    if (Zone.current[_capturingZoneKey] != true) {
      throw StateError(
        'Domain writes go through GtdDatabase.capturing, which is the '
        'transaction boundary; a bare GtdDatabase.transaction is refused so a '
        'rolled-back write can never leave a signed op behind. For writes that '
        'must never author ops, use GtdDatabase.uncapturedTransaction.',
      );
    }
    return super.transaction(action, requireNew: requireNew);
  }

  /// Plain-class DAO for universal search (no code generation required).
  late final SearchDao searchDao = SearchDao(this);

  /// DAO for synced key-value user preferences.
  late final UserPreferencesDao userPreferencesDao = UserPreferencesDao(this);

  @override
  int get schemaVersion => supportedSchemaVersion;

  /// The schema version this build reads and writes.
  ///
  /// The number the store's file carries in `PRAGMA user_version`. A file
  /// carrying a **higher** version was written by a newer build, and this
  /// build refuses it: opening it would relabel the file with a version it
  /// does not understand, and the newer build would then find a store it
  /// believes is old.
  static const int supportedSchemaVersion = 25;

  /// Completes with the [OpeningDetails] of this store's one open.
  ///
  /// **The migration runs on the first query, not at construction.** Production
  /// wraps the executor in `DatabaseConnection.delayed` (`database_provider.dart`),
  /// so anything read off this object immediately after building it reports the
  /// pre-migration state. A caller that has to act on "did this launch upgrade the
  /// schema?" therefore issues a query to force the open and awaits this.
  ///
  /// Fed from [MigrationStrategy.beforeOpen], which drift runs on **every**
  /// successful open, so the future completes on a launch that migrates
  /// nothing. Feeding it from `onUpgrade` instead would leave it unresolved for
  /// ever on such a launch, and hang the caller.
  ///
  /// **A migration that throws leaves it pending**: `beforeOpen` never runs,
  /// and the error surfaces through the query that forced the open. Force the
  /// open with a query first, and await this after it.
  ///
  /// It completes with a [StoreVersionTooNewError] when the open was refused
  /// (see [_failOpen]), so a caller awaiting it learns why rather than hanging.
  /// Any other migration failure is not routed here.
  Future<OpeningDetails> get opened => _opened.future;

  final Completer<OpeningDetails> _opened = Completer<OpeningDetails>();

  /// Completes [opened] with [error] when the open failed.
  ///
  /// [opened] is fed from `beforeOpen`, which drift runs only after the
  /// migration succeeded. A refused open never reaches it, so without this the
  /// future would stay unresolved and a caller awaiting it would hang for ever.
  void _failOpen(Object error) {
    if (_opened.isCompleted) return;
    _opened.completeError(error);
    // Nobody may be awaiting this future yet, and an error nobody listens for
    // is reported as unhandled. `ignore()` marks it as handled.
    _opened.future.ignore();
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
        beforeOpen: (details) async {
          if (!_opened.isCompleted) _opened.complete(details);
        },
        // Every migration entry point runs inside [_duringMigration]: drift's
        // recreate steps open a `transaction` on this db object, which the
        // [transaction] guard would otherwise refuse (a migration is outside
        // any [capturing] scope). Migrations author no ops, so the marker lets
        // them through without weakening the guard's runtime teeth.
        onCreate: (m) => _duringMigration(() async {
          await m.createAll();
          // A fresh store has no pre-existing tags to convert: mark the
          // time-context conversion done so it never runs here.
          await customStatement(
            'INSERT INTO local_migration_markers (name, completed_at) '
            "VALUES ('time_context_tag_conversion', "
            "strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))",
          );
          await ensureDeviceClockIdentity();
        }),
        onUpgrade: (m, from, to) => _duringMigration(() async {
          // A store written by a newer build. Drift calls
          // `onUpgrade` for **any** version difference, a downgrade included,
          // so this is where an older build meets a newer file. Refuse before
          // touching anything: the file keeps its version and every row, and
          // the app says the data belongs to a newer Jeeves instead of
          // relabelling it with a version this build does not understand.
          if (from > to) {
            final refusal = StoreVersionTooNewError(
              storeName: 'domain read model',
              storedVersion: from,
              supportedVersion: to,
            );
            _failOpen(refusal);
            throw refusal;
          }
          // v2 (issue #604): drop `todos.time_spent_minutes`, a denormalised
          // time-spent cache with no write path — time spent is derived from
          // `SUM(time_logs)` at read time. The column carried nothing on a v1
          // store: every row held the declared `0`, so this loses no data.
          //
          // A recreate rather than `ALTER TABLE ... DROP COLUMN`: that statement
          // needs sqlite 3.35, and the bundled library's version is a property
          // of whatever `sqlite3_flutter_libs` build a device ended up with.
          // `alterTable` copies the surviving columns into a table built from
          // the current declaration, re-creates the indices, and cycles
          // `PRAGMA foreign_keys` itself, so `time_logs.task_id` survives the
          // swap.
          if (from < 2) {
            await m.alterTable(
              TableMigration(todos, newColumns: [todos.projectId]),
            );
          }
          // v3 (issue #605): drop `UNIQUE (name, type)` from `tags`. Tag ids are
          // client-random, so two devices each creating "Alice"/`person` offline
          // reduce to two entities — and this table is a projection of reduced
          // state, which therefore has to be able to hold two rows. The constraint
          // made [DomainProjector]'s id-addressed insert raise instead, rolling
          // back every entity in the pull batch. `(name, type)` is now an eventual
          // invariant `DomainReconciler` folds towards (ADR-0043).
          //
          // A recreate for the same reason as v2 — the constraint is a table
          // constraint, so there is no `ALTER TABLE` that removes it. `alterTable`
          // copies every column into a table built from the current declaration,
          // re-creates the explicit indices, and skips the `sqlite_autoindex` the
          // dropped constraint owned; it runs inside drift's own transaction, so an
          // interruption rolls the whole swap back. No row and no column is lost —
          // including the `capture_tags` rows already orphaned by `merge` (#645),
          // which survive as the dangling references they were.
          if (from < 3) {
            await m.alterTable(TableMigration(tags));
          }
          // v4 (share-sheet capture): add the device-local `capture_attachments`
          // table. Purely additive — no existing row is touched.
          if (from < 4) {
            await m.createTable(captureAttachments);
          }
          // v5 (issue #823): drop `todos.clarified`. Every write path stored
          // `true` — an unclarified item is a Capture, and "has this been
          // clarified?" is a Capture's `clarified_at` — so the column held a
          // constant and nothing reads it. Same recreate as v2: every row and
          // every other column is copied unchanged, children keep their parent,
          // and an interruption rolls the whole swap back. A row that somehow
          // held `clarified = 0` stays an Outcome rather than being deleted.
          if (from < 5) {
            await m.alterTable(
              TableMigration(todos, newColumns: [todos.projectId]),
            );
          }
          // v6 (issue #107): the Bypassed Outcome tables. Created only;
          // nothing is dropped or altered, so no row of an existing store moves.
          if (from < 6) {
            await m.createTable(focusSessionPlanningBypasses);
            await m.createTable(focusSessionReschedules);
            await m.createTable(outcomeBypassDecisions);
          }
          // v7 (issue #238): `actions.time_context`, the TimeContext on an
          // Action. A nullable `ADD COLUMN` — no table rebuild, every existing
          // row reads NULL ("not gated"), nothing is lost. Guarded on the
          // column's absence so a store that already carries it (a rebuilt
          // fixture, a half-applied earlier attempt) does not fail the ladder.
          if (from < 7) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(actions)')
                .get();
            if (!existing.any((row) => row.read<String>('name') == 'time_context')) {
              await m.addColumn(actions, actions.timeContext);
            }
            // Device-local completion marker for the tag conversion (see
            // [LocalMigrationMarkers]); additive, guarded like the column.
            final tables = await m.database
                .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='table'")
                .get();
            if (!tables.any(
                (row) => row.read<String>('name') == 'local_migration_markers')) {
              await m.createTable(localMigrationMarkers);
            }
          }
          // v8 (sync host): the transactional outbox and the device's clock
          // identity. Created only; nothing is dropped or altered, so no row of
          // an existing store moves.
          if (from < 8) {
            final tables = await m.database
                .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='table'")
                .get();
            bool has(String name) =>
                tables.any((row) => row.read<String>('name') == name);
            if (!has('pending_changes')) await m.createTable(pendingChanges);
            if (!has('device_clock_identity')) {
              await m.createTable(deviceClockIdentity);
            }
            await ensureDeviceClockIdentity();
          }
          // v9 (day timeline): `focus_session_tasks.pinned_start_at`, the start
          // time the user set on a Plan entry. A nullable `ADD COLUMN` — no
          // table rebuild, every existing entry reads NULL ("Jeeves places it"),
          // nothing is lost. Guarded on the column's absence like v7.
          if (from < 9) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(focus_session_tasks)')
                .get();
            if (!existing
                .any((row) => row.read<String>('name') == 'pinned_start_at')) {
              await m.addColumn(focusSessionTasks, focusSessionTasks.pinnedStartAt);
            }
          }
          // v10 (issue #700): `focus_session_tasks.added_during_execution_at`,
          // when a Plan entry was added after Start Day. A nullable
          // `ADD COLUMN`; every existing row reads NULL (chosen in Planning),
          // which is correct because no earlier build could add one. Guarded on
          // the column's absence like v7.
          if (from < 10) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(focus_session_tasks)')
                .get();
            if (!existing.any((row) =>
                row.read<String>('name') == 'added_during_execution_at')) {
              await m.addColumn(
                  focusSessionTasks, focusSessionTasks.addedDuringExecutionAt);
            }
          }
          // v11 (issue #910): the recorded Sprint. Purely additive — one new
          // table, no existing row or column touched, nothing backfilled
          // (Sprints before this build were never recorded).
          if (from < 11) {
            final tables = await m.database
                .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='table'")
                .get();
            if (!tables.any((row) => row.read<String>('name') == 'sprints')) {
              await m.createTable(sprints);
            }
          }
          // v12 (issue #923): `actions.timeboxed`, whether the estimate is a
          // limit rather than a guess. A nullable `ADD COLUMN` — no table
          // rebuild, every existing row reads NULL ("not Timeboxed"), nothing
          // is lost. Guarded on the column's absence like v7.
          if (from < 12) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(actions)')
                .get();
            if (!existing.any((row) => row.read<String>('name') == 'timeboxed')) {
              await m.addColumn(actions, actions.timeboxed);
            }
          }
          // v13 (issue #401): the Habit data model. Purely additive — five new
          // tables and one index, no existing row or column touched, nothing
          // backfilled (there were no Habits before this build, so there is
          // nothing to backfill *from*).
          //
          // Each table is created only when it is missing, as v11 does for
          // `sprints`: a store that already carries one (a rebuilt fixture, a
          // half-applied earlier attempt) must not fail the ladder on it.
          if (from < 13) {
            final tables = await m.database
                .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='table'")
                .get();
            bool hasTable(String name) =>
                tables.any((row) => row.read<String>('name') == name);
            if (!hasTable('habits')) await m.createTable(habits);
            if (!hasTable('habit_commitments')) {
              await m.createTable(habitCommitments);
            }
            if (!hasTable('habit_check_ins')) {
              await m.createTable(habitCheckIns);
            }
            if (!hasTable('habit_inactive_periods')) {
              await m.createTable(habitInactivePeriods);
            }
            if (!hasTable('habit_tags')) await m.createTable(habitTags);
            // The Check-in index is declared on the table, but `createTable`
            // creates the table and not its indices — drift installs those
            // from `createAll`, which a migration does not run. Without it,
            // reading a day's Check-ins is a scan per Habit.
            final indices = await m.database
                .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='index'")
                .get();
            if (!indices.any((row) =>
                row.read<String>('name') == 'idx_habit_check_ins_habit_day')) {
              await m.createIndex(idxHabitCheckInsHabitDay);
            }
          }
          // v14 (issue #407): `focus_session_tasks.batch_id` and
          // `batch_suggestion_declined_at`, an accepted small-task suggestion
          // and a "Not today" on a Plan entry. Nullable `ADD COLUMN`s — no table
          // rebuild, every existing entry reads NULL (not batched, not
          // declined), nothing is lost. Each guarded on the column's absence
          // like v7.
          if (from < 14) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(focus_session_tasks)')
                .get();
            bool has(String name) =>
                existing.any((row) => row.read<String>('name') == name);
            if (!has('batch_id')) {
              await m.addColumn(focusSessionTasks, focusSessionTasks.batchId);
            }
            if (!has('batch_suggestion_declined_at')) {
              await m.addColumn(
                  focusSessionTasks, focusSessionTasks.batchSuggestionDeclinedAt);
            }
          }
          // v15 (issue #239): the named places and the named time windows, and
          // the two references an Action holds to them. Purely additive — two
          // new tables and two nullable columns, no existing row or column
          // touched, nothing backfilled (there were no places or windows
          // before this build, so there is nothing to backfill *from*).
          //
          // The tables are created only when missing, as v11 does for `sprints`
          // and v13 for the Habit tables: a store that already carries one (a
          // rebuilt fixture, a half-applied earlier attempt) must not fail the
          // ladder on it.
          if (from < 15) {
            final tables = await m.database
                .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='table'")
                .get();
            bool hasTable(String name) =>
                tables.any((row) => row.read<String>('name') == name);
            if (!hasTable('places')) await m.createTable(places);
            if (!hasTable('time_windows')) await m.createTable(timeWindows);
            // The two Action columns are nullable `ADD COLUMN`s, guarded on
            // their absence like v7: every existing Action reads NULL (no
            // place, no window), and nothing is lost.
            final existing = await m.database
                .customSelect('PRAGMA table_info(actions)')
                .get();
            bool has(String name) =>
                existing.any((row) => row.read<String>('name') == name);
            if (!has('place_id')) {
              await m.addColumn(actions, actions.placeId);
            }
            if (!has('time_window_id')) {
              await m.addColumn(actions, actions.timeWindowId);
            }
          }
          // v16 (issue #405): time spent on a Habit in Focus Mode. Purely
          // additive — two new local tables and one index, no existing row or
          // column touched, nothing backfilled. Each is created only when it is
          // missing, as v13 does for the Habit tables.
          if (from < 16) {
            final tables = await m.database
                .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='table'")
                .get();
            bool hasTable(String name) =>
                tables.any((row) => row.read<String>('name') == name);
            if (!hasTable('habit_time_logs')) await m.createTable(habitTimeLogs);
            if (!hasTable('habit_sprints')) await m.createTable(habitSprints);
            final indices = await m.database
                .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='index'")
                .get();
            if (!indices.any((row) =>
                row.read<String>('name') == 'idx_habit_time_logs_habit')) {
              await m.createIndex(idxHabitTimeLogsHabit);
            }
          }
          // v17 (issue #1075): `habits.place_id`, the Place a Habit is at. A
          // nullable `ADD COLUMN` — no table rebuild, every existing Habit
          // reads NULL (no place), nothing is lost. Guarded on the column's
          // absence like v7.
          if (from < 17) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(habits)')
                .get();
            if (!existing.any((row) => row.read<String>('name') == 'place_id')) {
              await m.addColumn(habits, habits.placeId);
            }
          }
          // v18 (issue #1074): the hours a named place carries, and the zone
          // they are read on. Three nullable `ADD COLUMN`s, guarded on their
          // absence like v7 and v15: every existing place reads NULL (no
          // window, no own hours, no zone), and nothing is lost. There is no
          // backfill — a place had no hours before this build, so there is
          // nothing to backfill *from*.
          if (from < 18) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(places)')
                .get();
            bool has(String name) =>
                existing.any((row) => row.read<String>('name') == name);
            if (!has('time_window_id')) {
              await m.addColumn(places, places.timeWindowId);
            }
            if (!has('hours')) {
              await m.addColumn(places, places.hours);
            }
            if (!has('time_zone')) {
              await m.addColumn(places, places.timeZone);
            }
          }
          // v19 (issue #49): `actions.stopped_at_limit_at`, the mark that says
          // an Action was stopped at its Timeboxed limit rather than completed
          // or replaced. A nullable `ADD COLUMN` — no table rebuild, every
          // existing Action reads NULL (not stopped at a limit), nothing is
          // lost. Guarded on the column's absence like v7.
          if (from < 19) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(actions)')
                .get();
            if (!existing.any((row) =>
                row.read<String>('name') == 'stopped_at_limit_at')) {
              await m.addColumn(actions, actions.stoppedAtLimitAt);
            }
          }
          // v20 (issue #1204): `captures.source_app_name` and
          // `captures.source_link` — what the app that pushed a Capture called
          // itself, and its link back to the original item. Two nullable
          // `ADD COLUMN`s, guarded on their absence like v18: every existing
          // Capture reads NULL (it came from no app and carries no link), and
          // nothing is lost. There is no backfill — nothing held these before
          // this build.
          if (from < 20) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(captures)')
                .get();
            bool has(String name) =>
                existing.any((row) => row.read<String>('name') == name);
            if (!has('source_app_name')) {
              await m.addColumn(captures, captures.sourceAppName);
            }
            if (!has('source_link')) {
              await m.addColumn(captures, captures.sourceLink);
            }
          }
          // v21 (issue #1205): `captures.source_package` and
          // `captures.source_package_label` — the package Android verified as
          // the caller of a push, and the name Android gave that package at
          // receipt. Two nullable `ADD COLUMN`s, guarded on their absence like
          // v20: every existing Capture reads NULL (the package is not
          // recoverable for a push already drained), and nothing is lost.
          if (from < 21) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(captures)')
                .get();
            bool has(String name) =>
                existing.any((row) => row.read<String>('name') == name);
            if (!has('source_package')) {
              await m.addColumn(captures, captures.sourcePackage);
            }
            if (!has('source_package_label')) {
              await m.addColumn(captures, captures.sourcePackageLabel);
            }
          }
          // v22 (issue #1184): `tags.removed_at` — when a Person was removed.
          // One nullable `ADD COLUMN`, guarded on its absence like v20 and v21:
          // every existing Person reads NULL (it was never removed) and every
          // row, link and colour is kept. There is no backfill — nothing held
          // this before this build.
          if (from < 22) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(tags)')
                .get();
            bool has(String name) =>
                existing.any((row) => row.read<String>('name') == name);
            if (!has('removed_at')) {
              await m.addColumn(tags, tags.removedAt);
            }
          }
          // v23 (issue #1303): `habit_commitments.starts_on` — the day the
          // user chose for a non-daily repeat rule to count from. One nullable
          // `ADD COLUMN`, guarded on its absence like v20 to v22: every
          // existing commitment reads NULL (it counts from the day it was
          // chosen) and nothing is lost. There is no backfill — nothing held
          // this before this build.
          if (from < 23) {
            final existing = await m.database
                .customSelect('PRAGMA table_info(habit_commitments)')
                .get();
            bool has(String name) =>
                existing.any((row) => row.read<String>('name') == name);
            if (!has('starts_on')) {
              await m.addColumn(habitCommitments, habitCommitments.startsOn);
            }
          }
          // v24 (issue #1761): the `projects` table and `todos.project_id`.
          // Additive and guarded, so a repeated run is safe: no row is changed
          // or removed, and no op is authored.
          if (from < 24) {
            final tableRows = await m.database
                .customSelect(
                  "SELECT name FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'projects'",
                )
                .get();
            if (tableRows.isEmpty) await m.createTable(projects);
            final columns = await m.database
                .customSelect('PRAGMA table_info(todos)')
                .get();
            if (!columns.any((r) => r.read<String>('name') == 'project_id')) {
              await m.addColumn(todos, todos.projectId);
            }
          }
          // v25 (issue #1334): `outcome_starts_after` — what an Outcome in a
          // Project starts after. Additive only: no existing row changes, no
          // backfill (every link is something a person made, and a store that
          // upgrades has never made one), and no op is authored — a migration
          // that authored one would publish a link no device holds.
          if (from < 25) {
            final tableRows = await m.database
                .customSelect(
                  "SELECT name FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'outcome_starts_after'",
                )
                .get();
            if (tableRows.isEmpty) await m.createTable(outcomeStartsAfter);
          }
        }),
      );

  /// Makes sure the one-row [DeviceClockIdentity] exists, minting a random node
  /// id if it does not, and returns the row. Idempotent.
  Future<({String deviceNodeId, String? enrolledMemberIdHex})>
      ensureDeviceClockIdentity() async {
    final random = Random.secure();
    final minted = [
      for (var i = 0; i < 16; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    await customStatement(
      'INSERT OR IGNORE INTO device_clock_identity (id, device_node_id) '
      'VALUES (1, ?)',
      [minted],
    );
    final row = await customSelect(
      'SELECT device_node_id, enrolled_member_id_hex FROM device_clock_identity '
      'WHERE id = 1',
    ).getSingle();
    return (
      deviceNodeId: row.read<String>('device_node_id'),
      enrolledMemberIdHex: row.readNullable<String>('enrolled_member_id_hex'),
    );
  }

  /// Invalidates Drift stream queries reading `todos` (and, when
  /// [includeTodoTags] is set, `todo_tags`) after a write, independent of what
  /// Drift itself would notify.
  ///
  /// **Still required now the store is Drift's own**, for two reasons
  /// that outlive the PowerSync views this was written for:
  ///
  /// 1. **The projector.** Reduced state is written into these tables by
  ///    `DomainProjector` through `customStatement`, which carries no `updates:`
  ///    set — so an entity reduced in from another device refreshes nothing
  ///    unless something fires this. That is the whole reason a *projected* row
  ///    appears in a live list at all.
  /// 2. **Cross-table reads.** Two GTD list watchers name only
  ///    `{todoTags, tags}` in `readsFrom`, and several Action-grain writes touch
  ///    `actions` without touching `todos` at all — Drift will not invalidate a
  ///    `todos` watcher for either, but the surfaces do change.
  ///
  /// Every `TodoDao` method that writes `todos` directly calls this right after
  /// the write. Methods built on `customUpdate` / `customInsert` with an explicit
  /// `updates:` set (e.g. `markDone`, `setIntent`) notify already and need no
  /// extra call; a redundant call is harmless. Callers that also edit person tags
  /// pass [includeTodoTags] so the `todo_tags`-backed watchers refresh too.
  ///
  /// The emitted [TableUpdate]s carry no [UpdateKind]: a null kind matches every
  /// registered stream query regardless of insert/update/delete, so the same
  /// call correctly serves update callers (`applyRouting`) and delete callers
  /// (`deleteOutcome`) without the caller having to thread the kind
  /// through. Over-notifying a kind-filtered watcher would at worst cause a
  /// redundant re-query; under-notifying is the bug this exists to prevent.
  void notifyTodosViewWrite({bool includeTodoTags = false}) => notifyUpdates({
        const TableUpdate('todos'),
        if (includeTodoTags) const TableUpdate('todo_tags'),
      });

  /// The [notifyTodosViewWrite] analogue for the Capture tables (issue #184).
  ///
  /// Every [CaptureDao] write calls this right after the write, and the projector
  /// relies on it for rows reduced in from another device. All three
  /// table updates are emitted with a null [UpdateKind] so Inbox, provenance and
  /// tag-hint watchers all refresh regardless of which table was touched;
  /// over-notifying at worst causes a redundant re-query.
  void notifyCapturesViewWrite() => notifyUpdates({
        const TableUpdate('captures'),
        const TableUpdate('capture_outcomes'),
        const TableUpdate('capture_tags'),
      });

  /// The [notifyTodosViewWrite] analogue for `actions` (issue #471).
  ///
  /// Fired by every [ActionDao] write and by the projector.
  void notifyActionsViewWrite() => notifyUpdates({
        const TableUpdate('actions'),
      });

  /// The [notifyTodosViewWrite] analogue for `time_logs` (issue #476).
  ///
  /// The terminal-transition hook in [ActionDao] (close-on-Done /
  /// close-and-reopen-on-supersede) writes `time_logs` inside the Action
  /// transaction, so its callers fire this right after commit — gated on
  /// [ActionWriteEffect.logChanged], so an Action mutation that touched no log
  /// never over-notifies the active-log and time-spent watchers.
  void notifyTimeLogsViewWrite() => notifyUpdates({
        const TableUpdate('time_logs'),
      });

  /// The [notifyTodosViewWrite] analogue for `sprints` — fired by the projector
  /// and the importer, which write through raw SQL.
  void notifySprintsViewWrite() => notifyUpdates({
        const TableUpdate('sprints'),
      });

  /// The [notifyTodosViewWrite] analogue for `tags`.
  ///
  /// [TagDao] reaches `tags` through `INSERT OR REPLACE`, which Drift notifies on
  /// its own — the explicit notify is what makes a *projected* Tag (one reduced
  /// in from another device, #550) refresh the tag pickers and cloud.
  void notifyTagsViewWrite() => notifyUpdates({
        const TableUpdate('tags'),
      });

  /// The [notifyTodosViewWrite] analogue for the FocusSession tables.
  ///
  /// Every Plan / Focus / Review surface reads across `focus_sessions`,
  /// `focus_session_tasks` and `focus_session_dispositions`, so they notify as one
  /// group — the same shape [notifyCapturesViewWrite] uses.
  void notifyFocusSessionsViewWrite() => notifyUpdates({
        const TableUpdate('focus_sessions'),
        const TableUpdate('focus_session_tasks'),
        const TableUpdate('focus_session_dispositions'),
        const TableUpdate('focus_session_planning_bypasses'),
        const TableUpdate('focus_session_reschedules'),
        const TableUpdate('outcome_bypass_decisions'),
      });

  /// The [notifyTodosViewWrite] analogue for `user_preferences`.
  ///
  /// [UserPreferencesDao] writes through `customUpdate` / `customInsert` with
  /// an explicit `updates:` set, which notifies unconditionally; the projector
  /// writes the same table without one, so it fires this instead.
  void notifyUserPreferencesViewWrite() => notifyUpdates({
        const TableUpdate('user_preferences'),
      });

  /// The [notifyTodosViewWrite] analogue for `places` (issue #239).
  ///
  /// Fired by the projector and the importer, which write through raw SQL, and
  /// by the place DAO once it exists.
  void notifyPlacesViewWrite() => notifyUpdates({
        const TableUpdate('places'),
      });

  /// The [notifyTodosViewWrite] analogue for `time_windows` (issue #239).
  void notifyTimeWindowsViewWrite() => notifyUpdates({
        const TableUpdate('time_windows'),
      });

  /// The [notifyTodosViewWrite] analogue for `projects` (issue #1761).
  void notifyProjectsViewWrite() => notifyUpdates({
        const TableUpdate('projects'),
      });

  /// The [notifyTodosViewWrite] analogue for `outcome_starts_after`
  /// (issue #1334).
  ///
  /// Fired by the projector, which writes the link table through raw SQL, and
  /// by every path that writes a link. `projects` rides along: a Project's
  /// page reads its links, so a link arriving from another device has to
  /// refresh the page that shows them.
  void notifyOutcomeStartsAfterViewWrite() => notifyUpdates({
        const TableUpdate('outcome_starts_after'),
        const TableUpdate('projects'),
      });
}
