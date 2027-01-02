/// Projects in the domain store (issue #1761): the writes behind the Project
/// line and the picker, their Undo, and the reads the Project page shows.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'test-user';
final _created = DateTime.utc(2026, 12, 30, 9);
final _ts = DateTime.utc(2026, 12, 31, 9);
final _later = DateTime.utc(2026, 12, 31, 10);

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
    DateTime? updatedAt,
  }) =>
      db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value('Outcome $id'),
            userId: const Value(_userId),
            createdAt: Value(createdAt ?? _created),
            updatedAt: Value(updatedAt),
            lastClarifiedAt: Value(_created),
            intent: Value(intent),
            doneAt: Value(doneAt),
            projectId: Value(projectId),
          ));

  Future<void> project(String id, String name, {String place = 'next'}) =>
      db.into(db.projects).insert(ProjectsCompanion(
            id: Value(id),
            userId: const Value(_userId),
            name: Value(name),
            projectPlace: Value(place),
            createdAt: Value(_created),
          ));

  Future<Map<String, Object?>> row(String id) async => (await db
          .customSelect('SELECT * FROM todos WHERE id = ?',
              variables: [Variable<String>(id)])
          .getSingle())
      .data;

  Future<List<String>> tagLinks(String id) async => [
        for (final link in await (db.select(db.todoTags)
              ..where((t) => t.todoId.equals(id)))
            .get())
          link.tagId,
      ];

  Future<Project?> projectRow(String id) =>
      (db.select(db.projects)..where((p) => p.id.equals(id)))
          .getSingleOrNull();

  Future<ProjectPlacement> put(String outcomeId, String projectId,
      {DateTime? now}) async {
    final result = await db.projectDao.putOutcomeInProject(
        outcomeId: outcomeId, projectId: projectId, now: now ?? _ts);
    return (result as Placed).change;
  }

  test('getTodo returns the stored projectId', () async {
    await outcome('o-1', projectId: 'p-1');

    expect((await db.todoDao.getTodo('o-1'))!.projectId, 'p-1');
  });

  group('putOutcomeInProject', () {
    test('writes the Project and its last use, and nothing else', () async {
      await outcome('o-1');
      await project('p-1', 'Move house');
      await db.into(db.todoTags).insert(TodoTagsCompanion(
            id: const Value('tt-1'),
            todoId: const Value('o-1'),
            tagId: const Value('folder-1'),
            userId: const Value(_userId),
          ));
      final before = await row('o-1');

      final change = await put('o-1', 'p-1');

      expect(change.previousProjectId, isNull);
      expect(change.movedFromMaybe, isFalse);
      expect(change.madeProjectId, isNull);
      // last_clarified_at and updated_at included: this is not a stamp.
      expect(await row('o-1'), {...before, 'project_id': 'p-1'});
      expect(await tagLinks('o-1'), ['folder-1']);
      expect((await projectRow('p-1'))!.lastUsedAt, encodeInstant(_ts));
      expect(capture.forCollection(todosCollection).single.fields,
          {'project_id': 'p-1'});
      expect(capture.forCollection(projectsCollection).single.fields,
          {'last_used_at': encodeInstant(_ts)});
    });

    test('moves a Someday/Maybe Outcome to Next', () async {
      await outcome('o-1', intent: 'maybe');
      await project('p-1', 'Move house');

      final change = await put('o-1', 'p-1');

      expect(change.movedFromMaybe, isTrue);
      expect((await row('o-1'))['intent'], 'next');
      expect(capture.forCollection(todosCollection).single.fields,
          {'project_id': 'p-1', 'intent': 'next'});
    });

    test('leaves a trashed Outcome in Trash', () async {
      await outcome('o-1', intent: 'trash');
      await project('p-1', 'Move house');

      await put('o-1', 'p-1');

      expect((await row('o-1'))['intent'], 'trash');
    });

    test('moves from one Project to another', () async {
      await outcome('o-1', projectId: 'p-1');
      await project('p-1', 'Move house');
      await project('p-2', 'Village concert');

      final change = await put('o-1', 'p-2');

      expect(change.previousProjectId, 'p-1');
      expect((await row('o-1'))['project_id'], 'p-2');
    });

    test('writes nothing for the Project it is already in', () async {
      await outcome('o-1', projectId: 'p-1');
      await project('p-1', 'Move house');

      final result = await db.projectDao
          .putOutcomeInProject(outcomeId: 'o-1', projectId: 'p-1', now: _ts);

      expect(result, isA<PlacementUnchanged>());
      expect(capture.recorded, isEmpty);
      expect((await projectRow('p-1'))!.lastUsedAt, isNull);
    });

    test('says when the Outcome or the Project is gone', () async {
      await outcome('o-1');
      await project('p-1', 'Move house');

      expect(
        await db.projectDao
            .putOutcomeInProject(outcomeId: 'no', projectId: 'p-1'),
        isA<OutcomeGone>(),
      );
      expect(
        await db.projectDao
            .putOutcomeInProject(outcomeId: 'o-1', projectId: 'no'),
        isA<ProjectGone>(),
      );
      expect(capture.recorded, isEmpty);
    });
  });

  group('putOutcomeInNewProject', () {
    test('makes the Project with a trimmed name and puts the Outcome in it',
        () async {
      await outcome('o-1');

      final result = await db.projectDao.putOutcomeInNewProject(
          outcomeId: 'o-1', name: '  Move house ', userId: _userId, now: _ts);
      final change = (result as Placed).change;

      final made = (await projectRow(change.madeProjectId!))!;
      expect(made.name, 'Move house');
      expect(made.projectPlace, 'next');
      expect(made.lastUsedAt, encodeInstant(_ts));
      expect((await row('o-1'))['project_id'], made.id);
      expect(capture.forCollection(projectsCollection).single.fields, {
        'user_id': _userId,
        'name': 'Move house',
        'project_place': 'next',
        'last_used_at': encodeInstant(_ts),
        'created_at': encodeInstant(_ts),
      });
    });

    test('keeps two Projects of the same name', () async {
      await outcome('o-1');
      await project('p-1', 'Move house');

      await db.projectDao.putOutcomeInNewProject(
          outcomeId: 'o-1', name: 'Move house', userId: _userId);

      expect(await db.select(db.projects).get(), hasLength(2));
    });

    test('refuses a blank name and one of 101 characters', () async {
      await outcome('o-1');

      for (final name in ['   ', 'x' * 101]) {
        expect(
          await db.projectDao.putOutcomeInNewProject(
              outcomeId: 'o-1', name: name, userId: _userId),
          isA<NameRefused>(),
        );
      }
      expect(await db.select(db.projects).get(), isEmpty);
      expect(capture.recorded, isEmpty);

      expect(
        await db.projectDao.putOutcomeInNewProject(
            outcomeId: 'o-1', name: 'x' * 100, userId: _userId),
        isA<Placed>(),
      );
    });

    test('makes no Project when the Outcome is gone', () async {
      expect(
        await db.projectDao.putOutcomeInNewProject(
            outcomeId: 'no', name: 'Move house', userId: _userId),
        isA<OutcomeGone>(),
      );
      expect(await db.select(db.projects).get(), isEmpty);
    });
  });

  group('takeOutcomeOut', () {
    test('clears the Project and changes nothing else; the Project stays',
        () async {
      await outcome('o-1', intent: 'maybe', projectId: 'p-1');
      await project('p-1', 'Move house');
      await db.into(db.todoTags).insert(TodoTagsCompanion(
            id: const Value('tt-1'),
            todoId: const Value('o-1'),
            tagId: const Value('folder-1'),
            userId: const Value(_userId),
          ));
      final before = await row('o-1');

      final result = await db.projectDao.takeOutcomeOut(outcomeId: 'o-1');

      expect((result as Placed).change.previousProjectId, 'p-1');
      expect(await row('o-1'), {...before, 'project_id': null});
      expect(await tagLinks('o-1'), ['folder-1']);
      expect(await projectRow('p-1'), isNotNull);
      expect(capture.recorded.single.fields, {'project_id': null});
    });

    test('writes nothing for an Outcome with no Project', () async {
      await outcome('o-1');

      expect(await db.projectDao.takeOutcomeOut(outcomeId: 'o-1'),
          isA<PlacementUnchanged>());
      expect(await db.projectDao.takeOutcomeOut(outcomeId: 'no'),
          isA<OutcomeGone>());
      expect(capture.recorded, isEmpty);
    });
  });

  group('undoPlacement', () {
    test('puts back the earlier Project and Someday/Maybe', () async {
      await outcome('o-1', intent: 'maybe', projectId: 'p-1');
      await project('p-1', 'Move house');
      await project('p-2', 'Village concert');
      final before = await row('o-1');
      final change = await put('o-1', 'p-2');
      capture.clear();

      await db.projectDao.undoPlacement(change);

      expect(await row('o-1'), before);
      expect(capture.recorded.single.fields,
          {'project_id': 'p-1', 'intent': 'maybe'});
    });

    test('leaves a later change of Project alone', () async {
      await outcome('o-1', intent: 'maybe');
      await project('p-1', 'Move house');
      await project('p-2', 'Village concert');
      final change = await put('o-1', 'p-1');
      await put('o-1', 'p-2', now: _later);
      await db.todoDao.setIntent('o-1', Intent.trash);
      capture.clear();

      await db.projectDao.undoPlacement(change);

      expect((await row('o-1'))['project_id'], 'p-2');
      expect((await row('o-1'))['intent'], 'trash');
      expect(capture.recorded, isEmpty);
    });

    test('removes a Project this change made, if no Outcome is in it',
        () async {
      await outcome('o-1');
      final change = (await db.projectDao.putOutcomeInNewProject(
              outcomeId: 'o-1', name: 'Mvoe house', userId: _userId) as Placed)
          .change;
      capture.clear();

      await db.projectDao.undoPlacement(change);

      expect(await db.select(db.projects).get(), isEmpty);
      expect((await row('o-1'))['project_id'], isNull);
      expect(capture.forCollection(projectsCollection).single.tombstone, isTrue);
    });

    test('keeps a Project this change made once another Outcome is in it',
        () async {
      await outcome('o-1');
      await outcome('o-2');
      final change = (await db.projectDao.putOutcomeInNewProject(
              outcomeId: 'o-1', name: 'Move house', userId: _userId) as Placed)
          .change;
      await put('o-2', change.madeProjectId!);

      await db.projectDao.undoPlacement(change);

      expect(await db.select(db.projects).get(), hasLength(1));
      expect((await row('o-1'))['project_id'], isNull);
    });

    test('undoes a take-out', () async {
      await outcome('o-1', projectId: 'p-1');
      await project('p-1', 'Move house');
      final change = (await db.projectDao.takeOutcomeOut(outcomeId: 'o-1')
              as Placed)
          .change;

      await db.projectDao.undoPlacement(change);

      expect((await row('o-1'))['project_id'], 'p-1');
    });
  });

  group('renameProject', () {
    test('writes the trimmed name and updated_at', () async {
      await project('p-1', 'Move house');

      expect(
        await db.projectDao.renameProject(
            projectId: 'p-1', name: ' Move flat ', now: _ts),
        isTrue,
      );

      expect((await projectRow('p-1'))!.name, 'Move flat');
      expect(capture.recorded.single.fields,
          {'name': 'Move flat', 'updated_at': encodeInstant(_ts)});
    });

    test('refuses a bad name or a Project that is gone', () async {
      await project('p-1', 'Move house');

      for (final (id, name) in [
        ('p-1', ' '),
        ('p-1', 'x' * 101),
        ('no', 'Move flat'),
      ]) {
        expect(
          await db.projectDao.renameProject(projectId: id, name: name),
          isFalse,
        );
      }
      expect(capture.recorded, isEmpty);
    });
  });

  group('reads', () {
    test('watchProjectNames answers the new name after a rename', () async {
      await project('p-1', 'Move house');
      await project('p-2', 'Allotment');

      expect(await db.projectDao.watchProjectNames().first,
          {'p-1': 'Move house', 'p-2': 'Allotment'});

      await db.projectDao.renameProject(
          projectId: 'p-1', name: 'Move flat', now: _ts);

      expect(await db.projectDao.watchProjectNames().first,
          {'p-1': 'Move flat', 'p-2': 'Allotment'});
    });

    test('watchProjects orders by name without case, with open and done '
        'counts', () async {
      await project('p-2', 'village concert');
      await project('p-1', 'Zebra');
      await project('p-3', 'Allotment');
      await outcome('o-1', projectId: 'p-3');
      await outcome('o-2', projectId: 'p-3', doneAt: encodeInstant(_ts));
      await outcome('o-3', projectId: 'p-3', intent: 'trash');
      await outcome('o-4', projectId: 'p-3', intent: 'maybe');

      final projects = await db.projectDao.watchProjects().first;

      expect([for (final p in projects) p.project.name],
          ['Allotment', 'village concert', 'Zebra']);
      expect([for (final p in projects) p.openCount], [2, 0, 0]);
      // The done one is counted done; the trashed one in neither.
      expect([for (final p in projects) p.doneCount], [1, 0, 0]);
    });

    test('watchProjects counts both ways, and a trashed Outcome in neither',
        () async {
      await project('p-1', 'Move house');
      await project('p-2', 'Village concert');
      await project('p-3', 'Allotment');
      await project('p-4', 'Zebra');
      // Four open and fifteen done.
      for (var i = 0; i < 4; i++) {
        await outcome('open-$i', projectId: 'p-1');
      }
      for (var i = 0; i < 15; i++) {
        await outcome('done-$i',
            projectId: 'p-1', doneAt: encodeInstant(_ts));
      }
      // Only trashed ones: neither count.
      await outcome('trashed', projectId: 'p-2', intent: 'trash');
      // Done and trashed counts as trashed.
      await outcome('trashed-done',
          projectId: 'p-2', intent: 'trash', doneAt: encodeInstant(_ts));
      // p-3 has none. An Outcome whose Project is gone adds no row.
      await outcome('orphan', projectId: 'gone');

      final projects = await db.projectDao.watchProjects().first;

      expect([for (final p in projects) p.project.name],
          ['Allotment', 'Move house', 'Village concert', 'Zebra']);
      expect([for (final p in projects) (p.openCount, p.doneCount)],
          [(0, 0), (4, 15), (0, 0), (0, 0)]);
    });

    test('watchProjects emits the new counts when an Outcome is completed',
        () async {
      await project('p-1', 'Move house');
      await outcome('o-1', projectId: 'p-1');
      await outcome('o-2', projectId: 'p-1');

      final emissions = <(int, int)>[];
      final subscription = db.projectDao.watchProjects().listen((rows) =>
          emissions.add((rows.single.openCount, rows.single.doneCount)));
      addTearDown(subscription.cancel);
      await pumpEventQueue();

      await (db.update(db.todos)..where((t) => t.id.equals('o-1')))
          .write(TodosCompanion(doneAt: Value(encodeInstant(_ts))));
      await pumpEventQueue();

      expect(emissions, [(2, 0), (1, 1)]);
    });

    test('watchProjectOutcomes sorts Outcomes into the four groups', () async {
      await project('p-1', 'Move house');
      await outcome('can', projectId: 'p-1');
      await outcome('wait', projectId: 'p-1');
      await outcome('done-old',
          projectId: 'p-1', doneAt: '2026-12-01T09:00:00.000Z');
      await outcome('done-new',
          projectId: 'p-1', doneAt: '2026-12-08T09:00:00.000Z');
      await outcome('trash-old',
          projectId: 'p-1', intent: 'trash', updatedAt: _ts);
      // Done and trashed counts as trashed.
      await outcome('trash-new',
          projectId: 'p-1',
          intent: 'trash',
          doneAt: '2026-12-02T09:00:00.000Z');
      await (db.update(db.todos)..where((t) => t.id.equals('trash-new')))
          .write(TodosCompanion(lastClarifiedAt: Value(_later)));
      await (db.update(db.todos)..where((t) => t.id.equals('trash-old')))
          .write(TodosCompanion(lastClarifiedAt: Value(_ts)));
      await outcome('elsewhere');
      for (final (id, name) in [('t-2', 'Mr Glossop'), ('t-1', 'Aunt Dahlia')]) {
        await db.into(db.tags).insert(TagsCompanion(
            id: Value(id),
            name: Value(name),
            type: const Value('person'),
            userId: const Value(_userId)));
        await db.into(db.todoTags).insert(TodoTagsCompanion(
            id: Value('link-$id'),
            todoId: const Value('wait'),
            tagId: Value(id),
            userId: const Value(_userId)));
      }

      final outcomes =
          await db.projectDao.watchProjectOutcomes('p-1').first;

      expect([for (final t in outcomes.canStart) t.id], ['can']);
      expect([for (final w in outcomes.waiting) w.outcome.id], ['wait']);
      expect(outcomes.waiting.single.personNames,
          ['Aunt Dahlia', 'Mr Glossop']);
      expect([for (final t in outcomes.done) t.id], ['done-new', 'done-old']);
      expect([for (final t in outcomes.trashed) t.id],
          ['trash-new', 'trash-old']);
      expect(outcomes.canStart.single.projectId, 'p-1');
    });

    test('an unknown place reads as Next, and a missing Project as none',
        () async {
      await project('p-1', 'Move house', place: 'someplace-new');
      await outcome('o-1', projectId: 'gone');

      final listed = await db.projectDao.watchProjects().first;
      expect(listed.single.project.name, 'Move house');
      expect(await db.projectDao.watchProject('p-1').first, isNotNull);
      expect(await db.projectDao.watchProject('gone').first, isNull);
    });
  });
}
