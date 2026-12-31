/// Projects across devices (issue #1761): a Project and an Outcome's place in
/// it travel. The Project is one value on the Outcome, so two devices that
/// choose differently end with the later choice and never with both.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace;
import 'package:uuid/uuid.dart';

import '../test_helpers.dart';
import 'harness/reduced_state.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const String _userId = 'sim-user';

String _id(String label) =>
    const Uuid().v5(jeevesWorkspaceNamespace, 'sim/$label');

void main() {
  setUpAll(configureSqliteForTests);

  late SimWorkspace workspace;
  late SimDevice a;
  late SimDevice b;

  setUp(() async {
    workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    a = workspace.a;
    b = workspace.b;
    await workspace.syncAll();
  });

  Future<void> settle() async {
    for (var round = 0; round < 3; round++) {
      await a.syncIfOnline();
      await b.syncIfOnline();
    }
  }

  Future<String> outcomeOn(SimDevice device, String label) async {
    final id = _id(label);
    await device.domain.todoDao.insertOutcome(
      id: id,
      title: 'Outcome $label',
      userId: _userId,
      now: device.clock.asDateTime,
    );
    return id;
  }

  Future<String> newProjectOn(
      SimDevice device, String outcomeId, String name) async {
    final result = await device.domain.projectDao.putOutcomeInNewProject(
        outcomeId: outcomeId,
        name: name,
        userId: _userId,
        now: device.clock.asDateTime);
    return (result as Placed).change.madeProjectId!;
  }

  /// A Project row written whole, as a peer's op would assert it.
  Future<void> projectOn(SimDevice device, String id, String name,
      {String place = 'next'}) async {
    final domain = device.domain;
    final createdAt = device.clock.asDateTime;
    await domain.capturing(() async {
      await domain.into(domain.projects).insert(ProjectsCompanion(
            id: Value(id),
            userId: const Value(_userId),
            name: Value(name),
            projectPlace: Value(place),
            createdAt: Value(createdAt),
          ));
      domain.opCapture.write(collection: projectsCollection, entityId: id, fields: {
        'user_id': _userId,
        'name': name,
        'project_place': place,
        'created_at': encodeInstant(createdAt),
      });
    });
  }

  Future<List<Map<String, Object?>>> converged(String table) async {
    final onA = await domainRows(a.domain, table, orderBy: 'id');
    expect(await domainRows(b.domain, table, orderBy: 'id'), onA,
        reason: '$table diverged');
    expect(await canonicalReducedState(b.database),
        await canonicalReducedState(a.database));
    return onA;
  }

  Future<String?> projectIdOf(SimDevice device, String outcomeId) async =>
      (await device.domain.todoDao.getTodo(outcomeId))!.projectId;

  test('different Projects chosen while apart end as the later choice',
      () async {
    final outcome = await outcomeOn(a, 'contested');
    await projectOn(a, _id('house'), 'Move house');
    await projectOn(a, _id('concert'), 'Village concert');
    await settle();

    b.goOffline();
    await a.domain.projectDao.putOutcomeInProject(
        outcomeId: outcome, projectId: _id('house'));
    workspace.clock.advance(60000);
    await b.domain.projectDao.putOutcomeInProject(
        outcomeId: outcome, projectId: _id('concert'));
    b.goOnline();
    await settle();

    await converged('todos');
    expect(await projectIdOf(a, outcome), _id('concert'));
  });

  test('the same name made on both gives two Projects on both', () async {
    final first = await outcomeOn(a, 'first');
    final second = await outcomeOn(a, 'second');
    await settle();

    b.goOffline();
    final onA = await newProjectOn(a, first, 'Move house');
    final onB = await newProjectOn(b, second, 'Move house');
    b.goOnline();
    await settle();

    final rows = await converged('projects');
    expect([for (final r in rows) r['name']], ['Move house', 'Move house']);
    expect({for (final r in rows) r['id']}, {onA, onB});
    await converged('todos');
    expect(await projectIdOf(b, first), onA);
    expect(await projectIdOf(a, second), onB);
  });

  test('a rename and a put made apart both survive', () async {
    final outcome = await outcomeOn(a, 'late-joiner');
    await projectOn(a, _id('house'), 'Move house');
    await settle();

    b.goOffline();
    await a.domain.projectDao
        .renameProject(projectId: _id('house'), name: 'Move flat');
    workspace.clock.advance(60000);
    await b.domain.projectDao.putOutcomeInProject(
        outcomeId: outcome, projectId: _id('house'), now: b.clock.asDateTime);
    b.goOnline();
    await settle();

    final project = (await converged('projects')).single;
    expect(project['name'], 'Move flat');
    expect(project['last_used_at'], isNotNull);
    expect(await projectIdOf(a, outcome), _id('house'));
  });

  test('an Outcome that arrives before its Project shows it once it does',
      () async {
    final outcome = await outcomeOn(a, 'early');
    await a.domain.todoDao.upsertOutcome(
      id: outcome,
      createColumns: const TodosCompanion(),
      updateColumns: TodosCompanion(projectId: Value(_id('house'))),
    );
    await settle();

    expect(await projectIdOf(b, outcome), _id('house'));
    expect(await b.domain.projectDao.watchProject(_id('house')).first, isNull);

    await projectOn(a, _id('house'), 'Move house');
    await settle();

    final shown = await b.domain.projectDao.watchProjectOutcomes(_id('house')).first;
    expect([for (final t in shown.canStart) t.id], [outcome]);
    expect((await converged('projects')).single['name'], 'Move house');
  });

  test('a place a later story writes is stored and does not stop the pull',
      () async {
    await projectOn(a, _id('house'), 'Move house', place: 'done');
    final after = await outcomeOn(a, 'after');
    await settle();

    expect((await converged('projects')).single['project_place'], 'done');
    expect(await b.domain.todoDao.getTodo(after), isNotNull);
  });
}
