/// Sublists (issue #1305): an Outcome holds at most one Sublist.
///
/// A Sublist is a `Tag(type='sublist')` linked through `todo_tags` — the shape
/// a Folder already uses (`Tag(type='project')`) — so membership needs no
/// schema change. What is new is that the link is *exclusive*: a second
/// Sublist displaces the first, and the displaced link is tombstoned so a peer
/// drops it too. Assigning a Sublist is Organising, so it must not stamp
/// `last_clarified_at`.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/organising_outcome.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'test-user';
final _now = DateTime.utc(2026, 12, 14, 9);

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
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

  Future<void> outcome(
    String id, {
    String intent = 'maybe',
    DateTime? lastClarifiedAt,
  }) =>
      db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(id),
        intent: Value(intent),
        lastClarifiedAt: Value(lastClarifiedAt),
        userId: const Value(_userId),
        createdAt: Value(_now),
        updatedAt: Value(_now),
      ));

  /// The Sublist links of [todoId], as the Tag ids it holds.
  Future<List<String>> sublistLinksOf(String todoId) async {
    final rows = await db.select(db.todoTags).get();
    final sublistIds = {
      for (final tag in await db.select(db.tags).get())
        if (tag.type == 'sublist') tag.id,
    };
    return [
      for (final row in rows)
        if (row.todoId == todoId && sublistIds.contains(row.tagId)) row.tagId,
    ];
  }

  Future<DateTime?> lastClarifiedAtOf(String todoId) async =>
      (await (db.select(db.todos)..where((t) => t.id.equals(todoId))).getSingle())
          .lastClarifiedAt;

  group('a Sublist link is exclusive', () {
    test('assigning one links the Outcome to it', () async {
      await outcome('o1');
      await sublist('books', 'Books to read');

      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      expect(await sublistLinksOf('o1'), ['books']);
    });

    test('assigning a second Sublist displaces the first and tombstones it',
        () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await sublist('trips', 'Trips to take');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      capture.clear();
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'trips');

      expect(await sublistLinksOf('o1'), ['trips'],
          reason: 'an Outcome holds one Sublist');
      final tombstones = capture.recorded
          .where((op) => op.tombstone && op.collection == todoTagsCollection)
          .map((op) => op.entityId)
          .toSet();
      expect(tombstones, {todoTagIdFor('o1', 'books')},
          reason: 'the displaced link is tombstoned so a peer drops it too');
    });

    test('clearing the Sublist leaves the Outcome in the default list',
        () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      await db.tagDao.setSublistOfOutcome('o1', _userId, null);

      expect(await sublistLinksOf('o1'), isEmpty);
    });

    test('a Sublist link on an Outcome that does not exist writes nothing',
        () async {
      await sublist('books', 'Books to read');

      await db.tagDao.setSublistOfOutcome('missing', _userId, 'books');

      expect(await db.select(db.todoTags).get(), isEmpty);
    });

    test('a Tag that is not a Sublist is refused', () async {
      await outcome('o1');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('home'),
        name: const Value('Home'),
        type: const Value('context'),
        userId: const Value(_userId),
      ));

      expect(
        () => db.tagDao.setSublistOfOutcome('o1', _userId, 'home'),
        throwsArgumentError,
      );
    });

    test('a Sublist that has gone writes nothing', () async {
      await outcome('o1');
      await sublist('books', 'Books to read');

      // The Sublist is deleted on another Device and its sync lands between
      // the picker opening and the write.
      await db.tagDao.deleteTag('books');

      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      expect(await db.select(db.todoTags).get(), isEmpty,
          reason: 'a Sublist that is gone writes no link');
    });

    test('a write to a Sublist that has gone leaves the Outcome where it is',
        () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await sublist('trips', 'Trips to take');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      // The Sublist is deleted on another Device and its sync lands between
      // the picker opening and the write.
      await db.tagDao.deleteTag('trips');

      await db.tagDao.setSublistOfOutcome('o1', _userId, 'trips');

      expect(await sublistLinksOf('o1'), ['books'],
          reason: 'the write to a Sublist that is gone touches nothing');
    });
  });

  group('is a Sublist there', () {
    test('a Sublist that is there is live', () async {
      await sublist('books', 'Books to read');

      expect(await db.tagDao.isLiveSublistTag('books'), isTrue);
    });

    test('a Sublist that has gone is not live', () async {
      await sublist('books', 'Books to read');
      await db.tagDao.deleteTag('books');

      expect(await db.tagDao.isLiveSublistTag('books'), isFalse);
    });

    test('a Tag that is not a Sublist is refused', () async {
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('home'),
        name: const Value('Home'),
        type: const Value('context'),
        userId: const Value(_userId),
      ));

      expect(
        () => db.tagDao.isLiveSublistTag('home'),
        throwsArgumentError,
      );
    });

    test('the default list is always there', () async {
      expect(await db.tagDao.isLiveSublistTag(null), isTrue,
          reason: 'the default list is not a Sublist, so it cannot have gone');
    });
  });

  group('a Sublist is Organising, not clarifying', () {
    test('assigning one does not stamp last_clarified_at', () async {
      await outcome('o1', lastClarifiedAt: _now);
      await sublist('books', 'Books to read');

      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      expect(await lastClarifiedAtOf('o1'), _now,
          reason: 'assigning a Sublist does not clarify the Outcome');
    });

    test('membership survives a move to Next and back to Someday/Maybe',
        () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      await db.todoDao.setIntent('o1', Intent.next, now: _now);
      expect(await sublistLinksOf('o1'), ['books'],
          reason: 'the membership is dormant, not lost');

      await db.todoDao.setIntent('o1', Intent.maybe, now: _now);
      expect(await sublistLinksOf('o1'), ['books'],
          reason: 'the Outcome comes back to its Sublist');
    });
  });

  group('bulk edits', () {
    test('the bulk Labels refuse a sublist Tag', () async {
      await outcome('o1');
      await sublist('books', 'Books to read');

      expect(
        () => db.tagDao.assignTagToOutcomes({'o1'}, 'books', _userId),
        throwsArgumentError,
        reason: 'a Sublist is exclusive and goes through its own writer',
      );
      expect(
        () => db.tagDao.removeTagFromOutcomes({'o1'}, 'books'),
        throwsArgumentError,
      );
    });

    test('a bulk assignment moves every Outcome onto one Sublist', () async {
      await outcome('o1');
      await outcome('o2');
      await sublist('books', 'Books to read');
      await sublist('trips', 'Trips to take');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'trips');

      final written = await db.tagDao.setSublistForOutcomes(
        {'o1', 'o2'},
        'books',
        _userId,
      );

      expect(written.written, {'o1', 'o2'});
      expect(written.outcome, OrganisingOutcome.organised);
      expect(await sublistLinksOf('o1'), ['books']);
      expect(await sublistLinksOf('o2'), ['books']);
    });

    test('a bulk assignment to a contested Outcome keeps the chosen Sublist',
        () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await sublist('trips', 'Trips to take');
      // Two links at once: the state a peer can leave behind.
      await db.tagDao.assignTag('o1', 'books', _userId);
      await db.tagDao.assignTag('o1', 'trips', _userId);

      final written =
          await db.tagDao.setSublistForOutcomes({'o1'}, 'books', _userId);

      expect(written.written, {'o1'},
          reason: 'the Outcome the user chose a Sublist for is written');
      expect(written.outcome, OrganisingOutcome.organised);
      expect(await sublistLinksOf('o1'), ['books'],
          reason: 'the contested Outcome ends up in the chosen Sublist only');
    });

    test('a bulk assignment leaves an Outcome already in the target alone',
        () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      final written =
          await db.tagDao.setSublistForOutcomes({'o1'}, 'books', _userId);

      expect(written.written, isEmpty,
          reason: 'an Outcome already in the target is not written again');
      expect(written.outcome, OrganisingOutcome.organised,
          reason: 'an Outcome already in the Sublist is where it should be');
      expect(await sublistLinksOf('o1'), ['books']);
    });

    test('a bulk assignment to a Sublist that has gone writes nothing',
        () async {
      await outcome('o1');
      await outcome('o2');
      await sublist('books', 'Books to read');

      // The Sublist is deleted on another Device and its sync lands between
      // the picker opening and the write.
      await db.tagDao.deleteTag('books');

      final written =
          await db.tagDao.setSublistForOutcomes({'o1', 'o2'}, 'books', _userId);

      expect(written.written, isEmpty,
          reason: 'a Sublist that is gone writes no Outcome');
      expect(written.outcome, OrganisingOutcome.destinationGone,
          reason: 'the write says the Sublist has gone');
      expect(await db.select(db.todoTags).get(), isEmpty,
          reason: 'the bulk write authors no link');
    });

    test('a bulk clear moves every Outcome back to the default list',
        () async {
      await outcome('o1');
      await outcome('o2');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');
      await db.tagDao.setSublistOfOutcome('o2', _userId, 'books');

      final written =
          await db.tagDao.setSublistForOutcomes({'o1', 'o2'}, null, _userId);

      expect(written.written, {'o1', 'o2'});
      expect(written.outcome, OrganisingOutcome.organised);
      expect(await sublistLinksOf('o1'), isEmpty);
      expect(await sublistLinksOf('o2'), isEmpty);
    });
  });

  group('reading membership', () {
    test('sublistOfOutcomes reports the Sublist of each Outcome', () async {
      await outcome('o1');
      await outcome('o2');
      await sublist('books', 'Books to read');
      await db.tagDao.setSublistOfOutcome('o1', _userId, 'books');

      final membership =
          await db.tagDao.sublistOfOutcomes({'o1', 'o2'});

      expect(membership, {'o1': 'books'});
    });

    test('sublistsOfOutcomes reports every Sublist of a contested Outcome',
        () async {
      await outcome('o1');
      await outcome('o2');
      await outcome('o3');
      await sublist('books', 'Books to read');
      await sublist('trips', 'Trips to take');
      await db.tagDao.assignTag('o1', 'books', _userId);
      await db.tagDao.assignTag('o1', 'trips', _userId);
      await db.tagDao.setSublistOfOutcome('o2', _userId, 'books');

      final membership =
          await db.tagDao.sublistsOfOutcomes({'o1', 'o2', 'o3'});

      expect(membership.keys, unorderedEquals(['o1', 'o2']));
      expect(membership['o1'], unorderedEquals(['books', 'trips']));
      expect(membership['o2'], ['books']);
    });

    test('outcomesWithMultipleLinksOfType finds a contested Outcome',
        () async {
      await outcome('o1');
      await sublist('books', 'Books to read');
      await sublist('trips', 'Trips to take');
      // Two links at once: the state a peer can leave behind.
      await db.tagDao.assignTag('o1', 'books', _userId);
      await db.tagDao.assignTag('o1', 'trips', _userId);

      final contested =
          await db.tagDao.outcomesWithMultipleLinksOfType('sublist');

      expect(contested, {'o1': ['books', 'trips']});
    });

    test('outcomesWithMultipleLinksOfType still finds a contested Folder',
        () async {
      await outcome('o1');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('folder-a'),
        name: const Value('Move house'),
        type: const Value('project'),
        userId: const Value(_userId),
      ));
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('folder-b'),
        name: const Value('Renovate'),
        type: const Value('project'),
        userId: const Value(_userId),
      ));
      await db.tagDao.assignTag('o1', 'folder-a', _userId);
      await db.tagDao.assignTag('o1', 'folder-b', _userId);

      expect(await db.tagDao.outcomesWithMultipleLinksOfType('project'),
          {'o1': ['folder-a', 'folder-b']});
    });
  });
}
