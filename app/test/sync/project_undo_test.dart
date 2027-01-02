/// Undo of a change of Project, once another device has written since
/// (issue #1761). The later write may carry the very value Undo looks for, so
/// it is the write that Undo knows, not the value.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';

import '../test_helpers.dart';
import 'host/host_harness.dart';

const String _userId = 'local';

void main() {
  setUpAll(configureSqliteForTests);

  late HostDevice device;
  late String outcome;

  setUp(() async {
    device = HostDevice.open('a');
    addTearDown(device.close);
    await device.startHost();
    outcome = 'o-1';
    await device.domain.todoDao
        .insertOutcome(id: outcome, title: 'Pack', userId: _userId);
  });

  Future<String> newProject(String name) async {
    const other = 'o-other';
    await device.domain.todoDao
        .insertOutcome(id: '$other-$name', title: name, userId: _userId);
    final result = await device.domain.projectDao.putOutcomeInNewProject(
        outcomeId: '$other-$name', name: name, userId: _userId);
    return (result as Placed).change.madeProjectId!;
  }

  Future<(String?, String)> stored() async {
    final row = (await device.domain.todoDao.getTodo(outcome))!;
    return (row.projectId, row.intent);
  }

  /// A write another device made after everything here so far.
  Future<void> peerWrites(Map<String, Object?> fields) async {
    device.wall.advance();
    final clock = Hlc(device.wall.nowMs, 0, 'b' * 32);
    await device.host!.applyRemote('peer', [
      Change(
        collection: todosCollection,
        entityId: outcome,
        fields: {
          for (final entry in fields.entries)
            entry.key: ClockedValue(entry.value, clock),
        },
      ),
    ]);
  }

  Future<ProjectPlacement> put(String projectId) async {
    device.wall.advance();
    final result = await device.domain.projectDao
        .putOutcomeInProject(outcomeId: outcome, projectId: projectId);
    return (result as Placed).change;
  }

  Future<void> onMaybe() => device.domain.capturing(() async {
        final db = device.domain;
        await (db.update(db.todos)..where((t) => t.id.equals(outcome)))
            .write(const TodosCompanion(intent: Value('maybe')));
        db.opCapture.write(
            collection: todosCollection,
            entityId: outcome,
            fields: {'intent': 'maybe'});
      });

  test('with nothing written since, Undo puts both back', () async {
    final concert = await newProject('Village concert');
    final house = await newProject('Move house');
    await put(concert);
    await onMaybe();
    final change = await put(house);

    await device.domain.projectDao.undoPlacement(change);

    expect(await stored(), (concert, 'maybe'));
  });

  test('Undo leaves a later choice that returns to the same Project', () async {
    final concert = await newProject('Village concert');
    final house = await newProject('Move house');
    final allotment = await newProject('Allotment');
    await put(concert);
    final change = await put(house);

    await peerWrites({'project_id': allotment});
    await peerWrites({'project_id': house});
    await device.domain.projectDao.undoPlacement(change);

    expect(await stored(), (house, 'next'));
  });

  test('Undo leaves a later return to Next, and still puts the Project back',
      () async {
    final house = await newProject('Move house');
    await onMaybe();
    final change = await put(house);

    await peerWrites({'intent': 'maybe'});
    await peerWrites({'intent': 'next'});
    await device.domain.projectDao.undoPlacement(change);

    expect(await stored(), (null, 'next'));
  });

  test('Undo leaves a later Project, and still puts Someday/Maybe back',
      () async {
    final house = await newProject('Move house');
    final allotment = await newProject('Allotment');
    await onMaybe();
    final change = await put(house);

    await peerWrites({'project_id': allotment});
    await device.domain.projectDao.undoPlacement(change);

    expect(await stored(), (allotment, 'maybe'));
  });

  test('Undo of a take-out leaves a later take-out', () async {
    final house = await newProject('Move house');
    final allotment = await newProject('Allotment');
    await put(house);
    device.wall.advance();
    final result =
        await device.domain.projectDao.takeOutcomeOut(outcomeId: outcome);

    await peerWrites({'project_id': allotment});
    await peerWrites({'project_id': null});
    await device.domain.projectDao.undoPlacement((result as Placed).change);

    expect(await stored(), (null, 'next'));
  });

  group('a change of several Outcomes', () {
    const second = 'o-2';

    setUp(() async {
      await device.domain.todoDao
          .insertOutcome(id: second, title: 'Get quotes', userId: _userId);
    });

    Future<(String?, String)> storedSecond() async {
      final row = (await device.domain.todoDao.getTodo(second))!;
      return (row.projectId, row.intent);
    }

    test('Undo leaves a later choice that returns to the same Project',
        () async {
      final house = await newProject('Move house');
      final allotment = await newProject('Allotment');
      device.wall.advance();
      final change = await device.domain.projectDao
          .putOutcomesInProject([outcome, second], house);

      await peerWrites({'project_id': allotment});
      await peerWrites({'project_id': house});
      await device.domain.projectDao.undoBatchPlacement(change);

      expect(await stored(), (house, 'next'));
      expect(await storedSecond(), (null, 'next'));
    });

    test('in a new Project, Undo keeps it while a later choice is in it',
        () async {
      final allotment = await newProject('Allotment');
      device.wall.advance();
      final change = await device.domain.projectDao
          .putOutcomesInNewProject([outcome, second], 'Move house', _userId);
      final house = change.madeProjectId!;

      await peerWrites({'project_id': allotment});
      await peerWrites({'project_id': house});
      await device.domain.projectDao.undoBatchPlacement(change);

      expect(await stored(), (house, 'next'));
      expect(await storedSecond(), (null, 'next'));
      expect(await device.domain.projectDao.watchProject(house).first,
          isNotNull);
    });

    test('Undo of a take-out leaves a later take-out', () async {
      final house = await newProject('Move house');
      final allotment = await newProject('Allotment');
      await device.domain.projectDao
          .putOutcomesInProject([outcome, second], house);
      device.wall.advance();
      final change =
          await device.domain.projectDao.takeOutcomesOut([outcome, second]);

      await peerWrites({'project_id': allotment});
      await peerWrites({'project_id': null});
      await device.domain.projectDao.undoBatchPlacement(change);

      expect(await stored(), (null, 'next'));
      expect(await storedSecond(), (house, 'next'));
    });
  });
}
