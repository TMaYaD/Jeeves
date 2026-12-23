import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_filter.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

Future<void> _insertTag(
  GtdDatabase db,
  String id,
  String name,
  String type,
) =>
    db.tagDao.upsertTag(TagsCompanion(
      id: Value(id),
      name: Value(name),
      type: Value(type),
      userId: const Value(_userId),
    ));

Future<void> _insertOutcome(
  GtdDatabase db,
  String id, {
  String intent = 'next',
  bool done = false,
}) async {
  final now = DateTime.utc(2026, 7, 28, 9);
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        intent: Value(intent),
        doneAt: Value(done ? '2026-07-28T10:00:00.000Z' : null),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
}

/// The first emission of [stream]: the rows the query answers with.
///
/// The wait is bounded, so a query that never answers fails the test instead
/// of hanging it.
Future<List<T>> _first<T>(Stream<List<T>> stream) =>
    stream.first.timeout(const Duration(seconds: 5));

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() async {
    db = _openInMemory();
    await _insertTag(db, 'proj', 'Garden', 'project');
    await _insertTag(db, 'other', 'Kitchen', 'project');
    await _insertTag(db, 'home', 'home', 'context');
    await _insertTag(db, 'work', 'work', 'context');
  });
  tearDown(() async => db.close());

  test('only open Outcomes are offered', () async {
    await _insertOutcome(db, 'o1');
    await _insertOutcome(db, 'o2', intent: 'maybe');
    await _insertOutcome(db, 'o3', intent: 'trash');
    await _insertOutcome(db, 'o4', done: true);

    final candidates = await _first(db.todoDao.watchBulkAddCandidates('proj'));

    expect(candidates.map((c) => c.outcome.id).toSet(), {'o1', 'o2'});
  });

  test('a person-blocked next Outcome is offered', () async {
    await _insertTag(db, 'sam', 'Sam', 'person');
    await _insertOutcome(db, 'o1');
    await db.tagDao.assignTag('o1', 'sam', _userId);

    final candidates = await _first(db.todoDao.watchBulkAddCandidates('proj'));

    expect(candidates.map((c) => c.outcome.id).toSet(), {'o1'});
  });

  test('inTarget marks the Outcomes already carrying the target', () async {
    await _insertOutcome(db, 'o1');
    await _insertOutcome(db, 'o2');
    await db.tagDao.assignTag('o1', 'proj', _userId);
    await db.tagDao.assignTag('o2', 'home', _userId);

    final candidates = await _first(db.todoDao.watchBulkAddCandidates('proj'));
    final byId = {for (final c in candidates) c.outcome.id: c};

    expect(byId['o1']!.inTarget, isTrue);
    expect(byId['o2']!.inTarget, isFalse);
  });

  test('a Label target marks the Outcomes carrying that Label', () async {
    await _insertOutcome(db, 'o1');
    await _insertOutcome(db, 'o2');
    await db.tagDao.assignTag('o1', 'home', _userId);

    final candidates = await _first(db.todoDao.watchBulkAddCandidates('home'));
    final byId = {for (final c in candidates) c.outcome.id: c};

    expect(byId['o1']!.inTarget, isTrue);
    expect(byId['o2']!.inTarget, isFalse);
  });

  test('the current Folder is named, and none is named when there is none',
      () async {
    await _insertOutcome(db, 'o1');
    await _insertOutcome(db, 'o2');
    await db.tagDao.assignTag('o1', 'other', _userId);

    final candidates = await _first(db.todoDao.watchBulkAddCandidates('proj'));
    final byId = {for (final c in candidates) c.outcome.id: c};

    expect(byId['o1']!.projectTagId, 'other');
    expect(byId['o1']!.projectName, 'Kitchen');
    expect(byId['o2']!.projectTagId, isNull);
    expect(byId['o2']!.projectName, isNull);
  });

  test('the Label filter is AND', () async {
    await _insertOutcome(db, 'o1');
    await _insertOutcome(db, 'o2');
    await _insertOutcome(db, 'o3');
    await db.tagDao.assignTag('o1', 'home', _userId);
    await db.tagDao.assignTag('o2', 'home', _userId);
    await db.tagDao.assignTag('o2', 'work', _userId);
    await db.tagDao.assignTag('o3', 'work', _userId);

    final candidates = await _first(db.todoDao.watchBulkAddCandidates('proj',
        filter: const OutcomeFilter(labelTagIds: {'home', 'work'})));

    // Only the Outcome that carries both Labels is offered. o1 carries one
    // and o3 the other, so a filter that kept either would offer them too.
    expect(candidates.map((c) => c.outcome.id).toSet(), {'o2'});
  });

  test('the open ids drop an Outcome that is done or trashed', () async {
    await _insertOutcome(db, 'o1');
    await _insertOutcome(db, 'o2', intent: 'maybe');
    await _insertOutcome(db, 'o3', intent: 'trash');
    await _insertOutcome(db, 'o4', done: true);

    final open = await db.todoDao.openOutcomeIds({'o1', 'o2', 'o3', 'o4'});

    expect(open, {'o1', 'o2'});
  });

  test('a selection longer than the SQLite variable limit is looked up in '
      'chunks', () async {
    // SQLite binds one variable per id, so one statement cannot hold a
    // selection of this size: the ids go in chunks.
    const count = 32767;
    final now = DateTime.utc(2026, 7, 28, 9);
    final ids = [for (var i = 0; i < count; i++) 'o$i'];
    await db.batch((batch) {
      batch.insertAll(db.todos, [
        for (final id in ids)
          TodosCompanion(
            id: Value(id),
            title: Value('Outcome $id'),
            intent: const Value('next'),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
      ]);
    });

    final open = await db.todoDao.openOutcomeIds(ids.toSet());

    expect(open.length, count);
  });

  test('the stream re-emits after an Outcome joins the target', () async {
    await _insertOutcome(db, 'o1');

    // One subscription for both emissions: the test waits for each one, so a
    // slow runner cannot miss the first or the second.
    final emissions = StreamIterator(db.todoDao.watchBulkAddCandidates('proj')
        .map((candidates) => candidates
            .map((c) => '${c.outcome.id}:${c.inTarget ? 'in' : 'out'}')
            .toList()));
    addTearDown(emissions.cancel);

    expect(await emissions.moveNext().timeout(const Duration(seconds: 5)),
        isTrue);
    expect(emissions.current, ['o1:out']);

    await db.tagDao.setProjectForOutcomes({'o1'}, 'proj', _userId);

    expect(await emissions.moveNext().timeout(const Duration(seconds: 5)),
        isTrue);
    expect(emissions.current, ['o1:in']);
  });
}
