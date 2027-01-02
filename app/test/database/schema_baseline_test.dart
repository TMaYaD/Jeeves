/// The domain store's schema baseline: what `onCreate` builds, on version 1.
///
/// This file replaces the 28-step migration-ladder suite. That ladder existed to
/// carry a PowerSync-managed store forward while its application-visible names
/// were *views* — `ALTER TABLE` on a view throws, so every step was guarded on
/// `sqlite_master`, and the guards were most of what was under test. The store is
/// now a fresh Drift-owned file and the ladder has no store to run
/// against, so what is worth pinning is the *shape it produces*: the columns
/// retired over 28 versions must not come back, and the invariants those versions
/// established must be present from the first open.
///
/// A future schema change is an ordinary Drift migration — bump [schemaVersion]
/// to 2, add an `onUpgrade` step, and pin its effect here.
library;

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/domain_op_capture.dart'
    show RecordingDomainOpCapture;
import '../test_helpers.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// The names `sqlite_master` holds for objects of [type], after `onCreate`.
Future<Set<String>> _objects(GtdDatabase db, String type) async {
  final rows = await db
      .customSelect(
        'SELECT name FROM sqlite_master WHERE type = ?',
        variables: [Variable<String>(type)],
      )
      .get();
  return rows.map((r) => r.read<String>('name')).toSet();
}

Future<List<Map<String, Object?>>> _columns(
  GtdDatabase db,
  String table,
) async {
  final rows = await db.customSelect('PRAGMA table_info($table)').get();
  return rows.map((r) => r.data).toList();
}

Future<Set<String>> _columnNames(GtdDatabase db, String table) async =>
    (await _columns(db, table)).map((c) => c['name'] as String).toSet();

/// The indexes SQLite created for [table]'s `UNIQUE (...)` **table constraints**.
///
/// `PRAGMA index_list` reports `origin` as `pk` for a primary key, `u` for a
/// `UNIQUE` clause inside the `CREATE TABLE`, and `c` for an explicit
/// `CREATE UNIQUE INDEX`. Filtering on `u` is the only way to say "the table
/// declares this pair unique" — and the only shape that can assert the *absence*
/// of one. An insert-throws assertion cannot: once a constraint is gone, the
/// insert succeeding is the expected state, so that shape passes whether or not
/// the migration ever ran.
Future<List<String>> _uniqueConstraintIndexes(
  GtdDatabase db,
  String table,
) async {
  final rows = await db.customSelect("PRAGMA index_list('$table')").get();
  return [
    for (final row in rows)
      if (row.read<String>('origin') == 'u') row.read<String>('name'),
  ];
}

/// Every row of [table] as full maps, ordered by [orderBy] — contents, not just
/// a count, because a recreate that dropped a column or reordered the copy would
/// keep the count intact.
Future<List<Map<String, Object?>>> _rows(
  GtdDatabase db,
  String table, {
  String orderBy = 'id',
}) async {
  final rows =
      await db.customSelect('SELECT * FROM $table ORDER BY $orderBy').get();
  return [for (final row in rows) row.data];
}

