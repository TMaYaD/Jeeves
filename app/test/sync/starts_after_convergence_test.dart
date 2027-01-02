/// Starts after links across devices (issue #1334): links made apart both stay,
/// and a loop made apart makes every device ignore the same newer link.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/starts_after_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/import/jeeves_export.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/ids.dart';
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

  /// Both devices hold a Project with the Outcomes `a` to `c`, and agree.
  Future<List<String>> seed() async {
    await projectOn(a, _id('house'), 'Move house');
    final ids = <String>[];
    for (final label in ['a', 'b', 'c']) {
      ids.add(await outcomeOn(a, label));
      await a.domain.projectDao
          .putOutcomeInProject(outcomeId: ids.last, projectId: _id('house'));
    }
    await settle();
    return ids;
  }

  /// Says "[later] starts after [earlier]" on [device], a minute after the
  /// last thing said on either.
  Future<StartsAfterChange> link(
      SimDevice device, String later, String earlier) async {
    workspace.clock.advance(60000);
    final result = await device.domain.startsAfterDao.changeLinks(
        outcomeId: later, add: [earlier], now: device.clock.asDateTime);
    return (result as LinksChanged).change;
  }

  Future<List<String>> pairs(GtdDatabase db) async => [
        for (final row in await db.select(db.outcomeStartsAfter).get())
          '${row.outcomeId}>${row.startsAfterOutcomeId}',
      ]..sort();

  Future<List<String>> ignoredOn(GtdDatabase db) async => [
        for (final ignored in (await db.projectDao
                .watchProjectOutcomes(_id('house'))
                .first)
            .ignored)
          '${ignored.link.outcomeId}>${ignored.link.startsAfterOutcomeId}',
      ];

  test('different links made apart both stay', () async {
    final [a1, b1, c1] = await seed();

    b.goOffline();
    await link(a, b1, a1);
    await link(b, c1, a1);
    b.goOnline();
    await settle();

    await converged('outcome_starts_after');
    expect(await pairs(a.domain), ['$b1>$a1', '$c1>$a1']..sort());
  });

  test('the same link made apart is one row', () async {
    final [a1, b1, _] = await seed();

    b.goOffline();
    await link(a, b1, a1);
    await link(b, b1, a1);
    b.goOnline();
    await settle();

    final rows = await converged('outcome_starts_after');
    expect(rows.single['id'], startsAfterIdFor(b1, a1));
  });

  test('a loop made apart ignores the same link on both, and "Very good" '
      'removes it for good', () async {
    final [a1, b1, _] = await seed();

    b.goOffline();
    await link(a, b1, a1);
    await link(b, a1, b1);
    b.goOnline();
    await settle();

    await converged('outcome_starts_after');
    expect(await ignoredOn(a.domain), ['$a1>$b1']);
    expect(await ignoredOn(b.domain), ['$a1>$b1']);

    // "Very good".
    workspace.clock.advance(60000);
    await a.domain.startsAfterDao.changeLinks(outcomeId: a1, remove: [b1]);
    await settle();
    expect(await pairs(b.domain), ['$b1>$a1']);

    // Removing the older link leaves nothing to bring back.
    workspace.clock.advance(60000);
    await b.domain.startsAfterDao.changeLinks(outcomeId: b1, remove: [a1]);
    await settle();

    await converged('outcome_starts_after');
    expect(await pairs(a.domain), isEmpty);
  });

  test('Undo of a removal brings the link back on both', () async {
    final [a1, b1, _] = await seed();
    await link(a, b1, a1);
    await settle();
    workspace.clock.advance(60000);
    final removed = (await a.domain.startsAfterDao
        .changeLinks(outcomeId: b1, remove: [a1]) as LinksChanged)
        .change;
    await settle();
    expect(await pairs(b.domain), isEmpty);

    workspace.clock.advance(60000);
    await a.domain.startsAfterDao.undoChange(removed);
    await settle();

    await converged('outcome_starts_after');
    expect(await pairs(b.domain), ['$b1>$a1']);
  });

  test('a move made on one device cuts the links on both', () async {
    final [a1, b1, c1] = await seed();
    await link(a, b1, a1);
    await link(a, c1, b1);
    await settle();

    workspace.clock.advance(60000);
    await b.domain.projectDao.takeOutcomeOut(outcomeId: b1);
    await settle();

    await converged('outcome_starts_after');
    expect(await pairs(a.domain), isEmpty);
  });

  test('a link to a trashed Outcome survives sync, export and import',
      () async {
    final [a1, b1, _] = await seed();
    await link(a, b1, a1);
    await a.domain.todoDao.setIntent(a1, Intent.trash);
    await settle();

    await converged('outcome_starts_after');
    expect(await pairs(b.domain), ['$b1>$a1']);

    final json = encodeJeevesExportJson(
        await buildJeevesExport(db: b.domain, userId: _userId));
    final restored = GtdDatabase(NativeDatabase.memory());
    addTearDown(restored.close);
    await importJeevesExport(content: json, userId: _userId, db: restored);

    expect(await pairs(restored), ['$b1>$a1']);
  });
}
