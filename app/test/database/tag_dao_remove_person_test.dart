/// Removing a Person (issue #1184): the record stays, the open waits end.
///
/// Deleting a Person took their name off every Outcome that had ever waited
/// on them. Removing one keeps the row, its colour and every link on a done or
/// trashed Outcome, ends the open waits, and hides them from the lists that
/// offer People. Typing the same name again brings the same Person back.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/ids.dart' show captureTagIdFor;

import '../test_helpers.dart';

const _userId = 'test-user';
final _now = DateTime.utc(2026, 12, 9, 9);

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

  Future<void> person(String id, String name, {String? color}) =>
      db.tagDao.upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: const Value('person'),
        color: Value(color),
        userId: const Value(_userId),
      ));

  Future<void> outcome(
    String id, {
    String intent = 'next',
    DateTime? doneAt,
    DateTime? lastClarifiedAt,
  }) =>
      db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(id),
        intent: Value(intent),
        doneAt: Value(doneAt?.toUtc().toIso8601String()),
        lastClarifiedAt: Value(lastClarifiedAt),
        userId: const Value(_userId),
        createdAt: Value(_now),
        updatedAt: Value(_now),
      ));

  Future<void> link(String todoId, String tagId) => db.into(db.todoTags).insert(
        TodoTagsCompanion(
          id: Value(todoTagIdFor(todoId, tagId)),
          todoId: Value(todoId),
          tagId: Value(tagId),
          userId: const Value(_userId),
        ),
      );

  Future<void> hint(String captureId, String tagId) =>
      db.into(db.captureTags).insert(CaptureTagsCompanion(
        id: Value(captureTagIdFor(captureId, tagId)),
        captureId: Value(captureId),
        tagId: Value(tagId),
        userId: const Value(_userId),
      ));

  Future<void> captureRow(String id, {DateTime? clarifiedAt}) =>
      db.into(db.captures).insert(CapturesCompanion(
        id: Value(id),
        title: Value(id),
        captureSource: const Value('manual'),
        clarifiedAt: Value(clarifiedAt),
        userId: const Value(_userId),
        createdAt: Value(_now),
      ));

  Future<Set<String>> todoTagsOf(String todoId) async {
    final rows = await (db.select(db.todoTags)
          ..where((tt) => tt.todoId.equals(todoId)))
        .get();
    return {for (final row in rows) row.tagId};
  }

  Future<Set<String>> captureTagsOf(String captureId) async {
    final rows = await (db.select(db.captureTags)
          ..where((ct) => ct.captureId.equals(captureId)))
        .get();
    return {for (final row in rows) row.tagId};
  }

  Future<Tag> tagRow(String id) =>
      (db.select(db.tags)..where((t) => t.id.equals(id))).getSingle();

  group('the removal flag on a Tag', () {
    test('a rename and a recolour keep a removed Person removed', () async {
      await person('alice', 'Alice', color: '#ff8800');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('alice'),
        removedAt: Value(_now),
      ));
      expect((await tagRow('alice')).removedAt, isNotNull);

      await db.tagDao.rename('alice', 'Alicia');
      expect((await tagRow('alice')).removedAt, isNotNull,
          reason: 'a rename must not bring a removed Person back');

      await db.tagDao.updateColor('alice', '#00ff00');
      final row = await tagRow('alice');
      expect(row.removedAt, isNotNull);
      expect(row.name, 'Alicia');
      expect(row.color, '#00ff00');
    });
  });




  group('removePerson', () {
    test('ends the open waits and keeps the record', () async {
      await person('alice', 'Alice', color: '#ff8800');
      await outcome('open');
      await outcome('maybe', intent: 'maybe');
      await outcome('done', doneAt: _now);
      await outcome('trashed', intent: 'trash');
      await link('open', 'alice');
      await link('maybe', 'alice');
      await link('done', 'alice');
      await link('trashed', 'alice');
      await captureRow('fresh');
      await captureRow('clarified', clarifiedAt: _now);
      await hint('fresh', 'alice');
      await hint('clarified', 'alice');

      final todosBefore = await db.select(db.todos).get();
      final capturesBefore = await db.select(db.captures).get();
      final actionsBefore = await db.select(db.actions).get();

      await db.tagDao.removePerson('alice', now: _now);

      // The open waits end; the done and trashed ones stay, so those Outcomes
      // still name them.
      expect(await todoTagsOf('open'), isEmpty);
      expect(await todoTagsOf('maybe'), isEmpty);
      expect(await todoTagsOf('done'), {'alice'});
      expect(await todoTagsOf('trashed'), {'alice'});

      // The hint on the Capture that is not clarified yet goes: clarify would
      // make the removed Person wait again. The clarified one stays.
      expect(await captureTagsOf('fresh'), isEmpty);
      expect(await captureTagsOf('clarified'), {'alice'});

      // Nothing was deleted.
      expect(await db.select(db.todos).get(), hasLength(todosBefore.length));
      expect(await db.select(db.captures).get(), hasLength(capturesBefore.length));
      expect(await db.select(db.actions).get(), hasLength(actionsBefore.length));
      final row = await tagRow('alice');
      expect(row.removedAt, _now);
      expect(row.color, '#ff8800');
    });

    test('does not stamp last_clarified_at', () async {
      await person('alice', 'Alice');
      await outcome('open', lastClarifiedAt: _now);
      await link('open', 'alice');
      final before = (await db.select(db.todos).getSingle()).lastClarifiedAt;

      await db.tagDao.removePerson('alice', now: _now);

      expect((await db.select(db.todos).getSingle()).lastClarifiedAt, before);
    });

    test('tombstones the links it ended', () async {
      await person('alice', 'Alice');
      await outcome('open');
      await outcome('done', doneAt: _now);
      await link('open', 'alice');
      await link('done', 'alice');
      await captureRow('fresh');
      await hint('fresh', 'alice');
      capture.clear();

      await db.tagDao.removePerson('alice', now: _now);

      final todoOps = {
        for (final op in capture.forCollection(todoTagsCollection))
          op.entityId: op.tombstone,
      };
      expect(todoOps[todoTagIdFor('open', 'alice')], isTrue);
      expect(todoOps.containsKey(todoTagIdFor('done', 'alice')), isFalse);

      final captureOps = capture.forCollection(captureTagsCollection);
      expect(captureOps, hasLength(1));
      expect(captureOps.single.entityId, captureTagIdFor('fresh', 'alice'));
      expect(captureOps.single.tombstone, isTrue);

      // The removal itself travels as an op.
      final tagOps = capture.forCollection(tagsCollection);
      expect(tagOps, hasLength(1));
      expect(tagOps.single.entityId, 'alice');
      expect(tagOps.single.tombstone, isFalse);
    });

    test('a Tag that is not a Person throws', () async {
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('label'),
        name: const Value('urgent'),
        type: const Value('context'),
        userId: const Value(_userId),
      ));
      await expectLater(
        db.tagDao.removePerson('label'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('a second removal writes nothing', () async {
      await person('alice', 'Alice');
      await db.tagDao.removePerson('alice', now: _now);
      capture.clear();

      await db.tagDao.removePerson('alice', now: _now);

      expect(capture.recorded, isEmpty);
    });

    test('removing a Person who shows again ends the wait again', () async {
      await person('alice', 'Alice');
      await db.tagDao.removePerson('alice', now: _now);

      // The wait comes back — a peer assigned the Person offline, or a done
      // Outcome was reopened — so the Person shows again.
      await outcome('open');
      await link('open', 'alice');
      await captureRow('fresh');
      await hint('fresh', 'alice');
      expect((await db.tagDao.watchTagsWithActiveCount('person').first)
          .map((e) => e.tag.id), contains('alice'));

      await db.tagDao.removePerson('alice', now: _now);

      expect(await todoTagsOf('open'), isEmpty,
          reason: 'the open wait ends again');
      expect(await captureTagsOf('fresh'), isEmpty,
          reason: 'the hint on an unclarified Capture goes again');
      expect((await db.tagDao.watchTagsWithActiveCount('person').first)
          .map((e) => e.tag.id), isNot(contains('alice')),
          reason: 'the Person is hidden again');
      expect((await tagRow('alice')).removedAt, _now,
          reason: 'the removal instant stays the first one');
    });

    test('an unknown Person writes nothing', () async {
      capture.clear();
      await db.tagDao.removePerson('nobody');
      expect(capture.recorded, isEmpty);
    });

    test('the same name brings the Person back with their record', () async {
      await person('alice', 'Alice', color: '#ff8800');
      await outcome('done', doneAt: _now);
      await link('done', 'alice');
      await db.tagDao.removePerson('alice', now: _now);

      final id = await db.tagDao.createPersonTag('Alice', _userId);

      expect(id, 'alice', reason: 'the same Person comes back, not a new one');
      final row = await tagRow('alice');
      expect(row.removedAt, isNull);
      expect(row.color, '#ff8800');
      expect(await todoTagsOf('done'), {'alice'},
          reason: 'the done Outcome still names them');
    });
  });


  group('picking a removed Person', () {
    test('a new link brings the Person back', () async {
      await person('alice', 'Alice', color: '#ff8800');
      await outcome('open');
      await db.tagDao.removePerson('alice', now: _now);
      expect((await tagRow('alice')).removedAt, isNotNull);
      capture.clear();

      await db.todoDao.setPersonTagsForTodo('open', {'alice'}, _userId);

      final row = await tagRow('alice');
      expect(row.removedAt, isNull,
          reason: 'the user picked them, so they are wanted again');
      expect(row.color, '#ff8800', reason: 'the same Person comes back');
      expect(await todoTagsOf('open'), {'alice'});

      // The restore travels to a peer as an op, like any other edit.
      final tagOps = capture.forCollection(tagsCollection);
      expect(tagOps, hasLength(1));
      expect(tagOps.single.entityId, 'alice');
      expect(tagOps.single.tombstone, isFalse);
      expect(tagOps.single.fields['removed_at'], isNull);
    });

    test('a link that was already there leaves the Person removed', () async {
      await person('alice', 'Alice');
      await outcome('open');
      await db.tagDao.removePerson('alice', now: _now);
      // The wait comes back: a peer assigned the Person offline, or the
      // Outcome was reopened. The picker lists them, ticked.
      await link('open', 'alice');
      expect((await tagRow('alice')).removedAt, isNotNull);
      capture.clear();

      // The user confirms the picker without touching the assignment.
      await db.todoDao.setPersonTagsForTodo('open', {'alice'}, _userId);

      expect((await tagRow('alice')).removedAt, isNotNull,
          reason: 'keeping an assignment is not picking the Person again');
      expect(await todoTagsOf('open'), {'alice'});
      expect(capture.forCollection(tagsCollection), isEmpty,
          reason: 'nothing about the Person changed, so nothing travels');
    });
  });


  group('merging and folding onto a removed Person', () {
    test('merging a live Person onto a removed one brings them back', () async {
      await person('alice', 'Alice');
      await person('alicia', 'Alicia');
      await db.tagDao.removePerson('alice', now: _now);

      await db.tagDao.merge('alicia', 'alice');

      final row = await tagRow('alice');
      expect(row.removedAt, isNull,
          reason: 'a merge says they are the same Person');
      expect(await db.select(db.tags).get(), hasLength(1));
    });

    test('merging a removed Person onto a removed one brings them back',
        () async {
      await person('alice', 'Alice');
      await person('alicia', 'Alicia');
      await db.tagDao.removePerson('alice', now: _now);
      await db.tagDao.removePerson('alicia', now: _now);

      await db.tagDao.merge('alicia', 'alice');

      final row = await tagRow('alice');
      expect(row.removedAt, isNull,
          reason: 'the user confirmed the merge, so this Person is wanted');
    });

    test('a fold of a removed and a live Alice leaves a live survivor', () async {
      await person('a-removed', 'Alice');
      await person('b-live', 'Alice');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('a-removed'),
        removedAt: Value(_now),
      ));

      await db.tagDao.foldDuplicateTags();

      final rows = await db.select(db.tags).get();
      expect(rows, hasLength(1));
      expect(rows.single.removedAt, isNull,
          reason: 'the survivor is MIN(id), and a live loser brings them back');
    });

    test('a fold of two removed Alices leaves them removed', () async {
      await person('a', 'Alice');
      await person('b', 'Alice');
      for (final id in ['a', 'b']) {
        await db.tagDao.upsertTag(TagsCompanion(
          id: Value(id),
          removedAt: Value(_now),
        ));
      }

      await db.tagDao.foldDuplicateTags();

      final rows = await db.select(db.tags).get();
      expect(rows, hasLength(1));
      expect(rows.single.removedAt, isNotNull);
    });
  });


  group('the lists that offer People', () {
    test('a removed Person is not offered', () async {
      await person('alice', 'Alice');
      await db.tagDao.removePerson('alice', now: _now);

      final people = await db.tagDao.watchPersonTags().first;
      expect(people.map((t) => t.id), isNot(contains('alice')));

      final withCount = await db.tagDao.watchTagsWithActiveCount('person').first;
      expect(withCount.map((e) => e.tag.id), isNot(contains('alice')));
    });

    test('a Person an open Outcome waits on is offered again', () async {
      await person('alice', 'Alice');
      await outcome('open');
      await link('open', 'alice');
      await db.tagDao.removePerson('alice', now: _now);
      expect((await db.tagDao.watchPersonTags().first).map((t) => t.id),
          isNot(contains('alice')),
          reason: 'the removal ended the open wait');

      // The wait comes back — a peer assigned the Person offline, or a done
      // Outcome was reopened. The Person shows again while something waits on
      // them.
      await link('open', 'alice');
      expect((await db.tagDao.watchPersonTags().first).map((t) => t.id),
          contains('alice'));
      final withCount = await db.tagDao.watchTagsWithActiveCount('person').first;
      expect(withCount.map((e) => e.tag.id), contains('alice'));
    });

    test('a Label is never hidden', () async {
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('urgent'),
        name: const Value('urgent'),
        type: const Value('context'),
        userId: const Value(_userId),
      ));
      final labels = await db.tagDao.watchByType('context').first;
      expect(labels.map((t) => t.id), contains('urgent'));
    });
  });

}