void main() {
  setUpAll(configureSqliteForTests);

  group('schema version', () {
    test('is 25 — twenty-four onUpgrade steps behind the fresh baseline',
        () async {
      final db = _openInMemory();
      addTearDown(db.close);
      expect(db.schemaVersion, 25);
      // A fresh file runs onCreate at the current version, not the ladder.
      expect(
        await db.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );
    });
  });

  group('onCreate builds real tables', () {
    test('every declared table exists, and none of them is a view', () async {
      final db = _openInMemory();
      addTearDown(db.close);

      final declared = db.allTables.map((t) => t.actualTableName).toSet();
      expect(declared, contains('todos'));
      expect(await _objects(db, 'table'), containsAll(declared));
      // The distinction the whole store swap turns on: `ALTER TABLE`, `changes()`
      // and `CREATE INDEX` all behave differently on a view, and the previous
      // store served these names as views.
      expect(await _objects(db, 'view'), isEmpty);
    });

    test('the dead-letter table is not among them', () async {
      final db = _openInMemory();
      addTearDown(db.close);

      // `sync_dead_letters` recorded non-retryable PowerSync upload failures.
      // The uploader is gone; the table went with it.
      expect(await _objects(db, 'table'), isNot(contains('sync_dead_letters')));
    });

    test('the actions(outcome_id, role) index is present', () async {
      final db = _openInMemory();
      addTearDown(db.close);

      // Installed by the storage engine before; declared on the table now. Its
      // absence would be a silent full scan per candidate Outcome behind the
      // Next List, which no other assertion here would notice.
      expect(await _objects(db, 'index'), contains('idx_actions_outcome_role'));
    });
  });

  group('columns retired across the old ladder stay retired', () {
    test('todos carries none of them', () async {
      final db = _openInMemory();
      addTearDown(db.close);

      expect(
        await _columnNames(db, 'todos'),
        isNot(anyElement(isIn(const [
          // v15: collapsed to a constant, then dropped.
          'state',
          // v19 (migration 0022).
          'waiting_for',
          // v14.
          'in_progress_since',
          'selected_for_today',
          'daily_selection_date',
          // v8.
          'blocked_by_todo_id',
          // v28 (issue #525) — `actions` is the only next-action grain.
          'next_action_text',
          // Dropped by the v2 onUpgrade (issue #604) — time spent is a
          // `SUM(time_logs)` derivation, never a stored cache (ADR-0030).
          'time_spent_minutes',
          // Never dropped by the ladder (SQLite DROP COLUMN was unreliable
          // across OS versions) and invisible to Drift; a fresh file simply
          // never has it. `done_at` is the completion record.
          'completed',
          // Dropped by the v4 onUpgrade — "has this been clarified?" is a
          // Capture's `clarified_at`; an Outcome is clarified by existing.
          'clarified',
        ]))),
      );
    });

    test('the columns later versions added are all present', () async {
      final db = _openInMemory();
      addTearDown(db.close);

      expect(
        await _columnNames(db, 'todos'),
        containsAll(const [
          'intent', // v10
          'done_at', // v12
          'last_clarified_at', // v19
          'last_next_action_completion_at', // v21
        ]),
      );
      expect(
        await _columnNames(db, 'time_logs'),
        containsAll(const [
          'focus_session_id', // v14
          'action_id', // v27 (issue #476, ADR-0001 story 6)
        ]),
      );
      expect(
        await _columnNames(db, 'focus_session_tasks'),
        containsAll(const [
          'id', // v17
          'disposition', // v16
          'user_id', // v22 (issue #381)
          'pinned_start_at', // v9 (a time the user sets on a Plan entry)
          'added_during_execution_at', // v10 (issue #700)
        ]),
      );
    });
  });

  group('declared invariants hold from the first open', () {
    test('user_preferences is unique per (user_id, key)', () async {
      final db = _openInMemory();
      addTearDown(db.close);

      final now = DateTime.parse('2026-07-30T09:00:00.000Z');
      // Explicit, distinct ids: derive them from a clock and two calls landing
      // in the same microsecond would fail on the `id` primary key instead of
      // the constraint this test exists to pin.
      Future<void> insert(String id) => db.customStatement(
            'INSERT INTO user_preferences (id, user_id, "key", value, updated_at) '
            "VALUES (?, 'u1', 'planning_time', '08:00', ?)",
            [id, now.toIso8601String()],
          );

      await insert('p1');
      // One row per preference per user is what makes the LWW reconciliation in
      // `services/user_preferences_conflict.dart` well defined.
      await expectLater(insert('p2'), throwsA(isA<Exception>()));
    });

    test('tags declares no (name, type) uniqueness, user_preferences still does',
        () async {
      // The asymmetry is the whole point (ADR-0043). A preference's entity id is
      // *derived* from `(workspace, key)`, so two devices writing the same
      // preference are two writes to one entity and its constraint is safe. A Tag
      // id is client-random by protocol policy, so two devices creating "Alice"
      // fork into two entities — reduced state can hold both, and a projection of
      // reduced state that could not represent them would raise instead of
      // converging (#605).
      final db = _openInMemory();
      addTearDown(db.close);

      expect(await _uniqueConstraintIndexes(db, 'tags'), isEmpty,
          reason: '(name, type) is an eventual invariant the DomainReconciler '
              'folds towards, not a schema constraint');
      // The control: the same detection *does* find one where one exists, so an
      // empty result above is a fact about `tags` rather than about the pragma.
      expect(await _uniqueConstraintIndexes(db, 'user_preferences'),
          hasLength(1));
    });

    test('todos defaults land without being supplied', () async {
      final db = _openInMemory();
      addTearDown(db.close);

      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('t1'),
            title: const Value('Ship it'),
            userId: const Value('u1'),
            createdAt: Value(DateTime.parse('2026-07-30T09:00:00.000Z')),
          ));

      final row = await db.select(db.todos).getSingle();
      expect(row.intent, 'next');
      expect(row.doneAt, isNull);
    });
  });

  group('v2 onUpgrade drops todos.time_spent_minutes', () {
    test('the upgrade drops the column and preserves every row', () async {
      // One raw sqlite3 database kept alive across two Drift opens: an
      // in-memory NativeDatabase is destroyed when its connection closes, so
      // the seed and the upgrade have to share the SAME underlying handle.
      // `closeUnderlyingOnClose: false` is what lets the first Drift
      // wrapper close without taking the data with it.
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      // Open 1: onCreate builds the v2 schema. Add the dropped column back and
      // rewind user_version to 1 so the second open sees a v1 store to upgrade.
      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement(
        'ALTER TABLE todos ADD COLUMN time_spent_minutes '
        'INTEGER NOT NULL DEFAULT 0',
      );

      final createdMs = DateTime.parse('2026-07-30T09:00:00.000Z')
          .millisecondsSinceEpoch;
      // Seed through raw SQL naming the column explicitly — the generated
      // companion no longer knows it — with a non-default value that must be
      // seen to have survived (well, its row must).
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent, '
        '  time_spent_minutes) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next', 42)",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent, '
        '  time_spent_minutes) '
        "VALUES ('t2', 'And another', 'u1', ?, 'maybe', 0)",
        [createdMs],
      );
      // A time_logs child of t1: the drop recreates `todos`, so this proves the
      // FK survives the swap rather than being severed with the old table.
      await seed.customStatement(
        'INSERT INTO time_logs (id, user_id, task_id, started_at) '
        "VALUES ('tl1', 'u1', 't1', '2026-07-30T09:30:00.000Z')",
      );
      await seed.customStatement('PRAGMA user_version = 1');
      await seed.close();

      // Open 2: Drift sees user_version=1 and schemaVersion=25, so it runs the
      // whole ladder — the v2 drop asserted here, and the v3 `tags` recreate the
      // group below owns.
      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );
      expect(await _columnNames(upgraded, 'todos'),
          isNot(contains('time_spent_minutes')),
          reason: 'v2 drops the dead cache column');

      final rows = await upgraded
          .customSelect('SELECT id, title, intent, user_id '
              'FROM todos ORDER BY id')
          .get();
      expect(rows.map((r) => r.read<String>('id')), ['t1', 't2'],
          reason: 'no row lost in the table recreate');
      expect(rows.first.read<String>('title'), 'Ship it');
      expect(rows.first.read<String>('intent'), 'next');
      expect(rows.last.read<String>('intent'), 'maybe');

      // The FK child survived, still attributed to its parent.
      final logs = await upgraded
          .customSelect("SELECT task_id FROM time_logs WHERE id = 'tl1'")
          .get();
      expect(logs.single.read<String>('task_id'), 't1');
    });
  });

  group('v3 onUpgrade drops the tags (name, type) uniqueness', () {
    /// A faithful v2 `tags` table: the current declaration with the retired
    /// `UNIQUE (name, type)` clause put back.
    ///
    /// Spliced onto the CREATE statement Drift itself emitted rather than
    /// hand-written, so the fixture cannot drift from the real column definitions
    /// (lengths, defaults, nullability) and quietly stop being a v2 store.
    Future<void> reinstateV2TagsTable(GtdDatabase seed) async {
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'tags'")
              .getSingle())
          .read<String>('sql');
      expect(createSql, isNot(contains('UNIQUE')),
          reason: 'onCreate must already build the v3 shape');
      await seed.customStatement('DROP TABLE tags');
      await seed.customStatement(
        createSql.replaceFirst(RegExp(r'\)\s*$'), ', UNIQUE (name, type))'),
      );
    }

    test('the upgrade drops the constraint and preserves every row', () async {
      // One raw sqlite3 handle across two Drift opens, for the reason the v2 test
      // states: an in-memory NativeDatabase dies with its connection.
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      // Registered at construction rather than left to the explicit close below:
      // every fixture assertion between here and there would otherwise leak this
      // handle on the failing path. The explicit close stays where it is and is
      // still load-bearing — `upgraded` opens over the same `raw`, so this one
      // has to be gone first — which is why the teardown only covers the case
      // where the test never reached it.
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);
      await reinstateV2TagsTable(seed);

      final createdMs =
          DateTime.parse('2026-07-30T09:00:00.000Z').millisecondsSinceEpoch;
      await seed.customStatement(
        'INSERT INTO tags (id, name, color, type, user_id) '
        "VALUES ('tag-alice', 'Alice', '#ff8800', 'person', 'u1')",
      );
      await seed.customStatement(
        'INSERT INTO tags (id, name, color, type, user_id) '
        "VALUES ('tag-home', 'Home', NULL, 'context', 'u1')",
      );
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ring Alice', 'u1', ?, 'next')",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO todo_tags (id, todo_id, tag_id, user_id) '
        "VALUES ('tt1', 't1', 'tag-alice', 'u1')",
      );
      await seed.customStatement(
        'INSERT INTO captures (id, title, created_at, user_id) '
        "VALUES ('c1', 'ring Alice back', ?, 'u1')",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO capture_tags (id, capture_id, tag_id, user_id) '
        "VALUES ('ct1', 'c1', 'tag-alice', 'u1')",
      );
      // **A pre-existing orphan** — the residue `TagDao.merge` leaves behind by
      // repointing only `todo_tags` (#645). FK enforcement is off (#637), so it is
      // on real users' disks today, and the recreate has to tolerate it: `tags` is
      // dropped and rebuilt mid-migration, and `capture_tags.tag_id` declares
      // `ON DELETE CASCADE`, so a migration that ran with enforcement on would
      // silently delete every tag hint instead of upgrading.
      await seed.customStatement(
        'INSERT INTO capture_tags (id, capture_id, tag_id, user_id) '
        "VALUES ('ct-orphan', 'c1', 'tag-long-gone', 'u1')",
      );

      final tagsBefore = await _rows(seed, 'tags');
      final todoTagsBefore = await _rows(seed, 'todo_tags');
      final captureTagsBefore = await _rows(seed, 'capture_tags');
      expect(await _uniqueConstraintIndexes(seed, 'tags'), hasLength(1),
          reason: 'the fixture is only a v2 store if the constraint is there');

      await seed.customStatement('PRAGMA user_version = 2');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );
      expect(await _uniqueConstraintIndexes(upgraded, 'tags'), isEmpty,
          reason: 'v3 drops UNIQUE (name, type)');

      // Data integrity is absolute: same rows, same contents, in all three
      // tables the recreate could have touched.
      expect(await _rows(upgraded, 'tags'), tagsBefore);
      expect(await _rows(upgraded, 'todo_tags'), todoTagsBefore);
      expect(await _rows(upgraded, 'capture_tags'), captureTagsBefore);
      expect(
        (await _rows(upgraded, 'capture_tags'))
            .map((row) => row['tag_id'])
            .toSet(),
        {'tag-alice', 'tag-long-gone'},
        reason: 'the orphan survives as the dangling reference it was',
      );

      // And the point of the drop: a peer's duplicate pair can now land.
      await upgraded.customStatement(
        'INSERT INTO tags (id, name, color, type, user_id) '
        "VALUES ('tag-alice-peer', 'Alice', '#00ff88', 'person', 'u1')",
      );
      expect(await _rows(upgraded, 'tags'), hasLength(3));
    });
  });

  group('v4 onUpgrade adds capture_attachments', () {
    test('a v3 store with Captures upgrades and keeps every row', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('DROP TABLE capture_attachments');
      // A genuine v3 store predates the v6 Bypassed tables too.
      for (final table in const [
        'focus_session_planning_bypasses',
        'focus_session_reschedules',
        'outcome_bypass_decisions',
      ]) {
        await seed.customStatement('DROP TABLE $table');
      }
      await seed.customStatement(
        'INSERT INTO captures (id, title, created_at, user_id) '
        "VALUES ('c1', 'Keep me', 1780000000000, 'u1')",
      );
      await seed.customStatement('PRAGMA user_version = 3');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );
      expect(await _objects(upgraded, 'table'), contains('capture_attachments'));
      expect(await _rows(upgraded, 'captures'), hasLength(1));
      expect(
        await _columnNames(upgraded, 'capture_attachments'),
        containsAll(['id', 'capture_id', 'relative_path', 'mime_type']),
      );
    });
  });

  group('v5 onUpgrade drops todos.clarified', () {
    test('the upgrade drops the column and preserves every row and child',
        () async {
      // One raw handle across two Drift opens, as in the v2 group.
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement(
        'ALTER TABLE todos ADD COLUMN clarified '
        'INTEGER NOT NULL DEFAULT 1 CHECK (clarified IN (0, 1))',
      );

      final createdMs =
          DateTime.parse('2026-07-30T09:00:00.000Z').millisecondsSinceEpoch;
      // t1 carries a non-default value in every column the migration must keep;
      // t2 is the legacy `clarified = 0` row the migration carries as an Outcome.
      await seed.customStatement(
        'INSERT INTO todos (id, title, notes, priority, due_date, user_id, '
        '  created_at, updated_at, done_at, intent, time_estimate, '
        '  energy_level, capture_source, location_id, last_clarified_at, '
        '  last_next_action_completion_at, clarified) '
        "VALUES ('t1', 'Ship it', 'some notes', 3, ?, 'u1', ?, ?, "
        "  '2026-07-31T09:00:00.000Z', 'next', 25, 'high', 'nirvana', "
        "  'loc1', ?, ?, 1)",
        [
          createdMs + 5000,
          createdMs,
          createdMs + 1000,
          createdMs + 2000,
          createdMs + 3000,
        ],
      );
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent, clarified) '
        "VALUES ('t2', 'Was an inbox item', 'u1', ?, 'maybe', 0)",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO actions (id, outcome_id, user_id, "text", role, created_at) '
        "VALUES ('a1', 't1', 'u1', 'Call', 'current', ?)",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO tags (id, name, type, user_id) '
        "VALUES ('tag1', 'Home', 'context', 'u1')",
      );
      await seed.customStatement(
        'INSERT INTO todo_tags (id, todo_id, tag_id, user_id) '
        "VALUES ('tt1', 't1', 'tag1', 'u1')",
      );
      await seed.customStatement(
        'INSERT INTO time_logs (id, user_id, task_id, started_at) '
        "VALUES ('tl1', 'u1', 't1', '2026-07-30T09:30:00.000Z')",
      );
      await seed.customStatement(
        'INSERT INTO captures (id, title, created_at, user_id) '
        "VALUES ('c1', 'raw thought', ?, 'u1')",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO capture_outcomes (id, capture_id, outcome_id, created_at, '
        '  user_id) '
        "VALUES ('co1', 'c1', 't1', ?, 'u1')",
        [createdMs],
      );

      Future<List<Map<String, Object?>>> todosWithoutClarified(
        GtdDatabase db,
      ) async => [
            for (final row in await _rows(db, 'todos'))
              {...row}..remove('clarified'),
          ];
      final todosBefore = await todosWithoutClarified(seed);
      expect(todosBefore, hasLength(2));
      final childTables = ['actions', 'todo_tags', 'time_logs', 'capture_outcomes'];
      final childrenBefore = {
        for (final t in childTables) t: await _rows(seed, t),
      };

      await seed.customStatement('PRAGMA user_version = 4');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );
      expect(await _columnNames(upgraded, 'todos'), isNot(contains('clarified')),
          reason: 'v5 drops the dead flag');

      // Both rows survive — the legacy `clarified = 0` one included — with every
      // other column exactly as seeded.
      expect(await todosWithoutClarified(upgraded), todosBefore);

      // Every child still points at its parent, byte for byte.
      for (final t in childTables) {
        expect(await _rows(upgraded, t), childrenBefore[t],
            reason: '$t rows survive the todos recreate');
      }
      expect(await _objects(upgraded, 'index'),
          contains('idx_actions_outcome_role'));
    });
  });

  group('v6 onUpgrade adds the Bypassed tables', () {
    const bypassedTables = [
      'focus_session_planning_bypasses',
      'focus_session_reschedules',
      'outcome_bypass_decisions',
    ];

    // Upgrades from each starting schema keep every row and end up shaped
    // exactly like a fresh v6 store.
    for (final fromVersion in [3, 4, 5]) {
      test('a v$fromVersion store upgrades, keeps every row and matches fresh v6',
          () async {
        final raw = sqlite3.openInMemory();
        addTearDown(raw.close);

        final seed = GtdDatabase(
          NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
        );
        var seedClosed = false;
        Future<void> closeSeed() async {
          if (seedClosed) return;
          seedClosed = true;
          await seed.close();
        }

        addTearDown(closeSeed);
        for (final table in bypassedTables) {
          await seed.customStatement('DROP TABLE $table');
        }
        if (fromVersion == 3) {
          await seed.customStatement('DROP TABLE capture_attachments');
        }
        final createdMs =
            DateTime.parse('2026-07-30T09:00:00.000Z').millisecondsSinceEpoch;
        if (fromVersion < 5) {
          // Stores before v5 still carry the dead `todos.clarified` column.
          await seed.customStatement(
            'ALTER TABLE todos ADD COLUMN clarified '
            'INTEGER NOT NULL DEFAULT 1 CHECK (clarified IN (0, 1))',
          );
        }
        await seed.customStatement(
          'INSERT INTO todos (id, title, user_id, created_at, intent) '
          "VALUES ('t1', 'Renew passport', 'u1', ?, 'next')",
          [createdMs],
        );
        await seed.customStatement(
          'INSERT INTO captures (id, title, created_at, user_id) '
          "VALUES ('c1', 'Keep me', ?, 'u1')",
          [createdMs],
        );
        if (fromVersion == 4) {
          await seed.customStatement(
            'INSERT INTO capture_attachments '
            '(id, capture_id, relative_path, mime_type, created_at, user_id) '
            "VALUES ('a1', 'c1', 'p/a1.jpg', 'image/jpeg', ?, 'u1')",
            [createdMs],
          );
        }
        // The v5 step drops `clarified`; every other column must survive.
        final todosBefore = [
          for (final row in await _rows(seed, 'todos'))
            {...row}..remove('clarified'),
        ];
        final capturesBefore = await _rows(seed, 'captures');
        final attachmentsBefore = fromVersion == 4
            ? await _rows(seed, 'capture_attachments')
            : <Map<String, Object?>>[];
        await seed.customStatement('PRAGMA user_version = $fromVersion');
        await closeSeed();

        final upgraded = GtdDatabase(
          NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
        );
        addTearDown(upgraded.close);
        final fresh = GtdDatabase(NativeDatabase.memory());
        addTearDown(fresh.close);

        expect(
          await upgraded.customSelect('PRAGMA user_version').getSingle().then(
                (r) => r.read<int>('user_version'),
              ),
          25,
        );
        expect(await _rows(upgraded, 'todos'), todosBefore);
        expect(await _rows(upgraded, 'captures'), capturesBefore);
        if (fromVersion == 4) {
          expect(await _rows(upgraded, 'capture_attachments'),
              attachmentsBefore);
        }
        for (final table in bypassedTables) {
          expect(await _rows(upgraded, table), isEmpty);
        }

        final freshTables = await _objects(fresh, 'table');
        expect(await _objects(upgraded, 'table'), freshTables);
        for (final table in freshTables) {
          expect(await _columnNames(upgraded, table),
              await _columnNames(fresh, table),
              reason: 'columns of $table match a fresh v6 store');
        }
      });
    }
  });

  group('v7 onUpgrade adds actions.time_context', () {
    test('adds a nullable column and keeps every existing Action row', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v6 `actions` table: the current declaration with the v7 column cut
      // out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'actions'")
              .getSingle())
          .read<String>('sql');
      final v3Sql = createSql.replaceFirst(
        RegExp(r',\s*"?time_context"?\s+TEXT\s+NULL', caseSensitive: false),
        '',
      );
      expect(v3Sql, isNot(contains('time_context')),
          reason: 'the fixture is only a v6 store without the column');
      await seed.customStatement('DROP TABLE actions');
      await seed.customStatement(v3Sql);

      final createdMs =
          DateTime.parse('2026-07-30T09:00:00.000Z').millisecondsSinceEpoch;
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next')",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO actions (id, outcome_id, user_id, text, role, created_at) '
        "VALUES ('a1', 't1', 'u1', 'Call Bob', 'current', ?)",
        [createdMs],
      );
      await seed.customStatement('PRAGMA user_version = 6');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'actions'), contains('time_context'));
      final rows = await upgraded
          .customSelect('SELECT id, text, role, time_context FROM actions')
          .get();
      expect(rows.single.read<String>('id'), 'a1');
      expect(rows.single.read<String>('text'), 'Call Bob');
      expect(rows.single.read<String>('role'), 'current');
      expect(rows.single.read<String?>('time_context'), isNull);
    });
  });

  group('v8 onUpgrade adds the sync host outbox and the clock identity', () {
    test('creates both tables, mints a device node id, and moves no row', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v7 store: the two new tables did not exist.
      await seed.customStatement('DROP TABLE pending_changes');
      await seed.customStatement('DROP TABLE device_clock_identity');
      final createdMs =
          DateTime.parse('2026-10-30T09:00:00.000Z').millisecondsSinceEpoch;
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next')",
        [createdMs],
      );
      await seed.customStatement('PRAGMA user_version = 7');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _objects(upgraded, 'table'),
          containsAll(['pending_changes', 'device_clock_identity']));
      final todos = await upgraded.customSelect('SELECT id, title FROM todos').get();
      expect(todos.single.read<String>('id'), 't1');
      expect(todos.single.read<String>('title'), 'Ship it');

      final identity = await upgraded
          .customSelect('SELECT device_node_id, enrolled_member_id_hex '
              'FROM device_clock_identity')
          .getSingle();
      expect(identity.read<String>('device_node_id'),
          matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(identity.read<String?>('enrolled_member_id_hex'), isNull);
      expect(
          await upgraded.customSelect('SELECT 1 FROM pending_changes').get(), isEmpty);
    });
  });

  group('v9 onUpgrade adds focus_session_tasks.pinned_start_at', () {
    test('adds a nullable column and keeps every existing Plan entry', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v8 `focus_session_tasks` table: the current declaration with the v9
      // column cut out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'focus_session_tasks'")
              .getSingle())
          .read<String>('sql');
      final v8Sql = createSql.replaceFirst(
        RegExp(r',\s*"?pinned_start_at"?\s+TEXT\s+NULL',
            caseSensitive: false),
        '',
      );
      expect(v8Sql, isNot(contains('pinned_start_at')),
          reason: 'the fixture is only a v8 store without the column');
      await seed.customStatement('DROP TABLE focus_session_tasks');
      await seed.customStatement(v8Sql);

      final createdMs =
          DateTime.parse('2026-07-30T09:00:00.000Z').millisecondsSinceEpoch;
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next')",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO focus_sessions (id, user_id, started_at) '
        "VALUES ('s1', 'u1', '2026-07-30T09:00:00.000Z')",
      );
      await seed.customStatement(
        'INSERT INTO focus_session_tasks '
        '(id, focus_session_id, task_id, position, user_id) '
        "VALUES ('fst1', 's1', 't1', 0, 'u1')",
      );
      await seed.customStatement('PRAGMA user_version = 8');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'focus_session_tasks'),
          contains('pinned_start_at'));
      final rows = await upgraded
          .customSelect('SELECT id, task_id, position, pinned_start_at '
              'FROM focus_session_tasks')
          .get();
      expect(rows.single.read<String>('id'), 'fst1');
      expect(rows.single.read<String>('task_id'), 't1');
      expect(rows.single.read<int>('position'), 0);
      expect(rows.single.read<String?>('pinned_start_at'), isNull,
          reason: 'an existing entry reads "Jeeves places it"');
    });

    test('a store that already carries the column upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      // The full v9 declaration with the version rewound: the guard must see
      // the column and skip the ADD COLUMN rather than fail the ladder.
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 8');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'focus_session_tasks'),
          contains('pinned_start_at'));
    });
  });

  group('device identity is minted per store', () {
    test('two fresh stores get different node ids and no enrolled member',
        () async {
      Future<Map<String, String?>> identityOf(GtdDatabase db) async {
        final row = await db
            .customSelect('SELECT device_node_id, enrolled_member_id_hex '
                'FROM device_clock_identity')
            .getSingle();
        return {
          'node': row.read<String>('device_node_id'),
          'member': row.read<String?>('enrolled_member_id_hex'),
        };
      }

      final first = _openInMemory();
      final second = _openInMemory();
      addTearDown(first.close);
      addTearDown(second.close);

      final a = await identityOf(first);
      final b = await identityOf(second);
      expect(a['node'], isNot(b['node']));
      expect(a['member'], isNull);
      expect(b['member'], isNull);
    });
  });

  group('v10 onUpgrade adds focus_session_tasks.added_during_execution_at', () {
    test('adds a nullable column and keeps every existing Plan entry', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v9 `focus_session_tasks`: the current declaration with the v10 column
      // cut out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'focus_session_tasks'")
              .getSingle())
          .read<String>('sql');
      final v9Sql = createSql.replaceFirst(
        RegExp(r',\s*"?added_during_execution_at"?\s+TEXT\s+NULL',
            caseSensitive: false),
        '',
      );
      expect(v9Sql, isNot(contains('added_during_execution_at')),
          reason: 'the fixture is only a v9 store without the column');
      await seed.customStatement('DROP TABLE focus_session_tasks');
      await seed.customStatement(v9Sql);
      await seed.customStatement(
        'INSERT INTO focus_session_tasks '
        '(id, focus_session_id, task_id, position, user_id) '
        "VALUES ('p1', 's1', 't1', 0, 'u1')",
      );
      await seed.customStatement('PRAGMA user_version = 9');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'focus_session_tasks'),
          contains('added_during_execution_at'));
      final rows = await upgraded
          .customSelect('SELECT id, position, added_during_execution_at '
              'FROM focus_session_tasks')
          .get();
      expect(rows.single.read<String>('id'), 'p1');
      expect(rows.single.read<int>('position'), 0);
      expect(rows.single.read<String?>('added_during_execution_at'), isNull);
    });
  });

  group('v11 onUpgrade adds the recorded Sprint table', () {
    test('creates sprints, keeps every existing row and matches a fresh store',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v10 store: the Sprint table did not exist.
      await seed.customStatement('DROP TABLE sprints');
      final createdMs =
          DateTime.parse('2026-11-10T09:00:00.000Z').millisecondsSinceEpoch;
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next')",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO time_logs (id, user_id, task_id, started_at) '
        "VALUES ('tl1', 'u1', 't1', '2026-11-10T09:00:00.000Z')",
      );
      await seed.customStatement('PRAGMA user_version = 10');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _objects(upgraded, 'table'), contains('sprints'));
      expect(await _columnNames(upgraded, 'sprints'), {
        'id',
        'user_id',
        'action_id',
        'started_at',
        'ended_at',
        'planned_duration_minutes',
      });
      expect(
        (await upgraded.customSelect('SELECT id FROM todos').getSingle())
            .read<String>('id'),
        't1',
      );
      expect(
        (await upgraded.customSelect('SELECT id FROM time_logs').getSingle())
            .read<String>('id'),
        'tl1',
      );
      expect(await upgraded.customSelect('SELECT 1 FROM sprints').get(), isEmpty,
          reason: 'nothing is backfilled');
    });
  });

  group('v12 onUpgrade adds actions.timeboxed', () {
    test('adds a nullable column and keeps every existing Action row',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v11 `actions` table: the current declaration with the v12 column cut
      // out of the CREATE statement Drift itself emitted. The cut takes the
      // column's CHECK constraint with it — the constraint names the column, so
      // leaving it behind would leave a v11 table that mentions `timeboxed`.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'actions'")
              .getSingle())
          .read<String>('sql');
      final v11Sql = createSql.replaceFirst(
        RegExp(r',\s*"timeboxed"\s+INTEGER.*?(?=,\s*"created_at")'),
        '',
      );
      expect(v11Sql, isNot(contains('timeboxed')),
          reason: 'the fixture is only a v11 store without the column');
      await seed.customStatement('DROP TABLE actions');
      await seed.customStatement(v11Sql);

      // The store spells an instant as ISO-8601 UTC text (`storeDateTimeAsText`
      // on the schema), so the fixture writes one: an epoch integer would be
      // read back as text and fail to parse.
      final createdAt = '2026-11-16T09:00:00.000Z';
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next')",
        [createdAt],
      );
      await seed.customStatement(
        'INSERT INTO actions (id, outcome_id, user_id, text, role, created_at) '
        "VALUES ('a1', 't1', 'u1', 'Call Bob', 'current', ?)",
        [createdAt],
      );
      await seed.customStatement('PRAGMA user_version = 11');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(await _columnNames(upgraded, 'actions'), contains('timeboxed'));
      expect(await _columnNames(upgraded, 'actions'),
          await _columnNames(fresh, 'actions'),
          reason: 'the upgraded store matches a fresh one');

      // The Action row from before the column existed is still there, and
      // reads NULL: not Timeboxed.
      final actions = await upgraded.select(upgraded.actions).get();
      expect(actions, hasLength(1));
      expect(actions.single.id, 'a1');
      expect(actions.single.actionText, 'Call Bob');
      expect(actions.single.role, 'current');
      expect(actions.single.timeboxed, isNull);
    });
  });

  group('v13 onUpgrade adds the Habit tables', () {
    /// The five tables the Habit data model adds, with their exact column
    /// sets. Written out rather than derived from the declarations: the point
    /// of the assertion is that the *stored* shape is the agreed one, and a
    /// fixture generated from the same declaration would agree with any
    /// mistake in it.
    const habitTables = <String, Set<String>>{
      'habits': {
        'id',
        'user_id',
        'title',
        'notes',
        'energy_level',
        'time_estimate_minutes',
        'anchor_kind',
        'anchor_part_of_day',
        'anchor_clock_time',
        'anchor_habit_id',
        'place_id',
        'created_at',
        'updated_at',
      },
      'habit_commitments': {
        'id',
        'user_id',
        'habit_id',
        'chosen_on',
        'starts_on',
        'created_at',
        'repeat_kind',
        'chosen_weekdays',
        'times_per_period',
        'interval_days',
        'preferred_days',
        'unit_label',
        'daily_target_amount',
      },
      'habit_check_ins': {
        'id',
        'user_id',
        'habit_id',
        'counts_for_day',
        'checked_in_at',
        'measured_amount',
      },
      'habit_inactive_periods': {
        'id',
        'user_id',
        'habit_id',
        'kind',
        'starts_on',
        'ends_before',
      },
      'habit_tags': {
        'id',
        'habit_id',
        'tag_id',
        'user_id',
      },
    };

    test('creates the five tables, keeps every existing row and leaves the '
        'habit tables empty', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v12 store: the Habit tables did not exist. Dropped children first,
      // so the fixture stays a faithful v11 store whatever a reader assumes
      // about foreign keys.
      for (final table in const [
        'habit_tags',
        'habit_commitments',
        'habit_check_ins',
        'habit_inactive_periods',
        'habits',
      ]) {
        await seed.customStatement('DROP TABLE $table');
      }
      final createdMs =
          DateTime.parse('2026-11-18T09:00:00.000Z').millisecondsSinceEpoch;
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next')",
        [createdMs],
      );
      await seed.customStatement(
        'INSERT INTO time_logs (id, user_id, task_id, started_at) '
        "VALUES ('tl1', 'u1', 't1', '2026-11-18T09:30:00.000Z')",
      );
      await seed.customStatement('PRAGMA user_version = 12');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      for (final entry in habitTables.entries) {
        expect(await _objects(upgraded, 'table'), contains(entry.key),
            reason: 'the migration creates ${entry.key}');
        expect(await _columnNames(upgraded, entry.key), entry.value,
            reason: 'the columns of ${entry.key} are the declared ones');
        expect(await _rows(upgraded, entry.key), isEmpty,
            reason: '${entry.key} holds no row — nothing is backfilled');
      }

      // The Check-in read asks for a day's Check-ins by (habit, day); without
      // the index that is a scan per Habit.
      expect(await _objects(upgraded, 'index'),
          contains('idx_habit_check_ins_habit_day'));

      // The rows that were there before the upgrade are still there.
      expect(
        (await upgraded.customSelect('SELECT id FROM todos').getSingle())
            .read<String>('id'),
        't1',
      );
      expect(
        (await upgraded.customSelect('SELECT id FROM time_logs').getSingle())
            .read<String>('id'),
        'tl1',
      );
    });
  });

  group('v14 onUpgrade adds the small-task suggestion fields', () {
    test('adds two nullable columns and keeps every existing Plan entry',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v13 `focus_session_tasks` table: the current declaration with the two
      // v14 columns cut out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'focus_session_tasks'")
              .getSingle())
          .read<String>('sql');
      final v13Sql = createSql
          .replaceFirst(
              RegExp(r',\s*"?batch_id"?\s+TEXT\s+NULL', caseSensitive: false),
              '')
          .replaceFirst(
              RegExp(r',\s*"?batch_suggestion_declined_at"?\s+TEXT\s+NULL',
                  caseSensitive: false),
              '');
      expect(v13Sql, isNot(contains('batch_')),
          reason: 'the fixture is only a v13 store without the columns');
      await seed.customStatement('DROP TABLE focus_session_tasks');
      await seed.customStatement(v13Sql);

      final createdAt = '2026-11-16T09:00:00.000Z';
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next')",
        [createdAt],
      );
      await seed.customStatement(
        'INSERT INTO focus_sessions (id, user_id, started_at) '
        "VALUES ('s1', 'u1', '2026-11-16T09:00:00.000Z')",
      );
      await seed.customStatement(
        'INSERT INTO focus_session_tasks '
        '(id, focus_session_id, task_id, position, user_id) '
        "VALUES ('fst1', 's1', 't1', 0, 'u1')",
      );
      await seed.customStatement('PRAGMA user_version = 13');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(await _columnNames(upgraded, 'focus_session_tasks'),
          await _columnNames(fresh, 'focus_session_tasks'),
          reason: 'the upgraded store matches a fresh one');
      final rows = await upgraded
          .customSelect('SELECT id, task_id, position, batch_id, '
              'batch_suggestion_declined_at FROM focus_session_tasks')
          .get();
      expect(rows.single.read<String>('id'), 'fst1');
      expect(rows.single.read<String>('task_id'), 't1');
      expect(rows.single.read<int>('position'), 0);
      expect(rows.single.read<String?>('batch_id'), isNull,
          reason: 'an existing entry is in no batch');
      expect(rows.single.read<String?>('batch_suggestion_declined_at'),
          isNull,
          reason: 'an existing entry was never declined');
    });

    test('a store that already carries the columns upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 13');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'focus_session_tasks'),
          containsAll(['batch_id', 'batch_suggestion_declined_at']));
    });
  });

  group('v15 onUpgrade adds the places and the time windows', () {
    /// The two tables issue #239 adds, with their exact column sets. Written
    /// out rather than derived from the declarations: the point of the
    /// assertion is that the *stored* shape is the agreed one, and a fixture
    /// generated from the same declaration would agree with any mistake in it.
    // `places` also carries the three columns v18 adds, because the store
    // this group upgrades is brought all the way up.
    const placeTables = <String, Set<String>>{
      'places': {
        'id',
        'user_id',
        'kind',
        'name',
        'latitude_microdegrees',
        'longitude_microdegrees',
        'radius_meters',
        'created_at',
        'updated_at',
        'time_window_id',
        'hours',
        'time_zone',
      },
      'time_windows': {
        'id',
        'user_id',
        'name',
        'hours',
        'created_at',
        'updated_at',
      },
    };

    test('creates the two tables, adds the two Action columns and keeps '
        'every existing row', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v14 store: neither table existed, and the Action carried no
      // reference to a place or a window.
      await seed.customStatement('DROP TABLE places');
      await seed.customStatement('DROP TABLE time_windows');
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'actions'")
              .getSingle())
          .read<String>('sql');
      final v14Sql = createSql
          .replaceFirst(
              RegExp(r',\s*"?place_id"?\s+TEXT\s+NULL', caseSensitive: false), '')
          .replaceFirst(RegExp(r',\s*"?time_window_id"?\s+TEXT\s+NULL',
              caseSensitive: false), '');
      expect(v14Sql, isNot(contains('place_id')),
          reason: 'the fixture is only a v14 store without the columns');
      expect(v14Sql, isNot(contains('time_window_id')),
          reason: 'the fixture is only a v14 store without the columns');
      await seed.customStatement('DROP TABLE actions');
      await seed.customStatement(v14Sql);

      final createdAt = '2026-11-24T09:00:00.000Z';
      const timeContext = '{"days":[1,2,3,4,5],"start":"09:00","end":"17:00"}';
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', ?, 'next')",
        [createdAt],
      );
      await seed.customStatement(
        'INSERT INTO actions (id, outcome_id, user_id, text, role, '
        'time_context, created_at) '
        "VALUES ('a1', 't1', 'u1', 'Call Bob', 'current', ?, ?)",
        [timeContext, createdAt],
      );
      await seed.customStatement('PRAGMA user_version = 14');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      for (final entry in placeTables.entries) {
        expect(await _objects(upgraded, 'table'), contains(entry.key),
            reason: 'the migration creates ${entry.key}');
        expect(await _columnNames(upgraded, entry.key), entry.value,
            reason: 'the columns of ${entry.key} are the declared ones');
        expect(await _rows(upgraded, entry.key), isEmpty,
            reason: '${entry.key} holds no row — nothing is backfilled');
      }

      expect(await _columnNames(upgraded, 'actions'),
          await _columnNames(fresh, 'actions'),
          reason: 'the upgraded store matches a fresh one');

      // The Action from before the columns existed is still there, keeps its
      // Time context, and reads as having no place and no window.
      final actions = await upgraded.select(upgraded.actions).get();
      expect(actions, hasLength(1));
      expect(actions.single.id, 'a1');
      expect(actions.single.actionText, 'Call Bob');
      expect(actions.single.role, 'current');
      expect(actions.single.timeContext, timeContext);
      expect(actions.single.placeId, isNull,
          reason: 'an existing Action is at no place');
      expect(actions.single.timeWindowId, isNull,
          reason: 'an existing Action is gated by no window');
    });

    test('a store that already carries the tables and the columns upgrades '
        'without failing', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 14');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _objects(upgraded, 'table'),
          containsAll(['places', 'time_windows']));
      expect(await _columnNames(upgraded, 'actions'),
          containsAll(['place_id', 'time_window_id']));
    });
  });

  group('v16 onUpgrade adds the Habit Focus tables', () {
    test('creates both tables with their exact columns and keeps every row',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v15 store: the two tables did not exist.
      await seed.customStatement('DROP TABLE habit_sprints');
      await seed.customStatement('DROP TABLE habit_time_logs');
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at, intent) '
        "VALUES ('t1', 'Ship it', 'u1', '2026-11-18T09:00:00.000Z', 'next')",
      );
      await seed.customStatement(
        'INSERT INTO habits (id, user_id, title, anchor_kind, created_at, '
        "updated_at) VALUES ('h1', 'u1', 'Meditate', 'none', "
        "'2026-11-18T09:00:00.000Z', '2026-11-18T09:00:00.000Z')",
      );
      await seed.customStatement('PRAGMA user_version = 15');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );
      expect(await _columnNames(upgraded, 'habit_time_logs'),
          {'id', 'user_id', 'habit_id', 'started_at', 'ended_at'});
      expect(await _columnNames(upgraded, 'habit_sprints'), {
        'id',
        'user_id',
        'habit_id',
        'started_at',
        'ended_at',
        'planned_duration_minutes',
      });
      expect(await _rows(upgraded, 'habit_time_logs'), isEmpty);
      expect(await _rows(upgraded, 'habit_sprints'), isEmpty);
      expect(await _objects(upgraded, 'index'),
          contains('idx_habit_time_logs_habit'));
      expect(
        (await upgraded.customSelect('SELECT id FROM todos').getSingle())
            .read<String>('id'),
        't1',
      );
      expect(
        (await upgraded.customSelect('SELECT id FROM habits').getSingle())
            .read<String>('id'),
        'h1',
      );
    });
  });

  group('v17 onUpgrade adds habits.place_id', () {
    test('adds a nullable column and keeps every existing Habit row',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v16 `habits` table: the current declaration with the v17 column cut
      // out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'habits'")
              .getSingle())
          .read<String>('sql');
      final v16Sql = createSql.replaceFirst(
        RegExp(r',\s*"?place_id"?\s+TEXT\s+NULL', caseSensitive: false),
        '',
      );
      expect(v16Sql, isNot(contains('place_id')),
          reason: 'the fixture is only a v16 store without the column');
      await seed.customStatement('DROP TABLE habits');
      await seed.customStatement(v16Sql);

      await seed.customStatement(
        'INSERT INTO habits (id, user_id, title, created_at) '
        "VALUES ('h1', 'u1', 'Read a book', '2026-11-24T09:00:00.000Z')",
      );
      await seed.customStatement('PRAGMA user_version = 16');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      expect(await _columnNames(upgraded, 'habits'),
          await _columnNames(fresh, 'habits'),
          reason: 'the upgraded store matches a fresh one');

      // The Habit from before the column existed is still there, and reads as
      // being at no place.
      final habits = await upgraded.select(upgraded.habits).get();
      expect(habits, hasLength(1));
      expect(habits.single.id, 'h1');
      expect(habits.single.title, 'Read a book');
      expect(habits.single.placeId, isNull,
          reason: 'an existing Habit is at no place');
    });

    test('a store that already carries the column upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 16');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'habits'), contains('place_id'));
    });
  });

  group('v18 onUpgrade adds the hours a named place carries', () {
    /// The three columns issue #1074 adds to `places`, with their exact
    /// names. Written out rather than derived from the declarations: the
    /// point of the assertion is that the *stored* shape is the agreed one.
    const placeHoursColumns = ['time_window_id', 'hours', 'time_zone'];

    test('adds the three columns and keeps every existing place', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A place that was there before the columns existed.
      await seed.into(seed.places).insert(PlacesCompanion(
            id: const Value('p1'),
            userId: const Value('u1'),
            kind: const Value('named'),
            name: const Value('Hardware store'),
            latitudeMicrodegrees: const Value(52370200),
            longitudeMicrodegrees: const Value(4895200),
            radiusMeters: const Value(150),
            createdAt: Value(DateTime.utc(2026, 11, 24, 9)),
          ));

      // Take the three columns away again, so the store is the shape a v16
      // build left behind: the rows stay, the columns go.
      for (final column in placeHoursColumns) {
        await seed.customStatement('ALTER TABLE places DROP COLUMN $column');
      }
      expect(await _columnNames(seed, 'places'),
          isNot(anyElement(isIn(placeHoursColumns))),
          reason: 'the fixture is only a v17 store without the columns');
      await seed.customStatement('PRAGMA user_version = 17');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      expect(await _columnNames(upgraded, 'places'),
          containsAll(placeHoursColumns));

      // The place is still there, and it reads as carrying no hours.
      final places = await upgraded.select(upgraded.places).get();
      expect(places, hasLength(1));
      expect(places.single.id, 'p1');
      expect(places.single.name, 'Hardware store');
      expect(places.single.timeWindowId, isNull,
          reason: 'an existing place is at no window');
      expect(places.single.hours, isNull,
          reason: 'an existing place carries no hours of its own');
      expect(places.single.timeZone, isNull,
          reason: 'an existing place carries no zone');
    });

    test('a store that already carries the columns upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 17');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _objects(upgraded, 'table'), contains('places'));
      expect(await _columnNames(upgraded, 'places'),
          containsAll(placeHoursColumns));
    });
  });

  group('v19 onUpgrade adds actions.stopped_at_limit_at', () {
    test('adds a nullable column and keeps every existing Action row',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v18 `actions` table: the current declaration with the v18 column cut
      // out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'actions'")
              .getSingle())
          .read<String>('sql');
      final v18Sql = createSql.replaceFirst(
        RegExp(r',\s*"?stopped_at_limit_at"?\s+\w+\s+NULL', caseSensitive: false),
        '',
      );
      expect(v18Sql, isNot(contains('stopped_at_limit_at')),
          reason: 'the fixture is only a v18 store without the column');
      await seed.customStatement('DROP TABLE actions');
      await seed.customStatement(v18Sql);

      await seed.customStatement(
        'INSERT INTO todos (id, user_id, title, created_at) '
        "VALUES ('t1', 'u1', 'Ship it', '2026-11-26T09:00:00.000Z')",
      );
      await seed.customStatement(
        'INSERT INTO actions (id, outcome_id, user_id, text, role, created_at) '
        "VALUES ('a1', 't1', 'u1', 'Draft the work', 'current', "
        "'2026-11-26T09:00:00.000Z')",
      );
      await seed.customStatement('PRAGMA user_version = 18');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      expect(await _columnNames(upgraded, 'actions'),
          await _columnNames(fresh, 'actions'),
          reason: 'the upgraded store matches a fresh one');

      // The Action from before the column existed is still there, and reads as
      // not stopped at a limit.
      final actions = await upgraded.select(upgraded.actions).get();
      expect(actions, hasLength(1));
      expect(actions.single.id, 'a1');
      expect(actions.single.actionText, 'Draft the work');
      expect(actions.single.role, 'current');
      expect(actions.single.stoppedAtLimitAt, isNull,
          reason: 'an existing Action was not stopped at a limit');
    });

    test('a store that already carries the column upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 18');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'actions'),
          contains('stopped_at_limit_at'));
    });
  });

  group('v20 onUpgrade adds captures.source_app_name and captures.source_link',
      () {
    test('adds two nullable columns and keeps every existing Capture row',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v19 `captures` table: the current declaration with the two v20
      // columns cut out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'captures'")
              .getSingle())
          .read<String>('sql');
      var v19Sql = createSql;
      for (final column in ['source_app_name', 'source_link']) {
        v19Sql = v19Sql.replaceFirst(
          RegExp(',\\s*"?$column"?\\s+\\w+\\s+NULL', caseSensitive: false),
          '',
        );
      }
      expect(v19Sql, isNot(contains('source_app_name')),
          reason: 'the fixture is only a v19 store without the column');
      expect(v19Sql, isNot(contains('source_link')),
          reason: 'the fixture is only a v19 store without the column');
      await seed.customStatement('DROP TABLE captures');
      await seed.customStatement(v19Sql);

      await seed.customStatement(
        'INSERT INTO captures (id, title, created_at, user_id) '
        "VALUES ('c1', 'Reply to Priya', '2026-11-26T09:00:00.000Z', 'u1')",
      );
      await seed.customStatement('PRAGMA user_version = 19');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      expect(await _columnNames(upgraded, 'captures'),
          await _columnNames(fresh, 'captures'),
          reason: 'the upgraded store matches a fresh one');

      // The Capture from before the columns existed is still there, and reads
      // as coming from no app and carrying no link.
      final captures = await upgraded.select(upgraded.captures).get();
      expect(captures, hasLength(1));
      expect(captures.single.id, 'c1');
      expect(captures.single.title, 'Reply to Priya');
      expect(captures.single.sourceAppName, isNull);
      expect(captures.single.sourceLink, isNull);
    });

    test('a store that already carries the columns upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 19');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'captures'),
          containsAll(['source_app_name', 'source_link']));
    });
  });

  group('v21 onUpgrade adds captures.source_package and '
      'captures.source_package_label', () {
    test('adds two nullable columns and keeps every existing Capture row',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v20 `captures` table: the current declaration with the two v21
      // columns cut out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'captures'")
              .getSingle())
          .read<String>('sql');
      var v20Sql = createSql;
      for (final column in ['source_package', 'source_package_label']) {
        v20Sql = v20Sql.replaceFirst(
          RegExp(',\\s*"?$column"?\\s+\\w+\\s+NULL', caseSensitive: false),
          '',
        );
      }
      expect(v20Sql, isNot(contains('source_package')),
          reason: 'the fixture is only a v20 store without the column');
      expect(v20Sql, isNot(contains('source_package_label')),
          reason: 'the fixture is only a v20 store without the column');
      await seed.customStatement('DROP TABLE captures');
      await seed.customStatement(v20Sql);

      await seed.customStatement(
        'INSERT INTO captures (id, title, created_at, user_id, '
        "source_app_name, source_link) "
        "VALUES ('c1', 'Reply to Priya', '2026-11-26T09:00:00.000Z', 'u1', "
        "'Mail Watcher', 'https://mail.example.com/m/123')",
      );
      await seed.customStatement('PRAGMA user_version = 20');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      expect(await _columnNames(upgraded, 'captures'),
          await _columnNames(fresh, 'captures'),
          reason: 'the upgraded store matches a fresh one');

      // The Capture from before the columns existed is still there, with what
      // it carried, and reads as coming from no verified package.
      final captures = await upgraded.select(upgraded.captures).get();
      expect(captures, hasLength(1));
      expect(captures.single.id, 'c1');
      expect(captures.single.sourceAppName, 'Mail Watcher');
      expect(captures.single.sourceLink, 'https://mail.example.com/m/123');
      expect(captures.single.sourcePackage, isNull);
      expect(captures.single.sourcePackageLabel, isNull);
    });

    test('a store that already carries the columns upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 20');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'captures'),
          containsAll(['source_package', 'source_package_label']));
    });
  });

  group('v22 onUpgrade adds tags.removed_at', () {
    test('adds one nullable column and keeps every Person, Outcome and link',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v21 `tags` table: the current declaration with the v22 column cut
      // out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'tags'")
              .getSingle())
          .read<String>('sql');
      final v21Sql = createSql.replaceFirst(
        RegExp(r',\s*"?removed_at"?\s+\w+\s+NULL', caseSensitive: false),
        '',
      );
      expect(v21Sql, isNot(contains('removed_at')),
          reason: 'the fixture is only a v21 store without the column');
      await seed.customStatement('DROP TABLE tags');
      await seed.customStatement(v21Sql);

      await seed.customStatement(
        'INSERT INTO tags (id, name, type, user_id) '
        "VALUES ('t-alice', 'Alice', 'person', 'u1')",
      );
      await seed.customStatement(
        'INSERT INTO todos (id, title, user_id, created_at) '
        "VALUES ('o1', 'Call Alice', 'u1', '2026-11-26T09:00:00.000Z')",
      );
      await seed.customStatement(
        'INSERT INTO todo_tags (id, todo_id, tag_id, user_id) '
        "VALUES ('tt1', 'o1', 't-alice', 'u1')",
      );
      await seed.customStatement(
        'INSERT INTO captures (id, title, capture_source, user_id, created_at) '
        "VALUES ('c1', 'ring Alice', 'manual', 'u1', '2026-11-26T09:00:00.000Z')",
      );
      await seed.customStatement(
        'INSERT INTO capture_tags (id, capture_id, tag_id, user_id) '
        "VALUES ('ct1', 'c1', 't-alice', 'u1')",
      );
      await seed.customStatement('PRAGMA user_version = 21');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      expect(await _columnNames(upgraded, 'tags'),
          await _columnNames(fresh, 'tags'),
          reason: 'the upgraded store matches a fresh one');

      // Every row and every link survives, and nobody is removed: the column
      // says when a Person was removed, and no Person was.
      final tags = await upgraded.select(upgraded.tags).get();
      expect(tags, hasLength(1));
      expect(tags.single.id, 't-alice');
      expect(tags.single.name, 'Alice');
      expect(tags.single.removedAt, isNull);
      expect(await upgraded.select(upgraded.todos).get(), hasLength(1));
      expect(await upgraded.select(upgraded.todoTags).get(), hasLength(1));
      expect(await upgraded.select(upgraded.captures).get(), hasLength(1));
      expect(await upgraded.select(upgraded.captureTags).get(), hasLength(1));
    });

    test('a store that already carries the column upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 21');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'tags'), contains('removed_at'));
    });
  });

  group('v23 onUpgrade adds habit_commitments.starts_on', () {
    test('adds one nullable column and keeps every Habit and commitment',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v22 `habit_commitments` table: the current declaration with the v23
      // column cut out of the CREATE statement Drift itself emitted.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'habit_commitments'")
              .getSingle())
          .read<String>('sql');
      final v22Sql = createSql.replaceFirst(
        RegExp(r',\s*"?starts_on"?\s+\w+\s+NULL', caseSensitive: false),
        '',
      );
      expect(v22Sql, isNot(contains('starts_on')),
          reason: 'the fixture is only a v22 store without the column');
      await seed.customStatement('DROP TABLE habit_commitments');
      await seed.customStatement(v22Sql);

      await seed.customStatement(
        'INSERT INTO habits (id, user_id, title, created_at) '
        "VALUES ('h-1', 'u1', 'Read', '2026-11-26T09:00:00.000Z')",
      );
      await seed.customStatement(
        'INSERT INTO habit_commitments (id, user_id, habit_id, chosen_on, '
        "created_at, repeat_kind) "
        "VALUES ('c-1', 'u1', 'h-1', '2026-11-26', "
        "'2026-11-26T09:00:00.000Z', 'every_day')",
      );
      await seed.customStatement('PRAGMA user_version = 22');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );

      expect(await _columnNames(upgraded, 'habit_commitments'),
          await _columnNames(fresh, 'habit_commitments'),
          reason: 'the upgraded store matches a fresh one');

      // Every commitment survives, and reads as counting from the day it was
      // chosen: it was written before a start date could be set.
      final commitments = await upgraded.select(upgraded.habitCommitments).get();
      expect(commitments, hasLength(1));
      expect(commitments.single.id, 'c-1');
      expect(commitments.single.repeatKind, 'every_day');
      expect(commitments.single.startsOn, isNull);
      expect(await upgraded.select(upgraded.habits).get(), hasLength(1));
    });

    test('a store that already carries the column upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 22');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'habit_commitments'),
          contains('starts_on'));
    });
  });

  group('v24 onUpgrade adds Projects', () {
    // From v1 too: the v2 and v5 steps rebuild `todos` from today's
    // declaration, which carries a column such a store does not.
    for (final fromVersion in [1, 23]) {
    test('from v$fromVersion adds the table and todos.project_id and keeps '
        'every row', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v23 store: today's declarations with the v24 column cut out of the
      // `todos` CREATE statement Drift emitted, and no `projects` table.
      final createSql = (await seed
              .customSelect("SELECT sql FROM sqlite_master "
                  "WHERE type = 'table' AND name = 'todos'")
              .getSingle())
          .read<String>('sql');
      final v23Sql = createSql.replaceFirst(
        RegExp(r',\s*"?project_id"?\s+\w+\s+NULL', caseSensitive: false),
        '',
      );
      expect(v23Sql, isNot(contains('project_id')),
          reason: 'the fixture is only a v23 store without the column');
      await seed.customStatement('DROP TABLE todos');
      await seed.customStatement(v23Sql);
      await seed.customStatement('DROP TABLE projects');

      await seed.customStatement(
        'INSERT INTO todos (id, user_id, title, created_at, intent) '
        "VALUES ('o-1', 'u1', 'Pack', '2026-11-26T09:00:00.000Z', 'maybe')",
      );
      await seed.customStatement('PRAGMA user_version = $fromVersion');
      await closeSeed();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded.customSelect('PRAGMA user_version').getSingle().then(
              (r) => r.read<int>('user_version'),
            ),
        25,
      );
      for (final table in ['todos', 'projects']) {
        expect(await _columnNames(upgraded, table),
            await _columnNames(fresh, table),
            reason: 'the upgraded store matches a fresh one');
      }
      final outcome = (await upgraded.select(upgraded.todos).get()).single;
      expect(outcome.title, 'Pack');
      expect(outcome.intent, 'maybe');
      expect(outcome.projectId, isNull);
      expect(await upgraded.select(upgraded.projects).get(), isEmpty);
    });
    }

    test('a store that already carries both upgrades without failing',
        () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await seed.customStatement('SELECT 1');
      await seed.customStatement('PRAGMA user_version = 23');
      await seed.close();

      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      addTearDown(upgraded.close);

      expect(await _columnNames(upgraded, 'todos'), contains('project_id'));
      expect(await _columnNames(upgraded, 'projects'), contains('name'));
    });
  });
  group('v25 onUpgrade adds outcome_starts_after', () {
    test('from v24 adds the table, keeps every row and writes no op', () async {
      final raw = sqlite3.openInMemory();
      addTearDown(raw.close);

      final seed = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      var seedClosed = false;
      Future<void> closeSeed() async {
        if (seedClosed) return;
        seedClosed = true;
        await seed.close();
      }

      addTearDown(closeSeed);

      // A v24 store: today's declarations with the link table dropped.
      await seed.customStatement('DROP TABLE outcome_starts_after');
      await seed.customStatement(
        'INSERT INTO todos (id, user_id, title, created_at, intent) '
        "VALUES ('o-1', 'u1', 'Pack', '2026-11-26T09:00:00.000Z', 'next')",
      );
      await seed.customStatement(
        'INSERT INTO projects (id, user_id, name, created_at) '
        "VALUES ('p-1', 'u1', 'Move house', '2026-11-26T09:00:00.000Z')",
      );
      final todosBefore = await _rows(seed, 'todos');
      final projectsBefore = await _rows(seed, 'projects');
      await seed.customStatement('PRAGMA user_version = 24');
      await closeSeed();

      final capture = RecordingDomainOpCapture();
      final upgraded = GtdDatabase(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
        opCapture: capture,
      );
      addTearDown(upgraded.close);
      final fresh = GtdDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);

      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .getSingle()
            .then((r) => r.read<int>('user_version')),
        25,
      );
      expect(
        await _columnNames(upgraded, 'outcome_starts_after'),
        await _columnNames(fresh, 'outcome_starts_after'),
        reason: 'the upgraded store matches a fresh one',
      );
      // The pair is the primary key, so the same link written twice is one row.
      final columns = await _columns(upgraded, 'outcome_starts_after');
      expect(
        {
          for (final column in columns)
            if ((column['pk'] as int) > 0) column['name'] as String,
        },
        {'outcome_id', 'starts_after_outcome_id'},
      );
      expect(
        await upgraded
            .customSelect('PRAGMA foreign_key_list(outcome_starts_after)')
            .get(),
        isEmpty,
        reason: 'rows can arrive in any order, so nothing is referenced',
      );
      expect(await _rows(upgraded, 'todos'), todosBefore);
      expect(await _rows(upgraded, 'projects'), projectsBefore);
      expect(
        await upgraded.select(upgraded.outcomeStartsAfter).get(),
        isEmpty,
        reason: 'the migration backfills nothing',
      );
      expect(capture.recorded, isEmpty, reason: 'a migration authors no op');
    });

    test(
      'a store that already carries the table upgrades without failing',
      () async {
        final raw = sqlite3.openInMemory();
        addTearDown(raw.close);

        final seed = GtdDatabase(
          NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
        );
        await seed.customStatement('SELECT 1');
        await seed.customStatement('PRAGMA user_version = 24');
        await seed.close();

        final upgraded = GtdDatabase(
          NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
        );
        addTearDown(upgraded.close);

        expect(
          await _columnNames(upgraded, 'outcome_starts_after'),
          containsAll(['outcome_id', 'starts_after_outcome_id', 'linked_at']),
        );
      },
    );
  });
}
