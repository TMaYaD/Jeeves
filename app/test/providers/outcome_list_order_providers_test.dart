/// The order the Outcome lists are drawn in: by Priority, then by due date
/// (issue #1313).
///
/// Every provider is read against a real in-memory database, so what these
/// tests check is the order the screen gets.
library;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

/// A clock every Outcome in a test shares, so the due dates are clear.
final _now = DateTime(2026, 12, 1, 9);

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

/// An Outcome with [priority] (the stored rank) and [dueDate], created
/// [minutes] after the ones before it.
Future<void> _insertOutcome(
  GtdDatabase db, {
  required String id,
  int? priority,
  DateTime? dueDate,
  String intent = 'next',
  int minutes = 0,
}) =>
    db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(id),
          priority: Value(priority),
          dueDate: Value(dueDate),
          intent: Value(intent),
          userId: const Value(_userId),
          createdAt: Value(_now.add(Duration(minutes: minutes))),
          updatedAt: Value(_now.add(Duration(minutes: minutes))),
        ));

/// The Outcomes a list provider hands over, in the order it hands them over.
Future<List<String>> _awaitOutcomes(
  ProviderContainer container,
  StreamProvider<List<Todo>> provider,
) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    final outcomes = container.read(provider).value;
    if (outcomes != null) return outcomes.map((t) => t.id).toList();
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('the list never arrived');
}

/// The Person groups a list provider hands over, in the order it hands them
/// over, with the Outcomes of each group in their order.
Future<List<MapEntry<String, List<String>>>> _awaitGrouped(
  ProviderContainer container,
  StreamProvider<Map<Tag, List<Todo>>> provider,
) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    final grouped = container.read(provider).value;
    if (grouped != null) {
      return grouped.entries
          .map((e) => MapEntry(e.key.name, e.value.map((t) => t.id).toList()))
          .toList();
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('the grouped list never arrived');
}

/// A container that keeps a listener on [provider], so the stream stays
/// subscribed while the test reads it.
ProviderContainer _container(GtdDatabase db) {
  final container = ProviderContainer(
    overrides: [databaseProvider.overrideWithValue(db)],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  setUpAll(configureSqliteForTests);

  test('Someday/Maybe lists Outcomes by Priority, then due date', () async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _insertOutcome(
      db,
      id: 'low',
      priority: OutcomePriority.low.storedRank,
      intent: 'maybe',
    );
    await _insertOutcome(db, id: 'none', intent: 'maybe');
    await _insertOutcome(
      db,
      id: 'high later',
      priority: OutcomePriority.high.storedRank,
      dueDate: _now.add(const Duration(days: 3)),
      intent: 'maybe',
      minutes: 2,
    );
    await _insertOutcome(
      db,
      id: 'high sooner',
      priority: OutcomePriority.high.storedRank,
      dueDate: _now.add(const Duration(days: 1)),
      intent: 'maybe',
      minutes: 3,
    );
    await _insertOutcome(
      db,
      id: 'medium',
      priority: OutcomePriority.medium.storedRank,
      intent: 'maybe',
      minutes: 4,
    );

    final container = _container(db);
    final subscription = container.listen(somedayMaybeProvider, (_, _) {});
    addTearDown(subscription.close);

    expect(
      await _awaitOutcomes(container, somedayMaybeProvider),
      ['high sooner', 'high later', 'medium', 'low', 'none'],
    );
  });

  test('a Folder lists its Outcomes by Priority, then due date', () async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _insertTag(db, 'folder', 'Renovation', 'project');
    await _insertOutcome(db, id: 'low', priority: OutcomePriority.low.storedRank);
    await _insertOutcome(db, id: 'none');
    await _insertOutcome(
      db,
      id: 'high',
      priority: OutcomePriority.high.storedRank,
      dueDate: _now.add(const Duration(days: 2)),
      minutes: 2,
    );
    await _insertOutcome(
      db,
      id: 'medium',
      priority: OutcomePriority.medium.storedRank,
      minutes: 3,
    );
    await db.tagDao.assignTag('low', 'folder', _userId);
    await db.tagDao.assignTag('none', 'folder', _userId);
    await db.tagDao.assignTag('high', 'folder', _userId);
    await db.tagDao.assignTag('medium', 'folder', _userId);

    final container = _container(db);
    final provider = projectOutcomesProvider('folder');
    final subscription = container.listen(provider, (_, _) {});
    addTearDown(subscription.close);

    expect(
      await _awaitOutcomes(container, provider),
      ['high', 'medium', 'low', 'none'],
    );
  });

  test('Waiting For lists Outcomes by Priority, then due date', () async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _insertTag(db, 'alice', 'Alice', 'person');
    await _insertOutcome(db, id: 'low', priority: OutcomePriority.low.storedRank);
    await _insertOutcome(db, id: 'none');
    await _insertOutcome(
      db,
      id: 'high later',
      priority: OutcomePriority.high.storedRank,
      dueDate: _now.add(const Duration(days: 3)),
      minutes: 2,
    );
    await _insertOutcome(
      db,
      id: 'high sooner',
      priority: OutcomePriority.high.storedRank,
      dueDate: _now.add(const Duration(days: 1)),
      minutes: 3,
    );
    await _insertOutcome(
      db,
      id: 'medium',
      priority: OutcomePriority.medium.storedRank,
      minutes: 4,
    );
    for (final id in ['low', 'none', 'high later', 'high sooner', 'medium']) {
      await db.tagDao.assignTag(id, 'alice', _userId);
    }

    final container = _container(db);
    final subscription = container.listen(waitingForProvider, (_, _) {});
    addTearDown(subscription.close);

    expect(
      await _awaitOutcomes(container, waitingForProvider),
      ['high sooner', 'high later', 'medium', 'low', 'none'],
    );
  });

  test('Waiting For sorts inside each Person group and keeps the groups in '
      'name order', () async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _insertTag(db, 'alice', 'Alice', 'person');
    await _insertTag(db, 'bob', 'Bob', 'person');
    await _insertOutcome(db, id: 'low', priority: OutcomePriority.low.storedRank);
    await _insertOutcome(db, id: 'high', priority: OutcomePriority.high.storedRank);
    await _insertOutcome(db, id: 'both', priority: OutcomePriority.medium.storedRank);
    await db.tagDao.assignTag('low', 'alice', _userId);
    await db.tagDao.assignTag('high', 'alice', _userId);
    await db.tagDao.assignTag('both', 'alice', _userId);
    await db.tagDao.assignTag('both', 'bob', _userId);

    final container = _container(db);
    final subscription = container.listen(waitingListGroupedProvider, (_, _) {});
    addTearDown(subscription.close);

    final grouped = await _awaitGrouped(container, waitingListGroupedProvider);

    expect(
      grouped.map((e) => e.key).toList(),
      ['Alice', 'Bob'],
      reason: 'the groups stay in name order',
    );
    expect(
      grouped[0].value,
      ['high', 'both', 'low'],
      reason: 'the Outcomes inside Alice\'s group are in the list order',
    );
    expect(
      grouped[1].value,
      ['both'],
      reason: 'the Outcome under both Persons shows in both groups',
    );
  });
}
