/// One [OutcomeFilter] value, applied by one shared SQL fragment, on every
/// filtered list (issue #1523).
///
/// A list used to apply the sidebar's Labels in SQL and its energy levels and
/// time-estimate ceiling in Dart, or only some of them at all. Now every
/// filtered list answers from the same fragment, so the same filter gives the
/// same rows everywhere: one table of filters and the shapes each one lets
/// through is run against each list query, over that list's own copy of the
/// shapes.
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

import '../test_helpers.dart';

const _userId = 'test-user';

/// The day the Next and Up Next queries judge Follow-ups on. No seeded Outcome
/// waits on a Person, so the day never changes what they return.
final _day = DateTime(2026, 12, 14);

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

/// The two Labels the shapes carry.
Future<void> _insertLabels(GtdDatabase db) async {
  for (final (id, name) in const [('home', 'Home'), ('work', 'Work')]) {
    await db.tagDao.upsertTag(TagsCompanion(
      id: Value(id),
      name: Value(name),
      type: const Value('context'),
      userId: const Value(_userId),
    ));
  }
}

/// Seeds one list's copy of the shapes — ids are [prefix] plus the shape name
/// — and returns those ids in creation order.
Future<List<String>> _seedShapes(
  GtdDatabase db, {
  required String prefix,
  required String intent,
}) async {
  final ids = <String>[];
  var createdAt = DateTime.utc(2026, 1, 1, 9);
  for (final (shape, labels, energyLevel, timeEstimate) in _shapes) {
    final id = '$prefix$shape';
    ids.add(id);
    createdAt = createdAt.add(const Duration(minutes: 1));
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(id),
          intent: Value(intent),
          energyLevel: Value(energyLevel),
          timeEstimate: Value(timeEstimate),
          userId: const Value(_userId),
          createdAt: Value(createdAt),
          updatedAt: Value(createdAt),
        ));
    for (final label in labels) {
      await db.tagDao.assignTag(id, label, _userId);
    }
  }
  // The `acted` Outcome's current Action: energy and estimate both differ
  // from the Outcome's own columns, which are what the shapes show.
  final actedAt = createdAt.add(const Duration(minutes: 1));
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
    await _insertLabels(db);
  });

  /// Runs the whole table of filters through [query] and holds it to the
  /// shapes each filter lets through. [ids] are the seeded ids, in shape
  /// order.
  Future<void> expectTable(
    Stream<List<Todo>> Function(OutcomeFilter filter) query,
    List<String> ids,
  ) async {
    for (final (name, filter, shapes) in _cases) {
      final rows = await query(filter).first;
      expect(
        rows.map((todo) => todo.id).toList(),
        [
          for (final shape in shapes)
            ids[_shapes.indexWhere((seeded) => seeded.$1 == shape)],
        ],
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
      (filter) => db.todoDao.watchTodosById(ids, filter: filter),
      ids,
    );
  });
}
