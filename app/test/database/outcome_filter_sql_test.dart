/// One [OutcomeFilter] value, applied by one shared SQL fragment, on every
/// filtered list (issue #1523).
///
/// A list used to apply the sidebar's Labels in SQL and its energy levels and
/// time-estimate ceiling in Dart, or only some of them at all. Now every
/// filtered list answers from the same fragment, so the same filter gives the
/// same rows everywhere: one table of filters and the shapes each one lets
/// through is run against each list query, over that list's own copy of the
/// shapes — Search included.
///
/// The rules the table pins:
/// * Labels are AND — an Outcome has to carry every selected Label.
/// * Energy levels are OR — an Outcome with no energy matches none of them.
/// * The time-estimate ceiling passes an estimate at or under it; an Outcome
///   with no estimate is under no ceiling.
/// * Energy and estimate are read from the Outcome's current Action, falling
///   back to the Outcome's own columns while it has none.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_filter.dart';
import 'package:jeeves/models/search_query.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

/// The day the Next and Up Next queries judge Follow-ups on. No seeded Outcome
/// waits on a Person, so the day never changes what they return.
final _day = DateTime(2026, 12, 14);

/// The instant the shapes are stamped from. Each shape is created a minute
/// after the one before it, so every list that reads oldest-first answers in
/// shape order.
final _epoch = DateTime.utc(2026, 1, 1, 9);

/// The shapes every list is seeded with: a name, the Labels, the energy level
/// and the time estimate of the Outcome carrying it.
///
/// They are seeded in this order, and every list answers in it.
const _shapes = <(String, Set<String>, String?, int?)>[
  ('bare', {}, null, null),
  ('home-low-15', {'home'}, 'low', 15),
  ('home-high-60', {'home'}, 'high', 60),
  ('both-low-30', {'home', 'work'}, 'low', 30),
  ('work-high-30', {'work'}, 'high', 30),
  ('acted', {'home'}, 'low', 15),
];

/// The filters every list is held to, and the shapes each one lets through.
///
/// `acted` is the Outcome whose current Action carries `high` and 60 minutes
/// where its own columns carry `low` and 15.
final _cases = <(String, OutcomeFilter, List<String>)>[
  (
    'no filter',
    const OutcomeFilter(),
    [
      'bare',
      'home-low-15',
      'home-high-60',
      'both-low-30',
      'work-high-30',
      'acted',
    ],
  ),
  (
    'one Label',
    const OutcomeFilter(labelTagIds: {'home'}),
    ['home-low-15', 'home-high-60', 'both-low-30', 'acted'],
  ),
  (
    'two Labels, AND',
    const OutcomeFilter(labelTagIds: {'home', 'work'}),
    ['both-low-30'],
  ),
  (
    'two energy levels, OR',
    const OutcomeFilter(energyLevels: {'low', 'high'}),
    ['home-low-15', 'home-high-60', 'both-low-30', 'work-high-30', 'acted'],
  ),
  (
    'a ceiling of 30 minutes',
    const OutcomeFilter(timeEstimateCeilingMinutes: 30),
    ['home-low-15', 'both-low-30', 'work-high-30'],
  ),
  (
    'a Label, an energy level and a ceiling together',
    const OutcomeFilter(
      labelTagIds: {'home'},
      energyLevels: {'low'},
      timeEstimateCeilingMinutes: 30,
    ),
    ['home-low-15', 'both-low-30'],
  ),
  (
    'an energy level the current Action carries',
    const OutcomeFilter(energyLevels: {'high'}),
    ['home-high-60', 'work-high-30', 'acted'],
  ),
  (
    'a ceiling the current Action is over',
    const OutcomeFilter(timeEstimateCeilingMinutes: 15),
    ['home-low-15'],
  ),
];

Future<void> _insertTag(
  GtdDatabase db,
  String id,
  String name,
  String type,
) async {
  await db.tagDao.upsertTag(TagsCompanion(
    id: Value(id),
    name: Value(name),
    type: Value(type),
    userId: const Value(_userId),
  ));
}

/// Seeds one list's copy of the shapes — ids are [prefix] plus the shape name
/// — and returns those ids by shape name.
///
/// The list a copy is seeded for decides how it sits in that list:
/// [waitingOnPerson] gives every Outcome a Person of its own, [sublistTagId]
/// puts it in that Sublist, [done] completes it, and a `trash` [intent]
/// trashes it.
Future<void> _insertCapture(GtdDatabase db, String id) async {
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value(id),
    userId: const Value(_userId),
    createdAt: Value(_epoch),
    updatedAt: Value(_epoch),
  ));
}

