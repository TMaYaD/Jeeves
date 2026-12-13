/// Behaviour tests for [BulkAddService], the write path of the bulk add
/// page.
///
/// The service decides which Outcomes are still eligible and which write
/// carries them into the target, so the tests drive it through the provider
/// the page uses.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/services/bulk_add_service.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    for (final (id, name, type) in const [
      ('proj', 'Garden', 'project'),
      ('other', 'Kitchen', 'project'),
      ('home', 'Home', 'context'),
    ]) {
      await db.tagDao.upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: Value(type),
        userId: const Value(_userId),
      ));
    }
    final now = DateTime.utc(2026, 7, 28, 9);
    Future<void> outcome(String id, {bool done = false}) async {
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value('Outcome $id'),
            intent: const Value('next'),
            doneAt: Value(done ? '2026-07-28T10:00:00.000Z' : null),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
    }

    await outcome('o1');
    await outcome('o2');
    await outcome('o3', done: true);

    container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
  });
  tearDown(() async => db.close());

  Future<Set<String>> tagIdsOf(String todoId) async {
    final rows = await (db.select(db.todoTags)
          ..where((tt) => tt.todoId.equals(todoId)))
        .get();
    return {for (final r in rows) r.tagId};
  }

  BulkAddService service() => container.read(bulkAddServiceProvider);

  test('the open Outcomes join the Label', () async {
    final written = await service().addOutcomes(
      selectedIds: {'o1', 'o2'},
      targetTagId: 'home',
      targetType: 'context',
      userId: _userId,
    );

    expect(written, {'o1', 'o2'});
    expect(await tagIdsOf('o1'), contains('home'));
    expect(await tagIdsOf('o2'), contains('home'));
  });

  test('an Outcome that is no longer open is not written', () async {
    final written = await service().addOutcomes(
      selectedIds: {'o1', 'o3'},
      targetTagId: 'home',
      targetType: 'context',
      userId: _userId,
    );

    expect(written, {'o1'});
    expect(await tagIdsOf('o3'), isEmpty);
  });

  test('an Outcome already in the target is not written again', () async {
    await db.tagDao.assignTag('o1', 'home', _userId);

    final written = await service().addOutcomes(
      selectedIds: {'o1', 'o2'},
      targetTagId: 'home',
      targetType: 'context',
      userId: _userId,
    );

    expect(written, {'o2'});
  });

  test('an Outcome in another Folder moves to the target Folder',
      () async {
    await db.tagDao.assignTag('o1', 'other', _userId);

    final written = await service().addOutcomes(
      selectedIds: {'o1'},
      targetTagId: 'proj',
      targetType: 'project',
      userId: _userId,
    );

    expect(written, {'o1'});
    expect(await tagIdsOf('o1'), contains('proj'));
    // The single-Folder rule: the old link is gone, not merely hidden.
    expect(await tagIdsOf('o1'), isNot(contains('other')));
  });

  test('nothing is written when no Outcome is selected', () async {
    final written = await service().addOutcomes(
      selectedIds: {},
      targetTagId: 'home',
      targetType: 'context',
      userId: _userId,
    );

    expect(written, isEmpty);
    expect(await tagIdsOf('o1'), isEmpty);
  });

  test('an Outcome completed after the page read the list is not written',
      () async {
    // The page read the list before the sync landed: `o1` was on it.
    final candidates = await db.todoDao.watchBulkAddCandidates('home').first;
    expect(candidates.map((c) => c.outcome.id), contains('o1'));

    await db.uncapturedTransaction(() => db.customStatement(
        "UPDATE todos SET done_at = '2026-07-28T11:00:00.000Z' WHERE id = 'o1'"));

    final written = await service().addOutcomes(
      selectedIds: {'o1', 'o2'},
      targetTagId: 'home',
      targetType: 'context',
      userId: _userId,
    );

    expect(written, {'o2'});
    expect(await tagIdsOf('o1'), isEmpty);
    expect(await tagIdsOf('o2'), contains('home'));
  });

  test('an Outcome trashed after the page read the list is not written',
      () async {
    final candidates = await db.todoDao.watchBulkAddCandidates('proj').first;
    expect(candidates.map((c) => c.outcome.id), contains('o1'));

    await db.uncapturedTransaction(() => db.customStatement(
        "UPDATE todos SET intent = 'trash' WHERE id = 'o1'"));

    final written = await service().addOutcomes(
      selectedIds: {'o1', 'o2'},
      targetTagId: 'proj',
      targetType: 'project',
      userId: _userId,
    );

    expect(written, {'o2'});
    expect(await tagIdsOf('o1'), isEmpty);
    expect(await tagIdsOf('o2'), contains('proj'));
  });
}
