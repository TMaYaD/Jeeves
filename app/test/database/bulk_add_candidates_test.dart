import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';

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

/// The first emission of [watch], or an empty list when the stream says
/// nothing.
Future<List<T>> _first<T>(Stream<List<T>> stream) async {
  final result = <List<T>>[];
  final subscription = stream.listen(result.add);
  await Future<void>.delayed(const Duration(milliseconds: 200));
  await subscription.cancel();
  return result.isEmpty ? <T>[] : result.first;
}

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

  test('the current Project is named, and none is named when there is none',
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

    final candidates = await _first(
        db.todoDao.watchBulkAddCandidates('proj', labelTagIds: {'home'}));

    expect(candidates.map((c) => c.outcome.id).toSet(), {'o1', 'o2'});
  });

  test('the open ids drop an Outcome that is done or trashed', () async {
    await _insertOutcome(db, 'o1');
    await _insertOutcome(db, 'o2', intent: 'maybe');
    await _insertOutcome(db, 'o3', intent: 'trash');
    await _insertOutcome(db, 'o4', done: true);

    final open = await db.todoDao.openOutcomeIds({'o1', 'o2', 'o3', 'o4'});

    expect(open, {'o1', 'o2'});
  });

  test('the stream re-emits after an Outcome joins the target', () async {
    await _insertOutcome(db, 'o1');

    final emissions = <List<String>>[];
    final subscription =
        db.todoDao.watchBulkAddCandidates('proj').listen((candidates) {
      emissions.add(candidates
          .map((c) => '${c.outcome.id}:${c.inTarget ? 'in' : 'out'}')
          .toList());
    });
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await db.tagDao.setProjectForOutcomes({'o1'}, 'proj', _userId);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await subscription.cancel();

    expect(emissions.first, ['o1:out']);
    expect(emissions.last, ['o1:in']);
  });
}
