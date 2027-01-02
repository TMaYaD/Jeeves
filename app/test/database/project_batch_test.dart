/// Several Outcomes into a Project at once (issue #1775): the batch writes, the
/// one Undo that puts them all back, and the reads behind the sheet and the
/// "Add Outcomes" page.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'test-user';
final _created = DateTime.utc(2026, 12, 30, 9);
final _ts = DateTime.utc(2026, 12, 31, 9);

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() async => db.close());

  Future<void> outcome(
    String id, {
    String intent = 'next',
    String? doneAt,
    String? projectId,
    DateTime? createdAt,
  }) =>
      db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value('Outcome $id'),
            userId: const Value(_userId),
            createdAt: Value(createdAt ?? _created),
            lastClarifiedAt: Value(_created),
            intent: Value(intent),
            doneAt: Value(doneAt),
            projectId: Value(projectId),
          ));

  Future<void> project(String id, String name) =>
      db.into(db.projects).insert(ProjectsCompanion(
            id: Value(id),
            userId: const Value(_userId),
            name: Value(name),
            projectPlace: const Value('next'),
            createdAt: Value(_created),
          ));

  Future<Map<String, Object?>> row(String id) async => (await db
          .customSelect('SELECT * FROM todos WHERE id = ?',
              variables: [Variable<String>(id)])
          .getSingle())
      .data;

  Future<Object?> projectOf(String id) async => (await row(id))['project_id'];

  Future<List<Project>> allProjects() => db.select(db.projects).get();

  Future<Project> projectRow(String id) =>
      (db.select(db.projects)..where((p) => p.id.equals(id))).getSingle();

  /// Fails any later write of Outcome [id], to show the batch is one change.
  Future<void> failWritesOf(String id) => db.customStatement(
      'CREATE TRIGGER fail_write BEFORE UPDATE ON todos '
      "WHEN NEW.id = '$id' BEGIN SELECT RAISE(ABORT, 'no'); END");

  /// Two Outcomes from two Projects and one with none.
  Future<void> mixed() async {
    await project('p-1', 'Move house');
    await project('p-2', 'Village concert');
    await project('p-3', 'Allotment');
    await outcome('o-1', projectId: 'p-1');
    await outcome('o-2', projectId: 'p-2');
    await outcome('o-3');
  }

  group('putOutcomesInProject', () {
    test('puts Outcomes from two Projects and from none in one', () async {
      await mixed();

      final change = await db.projectDao
          .putOutcomesInProject(['o-1', 'o-2', 'o-3'], 'p-3', now: _ts);

      expect(change.status, BatchPlacementStatus.written);
      expect(change.projectId, 'p-3');
      expect(change.outcomeCount, 3);
      expect(change.madeProjectId, isNull);
      expect([for (final c in change.changes) c.previousProjectId],
          ['p-1', 'p-2', null]);
      for (final id in ['o-1', 'o-2', 'o-3']) {
        expect(await projectOf(id), 'p-3');
      }
      expect((await projectRow('p-3')).lastUsedAt, encodeInstant(_ts));
      expect(capture.forCollection(projectsCollection), hasLength(1));
      expect(capture.forCollection(todosCollection), hasLength(3));
    });

    test('skips done, trashed and deleted Outcomes', () async {
      await project('p-1', 'Move house');
      await outcome('done', doneAt: encodeInstant(_ts));
      await outcome('trash', intent: 'trash');
      await outcome('open');

      final change = await db.projectDao
          .putOutcomesInProject(['done', 'trash', 'gone', 'open'], 'p-1');

      expect(change.outcomeCount, 1);
      expect(change.changes.single.outcomeId, 'open');
      expect(await projectOf('done'), isNull);
      expect(await projectOf('trash'), isNull);
    });

    test('counts one already there and does not write it', () async {
      await project('p-1', 'Move house');
      await outcome('o-1', projectId: 'p-1');
      await outcome('o-2');

      final change =
          await db.projectDao.putOutcomesInProject(['o-1', 'o-2'], 'p-1');

      expect(change.outcomeCount, 2);
      expect([for (final c in change.changes) c.outcomeId], ['o-2']);
      expect(capture.forCollection(todosCollection).single.entityId, 'o-2');
    });

    test('writes nothing when every one is already there', () async {
      await project('p-1', 'Move house');
      await outcome('o-1', projectId: 'p-1');

      final change = await db.projectDao.putOutcomesInProject(['o-1'], 'p-1');

      expect(change.status, BatchPlacementStatus.nothingToWrite);
      expect(change.outcomeCount, 1);
      expect(capture.recorded, isEmpty);
      expect((await projectRow('p-1')).lastUsedAt, isNull);
    });

    test('says when the Project has gone', () async {
      await outcome('o-1');

      final change = await db.projectDao.putOutcomesInProject(['o-1'], 'no');

      expect(change.status, BatchPlacementStatus.projectGone);
      expect(capture.recorded, isEmpty);
      expect(await projectOf('o-1'), isNull);
    });

    test('moves Someday/Maybe to Next, and Undo returns it', () async {
      await project('p-1', 'Move house');
      await outcome('o-1', intent: 'maybe');
      await outcome('o-2');
      final before = await row('o-1');

      final change =
          await db.projectDao.putOutcomesInProject(['o-1', 'o-2'], 'p-1');

      expect([for (final c in change.changes) c.movedFromMaybe], [true, false]);
      expect((await row('o-1'))['intent'], 'next');

      await db.projectDao.undoBatchPlacement(change);

      expect(await row('o-1'), before);
    });

    test('writes nothing when a later Outcome fails', () async {
      await mixed();
      await failWritesOf('o-2');

      await expectLater(
          db.projectDao.putOutcomesInProject(['o-1', 'o-2', 'o-3'], 'p-3'),
          throwsA(anything));

      expect(await projectOf('o-1'), 'p-1');
      expect((await projectRow('p-3')).lastUsedAt, isNull);
      expect(capture.recorded, isEmpty);
    });
  });

  group('putOutcomesInNewProject', () {
    test('makes one Project and puts each Outcome in it', () async {
      await mixed();

      final change = await db.projectDao.putOutcomesInNewProject(
          ['o-1', 'o-3'], '  Garden party ', _userId,
          now: _ts);

      expect(change.status, BatchPlacementStatus.written);
      expect(change.outcomeCount, 2);
      final made = await projectRow(change.madeProjectId!);
      expect(made.name, 'Garden party');
      expect(made.lastUsedAt, encodeInstant(_ts));
      expect(change.projectId, made.id);
      expect(await projectOf('o-1'), made.id);
      expect(await projectOf('o-3'), made.id);
      expect(capture.forCollection(projectsCollection), hasLength(1));
    });

    test('makes no Project when no chosen Outcome is still open', () async {
      await outcome('done', doneAt: encodeInstant(_ts));

      final change = await db.projectDao
          .putOutcomesInNewProject(['done', 'gone'], 'Garden party', _userId);

      expect(change.status, BatchPlacementStatus.nothingToWrite);
      expect(await allProjects(), isEmpty);
      expect(capture.recorded, isEmpty);
    });

    test('refuses a blank name', () async {
      await outcome('o-1');

      final change = await db.projectDao
          .putOutcomesInNewProject(['o-1'], '   ', _userId);

      expect(change.status, BatchPlacementStatus.nameRefused);
      expect(await allProjects(), isEmpty);
    });

    test('Undo removes the made Project', () async {
      await outcome('o-1');
      await outcome('o-2');
      final change = await db.projectDao
          .putOutcomesInNewProject(['o-1', 'o-2'], 'Garden party', _userId);
      capture.clear();

      await db.projectDao.undoBatchPlacement(change);

      expect(await allProjects(), isEmpty);
      expect(await projectOf('o-1'), isNull);
      expect(await projectOf('o-2'), isNull);
      expect(capture.forCollection(projectsCollection).single.tombstone, isTrue);
    });

    test('Undo keeps a made Project that another Outcome has joined', () async {
      await outcome('o-1');
      await outcome('o-2');
      final change = await db.projectDao
          .putOutcomesInNewProject(['o-1'], 'Garden party', _userId);
      await db.projectDao
          .putOutcomesInProject(['o-2'], change.madeProjectId!);

      await db.projectDao.undoBatchPlacement(change);

      expect(await allProjects(), hasLength(1));
      expect(await projectOf('o-1'), isNull);
    });
  });

  group('takeOutcomesOut', () {
    test('clears only the Project, and Undo restores the whole rows', () async {
      await mixed();
      await db.into(db.todoTags).insert(TodoTagsCompanion(
            id: const Value('tt-1'),
            todoId: const Value('o-1'),
            tagId: const Value('folder-1'),
            userId: const Value(_userId),
          ));
      final before = [await row('o-1'), await row('o-2')];
      Future<List<Object>> links() async =>
          [for (final l in await db.select(db.todoTags).get()) l.toJson()];
      final linksBefore = await links();

      final change =
          await db.projectDao.takeOutcomesOut(['o-1', 'o-2', 'o-3']);

      expect(change.status, BatchPlacementStatus.written);
      expect(change.projectId, isNull);
      expect(change.outcomeCount, 2);
      expect([await row('o-1'), await row('o-2')], [
        {...before[0], 'project_id': null},
        {...before[1], 'project_id': null},
      ]);
      expect(await links(), linksBefore);
      expect(await allProjects(), hasLength(3));

      await db.projectDao.undoBatchPlacement(change);

      expect([await row('o-1'), await row('o-2')], before);
      expect(await links(), linksBefore);
    });

    test('leaves alone a Project that has not arrived here', () async {
      await outcome('o-1', projectId: 'not-yet-synced');

      final change = await db.projectDao.takeOutcomesOut(['o-1']);

      expect(change.status, BatchPlacementStatus.nothingToWrite);
      expect(await projectOf('o-1'), 'not-yet-synced');
    });
  });

  group('undoBatchPlacement', () {
    test('leaves an Outcome moved since and restores the rest', () async {
      await mixed();
      final change = await db.projectDao
          .putOutcomesInProject(['o-1', 'o-2', 'o-3'], 'p-3');
      await db.projectDao.putOutcomesInProject(['o-2'], 'p-1');

      await db.projectDao.undoBatchPlacement(change);

      expect(await projectOf('o-1'), 'p-1');
      expect(await projectOf('o-2'), 'p-1');
      expect(await projectOf('o-3'), isNull);
    });

    test('restores none when a later Outcome fails', () async {
      await mixed();
      final change = await db.projectDao
          .putOutcomesInProject(['o-1', 'o-2', 'o-3'], 'p-3');
      await failWritesOf('o-2');
      capture.clear();

      await expectLater(
          db.projectDao.undoBatchPlacement(change), throwsA(anything));

      for (final id in ['o-1', 'o-2', 'o-3']) {
        expect(await projectOf(id), 'p-3');
      }
      expect(capture.recorded, isEmpty);
    });
  });

  Future<void> person(String outcomeId, String tagId, String name) async {
    await db.into(db.tags).insert(TagsCompanion(
        id: Value(tagId),
        name: Value(name),
        type: const Value('person'),
        userId: const Value(_userId)));
    await db.into(db.todoTags).insert(TodoTagsCompanion(
        id: Value('link-$tagId'),
        todoId: Value(outcomeId),
        tagId: Value(tagId),
        userId: const Value(_userId)));
  }

  group('outcomesForPlacement', () {
    test('gives the open ones in the order asked for', () async {
      await mixed();
      await outcome('done', doneAt: encodeInstant(_ts));

      final chosen = await db.projectDao
          .outcomesForPlacement(['o-3', 'done', 'gone', 'o-1']);

      expect(chosen, [
        (id: 'o-3', title: 'Outcome o-3', projectId: null),
        (id: 'o-1', title: 'Outcome o-1', projectId: 'p-1'),
      ]);
    });
  });

  group('watchOutcomesToAdd', () {
    test('lists every open Outcome outside the Project, oldest first',
        () async {
      await project('p-1', 'Move house');
      await project('p-2', 'Village concert');
      await outcome('b', createdAt: _ts);
      await outcome('z', projectId: 'p-2');
      await outcome('a', intent: 'maybe');
      await outcome('here', projectId: 'p-1');
      await outcome('done', doneAt: encodeInstant(_ts));
      await outcome('trash', intent: 'trash');
      await outcome('lost', projectId: 'not-yet-synced');

      final list = await db.projectDao.watchOutcomesToAdd('p-1').first;

      expect([for (final o in list) o.outcome.id], ['a', 'lost', 'z', 'b']);
      expect([for (final o in list) o.projectName],
          [null, null, 'Village concert', null]);
    });

    test('names each Person once, on one entry', () async {
      await project('p-1', 'Move house');
      await outcome('o-1');
      await person('o-1', 't-2', 'Mr Glossop');
      await person('o-1', 't-1', 'Aunt Dahlia');

      final list = await db.projectDao.watchOutcomesToAdd('p-1').first;

      expect(list.single.personNames, ['Aunt Dahlia', 'Mr Glossop']);
    });

    test('says a Project rename', () async {
      await project('p-1', 'Move house');
      await project('p-2', 'Village concert');
      await outcome('o-1', projectId: 'p-2');

      final names = db.projectDao
          .watchOutcomesToAdd('p-1')
          .map((list) => list.single.projectName);
      final seen = expectLater(
          names, emitsThrough('Summer concert'));
      await db.projectDao
          .renameProject(projectId: 'p-2', name: 'Summer concert');

      await seen;
    });
  });
}
