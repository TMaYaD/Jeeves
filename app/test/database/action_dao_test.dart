/// ActionDao lifecycle primitives (ADR-0001 story 2, issue #472).
///
/// Drives the real DAO against an in-memory SQLite database where `actions` is
/// a real table (the production view topology is exercised separately in
/// `action_view_notify_test.dart`). Covers create / in-place-edit / no-op
/// semantics of `setCurrentAction`, the explicit `supersedeCurrentAction` /
/// `clearCurrentAction` affordances, the 0..1-current invariant and its
/// multi-current convergence, user_id derivation, and — the crux — the stamping
/// rule: every mutating primitive stamps `last_clarified_at`, while no-ops and
/// convergence-only repair do not.
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/habit_dao.dart'
    show defaultNewHabitCommitment;
import 'package:jeeves/database/daos/place_dao.dart' show pinPlaceKind;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart' show habitDayKey;
import 'package:jeeves/models/place_area.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import '../test_helpers.dart';

const _userId = 'test-user';
final _t0 = DateTime.parse('2026-07-01T09:00:00.000Z');
final _t1 = DateTime.parse('2026-07-01T10:00:00.000Z');
final _t2 = DateTime.parse('2026-07-01T11:00:00.000Z');
final _t3 = DateTime.parse('2026-07-01T12:00:00.000Z');

Future<void> _seedOutcome(
  GtdDatabase db, {
  String id = 'o1',
  DateTime? lastClarifiedAt,
}) async {
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        userId: const Value(_userId),
        createdAt: Value(_t0),
        lastClarifiedAt: Value(lastClarifiedAt),
      ));
}

Future<List<Map<String, Object?>>> _actions(GtdDatabase db, String outcomeId) async {
  final rows = await db
      .customSelect(
        "SELECT * FROM actions WHERE outcome_id = ? ORDER BY created_at, id",
        variables: [Variable<String>(outcomeId)],
      )
      .get();
  return rows.map((r) => r.data).toList();
}

Future<Map<String, Object?>?> _current(GtdDatabase db, String outcomeId) async {
  final rows = await db
      .customSelect(
        "SELECT * FROM actions WHERE outcome_id = ? AND role = 'current'",
        variables: [Variable<String>(outcomeId)],
      )
      .get();
  return rows.isEmpty ? null : rows.single.data;
}

Future<DateTime?> _lastClarified(GtdDatabase db, String outcomeId) async {
  final row = await (db.select(db.todos)..where((t) => t.id.equals(outcomeId)))
      .getSingle();
  return row.lastClarifiedAt;
}

/// Sets the Outcome's raw mirror columns directly.
///
/// `ActionDao` never writes them on the current grain — `TodoDao.updateFields`
/// is the D1 dual-writer, and `applySetCurrentAction` *seeds from* the columns
/// rather than writing to them. Seeding here is what makes "the planned write
/// left the columns alone" a falsifiable claim.
Future<void> _mirrorColumns(
  GtdDatabase db,
  String outcomeId, {
  String? energy,
  int? time,
}) async {
  await (db.update(db.todos)..where((t) => t.id.equals(outcomeId))).write(
    TodosCompanion(energyLevel: Value(energy), timeEstimate: Value(time)),
  );
}

/// The Outcome's **raw** `energy_level` / `time_estimate` columns.
///
/// Deliberately a raw `select(db.todos)` and never [TodoDao.getTodo]: that one
/// carries the D2 projection, which COALESCEs the current Action's value over
/// the column. Reading the mirror through it would make a *missing* mirror
/// unfalsifiable — the assertion would pass on the Action's own value.
Future<({String? energy, int? time})> _todoColumns(
  GtdDatabase db,
  String outcomeId,
) async {
  final row = await (db.select(db.todos)..where((t) => t.id.equals(outcomeId)))
      .getSingle();
  return (energy: row.energyLevel, time: row.timeEstimate);
}

/// Planned rows for an Outcome, in the DAO's queue order (position, created_at,
/// id), as (id, text, position) records.
Future<List<(String, String, int?)>> _planned(
  GtdDatabase db,
  String outcomeId,
) async {
  final rows = await db.actionDao.getPlannedActions(outcomeId);
  return [for (final r in rows) (r.id, r.actionText, r.position)];
}

