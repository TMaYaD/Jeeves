/// The current Actions' times and Place hours, read from one snapshot
/// (GitHub #1270).
///
/// The three maps the planning screen uses describe the same Actions, so
/// they must come from one read: a write that commits between two reads can
/// give an Outcome a time neither its old nor its new Action allows.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_window_hours.dart';

import '../test_helpers.dart';

const _userId = 'test-user';
final _ts = DateTime.utc(2026, 12, 7, 9);

final _placeHours = <int, DayHours>{
  for (var day = 1; day <= 7; day++)
    day: (startMinute: 14 * 60, endMinute: 20 * 60),
};

final _windowHours = <int, DayHours>{
  for (var day = 1; day <= 7; day++)
    day: (startMinute: 11 * 60, endMinute: 20 * 60),
};

/// Lands a write in the gap between two reads of the current Actions.
///
/// The write is the one a sync pull would land: the current Action is given
/// a time window of its own, so the Place's hours no longer apply to it.
/// Wall clock cannot schedule a write into the gap; intercepting the
/// executor can — the write is fired the moment the current-Actions select
/// answers, and nothing else about the database is faked.
class _WriteInTheGap extends QueryInterceptor {
  _WriteInTheGap(this.landWrite);

  /// Lands the rival write. Runs at most once.
  final Future<void> Function() landWrite;

  /// Set immediately before the call under test.
  bool armed = false;

  /// How many times the rival actually landed, so a test can assert the gap
  /// was reached rather than passing because the interleave never happened.
  int firedCount = 0;

  /// The rival write, so a test can wait for it to land.
  Future<void>? pendingWrite;

  /// The statements this interceptor saw, so a test can check what it matched.
  final statements = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    statements.add(statement);
    final rows = await super.runSelect(executor, statement, args);
    // The first statement that reads the current Actions after the test armed
    // the gap: whichever read comes first in the implementation under test.
    if (armed && _readsCurrentActions(statement)) {
      armed = false;
      firedCount++;
      // Fire the write and do not wait for it: the statement that is
      // answering is still running. Waiting for the write here would wait for
      // that statement, which waits for this hook.
      //
      // The write is fired from the root zone, outside the zone of the read
      // that called this hook — and outside the zone of the transaction the
      // snapshot opens. A write from another zone waits for an open
      // transaction, so it lands after the snapshot has closed; a write from
      // inside the transaction's own zone would join that transaction, which
      // is what a test in this zone would do.
      pendingWrite = Zone.root.run(landWrite);
      await Future<void>.delayed(Duration.zero);
    }
    return rows;
  }
}

/// Whether [statement] is the read of the current Actions and the window
/// each names.
///
/// drift quotes the identifiers it generates, so this is the select over
/// `"actions"` joined with `"time_windows"`; the Place-hours query is raw
/// SQL and does not quote them.
bool _readsCurrentActions(String statement) =>
    statement.contains('"actions"') && statement.contains('"time_windows"');

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });
  tearDown(() async => db.close());

  /// Writes the fixture: an Outcome with a current Action at a named Place
  /// that opens 14:00–20:00, and a named window of 11:00–20:00 that the
  /// Action does not carry yet.
  Future<String> seed() async {
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('todo-errand'),
          title: const Value('Buy milk'),
          userId: const Value(_userId),
          createdAt: Value(_ts),
          updatedAt: Value(_ts),
        ));
    await db.into(db.actions).insert(ActionsCompanion(
          id: const Value('action-errand'),
          outcomeId: const Value('todo-errand'),
          userId: const Value(_userId),
          actionText: const Value('Buy milk'),
          role: const Value('current'),
          createdAt: Value(_ts),
          updatedAt: Value(_ts),
        ));
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Hardware store',
      latitudeDegrees: 52.3702,
      longitudeDegrees: 4.8952,
      radiusMeters: 150,
      userId: _userId,
    );
    await db.placeDao.setPlaceHours(
      placeId: placeId!,
      timeWindowId: null,
      hours: TimeWindowHours.create(_placeHours),
    );
    await db.actionDao.setNamedPlace('action-errand', placeId);
    final windowId = await db.timeWindowDao.createTimeWindow(
      name: 'Morning',
      hours: _windowHours,
      userId: _userId,
    );
    return windowId!;
  }

  /// Gives the current Action a time window of its own, the way a sync pull
  /// would: the Action's own time then replaces the Place's hours.
  Future<void> giveItItsOwnWindow(String windowId) async {
    await (db.update(db.actions)
          ..where((a) => a.id.equals('action-errand')))
        .write(ActionsCompanion(timeWindowId: Value(windowId)));
  }

  test('one read gives the windows, the Time contexts and the Place hours',
      () async {
    db = GtdDatabase(NativeDatabase.memory());
    await seed();

    final times = await db.actionDao.getCurrentTimesAndPlaceHours();

    expect(times.windows, isEmpty);
    expect(times.contexts, isEmpty);
    expect(times.placeHours.keys, ['todo-errand']);
    expect(
      times.placeHours['todo-errand']!.hours.hours.hoursForDay(1),
      (startMinute: 14 * 60, endMinute: 20 * 60),
    );
  });

  test('the one read gives the same maps as the two reads it replaces',
      () async {
    db = GtdDatabase(NativeDatabase.memory());
    await seed();

    final times = await db.actionDao.getCurrentTimesAndPlaceHours();
    final currentTimes = await db.actionDao.getCurrentTimes();
    final placeHours = await db.actionDao.getCurrentPlaceHours();

    expect(times.windows, currentTimes.windows);
    expect(times.contexts, currentTimes.contexts);
    expect(times.placeHours, placeHours);
  });

  test('a write that lands while the snapshot is read does not split it',
      () async {
    late String windowId;
    final gap = _WriteInTheGap(() async {
      await giveItItsOwnWindow(windowId);
    });
    db = GtdDatabase(NativeDatabase.memory().interceptWith(gap));
    windowId = await seed();

    gap.armed = true;
    final times = await db.actionDao.getCurrentTimesAndPlaceHours();

    expect(gap.firedCount, 1, reason: 'the write never landed in the gap');
    // The whole answer describes the state before the write: the Action is
    // still at the Place, so the Place's hours apply and no window does.
    expect(times.windows, isEmpty);
    expect(times.placeHours.keys, ['todo-errand']);

    // Once the write has landed, the next read describes the other state:
    // the Action has a window of its own, so the Place's hours do not apply.
    await gap.pendingWrite;
    final after = await db.actionDao.getCurrentTimesAndPlaceHours();
    expect(after.windows.keys, ['todo-errand']);
    expect(
      after.windows['todo-errand']!.hours.hoursForDay(1),
      (startMinute: 11 * 60, endMinute: 20 * 60),
    );
    expect(after.placeHours, isEmpty);
  });
}