Future<Map<String, String>> _seedShapes(
  GtdDatabase db, {
  required String prefix,
  required String intent,
  bool waitingOnPerson = false,
  String? sublistTagId,
  bool done = false,
}) async {
  final ids = <String, String>{};
  final shapeCount = _shapes.length;
  var index = 0;
  for (final (shape, labels, energyLevel, timeEstimate) in _shapes) {
    final id = '$prefix$shape';
    ids[shape] = id;
    final createdAt = _epoch.add(Duration(minutes: index));
    // The lists that read newest-first — Done and Trash — answer in shape
    // order because each shape's stamp counts down as the shapes go.
    final newestFirst = _epoch.add(Duration(minutes: shapeCount - index));
    index++;
    await db.into(db.todos).insert(TodosCompanion(
      id: Value(id),
      title: Value(id),
      intent: Value(intent),
      energyLevel: Value(energyLevel),
      timeEstimate: Value(timeEstimate),
      // `done_at` is ISO-8601 UTC text, as [TodoDao.markDone] stores it.
      doneAt: Value(done ? newestFirst.toIso8601String() : null),
      lastClarifiedAt: Value(intent == 'trash' ? newestFirst : null),
      userId: const Value(_userId),
      createdAt: Value(createdAt),
      updatedAt: Value(createdAt),
    ));
    for (final label in labels) {
      await db.tagDao.assignTag(id, label, _userId);
    }
    if (waitingOnPerson) {
      await _insertTag(db, '$id-person', 'Person of $id', 'person');
      await db.tagDao.assignTag(id, '$id-person', _userId);
    }
    if (sublistTagId != null) {
      await db.tagDao.assignTag(id, sublistTagId, _userId);
    }
  }
  // The `acted` Outcome's current Action: energy and estimate both differ
  // from the Outcome's own columns, which are what the shapes show.
  final actedAt = _epoch.add(Duration(minutes: shapeCount + 1));
  await db.into(db.actions).insert(ActionsCompanion(
    id: Value('${prefix}acted-action'),
    outcomeId: Value('${prefix}acted'),
    userId: const Value(_userId),
    actionText: const Value('do the acted thing'),
    role: const Value('current'),
    energyLevel: const Value('high'),
    timeEstimate: const Value(60),
    createdAt: Value(actedAt),
    updatedAt: Value(actedAt),
  ));
  return ids;
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    // The two Labels the shapes carry.
    await _insertTag(db, 'home', 'Home', 'context');
    await _insertTag(db, 'work', 'Work', 'context');
  });

  /// Runs the whole table of filters through [query] and holds it to the
  /// shapes each filter lets through. [ids] are the seeded ids by shape name.
  Future<void> expectTable(
    Stream<List<Todo>> Function(OutcomeFilter filter) query,
    Map<String, String> ids,
  ) async {
    for (final (name, filter, shapes) in _cases) {
      final rows = await query(filter).first;
      expect(
        rows.map((todo) => todo.id).toList(),
        [for (final shape in shapes) ids[shape]!],
        reason: 'filter: $name',
      );
    }
  }

  test('watchNext answers every filter', () async {
    final ids = await _seedShapes(db, prefix: 'next-', intent: 'next');
    await expectTable(
      (filter) => db.todoDao.watchNext(filter: filter, followUpDay: _day),
      ids,
    );
  });

  test('watchOffUpNextPlanningCandidates answers every filter', () async {
    final ids = await _seedShapes(db, prefix: 'off-', intent: 'maybe');
    await expectTable(
      (filter) => db.todoDao.watchOffUpNextPlanningCandidates(
        filter: filter,
        followUpDay: _day,
      ),
      ids,
    );
  });

  test('watchTodosById answers every filter', () async {
    final ids = await _seedShapes(db, prefix: 'byid-', intent: 'next');
    await expectTable(
      (filter) => db.todoDao.watchTodosById(ids.values.toList(),
          filter: filter),
      ids,
    );
  });

  test('watchPersonTagged answers every filter', () async {
    final ids = await _seedShapes(db,
        prefix: 'waiting-', intent: 'next', waitingOnPerson: true);
    await expectTable(
      (filter) => db.todoDao.watchPersonTagged(filter: filter),
      ids,
    );
  });

  test('watchPersonTaggedGrouped answers every filter', () async {
    final ids = await _seedShapes(db,
        prefix: 'grouped-', intent: 'next', waitingOnPerson: true);
    for (final (name, filter, shapes) in _cases) {
      final grouped =
          await db.todoDao.watchPersonTaggedGrouped(filter: filter).first;
      // A Person whose Outcomes are all filtered out has no group at all.
      expect(
        grouped.map((person, outcomes) => MapEntry(
            person.id, outcomes.map((todo) => todo.id).toList())),
        {
          for (final shape in shapes) '${ids[shape]}-person': [ids[shape]!],
        },
        reason: 'filter: $name',
      );
    }
  });

  test('watchSomedayDefaultList answers every filter', () async {
    final ids = await _seedShapes(db, prefix: 'someday-', intent: 'maybe');
    await expectTable(
      (filter) => db.todoDao.watchSomedayDefaultList(filter: filter),
      ids,
    );
  });

  test('watchSublistOutcomes answers every filter', () async {
    await _insertTag(db, 'books', 'Books', 'sublist');
    final ids = await _seedShapes(db,
        prefix: 'sublist-', intent: 'maybe', sublistTagId: 'books');
    await expectTable(
      (filter) => db.todoDao.watchSublistOutcomes('books', filter: filter),
      ids,
    );
  });

  test('watchDone answers every filter', () async {
    final ids =
        await _seedShapes(db, prefix: 'done-', intent: 'next', done: true);
    await expectTable((filter) => db.todoDao.watchDone(filter: filter), ids);
  });

  test('watchTrash answers every filter', () async {
    final ids = await _seedShapes(db, prefix: 'trash-', intent: 'trash');
    await expectTable((filter) => db.todoDao.watchTrash(filter: filter), ids);
  });

  test('watchBulkAddCandidates answers every filter', () async {
    final ids = await _seedShapes(db, prefix: 'bulk-', intent: 'next');
    for (final (name, filter, shapes) in _cases) {
      final candidates =
          await db.todoDao.watchBulkAddCandidates('work', filter: filter).first;
      expect(
        candidates.map((candidate) => candidate.outcome.id).toList(),
        [for (final shape in shapes) ids[shape]!],
        reason: 'filter: $name',
      );
    }
  });

  test('Search answers every filter', () async {
    // Every seeded title carries the term, so the text search lets the whole
    // table of shapes through and only the filter narrows the hits.
    final ids = await _seedShapes(db, prefix: 'search-', intent: 'next');
    await _insertCapture(db, 'search-capture');
    await db.captureDao.assignTagHint('search-capture', 'home', _userId);

    for (final (name, filter, shapes) in _cases) {
      final hits = await db.searchDao
          .search(SearchQuery(text: 'search-', outcomeFilter: filter))
          .first;
      // Search reads most-recently-updated first, so the shapes come back in
      // reverse; the filter decides which of them, not the order.
      expect(
        hits.where((hit) => hit.todo != null).map((hit) => hit.id).toSet(),
        {for (final shape in shapes) ids[shape]!},
        reason: 'filter: $name',
      );
      // A Capture has no Labels, only hints, and no energy level or time
      // estimate at all, so it cannot answer an Outcome filter: it is findable
      // unfiltered and drops out under any of the three.
      expect(
        hits.where((hit) => hit.isCapture).map((hit) => hit.id),
        filter.isActive ? isEmpty : ['search-capture'],
        reason: 'filter: $name',
      );
    }
  });

  test('a Search hit found under one Label still lists every Label', () async {
    final ids = await _seedShapes(db, prefix: 'searchtags-', intent: 'next');

    final hits = await db.searchDao
        .search(const SearchQuery(
          text: 'searchtags-',
          outcomeFilter: OutcomeFilter(labelTagIds: {'home'}),
        ))
        .first;

    // The filter picks the Outcome by its Labels; it does not decide which of
    // them the hit is shown with.
    final both = hits.firstWhere((hit) => hit.id == ids['both-low-30']);
    expect(both.tags.map((tag) => tag.id), containsAll(['home', 'work']));
  });

  test('the hidden done-match count answers every filter', () async {
    await _seedShapes(db, prefix: 'searchdone-', intent: 'next', done: true);

    for (final (name, filter, shapes) in _cases) {
      final count = await db.searchDao
          .countDoneOnlyMatches(
            SearchQuery(text: 'searchdone-', outcomeFilter: filter),
          )
          .first;
      // The hint counts under the same filter as the results, so it never
      // promises rows that Include Done then hides.
      expect(count, shapes.length, reason: 'filter: $name');
    }
  });
}