final _t4 = DateTime.parse('2026-07-01T13:00:00.000Z');

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late RecordingDomainOpCapture capture;
  setUp(() async {
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    await _seedOutcome(db);
  });
  tearDown(() => db.close());

  group('setCurrentAction', () {
    test('creates a current Action, deriving user_id from the Outcome, and '
        'stamps last_clarified_at', () async {
      await db.actionDao.setCurrentAction('o1', 'call the plumber', now: _t1);

      final cur = await _current(db, 'o1');
      expect(cur, isNotNull);
      expect(cur!['text'], 'call the plumber');
      expect(cur['role'], 'current');
      expect(cur['user_id'], _userId);
      expect(cur['done_at'], isNull);
      expect(await _lastClarified(db, 'o1'), _t1);
    });

    test('edits the current Action in place — same row id, no superseded row '
        'ever produced', () async {
      await db.actionDao.setCurrentAction('o1', 'first', now: _t1);
      final firstId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.setCurrentAction('o1', 'second', now: _t2);

      final rows = await _actions(db, 'o1');
      expect(rows, hasLength(1), reason: 'edit must not mint a new row');
      expect(rows.single['id'], firstId, reason: 'same Action identity');
      expect(rows.single['text'], 'second');
      expect(rows.single['role'], 'current');
      expect(rows.single['updated_at'], _t2.toIso8601String());
      expect(await _lastClarified(db, 'o1'), _t2);
    });

    test('trims text; identical normalised text is a no-op that does not stamp',
        () async {
      await db.actionDao.setCurrentAction('o1', 'do it', now: _t1);
      expect(await _lastClarified(db, 'o1'), _t1);

      await db.actionDao.setCurrentAction('o1', '  do it  ', now: _t3);

      final cur = await _current(db, 'o1');
      expect(cur!['text'], 'do it');
      expect(cur['updated_at'], _t1.toIso8601String(),
          reason: 'no-op must not touch the row');
      expect(await _lastClarified(db, 'o1'), _t1,
          reason: 'no-op must not stamp');
    });

    test('blank text is a caller error', () async {
      expect(
        () => db.actionDao.setCurrentAction('o1', '   ', now: _t1),
        throwsArgumentError,
      );
    });
  });

  group('supersedeCurrentAction', () {
    test('flips the current row to superseded with no linkage columns, and can '
        'mint a replacement', () async {
      await db.actionDao.setCurrentAction('o1', 'old', now: _t1);
      final oldId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao
          .supersedeCurrentAction('o1', newActionText: 'new', now: _t2);

      final rows = await _actions(db, 'o1');
      expect(rows, hasLength(2));
      final old = rows.firstWhere((r) => r['id'] == oldId);
      expect(old['role'], 'superseded');
      // the terminal time is updated_at; there is no linkage column.
      expect(old['updated_at'], _t2.toIso8601String());
      expect(rows.map((r) => r.keys).expand((k) => k),
          isNot(contains('superseded_by_id')));

      final cur = await _current(db, 'o1');
      expect(cur!['text'], 'new');
      expect(cur['id'], isNot(oldId));
      expect(await _lastClarified(db, 'o1'), _t2);
    });

    test('with no replacement leaves the Outcome actionless', () async {
      await db.actionDao.setCurrentAction('o1', 'old', now: _t1);

      await db.actionDao.supersedeCurrentAction('o1', now: _t2);

      expect(await _current(db, 'o1'), isNull);
      expect((await _actions(db, 'o1')).single['role'], 'superseded');
      expect(await _lastClarified(db, 'o1'), _t2);
    });

    test('with a replacement mints the new current and retires the old',
        () async {
      await db.actionDao.setCurrentAction('o1', 'old', now: _t1);

      await db.actionDao
          .supersedeCurrentAction('o1', newActionText: 'new', now: _t2);

      expect((await _current(db, 'o1'))!['text'], 'new');
      final retired = (await _actions(db, 'o1'))
          .firstWhere((r) => r['role'] == 'superseded');
      expect(retired['text'], 'old',
          reason: 'the replaced Action keeps its text (history is kept)');
    });
  });

  group('clearCurrentAction', () {
    test('ends the current Action as superseded and stamps', () async {
      await db.actionDao.setCurrentAction('o1', 'old', now: _t1);

      await db.actionDao.clearCurrentAction('o1', now: _t2);

      expect(await _current(db, 'o1'), isNull);
      expect(await _lastClarified(db, 'o1'), _t2);
    });

    test('is a no-op that does not stamp when already actionless', () async {
      await _seedOutcome(db, id: 'o2', lastClarifiedAt: _t0);

      await db.actionDao.clearCurrentAction('o2', now: _t2);

      expect(await _actions(db, 'o2'), isEmpty);
      expect(await _lastClarified(db, 'o2'), _t0,
          reason: 'no current row → no stamp');
    });

    test('leaves the retired Action as history', () async {
      await db.actionDao.setCurrentAction('o1', 'old', now: _t1);

      await db.actionDao.clearCurrentAction('o1', now: _t2);

      expect(await _current(db, 'o1'), isNull);
      expect((await _actions(db, 'o1')).single['role'], 'superseded',
          reason: 'the superseded row is what stops the sweep resurrecting '
              'the abandoned Action');
      expect((await _actions(db, 'o1')).single['text'], 'old');
    });

    test('abandon stamps where completion does not', () async {
      await db.actionDao.setCurrentAction('o1', 'old', now: _t1);
      await db.actionDao.clearCurrentAction('o1', now: _t2);

      expect(await _lastClarified(db, 'o1'), _t2,
          reason: 'abandoning is a clarifying act');

      await db.actionDao.setCurrentAction('o1', 'another', now: _t3);
      await db.actionDao.completeCurrentAction('o1', now: _t4);

      expect(await _lastClarified(db, 'o1'), _t3,
          reason: 'completion is engagement, not clarification');
    });
  });

  group('0..1-current invariant (multi-current convergence)', () {
    test('a primitive converges an accidental multi-current set: keeps the '
        'winner (greatest updated_at, tie-break smallest id), retires the rest, '
        'without stamping for the convergence itself', () async {
      await _seedOutcome(db, id: 'oc', lastClarifiedAt: _t0);
      await db.customStatement(
        "INSERT INTO actions (id, outcome_id, user_id, text, role, created_at, "
        "updated_at) VALUES "
        "('a', 'oc', ?, 'losing', 'current', ?, ?), "
        "('b', 'oc', ?, 'winning', 'current', ?, ?)",
        [
          _userId,
          _t0.toIso8601String(),
          _t1.toIso8601String(),
          _userId,
          _t0.toIso8601String(),
          _t2.toIso8601String(),
        ],
      );

      // setCurrentAction with the winner's text: convergence retires 'a', and
      // the winner 'b' already matches the text so the primary write is a no-op
      // → no stamp is owed, only the convergence repair happened.
      await db.actionDao.setCurrentAction('oc', 'winning', now: _t3);

      final currents = await db
          .customSelect(
            "SELECT id FROM actions WHERE outcome_id = 'oc' AND role = 'current'",
          )
          .get();
      expect(currents.map((r) => r.data['id']), ['b']);
      final a = await db
          .customSelect("SELECT role FROM actions WHERE id = 'a'")
          .getSingle();
      expect(a.data['role'], 'superseded');
      expect(await _lastClarified(db, 'oc'), _t0,
          reason: 'convergence is repair, not clarification — no stamp');
    });
  });

  group('editAction', () {
    test('renames a planned row in place and stamps', () async {
      await db.actionDao.addPlannedAction('o1', 'draft', now: _t1);
      final id = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.editAction(id, text: 'draft the outline', now: _t2);

      expect((await _planned(db, 'o1')).single.$2, 'draft the outline');
      expect(await _lastClarified(db, 'o1'), _t2);
    });
  });

  group('addPlannedAction', () {
    test('appends dense positions 0,1,2 and stamps each time', () async {
      await db.actionDao.addPlannedAction('o1', 'a', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'b', now: _t2);
      await db.actionDao.addPlannedAction('o1', 'c', now: _t3);

      final planned = await _planned(db, 'o1');
      expect(planned.map((p) => p.$2), ['a', 'b', 'c']);
      expect(planned.map((p) => p.$3), [0, 1, 2]);
      expect(await _lastClarified(db, 'o1'), _t3);
    });

    test('blank text throws and does not stamp', () async {
      await _seedOutcome(db, id: 'o2', lastClarifiedAt: _t0);
      expect(
        () => db.actionDao.addPlannedAction('o2', '   ', now: _t1),
        throwsArgumentError,
      );
      expect(await _lastClarified(db, 'o2'), _t0);
    });

    test('explicit position inserts and shifts the rest down', () async {
      await db.actionDao.addPlannedAction('o1', 'a', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'b', now: _t2);
      await db.actionDao.addPlannedAction('o1', 'inserted', position: 1, now: _t3);

      final planned = await _planned(db, 'o1');
      expect(planned.map((p) => p.$2), ['a', 'inserted', 'b']);
      expect(planned.map((p) => p.$3), [0, 1, 2]);
    });

    test('explicit position lands correctly when stored positions have a gap',
        () async {
      // Seed a, b, c at dense 0,1,2 then remove the head — removePlannedAction
      // leaves the gap in `position` intact, so stored positions become [1, 2]
      // (no row at 0). A fresh insert at queue index 1 must land between the
      // survivors, comparing ordered index rather than the raw stored position.
      await db.actionDao.addPlannedAction('o1', 'a', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'b', now: _t2);
      await db.actionDao.addPlannedAction('o1', 'c', now: _t3);
      final head = (await _planned(db, 'o1')).first;
      await db.actionDao.removePlannedAction(head.$1, now: _t3);
      expect((await _planned(db, 'o1')).map((p) => p.$3), [1, 2],
          reason: 'remove leaves a gap at position 0');

      await db.actionDao
          .addPlannedAction('o1', 'inserted', position: 1, now: _t4);

      final planned = await _planned(db, 'o1');
      expect(planned.map((p) => p.$2), ['b', 'inserted', 'c']);
      expect(planned.map((p) => p.$3), [0, 1, 2],
          reason: 'the insert re-densifies around the opened slot');
    });

    test('a planned row never surfaces as the current Action', () async {
      await db.actionDao.addPlannedAction('o1', 'planned only', now: _t1);
      expect(await _current(db, 'o1'), isNull,
          reason: 'planned rows are not engageable');
      expect(await db.actionDao.getCurrentActionTexts({'o1'}), isEmpty);
    });
  });

  group('reorderPlannedActions', () {
    Future<List<String>> ids(String outcomeId) async =>
        [for (final p in await _planned(db, outcomeId)) p.$1];

    test('rewrites dense positions in the given order and stamps once',
        () async {
      await db.actionDao.addPlannedAction('o1', 'a', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'b', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'c', now: _t1);
      final order = await ids('o1');

      await db.actionDao.reorderPlannedActions(
        'o1',
        [order[2], order[0], order[1]],
        now: _t4,
      );

      final planned = await _planned(db, 'o1');
      expect(planned.map((p) => p.$2), ['c', 'a', 'b']);
      expect(planned.map((p) => p.$3), [0, 1, 2]);
      expect(await _lastClarified(db, 'o1'), _t4);
    });

    test('an unchanged order is a no-op: no write, no stamp', () async {
      await db.actionDao.addPlannedAction('o1', 'a', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'b', now: _t2);
      final order = await ids('o1');

      await db.actionDao.reorderPlannedActions('o1', order, now: _t4);

      expect(await _lastClarified(db, 'o1'), _t2,
          reason: 'no-op reorder must not stamp');
    });

    test('drift tolerance: unknown ids are ignored and a missing planned row is '
        'appended in prior relative order', () async {
      await db.actionDao.addPlannedAction('o1', 'a', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'b', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'c', now: _t1);
      final order = await ids('o1');

      // Reorder names only b and a (c omitted) plus a stranger id.
      await db.actionDao.reorderPlannedActions(
        'o1',
        [order[1], 'ghost', order[0]],
        now: _t4,
      );

      final planned = await _planned(db, 'o1');
      // b, a as named; c appended keeping its prior relative order.
      expect(planned.map((p) => p.$2), ['b', 'a', 'c']);
      expect(planned.map((p) => p.$3), [0, 1, 2]);
    });
  });

  // The planned-queue effort pickers (#477) add exactly two write paths, and
  // both must stay Action-local. A `planned` row's metadata reaching
  // `todos.energy_level` / `time_estimate` would be read back by D2's COALESCE
  // as if it were the *current* Action's value — the mirror invariant (D1)
  // broken by a row that is not even engageable (ADR-0004).
  group('planned-row metadata is Action-local (D1 preservation)', () {
    test('addPlannedAction with metadata writes nothing to the Outcome columns',
        () async {
      // The columns hold the current Action's mirrored values (what
      // TodoDao.updateFields, the D1 dual-writer, would have left there).
      await _mirrorColumns(db, 'o1', energy: 'low', time: 5);
      await db.actionDao.setCurrentAction('o1', 'the current one',
          energyLevel: 'low', timeEstimate: 5, now: _t1);

      await db.actionDao.addPlannedAction('o1', 'later',
          energyLevel: 'high', timeEstimate: 120, now: _t2);

      final planned = await db.actionDao.getPlannedActions('o1');
      expect(planned.single.energyLevel, 'high');
      expect(planned.single.timeEstimate, 120);
      final cols = await _todoColumns(db, 'o1');
      expect(cols.energy, 'low',
          reason: 'the columns still mirror the *current* Action');
      expect(cols.time, 5);
    });

    test('addPlannedAction on an Actionless Outcome leaves the draft columns '
        'alone', () async {
      await (db.update(db.todos)..where((t) => t.id.equals('o1'))).write(
        const TodosCompanion(
          energyLevel: Value('medium'),
          timeEstimate: Value(25),
        ),
      );

      await db.actionDao.addPlannedAction('o1', 'later',
          energyLevel: 'high', timeEstimate: 120, now: _t2);

      final cols = await _todoColumns(db, 'o1');
      expect(cols.energy, 'medium',
          reason: 'the Actionless draft (D3) is not clobbered by a planned row');
      expect(cols.time, 25);
    });

    test('editAction on a planned row writes nothing to the Outcome columns',
        () async {
      await _mirrorColumns(db, 'o1', energy: 'low', time: 5);
      await db.actionDao.setCurrentAction('o1', 'the current one',
          energyLevel: 'low', timeEstimate: 5, now: _t1);
      await db.actionDao.addPlannedAction('o1', 'later', now: _t2);
      final plannedId = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.editAction(plannedId,
          text: 'later, revised',
          energyLevel: 'high',
          timeEstimate: 90,
          now: _t3);

      final planned = await db.actionDao.getPlannedActions('o1');
      expect(planned.single.actionText, 'later, revised');
      expect(planned.single.energyLevel, 'high');
      expect(planned.single.timeEstimate, 90);
      final cols = await _todoColumns(db, 'o1');
      expect(cols.energy, 'low');
      expect(cols.time, 5);
    });

    test('editAction clear flags null the planned row only', () async {
      await _mirrorColumns(db, 'o1', energy: 'low', time: 5);
      await db.actionDao.setCurrentAction('o1', 'the current one',
          energyLevel: 'low', timeEstimate: 5, now: _t1);
      await db.actionDao.addPlannedAction('o1', 'later',
          energyLevel: 'high', timeEstimate: 90, now: _t2);
      final plannedId = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.editAction(plannedId,
          clearEnergyLevel: true, clearTimeEstimate: true, now: _t3);

      final planned = await db.actionDao.getPlannedActions('o1');
      expect(planned.single.energyLevel, isNull);
      expect(planned.single.timeEstimate, isNull);
      final cols = await _todoColumns(db, 'o1');
      expect(cols.energy, 'low');
      expect(cols.time, 5);
    });
  });

  group('editAction upholds D1 on a current row (issue #477)', () {
    /// Opens the planned-row sheet's write against a row that has *become*
    /// `current` since the sheet captured it — a promote synced from another
    /// device, or a promote-then-tap before the planned-queue watcher
    /// re-emits. Returns the Action's id.
    Future<String> raceThePromote() async {
      await db.actionDao.addPlannedAction('o1', 'draft the outline',
          energyLevel: 'low', timeEstimate: 5, now: _t1);
      final actionId = (await _planned(db, 'o1')).single.$1;
      await db.actionDao.promotePlannedAction(actionId, now: _t2);
      expect(await _todoColumns(db, 'o1'), (energy: 'low', time: 5),
          reason: '_promoteRow established the mirror at promotion');

      // The Save the sheet was always going to issue, unaware of the flip.
      await db.actionDao.editAction(actionId,
          text: 'draft the outline',
          energyLevel: 'high',
          timeEstimate: 90,
          now: _t3);
      return actionId;
    }

    test('a row promoted between sheet-open and Save still mirrors', () async {
      await raceThePromote();

      final cur = await db.actionDao.getCurrentAction('o1');
      expect(cur!.energyLevel, 'high');
      expect(cur.timeEstimate, 90);
      // Raw columns, never getTodo: the D2 projection COALESCEs the current
      // Action's value over the column, so reading the mirror through it would
      // make a *missing* mirror unfalsifiable.
      expect(await _todoColumns(db, 'o1'), (energy: 'high', time: 90));
    });

    test('and the edited values are what survive abandoning the Action',
        () async {
      await raceThePromote();

      // Abandon writes nothing to the columns, so whatever D1 left there is
      // what D2 falls back to once no current Action exists. Without the
      // mirror the *pre-edit* 'low' / 5 would resurface here as the Outcome's
      // effective effort — in lists, capacity maths, Sprint counts and search
      // filters alike.
      await db.actionDao.clearCurrentAction('o1', now: _t4);
      expect(await db.actionDao.getCurrentAction('o1'), isNull);

      final todo = await db.todoDao.getTodo('o1');
      expect(todo!.energyLevel, 'high');
      expect(todo.timeEstimate, 90);
    });

    test('clear flags null both grains on a current row', () async {
      await _mirrorColumns(db, 'o1', energy: 'low', time: 5);
      await db.actionDao.setCurrentAction('o1', 'the current one',
          energyLevel: 'low', timeEstimate: 5, now: _t1);
      final curId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.editAction(curId,
          clearEnergyLevel: true, clearTimeEstimate: true, now: _t2);

      final cur = await db.actionDao.getCurrentAction('o1');
      expect(cur!.energyLevel, isNull);
      expect(cur.timeEstimate, isNull);
      expect(await _todoColumns(db, 'o1'), (energy: null, time: null));
    });

    test('a text-only edit leaves the mirrored effort values in place',
        () async {
      await _mirrorColumns(db, 'o1', energy: 'low', time: 5);
      await db.actionDao.setCurrentAction('o1', 'the current one',
          energyLevel: 'low', timeEstimate: 5, now: _t1);
      final curId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.editAction(curId, text: 'the current one, revised',
          now: _t2);

      expect((await _current(db, 'o1'))!['text'], 'the current one, revised');
      expect(await _todoColumns(db, 'o1'), (energy: 'low', time: 5),
          reason: 'the mirror re-asserts the row values, it does not null them');
    });
  });

  group('promotePlannedAction', () {
    // The invariant the planned-row effort pickers depend on: a planned row's
    // metadata is Action-local until promotion, and promotion is what
    // re-establishes the D1 mirror. Seeded so the planned row's values
    // *differ* from the columns — otherwise the assertion cannot fail.
    test('the promoted row overwrites the Outcome columns with its own '
        'metadata', () async {
      await (db.update(db.todos)..where((t) => t.id.equals('o1'))).write(
        const TodosCompanion(
          energyLevel: Value('low'),
          timeEstimate: Value(5),
        ),
      );
      await db.actionDao.addPlannedAction('o1', 'do the thing',
          energyLevel: 'high', timeEstimate: 30, now: _t1);
      final id = (await _planned(db, 'o1')).single.$1;

      // Before promotion the columns are untouched by the planned row.
      var cols = await _todoColumns(db, 'o1');
      expect(cols.energy, 'low');
      expect(cols.time, 5);

      await db.actionDao.promotePlannedAction(id, now: _t2);

      cols = await _todoColumns(db, 'o1');
      expect(cols.energy, 'high',
          reason: '_promoteRow mirrors the promoted row onto the columns');
      expect(cols.time, 30);
    });

    test('a promoted row with no metadata seeds from the Outcome draft (D3) — '
        'onto the Action and the mirror alike', () async {
      // On an Actionless Outcome these columns are the draft the user typed with
      // no Action to carry it — not a stale mirror. Promotion is a creation
      // path, so it seeds the promoted Action from the draft (matching
      // applySetCurrentAction's birth rule) instead of NULLing it away.
      await (db.update(db.todos)..where((t) => t.id.equals('o1'))).write(
        const TodosCompanion(
          energyLevel: Value('low'),
          timeEstimate: Value(5),
        ),
      );
      await db.actionDao.addPlannedAction('o1', 'no effort set', now: _t1);
      final id = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.promotePlannedAction(id, now: _t2);

      final cols = await _todoColumns(db, 'o1');
      expect(cols.energy, 'low',
          reason: 'the D3 draft seeds the promotion, it is not erased');
      expect(cols.time, 5);
      // The seeded draft lands on the promoted Action too, so D1 holds — the
      // column value is not a mirror of something the current Action lacks.
      final cur = await _current(db, 'o1');
      expect(cur!['energy_level'], 'low');
      expect(cur['time_estimate'], 5);
    });

    test('per-field seeding: an explicit field on the promoted row wins, a '
        'NULL field seeds from the draft', () async {
      // The mixed shape is the only one that pins per-field (not whole-row)
      // seeding: draft low/5, a row carrying energy but no estimate must land
      // high (explicit) / 5 (seeded) — never high/null, never low/5.
      await (db.update(db.todos)..where((t) => t.id.equals('o1'))).write(
        const TodosCompanion(
          energyLevel: Value('low'),
          timeEstimate: Value(5),
        ),
      );
      await db.actionDao.addPlannedAction('o1', 'partial effort',
          energyLevel: 'high', now: _t1);
      final id = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.promotePlannedAction(id, now: _t2);

      final cur = await _current(db, 'o1');
      expect(cur!['energy_level'], 'high', reason: 'explicit row value wins');
      expect(cur['time_estimate'], 5, reason: 'the NULL field seeds the draft');
      final cols = await _todoColumns(db, 'o1');
      expect(cols.energy, 'high');
      expect(cols.time, 5);
    });

    test('complete then promote a queued row with no estimates inherits the '
        'finished Action estimate through the draft (#723 flow)', () async {
      // A sprint: the current Action carries medium/25 (mirrored onto the
      // columns, D1); a queued planned row has no estimates.
      await _mirrorColumns(db, 'o1', energy: 'medium', time: 25);
      await db.actionDao.setCurrentAction('o1', 'the sprint task',
          energyLevel: 'medium', timeEstimate: 25, now: _t1);
      await db.actionDao.addPlannedAction('o1', 'next up', now: _t2);
      final queuedId = (await _planned(db, 'o1')).single.$1;

      // Completion writes nothing to the columns, so they still hold the
      // finished Action's mirrored medium/25 — the Outcome's draft now.
      await db.actionDao.completeCurrentAction('o1', now: _t3);
      await db.actionDao.promotePlannedAction(queuedId, now: _t4);

      final cur = await _current(db, 'o1');
      expect(cur!['energy_level'], 'medium',
          reason: 'promoting a no-estimate row inherits the draft');
      expect(cur['time_estimate'], 25);
      expect(await _todoColumns(db, 'o1'), (energy: 'medium', time: 25));
    });

    test('flips role to current, clears position, mirrors metadata, and stamps',
        () async {
      await db.actionDao.addPlannedAction('o1', 'do the thing',
          energyLevel: 'high', timeEstimate: 30, now: _t1);
      final id = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.promotePlannedAction(id, now: _t2);

      final cur = await _current(db, 'o1');
      expect(cur!['id'], id, reason: 'same row, flipped role');
      expect(cur['role'], 'current');
      expect(cur['position'], isNull);
      expect(await _planned(db, 'o1'), isEmpty);
      // The energy/time mirror is a separate mechanism and deliberately stays:
      // the promoted row carried its own high/30 (no draft to seed here), so the
      // mirror re-asserts those onto the columns for the D2 read fallback.
      final todo = await db.todoDao.getTodo('o1');
      expect(todo!.energyLevel, 'high');
      expect(todo.timeEstimate, 30);
      expect(await _lastClarified(db, 'o1'), _t2);
    });

    test('refuses with StateError when a current Action already exists',
        () async {
      await db.actionDao.setCurrentAction('o1', 'current one', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'planned one', now: _t2);
      final plannedId = (await _planned(db, 'o1')).single.$1;

      expect(
        () => db.actionDao.promotePlannedAction(plannedId, now: _t3),
        throwsStateError,
      );
      // Nothing changed: still one current + one planned.
      expect((await _current(db, 'o1'))!['text'], 'current one');
      expect((await _planned(db, 'o1')).single.$2, 'planned one');
    });

    test('is a no-op on a missing row and on an already-current row', () async {
      await db.actionDao.setCurrentAction('o1', 'live', now: _t1);
      final curId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.promotePlannedAction('nope', now: _t2);
      await db.actionDao.promotePlannedAction(curId, now: _t2);

      expect((await _current(db, 'o1'))!['text'], 'live');
      expect(await _lastClarified(db, 'o1'), _t1, reason: 'no-op → no stamp');
    });
  });

  group('supersedeAndPromote', () {
    test('retires the current (terminal time = updated_at) and flips '
        'the planned row up, one stamp', () async {
      await db.actionDao.setCurrentAction('o1', 'old current',
          energyLevel: 'high', timeEstimate: 90, now: _t1);
      final oldId = (await _current(db, 'o1'))!['id'] as String;
      // The D1-consistent starting state: the columns mirror the old current.
      // Without this the "did not inherit" assertions below would pass on
      // columns that were never anything but NULL.
      await _mirrorColumns(db, 'o1', energy: 'high', time: 90);
      await db.actionDao.addPlannedAction('o1', 'new current',
          energyLevel: 'low', now: _t2);
      final plannedId = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.supersedeAndPromote(plannedId, now: _t3);

      final old = (await _actions(db, 'o1')).firstWhere((r) => r['id'] == oldId);
      expect(old['role'], 'superseded');
      expect(old['updated_at'], _t3.toIso8601String());
      final cur = await _current(db, 'o1');
      expect(cur!['id'], plannedId);
      expect(cur['text'], 'new current');
      // Raw columns, not getTodo: the projection would COALESCE the promoted
      // Action's own value over a missing mirror and pass either way.
      // The mirror now reads as the *promoted* row: 'low' with no estimate,
      // overwriting the retired Action's 'high' / 90 rather than inheriting
      // them (D4).
      expect(await _todoColumns(db, 'o1'), (energy: 'low', time: null));
      // The superseded row keeps its own frozen values — history is truthful,
      // and the promoted row never inherits from it (D4).
      expect(old['energy_level'], 'high');
      expect(old['time_estimate'], 90);
      expect(await _planned(db, 'o1'), isEmpty);
      expect(await _lastClarified(db, 'o1'), _t3);
    });

    test('on an Actionless Outcome (nothing to retire) it seeds the promoted '
        'row from the draft, like a plain promote', () async {
      await (db.update(db.todos)..where((t) => t.id.equals('o1'))).write(
        const TodosCompanion(
          energyLevel: Value('medium'),
          timeEstimate: Value(25),
        ),
      );
      await db.actionDao.addPlannedAction('o1', 'promote me', now: _t1);
      final plannedId = (await _planned(db, 'o1')).single.$1;

      // No current Action exists, so there is nothing to supersede: the
      // degenerate case is a creation path and must seed, not NULL the draft.
      await db.actionDao.supersedeAndPromote(plannedId, now: _t2);

      final cur = await _current(db, 'o1');
      expect(cur!['id'], plannedId);
      expect(cur['energy_level'], 'medium',
          reason: 'the Actionless case seeds the draft; D4 overwrite needs a '
              'live current to retire');
      expect(cur['time_estimate'], 25);
      expect(await _todoColumns(db, 'o1'), (energy: 'medium', time: 25));
    });

    test('idempotent replay: a second call on the now-current row is a no-op',
        () async {
      await db.actionDao.setCurrentAction('o1', 'old', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'new', now: _t2);
      final plannedId = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.supersedeAndPromote(plannedId, now: _t3);
      await db.actionDao.supersedeAndPromote(plannedId, now: _t4);

      expect((await _current(db, 'o1'))!['id'], plannedId);
      expect(await _lastClarified(db, 'o1'), _t3,
          reason: 'the replay finds a current row → no-op, no fresh stamp');
    });
  });

  group('demoteCurrentAction', () {
    test('flips the current back to planned at position 0 (shifting) and '
        'stamps', () async {
      await db.actionDao.addPlannedAction('o1', 'kept', now: _t1);
      await db.actionDao.setCurrentAction('o1', 'demote me', now: _t2);
      final curId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.demoteCurrentAction(curId, now: _t3);

      expect(await _current(db, 'o1'), isNull);
      final planned = await _planned(db, 'o1');
      expect(planned.map((p) => p.$2), ['demote me', 'kept']);
      expect(planned.map((p) => p.$3), [0, 1]);
      expect(await _lastClarified(db, 'o1'), _t3);
    });

    test('honours an explicit position', () async {
      await db.actionDao.addPlannedAction('o1', 'first', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'second', now: _t1);
      await db.actionDao.setCurrentAction('o1', 'demoted', now: _t2);
      final curId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.demoteCurrentAction(curId, position: 1, now: _t3);

      expect((await _planned(db, 'o1')).map((p) => p.$2),
          ['first', 'demoted', 'second']);
    });

    test('no-op on a missing or non-current row', () async {
      await db.actionDao.addPlannedAction('o1', 'planned', now: _t1);
      final plannedId = (await _planned(db, 'o1')).single.$1;

      await db.actionDao.demoteCurrentAction(plannedId, now: _t2);

      expect((await _planned(db, 'o1')).single.$2, 'planned',
          reason: 'a planned row is never demoted');
      expect(await _lastClarified(db, 'o1'), _t1);
    });

    // Demote is unchanged code, but it leaves the Outcome Actionless with its
    // draft intact — the same regime complete / abandon leave. The seeding rule
    // therefore applies evenly across all three terminal transitions; these pin
    // that a demoted row promotes back with its estimate, however it got there.
    test('round-trip: demote keeps the estimate, a later promote restores it',
        () async {
      await _mirrorColumns(db, 'o1', energy: 'medium', time: 25);
      await db.actionDao.setCurrentAction('o1', 'demote me',
          energyLevel: 'medium', timeEstimate: 25, now: _t1);
      final curId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.demoteCurrentAction(curId, now: _t2);
      // The demoted row keeps its own metadata (Action-local); the columns keep
      // the mirror the current Action left behind.
      expect((await _planned(db, 'o1')).single.$1, curId);

      await db.actionDao.promotePlannedAction(curId, now: _t3);

      final cur = await _current(db, 'o1');
      expect(cur!['energy_level'], 'medium');
      expect(cur['time_estimate'], 25);
      expect(await _todoColumns(db, 'o1'), (energy: 'medium', time: 25));
    });

    test('clear the demoted row estimates, then promote: the untouched Outcome '
        'draft re-seeds it', () async {
      await _mirrorColumns(db, 'o1', energy: 'medium', time: 25);
      await db.actionDao.setCurrentAction('o1', 'demote me',
          energyLevel: 'medium', timeEstimate: 25, now: _t1);
      final curId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.demoteCurrentAction(curId, now: _t2);
      // A clear on a *planned* row is deliberately Action-local: it nulls the
      // row but never the Outcome columns, so the draft survives untouched.
      await db.actionDao.editAction(curId,
          clearEnergyLevel: true, clearTimeEstimate: true, now: _t3);
      expect(await _todoColumns(db, 'o1'), (energy: 'medium', time: 25),
          reason: 'the planned-row clear did not reach the Outcome draft');

      await db.actionDao.promotePlannedAction(curId, now: _t4);

      // Promotion seeds from that surviving draft — the estimate is not lost.
      final cur = await _current(db, 'o1');
      expect(cur!['energy_level'], 'medium');
      expect(cur['time_estimate'], 25);
      expect(await _todoColumns(db, 'o1'), (energy: 'medium', time: 25));
    });
  });

  group('removePlannedAction', () {
    test('hard-deletes the planned row, leaves the others, and stamps',
        () async {
      await db.actionDao.addPlannedAction('o1', 'a', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'b', now: _t1);
      await db.actionDao.addPlannedAction('o1', 'c', now: _t1);
      final planned = await _planned(db, 'o1');
      final bId = planned[1].$1;

      await db.actionDao.removePlannedAction(bId, now: _t4);

      final rows = await _actions(db, 'o1');
      expect(rows, hasLength(2), reason: 'b is gone, no tombstone');
      expect(rows.map((r) => r['text']), containsAll(['a', 'c']));
      expect(rows.map((r) => r['text']), isNot(contains('b')));
      // Positions untouched (0 and 2) — the read tie-break covers the gap.
      expect((await _planned(db, 'o1')).map((p) => p.$2), ['a', 'c']);
      expect(await _lastClarified(db, 'o1'), _t4);
    });

    test('never deletes a current row', () async {
      await db.actionDao.setCurrentAction('o1', 'live', now: _t1);
      final curId = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.removePlannedAction(curId, now: _t2);

      expect((await _current(db, 'o1'))!['text'], 'live');
      expect(await _lastClarified(db, 'o1'), _t1, reason: 'no-op → no stamp');
    });
  });

  group('removePlannedAction drops its one-time pin (#1281)', () {
    final pinArea = PlaceArea.create(
      latitudeDegrees: 51.5,
      longitudeDegrees: -0.12,
    )!;

    Future<List<Place>> pinsIn(GtdDatabase db) =>
        (db.select(db.places)..where((p) => p.kind.equals(pinPlaceKind))).get();

    /// A planned Action on [outcomeId] that points at a fresh one-time pin.
    /// Returns the Action's id and the pin's id.
    Future<(String actionId, String pinId)> plannedActionWithPin(
      GtdDatabase db,
      String outcomeId,
    ) async {
      await db.actionDao.setCurrentAction(outcomeId, 'pinned', now: _t1);
      final actionId = (await db.actionDao.getCurrentAction(outcomeId))!.id;
      final pinId = await db.actionDao.setPin(actionId, pinArea, now: _t2);
      expect(pinId, isNotNull, reason: 'the pin must be minted to test it');
      await db.actionDao.demoteCurrentAction(actionId, now: _t3);
      return (actionId, pinId!);
    }

    test('drops the pin the removed Action pointed at', () async {
      final (actionId, pinId) = await plannedActionWithPin(db, 'o1');
      expect(await pinsIn(db), hasLength(1));

      await db.actionDao.removePlannedAction(actionId, now: _t4);

      expect(await pinsIn(db), isEmpty);
      expect(
        await (db.select(db.places)..where((p) => p.id.equals(pinId))).get(),
        isEmpty,
      );
    });

    test('keeps a named Place', () async {
      await db.actionDao.setCurrentAction('o1', 'named', now: _t1);
      final actionId = (await db.actionDao.getCurrentAction('o1'))!.id;
      final placeId = await db.placeDao.createNamedPlace(
        name: 'Hardware store',
        latitudeDegrees: 52.3702,
        longitudeDegrees: 4.8952,
        userId: _userId,
        now: _t1,
      );
      await db.actionDao.setNamedPlace(actionId, placeId, now: _t2);
      await db.actionDao.demoteCurrentAction(actionId, now: _t3);

      await db.actionDao.removePlannedAction(actionId, now: _t4);

      expect(
        await (db.select(db.places)..where((p) => p.id.equals(placeId!))).get(),
        hasLength(1),
      );
      expect(
        (await db.placeDao.watchNamedPlaces().first).map((p) => p.id),
        contains(placeId),
      );
    });

    test('keeps a pin another Action points at', () async {
      // No DAO path shares a pin today, so the second reference is written
      // directly: the guard is about the state, not about a path.
      final (actionId, pinId) = await plannedActionWithPin(db, 'o1');
      await _seedOutcome(db, id: 'o2');
      await db.actionDao.setCurrentAction('o2', 'keep me', now: _t1);
      final otherActionId = (await db.actionDao.getCurrentAction('o2'))!.id;
      await (db.update(db.actions)..where((a) => a.id.equals(otherActionId)))
          .write(ActionsCompanion(placeId: Value(pinId)));

      await db.actionDao.removePlannedAction(actionId, now: _t4);

      expect(
        await (db.select(db.places)..where((p) => p.id.equals(pinId))).get(),
        hasLength(1),
        reason: 'a pin something still points at is not this Action\'s to take',
      );
      final resolved = await db.actionDao.placeAndTimeWindowFor(otherActionId);
      expect(resolved.place?.id, pinId);
    });

    test('keeps a pin a Habit points at', () async {
      final (actionId, pinId) = await plannedActionWithPin(db, 'o1');
      final habitId = await db.habitDao.createHabit(
        userId: _userId,
        title: 'Read',
        today: habitDayKey(_t1),
        now: _t1,
        firstCommitment: defaultNewHabitCommitment,
      );
      await (db.update(db.habits)..where((h) => h.id.equals(habitId)))
          .write(HabitsCompanion(placeId: Value(pinId)));

      await db.actionDao.removePlannedAction(actionId, now: _t4);

      expect(
        await (db.select(db.places)..where((p) => p.id.equals(pinId))).get(),
        hasLength(1),
        reason: 'a pin a Habit still points at is not this Action\'s to take',
      );
    });

    test('rolls the pin delete back with the Action', () async {
      final (actionId, pinId) = await plannedActionWithPin(db, 'o1');
      await db.customStatement(
          'CREATE TRIGGER todos_update_fails BEFORE UPDATE ON todos '
          "BEGIN SELECT RAISE(ABORT, 'todos is frozen'); END");

      await expectLater(
        db.actionDao.removePlannedAction(actionId, now: _t4),
        throwsA(anything),
      );

      expect(
        await (db.select(db.actions)..where((a) => a.id.equals(actionId))).get(),
        hasLength(1),
        reason: 'the Action delete must roll back with the pin delete',
      );
      expect(
        await (db.select(db.places)..where((p) => p.id.equals(pinId))).get(),
        hasLength(1),
        reason: 'the pin delete must roll back with the Action delete',
      );
    });
  });

  group('watchPlannedActions ordering', () {
    test('duplicate positions tie-break on created_at then id', () async {
      // Two rows sharing position 0 (a cross-device collision) must still order
      // deterministically.
      await db.customStatement(
        "INSERT INTO actions (id, outcome_id, user_id, text, role, position, "
        "created_at) VALUES "
        "('zzz', 'o1', ?, 'later', 'planned', 0, ?), "
        "('aaa', 'o1', ?, 'earlier', 'planned', 0, ?)",
        [
          _userId,
          _t2.toIso8601String(),
          _userId,
          _t1.toIso8601String(),
        ],
      );

      final planned = await _planned(db, 'o1');
      // Same position → earlier created_at wins.
      expect(planned.map((p) => p.$2), ['earlier', 'later']);
    });
  });

  group('setTimeContext', () {
    final windowed =
        TimeContext.create(days: {2, 4}, startMinute: 540, endMinute: 1020)!;

    test('writes, reads back parsed, clears — and never stamps', () async {
      await db.actionDao.setCurrentAction('o1', 'call', now: _t1);
      final id = (await _current(db, 'o1'))!['id'] as String;

      await db.actionDao.setTimeContext(id, windowed, now: _t2);
      expect((await _current(db, 'o1'))!['time_context'], windowed.encode());
      expect(await _lastClarified(db, 'o1'), _t1,
          reason: 'context assignment is Organising, not clarifying');
      expect(await db.actionDao.watchCurrentTimeContexts().first,
          {'o1': windowed});

      await db.actionDao.setTimeContext(id, null, now: _t3);
      expect((await _current(db, 'o1'))!['time_context'], isNull);
      expect(await db.actionDao.watchCurrentTimeContexts().first, isEmpty);
    });

    test('an unchanged value is a no-op', () async {
      await db.actionDao.setCurrentAction('o1', 'call', now: _t1);
      final id = (await _current(db, 'o1'))!['id'] as String;
      await db.actionDao.setTimeContext(id, windowed, now: _t2);
      await db.actionDao.setTimeContext(id, windowed, now: _t3);
      expect((await db.actionDao.getCurrentAction('o1'))!.updatedAt, _t2);
    });

    test('is not inherited by a successor Action', () async {
      await db.actionDao.setCurrentAction('o1', 'call', now: _t1);
      final id = (await _current(db, 'o1'))!['id'] as String;
      await db.actionDao.setTimeContext(id, windowed, now: _t2);

      await db.actionDao
          .supersedeCurrentAction('o1', newActionText: 'email', now: _t3);
      expect((await _current(db, 'o1'))!['time_context'], isNull);
    });

    test('an unparseable stored value gates nothing', () async {
      await db.actionDao.setCurrentAction('o1', 'call', now: _t1);
      await db.customStatement(
          "UPDATE actions SET time_context = 'garbage' WHERE outcome_id = 'o1'");
      expect(await db.actionDao.watchCurrentTimeContexts().first, isEmpty);
    });
  });

  group('the Action\'s Place and time window (issue #239)', () {
    late String actionId;

    final area = PlaceArea.create(
      latitudeDegrees: 51.5074,
      longitudeDegrees: -0.1278,
      radiusMeters: 150,
    )!;

    setUp(() async {
      await db.actionDao.setCurrentAction('o1', 'call the plumber', now: _t1);
      actionId = (await _current(db, 'o1'))!['id'] as String;
    });

    Future<String> namedPlace(String name, {int radiusMeters = 150}) async {
      final id = await db.placeDao.createNamedPlace(
        name: name,
        latitudeDegrees: 52.3702,
        longitudeDegrees: 4.8952,
        radiusMeters: radiusMeters,
        userId: _userId,
        now: _t1,
      );
      return id!;
    }

    Future<String> timeWindow(String name) async {
      final id = await db.timeWindowDao.createTimeWindow(
        name: name,
        hours: {1: (startMinute: 11 * 60, endMinute: 20 * 60)},
        userId: _userId,
        now: _t1,
      );
      return id!;
    }

    test('a named Place attaches to the Action and resolves with its name '
        'and its area', () async {
      final placeId = await namedPlace('Hardware store', radiusMeters: 300);

      expect(await db.actionDao.setNamedPlace(actionId, placeId, now: _t2),
          isTrue);

      final resolved = await db.actionDao.placeAndTimeWindowFor(actionId);
      expect(resolved.place!.id, placeId);
      expect(resolved.place!.name, 'Hardware store');
      expect(resolved.place!.isPin, isFalse);
      expect(resolved.place!.area.radiusMeters, 300);
      expect(resolved.place!.area.latitudeMicrodegrees, 52370200);
      expect(resolved.timeWindow, isNull);
      // Organising, not clarifying: the stamp does not move.
      expect(await _lastClarified(db, 'o1'), _t1);
    });

    test('a pin replaces the named Place, and the named Place stays in the '
        'list', () async {
      final placeId = await namedPlace('Hardware store');
      await db.actionDao.setNamedPlace(actionId, placeId, now: _t2);

      final pinId =
          await db.actionDao.setPin(actionId, area, now: _t3);

      expect(pinId, isNotNull);
      final resolved = await db.actionDao.placeAndTimeWindowFor(actionId);
      expect(resolved.place!.id, pinId);
      expect(resolved.place!.isPin, isTrue);
      expect(resolved.place!.name, isNull);
      // The named Place is the user's own and is left where it was.
      final named = await db.placeDao.watchNamedPlaces().first;
      expect(named.map((p) => p.id), [placeId]);
    });

    test('replacing a pin deletes the old pin row and tombstones it',
        () async {
      final first = await db.actionDao.setPin(actionId, area, now: _t2);
      capture.clear();

      final second = await db.actionDao.setPin(
        actionId,
        PlaceArea.create(latitudeDegrees: 52.0, longitudeDegrees: 0.5)!,
        now: _t3,
      );

      expect((await db.select(db.places).get()).map((p) => p.id), [second]);
      final tombstoned = capture.recorded
          .where((op) => op.tombstone)
          .map((op) => '${op.collection}/${op.entityId}');
      expect(tombstoned, contains('places/$first'));
      expect(
        (await db.actionDao.placeAndTimeWindowFor(actionId)).place!.id,
        second,
      );
    });

    test('clearing the Place takes the pin it pointed at with it', () async {
      await db.actionDao.setPin(actionId, area, now: _t2);

      expect(await db.actionDao.setNamedPlace(actionId, null, now: _t3), isTrue);

      expect(await db.select(db.places).get(), isEmpty);
      expect((await db.actionDao.placeAndTimeWindowFor(actionId)).place, isNull);
    });

    test('a Place that does not exist is refused, and so is a pin id',
        () async {
      expect(
        await db.actionDao.setNamedPlace(actionId, 'no-such-place', now: _t2),
        isFalse,
      );
      expect((await _current(db, 'o1'))!['place_id'], isNull);

      final pinId = await db.actionDao.setPin(actionId, area, now: _t2);
      expect(await db.actionDao.setNamedPlace(actionId, pinId, now: _t3),
          isFalse);
      expect((await _current(db, 'o1'))!['place_id'], pinId);
    });

    test('setTimeWindow clears the TimeContext, and a TimeContext clears the '
        'window', () async {
      final windowId = await timeWindow('Store hours');
      final context = TimeContext.create(days: {2, 4})!;

      await db.actionDao.setTimeContext(actionId, context, now: _t2);
      expect(await db.actionDao.setTimeWindow(actionId, windowId, now: _t3),
          isTrue);
      expect((await _current(db, 'o1'))!['time_context'], isNull);
      expect((await _current(db, 'o1'))!['time_window_id'], windowId);

      await db.actionDao.setTimeContext(actionId, context, now: _t4);
      expect((await _current(db, 'o1'))!['time_window_id'], isNull);
      expect((await _current(db, 'o1'))!['time_context'], context.encode());
    });

    test('a window that does not exist is refused', () async {
      expect(
        await db.actionDao.setTimeWindow(actionId, 'no-such-window', now: _t2),
        isFalse,
      );
      expect((await _current(db, 'o1'))!['time_window_id'], isNull);
    });

    test('a dangling place_id resolves to no place', () async {
      await db.customStatement(
          "UPDATE actions SET place_id = 'gone' WHERE id = '$actionId'");

      expect((await db.actionDao.placeAndTimeWindowFor(actionId)).place, isNull);
    });

    test('hours the app cannot read resolve to no window', () async {
      final windowId = await timeWindow('Store hours');
      await db.actionDao.setTimeWindow(actionId, windowId, now: _t2);
      await db.customStatement(
          "UPDATE time_windows SET hours = 'not hours' WHERE id = '$windowId'");

      expect(
        (await db.actionDao.placeAndTimeWindowFor(actionId)).timeWindow,
        isNull,
      );
    });

    test('a window governs the TimeContext when a concurrent edit left both',
        () async {
      final windowId = await timeWindow('Store hours');
      final context = TimeContext.create(days: {2, 4})!;
      // Both set, as two devices editing while apart would leave them.
      await db.customStatement(
          "UPDATE actions SET time_context = '${context.encode()}', "
          "time_window_id = '$windowId' WHERE id = '$actionId'");

      expect(await db.actionDao.watchCurrentTimeContexts().first, isEmpty,
          reason: 'the named window governs the Action\'s time');
      expect(
        (await db.actionDao.placeAndTimeWindowFor(actionId)).timeWindow!.name,
        'Store hours',
      );
    });

    test('the Outcome\'s Labels are untouched by any of it', () async {
      final tagId =
          await db.tagDao.findOrCreateTag('errand', 'context', _userId);
      await db.tagDao.assignTag('o1', tagId, _userId);
      final placeId = await namedPlace('Hardware store');
      final windowId = await timeWindow('Store hours');

      await db.actionDao.setNamedPlace(actionId, placeId, now: _t2);
      await db.actionDao.setTimeWindow(actionId, windowId, now: _t2);
      await db.actionDao.setPin(actionId, area, now: _t3);

      final links = await db.select(db.todoTags).get();
      expect(links.map((l) => l.tagId), [tagId]);
      final tag = await (db.select(db.tags)..where((t) => t.id.equals(tagId)))
          .getSingle();
      expect(tag.type, 'context');
    });

    test('a successor Action inherits neither the Place nor the window',
        () async {
      final placeId = await namedPlace('Hardware store');
      final windowId = await timeWindow('Store hours');
      await db.actionDao.setNamedPlace(actionId, placeId, now: _t2);
      await db.actionDao.setTimeWindow(actionId, windowId, now: _t2);

      await db.actionDao
          .supersedeCurrentAction('o1', newActionText: 'email', now: _t3);

      final successor = (await _current(db, 'o1'))!;
      expect(successor['place_id'], isNull);
      expect(successor['time_window_id'], isNull);
      expect(successor['time_context'], isNull);
    });
  });
}
