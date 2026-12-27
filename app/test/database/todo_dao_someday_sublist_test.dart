/// The default Someday/Maybe list and the Sublist lists (issue #1305).
///
/// Someday/Maybe is the **default list**: the `maybe` Outcomes in no Sublist.
/// An Outcome in a Sublist is on that Sublist's list instead, and it is on
/// neither while it is not `maybe` — the link is dormant, not lost.
///
/// A link to a Sublist that no longer exists does not hold an Outcome out of
/// the default list: the Outcome falls back to Someday/Maybe rather than
/// disappearing from every list.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_filter.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/sublist_choice.dart';

import '../test_helpers.dart';

const _userId = 'test-user';
final _now = DateTime.utc(2026, 12, 14, 9);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = GtdDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  Future<void> sublist(String id, String name) => db.tagDao.upsertTag(
        TagsCompanion(
          id: Value(id),
          name: Value(name),
          type: const Value('sublist'),
          userId: const Value(_userId),
        ),
      );

  Future<void> tag(String id, String name, String type) =>
      db.tagDao.upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: Value(type),
        userId: const Value(_userId),
      ));

  Future<void> outcome(String id, {String intent = 'maybe'}) =>
      db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(id),
        intent: Value(intent),
        userId: const Value(_userId),
        createdAt: Value(_now),
        updatedAt: Value(_now),
      ));

  Future<List<String>> idsOf(Stream<List<Todo>> stream) async =>
      (await stream.first).map((todo) => todo.id).toList();

  group('the default list', () {
    test('an Outcome with no Sublist is in it', () async {
      await outcome('o1');
      await outcome('o2');

      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), ['o1', 'o2']);
    });

    test('an Outcome with only a Folder or Label link is in it', () async {
      await outcome('o1');
      await tag('move', 'Move house', 'project');
      await tag('home', 'Home', 'context');
      await db.tagDao.assignTag('o1', 'move', _userId);
      await db.tagDao.assignTag('o1', 'home', _userId);

      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), ['o1'],
          reason: 'a Folder or a Label is not a Sublist');
    });

    test('a Sublist member is not in it', () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), isEmpty);
    });

    test('an Outcome that is not maybe is not in it', () async {
      await outcome('o1', intent: 'next');

      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), isEmpty);
    });

    test('a link to a Sublist that no longer exists falls back to it',
        () async {
      await outcome('o1');
      // A junction row whose Tag row is gone: the state a deleted Sublist
      // leaves behind.
      await db.into(db.todoTags).insert(TodoTagsCompanion(
        id: Value('link'),
        todoId: const Value('o1'),
        tagId: const Value('gone'),
        userId: const Value(_userId),
      ));

      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), ['o1'],
          reason: 'an Outcome is never in no list at all');
    });

    test('a Label filter narrows it', () async {
      await outcome('o1');
      await outcome('o2');
      await tag('home', 'Home', 'context');
      await db.tagDao.assignTag('o1', 'home', _userId);

      expect(
        await idsOf(db.todoDao.watchSomedayDefaultList(
            filter: const OutcomeFilter(labelTagIds: {'home'}))),
        ['o1'],
      );
    });
  });

  group('a Sublist list', () {
    test('holds the Outcomes in that Sublist', () async {
      await outcome('o1');
      await outcome('o2');
      await sublist('books', 'Books to read');
      await sublist('trips', 'Trips to take');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');
      await db.tagDao.setSublistOfOutcome('o2', _userId, 'trips');

      expect(await idsOf(db.todoDao.watchSublistOutcomes('books')), ['o1']);
      expect(await idsOf(db.todoDao.watchSublistOutcomes('trips')), ['o2']);
    });

    test('holds nothing for a Sublist that does not exist', () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      expect(await idsOf(db.todoDao.watchSublistOutcomes('missing')), isEmpty);
    });

    test('holds nothing while the Outcome is not maybe', () async {
      await outcome('o1', intent: 'next');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      expect(await idsOf(db.todoDao.watchSublistOutcomes('books')), isEmpty,
          reason: 'the membership is dormant, not shown on the wrong list');
    });

    test('a Label filter narrows it', () async {
      await outcome('o1');
      await outcome('o2');
      await sublist('books', 'Books to read');
      await tag('home', 'Home', 'context');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');
      await db.tagDao.setSublistOfOutcome('o2', _userId, 'books');
      await db.tagDao.assignTag('o1', 'home', _userId);

      expect(
        await idsOf(db.todoDao.watchSublistOutcomes('books',
            filter: const OutcomeFilter(labelTagIds: {'home'}))),
        ['o1'],
      );
    });
  });

  group('every maybe Outcome', () {
    test('watchSomedayMaybe still returns them all', () async {
      await outcome('o1');
      await outcome('o2');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      expect(await idsOf(db.todoDao.watchSomedayMaybe()), ['o1', 'o2'],
          reason: 'the review and the trigger still cover every Outcome');
    });
  });

  group('routing to a Sublist', () {
    test('a Sublist that has gone lands the Outcome in the default list',
        () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      final landed = await db.todoDao.applyRouting(
        'o1',
        to: RoutingKind.maybe,
        sublist: SublistChoice.sublist('gone'),
        userId: _userId,
      );

      expect(landed, isTrue);
      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), ['o1'],
          reason: 'the Outcome is in the default list, not in a Sublist that '
              'has gone');
      expect(await idsOf(db.todoDao.watchSublistOutcomes('books')), isEmpty,
          reason: 'the membership it held is cleared with the route');
    });

    test('a Sublist that is there holds the Outcome', () async {
      await outcome('o1');
      await sublist('books', 'Books to read');

      await db.todoDao.applyRouting(
        'o1',
        to: RoutingKind.maybe,
        sublist: SublistChoice.sublist('books'),
        userId: _userId,
      );

      expect(await idsOf(db.todoDao.watchSublistOutcomes('books')), ['o1']);
      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), isEmpty);
    });
  });

  group('bulk routing to a Sublist', () {
    Future<Map<String, String>> links() =>
        db.tagDao.sublistOfOutcomes({'o1', 'o2'});

    test('every routed Outcome is filed in the chosen Sublist', () async {
      await outcome('o1', intent: 'next');
      await outcome('o2', intent: 'next');
      await sublist('books', 'Books to read');

      final landed = await db.todoDao.applyRoutingToOutcomes(
        {'o1', 'o2', 'gone'},
        to: RoutingKind.maybe,
        sublist: SublistChoice.sublist('books'),
        userId: _userId,
      );

      expect(landed, {'o1', 'o2'});
      expect(await links(), {'o1': 'books', 'o2': 'books'});
      expect(await idsOf(db.todoDao.watchSublistOutcomes('books')),
          ['o1', 'o2']);
    });

    test('the default list clears the Sublist each Outcome held', () async {
      await outcome('o1', intent: 'next');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      await db.todoDao.applyRoutingToOutcomes(
        {'o1'},
        to: RoutingKind.maybe,
        sublist: const SublistChoice.defaultList(),
        userId: _userId,
      );

      expect(await links(), isEmpty);
      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), ['o1']);
    });

    test('a Sublist that has gone lands them in the default list', () async {
      await outcome('o1', intent: 'next');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      await db.todoDao.applyRoutingToOutcomes(
        {'o1'},
        to: RoutingKind.maybe,
        sublist: SublistChoice.sublist('gone'),
        userId: _userId,
      );

      expect(await links(), isEmpty);
      expect(await idsOf(db.todoDao.watchSomedayDefaultList()), ['o1']);
    });

    test('no choice leaves membership alone', () async {
      await outcome('o1', intent: 'next');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      await db.todoDao.applyRoutingToOutcomes(
        {'o1'},
        to: RoutingKind.maybe,
        userId: _userId,
      );

      expect(await links(), {'o1': 'books'});
    });

    test('a Sublist write needs the user id', () async {
      await outcome('o1', intent: 'next');

      await expectLater(
        db.todoDao.applyRoutingToOutcomes(
          {'o1'},
          to: RoutingKind.maybe,
          sublist: const SublistChoice.defaultList(),
        ),
        throwsArgumentError,
      );
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
    });
  });
}
