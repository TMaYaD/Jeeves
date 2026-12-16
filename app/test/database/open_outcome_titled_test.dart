/// Tests for [TodoDao.openOutcomeTitled] — the check behind "the user typed a
/// title that names no Outcome" (issue #1350).
///
/// A title that already belongs to a live Outcome is that Outcome's title,
/// not a new one's; the check is what keeps the two apart.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';

import '../test_helpers.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

const _user = 'local';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() => db = _openInMemory());
  tearDown(() => db.close());

  Future<void> outcome(String id, String title) =>
      db.todoDao.insertOutcome(id: id, title: title, userId: _user);

  test('finds the Outcome whose title is exactly the given one', () async {
    await outcome('o1', 'Fix the bike');

    final found = await db.todoDao.openOutcomeTitled('Fix the bike');

    expect(found?.id, 'o1');
    expect(found?.title, 'Fix the bike');
  });

  test('case and outer spaces do not make a different title', () async {
    await outcome('o1', 'Fix the bike');

    expect((await db.todoDao.openOutcomeTitled('fix the bike'))?.id, 'o1');
    expect((await db.todoDao.openOutcomeTitled('  FIX THE BIKE  '))?.id, 'o1');
  });

  test('a title with a letter outside ASCII is folded the same way', () async {
    await outcome('o1', 'Café');

    expect((await db.todoDao.openOutcomeTitled('café'))?.id, 'o1');
    expect((await db.todoDao.openOutcomeTitled('CAFÉ'))?.id, 'o1');
    expect((await db.todoDao.openOutcomeTitled('Café'))?.id, 'o1');
    expect(await db.todoDao.openOutcomeTitled('Cafés'), isNull,
        reason: 'a title that carries more is not the title');
  });

  test('a title that carries a wildcard is matched as itself', () async {
    await outcome('o1', '50% off');
    await outcome('o2', 'Fix_the_bike');

    expect((await db.todoDao.openOutcomeTitled('50% off'))?.id, 'o1');
    expect((await db.todoDao.openOutcomeTitled('Fix_the_bike'))?.id, 'o2');
    expect(await db.todoDao.openOutcomeTitled('50X off'), isNull);
  });

  test('a title that names no Outcome is null', () async {
    await outcome('o1', 'Fix the bike');

    expect(await db.todoDao.openOutcomeTitled('Fix the shed'), isNull);
    expect(await db.todoDao.openOutcomeTitled('Fix'), isNull,
        reason: 'a part of a title is not the title');
  });

  test('a blank title is null', () async {
    await outcome('o1', 'Fix the bike');

    expect(await db.todoDao.openOutcomeTitled(''), isNull);
    expect(await db.todoDao.openOutcomeTitled('   '), isNull);
  });

  test('a trashed Outcome does not stand in the way', () async {
    await outcome('o1', 'Fix the bike');
    await db.todoDao.applyRouting('o1', to: RoutingKind.trash);

    expect(await db.todoDao.openOutcomeTitled('Fix the bike'), isNull);
  });

  test('a finished Outcome does not stand in the way', () async {
    await outcome('o1', 'Fix the bike');
    await db.todoDao.markDone('o1');

    expect(await db.todoDao.openOutcomeTitled('Fix the bike'), isNull);
  });
}
