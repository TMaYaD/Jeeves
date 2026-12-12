import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/bulk_add_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    await db.tagDao.upsertTag(TagsCompanion(
      id: const Value('proj'),
      name: const Value('Garden'),
      type: const Value('project'),
      userId: const Value(_userId),
    ));
    final now = DateTime.utc(2026, 7, 28, 9);
    await db.into(db.todos).insert(TodosCompanion(
      id: const Value('low'),
      title: const Value('Low energy outcome'),
      energyLevel: const Value('low'),
      userId: const Value(_userId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
    await db.into(db.todos).insert(TodosCompanion(
      id: const Value('high'),
      title: const Value('High energy outcome'),
      energyLevel: const Value('high'),
      userId: const Value(_userId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
  });
  tearDown(() async => db.close());

  Future<List<String>> candidateIds(ProviderContainer container) async {
    List<String>? actual;
    for (var attempt = 0; attempt < 100; attempt++) {
      final candidates = container.read(bulkAddCandidatesProvider('proj')).value;
      actual = candidates?.map((c) => c.outcome.id).toList();
      if (actual != null) return actual;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return actual ?? <String>[];
  }

  /// Polls until the candidates are exactly [expected], so a rebuild after a
  /// filter change is not read as the previous value.
  Future<void> expectCandidates(
      ProviderContainer container, List<String> expected) async {
    List<String>? actual;
    for (var attempt = 0; attempt < 100; attempt++) {
      final candidates = container.read(bulkAddCandidatesProvider('proj')).value;
      actual = candidates?.map((c) => c.outcome.id).toList();
      if (actual != null && actual.join(',') == expected.join(',')) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(actual, expected);
  }

  test('the energy filter narrows the candidates', () async {
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final subscription =
        container.listen(bulkAddCandidatesProvider('proj'), (_, _) {});
    addTearDown(subscription.close);

    expect(await candidateIds(container), containsAll(['low', 'high']));

    container.read(energyFilterProvider.notifier).toggle('low');
    await expectCandidates(container, ['low']);

    container.read(energyFilterProvider.notifier).clear();
    await expectCandidates(container, ['low', 'high']);
  });

  test('bulkAddMatches matches the title or the notes, in any case', () async {
    await db.todoDao.insertOutcome(
      id: 'o',
      title: 'Buy MILK',
      notes: 'at the corner shop',
      userId: _userId,
    );
    final outcome = await (db.select(db.todos)
          ..where((t) => t.id.equals('o')))
        .getSingle();

    expect(bulkAddMatches(outcome, ''), isTrue);
    expect(bulkAddMatches(outcome, '  '), isTrue);
    expect(bulkAddMatches(outcome, 'milk'), isTrue);
    expect(bulkAddMatches(outcome, 'MILK'), isTrue);
    expect(bulkAddMatches(outcome, 'corner'), isTrue);
    expect(bulkAddMatches(outcome, 'bread'), isFalse);
  });
}
