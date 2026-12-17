/// Sublists across devices (issue #1305): a Sublist and an Outcome's
/// membership travel, and an Outcome holds only one.
///
/// A Sublist is a `Tag(type='sublist')` linked through `todo_tags`, so the
/// link travels like a Folder's. What is new is that the link is *exclusive*:
/// two devices assigning different Sublists to the same Outcome leave it with
/// two links, and the convergence pass has to leave it with one. The rule is
/// the Folder rule — the link with the greatest clock wins — so the later
/// assignment stands.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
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

  Future<String> fingerprint(List<SimDevice> devices) async {
    final parts = <String>[];
    for (final device in devices) {
      final depths = await device.database
          .customSelect('SELECT (SELECT COUNT(*) FROM op_log) AS ops, '
              '(SELECT COUNT(*) FROM outbox WHERE sent_at IS NULL) AS unsent')
          .getSingle();
      parts.add('${device.label}=${depths.read<int>('ops')}ops/'
          '${depths.read<int>('unsent')}unsent/'
          '${await canonicalReducedState(device.database)}');
    }
    return parts.join('|');
  }

  Future<void> settle(List<SimDevice> order, {int maxRounds = 12}) async {
    var before = await fingerprint(order);
    for (var round = 1; round <= maxRounds; round++) {
      for (final device in order) {
        await device.syncIfOnline();
      }
      final after = await fingerprint(order);
      if (after == before) return;
      before = after;
    }
    fail('sync did not reach a fixpoint in $maxRounds rounds over '
        '${order.map((device) => device.label).join(", ")}');
  }

  Future<List<List<Map<String, Object?>>>> rowsOnEach(
    List<SimDevice> devices,
    String table, {
    String orderBy = 'id',
  }) async =>
      [
        for (final device in devices)
          await domainRows(device.domain, table, orderBy: orderBy),
      ];

  Future<List<Map<String, Object?>>> expectConverged(
    List<SimDevice> devices,
    String table, {
    String orderBy = 'id',
  }) async {
    final perDevice = await rowsOnEach(devices, table, orderBy: orderBy);
    for (var index = 1; index < perDevice.length; index++) {
      expect(perDevice[index], perDevice.first,
          reason: '$table diverged between ${devices.first.label} and '
              '${devices[index].label}');
    }
    return perDevice.first;
  }

  Future<void> expectReducedStateAgrees(List<SimDevice> devices) async {
    final canonical = <String>[
      for (final device in devices) await canonicalReducedState(device.database),
    ];
    for (var index = 1; index < canonical.length; index++) {
      expect(canonical[index], canonical.first,
          reason: 'reduced state diverged between ${devices.first.label} and '
              '${devices[index].label}');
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

  Future<void> sublistOn(SimDevice device, String label, String name) async {
    await device.domain.tagDao.upsertTag(TagsCompanion(
      id: Value(_id(label)),
      name: Value(name),
      type: const Value('sublist'),
      userId: const Value(_userId),
    ));
  }

  group('a Sublist reaches the other device', () {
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

    test('the Sublist and its membership appear on the peer', () async {
      final outcome = await outcomeOn(a, 'sublist-outcome');
      await sublistOn(a, 'sublist-books', 'Books to read');
      await a.domain.tagDao
          .setSublistOfOutcome(outcome, _userId, _id('sublist-books'));

      await settle([a, b]);

      final tags = await expectConverged([a, b], 'tags');
      final books = tags.where((row) => row['name'] == 'Books to read').toList();
      expect(books, hasLength(1));
      expect(books.single['type'], 'sublist');

      final junctions = await expectConverged([a, b], 'todo_tags');
      expect(junctions.map((row) => row['todo_id']).toSet(), {outcome});
      expect(junctions.map((row) => row['tag_id']).toSet(), {_id('sublist-books')});

      await expectReducedStateAgrees([a, b]);
    });
  });

  group('one Sublist per Outcome across devices', () {
    late SimWorkspace workspace;
    late SimDevice a;
    late SimDevice b;
    late String outcome;
    late String books;
    late String trips;

    setUp(() async {
      workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      a = workspace.a;
      b = workspace.b;
      outcome = await outcomeOn(a, 'sublist-contested');
      books = _id('sublist-one');
      trips = _id('sublist-two');
      await a.domain.tagDao.upsertTag(TagsCompanion(
        id: Value(books),
        name: const Value('Books to read'),
        type: const Value('sublist'),
        userId: const Value(_userId),
      ));
      await a.domain.tagDao.upsertTag(TagsCompanion(
        id: Value(trips),
        name: const Value('Trips to take'),
        type: const Value('sublist'),
        userId: const Value(_userId),
      ));
      await workspace.syncAll();
      await settle([a, b]);
    });

    test('the later of two offline assignments stands', () async {
      b.goOffline();
      await a.domain.tagDao.setSublistOfOutcome(outcome, _userId, books);
      workspace.clock.advance(60000);
      await b.domain.tagDao.setSublistOfOutcome(outcome, _userId, trips);

      b.goOnline();
      await settle([a, b]);

      final links = await expectConverged([a, b], 'todo_tags');
      final held = links
          .where((row) =>
              row['todo_id'] == outcome &&
              (row['tag_id'] == books || row['tag_id'] == trips))
          .toList();
      expect(held, hasLength(1), reason: 'an Outcome holds one Sublist');
      expect(held.single['tag_id'], trips);
      await expectReducedStateAgrees([a, b]);
    });

    test('a further sync authors nothing', () async {
      b.goOffline();
      await a.domain.tagDao.setSublistOfOutcome(outcome, _userId, books);
      workspace.clock.advance(60000);
      await b.domain.tagDao.setSublistOfOutcome(outcome, _userId, trips);
      b.goOnline();
      await settle([a, b]);

      Future<int> opCount(SimDevice device) async => (await device.database
              .customSelect('SELECT COUNT(*) AS n FROM op_log')
              .getSingle())
          .read<int>('n');
      final before = [await opCount(a), await opCount(b)];
      await a.sync();
      await b.sync();
      expect([await opCount(a), await opCount(b)], before);
    });
  });

  group('one Sublist per Outcome across three devices', () {
    test('the later assignment stands when the older one arrives last',
        () async {
      final workspace = await SimWorkspace.create(deviceCount: 3);
      addTearDown(workspace.close);
      final a = workspace.a;
      final b = workspace.b;
      final c = workspace.devices[2];
      await workspace.syncAll();

      final outcome = await outcomeOn(a, 'sublist-order');
      final books = _id('sublist-order-books');
      final trips = _id('sublist-order-trips');
      await a.domain.tagDao.upsertTag(TagsCompanion(
        id: Value(books),
        name: const Value('Books to read'),
        type: const Value('sublist'),
        userId: const Value(_userId),
      ));
      await a.domain.tagDao.upsertTag(TagsCompanion(
        id: Value(trips),
        name: const Value('Trips to take'),
        type: const Value('sublist'),
        userId: const Value(_userId),
      ));
      await workspace.syncAll();
      await settle([a, b, c]);

      // Two devices assign the same Outcome while offline: the older one
      // first, the later one after. The later assignment syncs first, so the
      // repair only runs once the older one has arrived.
      b.goOffline();
      c.goOffline();
      await b.domain.tagDao.setSublistOfOutcome(outcome, _userId, books);
      workspace.clock.advance(60000);
      await c.domain.tagDao.setSublistOfOutcome(outcome, _userId, trips);

      c.goOnline();
      await settle([a, c]);
      b.goOnline();
      await settle([a, b, c]);

      final links = await expectConverged([a, b, c], 'todo_tags');
      final held = links
          .where((row) =>
              row['todo_id'] == outcome &&
              (row['tag_id'] == books || row['tag_id'] == trips))
          .toList();
      expect(held, hasLength(1), reason: 'an Outcome holds one Sublist');
      expect(held.single['tag_id'], trips,
          reason: 'the later assignment stands, whatever order the ops '
              'arrived in');
      await expectReducedStateAgrees([a, b, c]);
    });
  });

  group('a deleted Sublist', () {
    test('its Outcomes are in the default list on the peer', () async {
      final workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      final a = workspace.a;
      final b = workspace.b;
      await workspace.syncAll();

      final outcome = await outcomeOn(a, 'sublist-deleted');
      final books = _id('sublist-deleted-books');
      await a.domain.tagDao.upsertTag(TagsCompanion(
        id: Value(books),
        name: const Value('Books to read'),
        type: const Value('sublist'),
        userId: const Value(_userId),
      ));
      await a.domain.tagDao
          .setSublistOfOutcome(outcome, _userId, books);
      await workspace.syncAll();
      await settle([a, b]);

      await a.domain.tagDao.deleteTag(books);
      await settle([a, b]);

      final links = await domainRows(b.domain, 'todo_tags');
      expect(
        links.where((row) => row['todo_id'] == outcome),
        isEmpty,
        reason: 'the Outcome is back in the default list, not lost',
      );
      final outcomeRow = await domainRows(b.domain, 'todos');
      expect(outcomeRow.map((row) => row['id']), contains(outcome),
          reason: 'no data is lost');
      await expectConverged([a, b], 'todo_tags');
      await expectReducedStateAgrees([a, b]);
    });
  });
}
