/// An entity deleted on one device and edited on another ends up the same on
/// both (issue #1584).
///
/// The edit is newer than the deletion, so merge state holds a deletion and one
/// live field. That field cannot rebuild a row, so no device may keep one: the
/// device that made the edit must remove the row it still holds.
///
/// The acts run through the **real DAOs** on two simulated devices: A deletes,
/// and B, offline and not yet knowing, edits afterwards.
///
/// It also covers a fully deleted ID that shares its pair with a live one
/// (#1689): the live row stays.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/domain_rebuild.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace;
import 'package:uuid/uuid.dart';

import '../test_helpers.dart';
import 'harness/reduced_state.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';
import 'host/host_harness.dart';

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

  Future<List<Object?>> idsOn(SimDevice device, String table) async =>
      [for (final row in await domainRows(device.domain, table)) row['id']];

  Future<void> expectSameEverywhere(
      SimDevice a, SimDevice b, String table) async {
    expect(await domainRows(b.domain, table), await domainRows(a.domain, table),
        reason: 'the two devices hold different $table rows');
    expect(await canonicalReducedState(b.database),
        await canonicalReducedState(a.database),
        reason: 'reduced state diverged between A and B');
  }

  for (final bFirst in [false, true]) {
    final order = bFirst ? 'B syncs first' : 'A syncs first';

    test('an Outcome deleted on A and edited on B is gone from both ($order)',
        () async {
      final workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      final a = workspace.a;
      final b = workspace.b;
      final clock = workspace.clock;

      final outcome = _id('deleted-then-edited');
      await a.domain.todoDao.insertOutcome(
        id: outcome,
        title: 'Deleted then edited',
        notes: 'old notes',
        userId: _userId,
        now: clock.asDateTime,
      );
      await workspace.syncAll();
      expect(await idsOn(b, 'todos'), [outcome]);

      b.goOffline();
      clock.advance(1000);
      await a.domain.todoDao.deleteOutcome(outcome);
      clock.advance(60000);
      await b.domain.todoDao.updateFields(outcome,
          notes: 'written after the deletion', now: clock.asDateTime);

      b.goOnline();
      await settle(bFirst ? [b, a] : [a, b]);

      expect(await idsOn(a, 'todos'), isEmpty);
      expect(await idsOn(b, 'todos'), isEmpty);
      await expectSameEverywhere(a, b, 'todos');
    });

    test('an Action removed on A and reworded on B is gone from both ($order)',
        () async {
      final workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      final a = workspace.a;
      final b = workspace.b;
      final clock = workspace.clock;

      final outcome = _id('keeps-its-outcome');
      await a.domain.todoDao.insertOutcome(
        id: outcome,
        title: 'Still here',
        userId: _userId,
        now: clock.asDateTime,
      );
      await a.domain.actionDao
          .addPlannedAction(outcome, 'old wording', now: clock.asDateTime);
      await workspace.syncAll();
      final action = (await idsOn(b, 'actions')).single! as String;

      b.goOffline();
      clock.advance(1000);
      await a.domain.actionDao
          .removePlannedAction(action, now: clock.asDateTime);
      clock.advance(60000);
      await b.domain.actionDao
          .editAction(action, text: 'new wording', now: clock.asDateTime);

      b.goOnline();
      await settle(bFirst ? [b, a] : [a, b]);

      expect(await idsOn(a, 'actions'), isEmpty);
      expect(await idsOn(b, 'actions'), isEmpty);
      await expectSameEverywhere(a, b, 'actions');
    });
  }

  test('an Outcome created again after its deletion is on both', () async {
    final workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    final a = workspace.a;
    final b = workspace.b;
    final clock = workspace.clock;

    final outcome = _id('created-again');
    Future<void> create(String title) => a.domain.todoDao.insertOutcome(
          id: outcome,
          title: title,
          userId: _userId,
          now: clock.asDateTime,
        );
    await create('First life');
    await workspace.syncAll();
    clock.advance(1000);
    await a.domain.todoDao.deleteOutcome(outcome);
    await workspace.syncAll();
    expect(await idsOn(b, 'todos'), isEmpty);

    clock.advance(1000);
    await create('Second life');
    await workspace.syncAll();

    expect(await idsOn(b, 'todos'), [outcome]);
    await expectSameEverywhere(a, b, 'todos');
  });

  test('a late edit to a retired Plan entry keeps the live one on its pair',
      () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final session = _id('session');
    final outcome = _id('planned');
    final retired = _id('retired-plan-entry');
    final live = _id('live-plan-entry');
    Map<String, ClockedValue> fields(Map<String, Object?> values) {
      final clock = host.mintClock();
      return {
        for (final MapEntry(:key, :value) in values.entries)
          key: ClockedValue(value, clock),
      };
    }

    Future<void> apply(Change change) => host.applyRemote('peer', [change]);

    await apply(Change(
      collection: 'focus_session_tasks',
      entityId: retired,
      tombstone: host.mintClock(),
    ));
    await apply(Change(
      collection: 'focus_session_tasks',
      entityId: live,
      fields: fields({
        'focus_session_id': session,
        'task_id': outcome,
        'position': 0,
        'user_id': _userId,
      }),
    ));
    final before = await domainRows(device.domain, 'focus_session_tasks');
    expect(before.single['id'], live);

    await apply(Change(
      collection: 'focus_session_tasks',
      entityId: retired,
      fields: fields({'focus_session_id': session, 'task_id': outcome}),
    ));

    expect(await domainRows(device.domain, 'focus_session_tasks'), before);
  });

  for (final (collection, pair) in [
    (
      'focus_session_tasks',
      {
        'focus_session_id': _id('session'),
        'task_id': _id('planned'),
        'position': 0,
        'user_id': _userId,
      },
    ),
    (
      'todo_tags',
      {
        'todo_id': _id('tagged'),
        'tag_id': _id('tag'),
        'user_id': _userId,
      },
    ),
  ]) {
    test('a fully deleted ID keeps the live row on its pair ($collection)',
        () async {
      final device = HostDevice.open('a');
      addTearDown(device.close);
      final host = await device.startHost();
      final retired = _id('retired-$collection');
      final live = _id('live-$collection');
      Future<void> write(String entityId) {
        final clock = host.mintClock();
        return host.applyRemote('peer', [
          Change(
            collection: collection,
            entityId: entityId,
            fields: {
              for (final MapEntry(:key, :value) in pair.entries)
                key: ClockedValue(value, clock),
            },
          ),
        ]);
      }

      Future<void> delete(String entityId) => host.applyRemote('peer', [
            Change(
              collection: collection,
              entityId: entityId,
              tombstone: host.mintClock(),
            ),
          ]);

      await write(retired);
      await write(live);
      final before = await domainRows(device.domain, collection);
      expect(before.single['id'], live);

      await delete(retired);
      expect(await domainRows(device.domain, collection), before);

      await delete(live);
      expect(await domainRows(device.domain, collection), isEmpty);
    });
  }

  test('a cleared snooze keeps its row when a later write cannot rebuild it',
      () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final setting = _id('snooze-setting');
    Change change(Map<String, Object?> values, {bool deletes = false}) {
      final clock = host.mintClock();
      return Change(
        collection: 'user_preferences',
        entityId: setting,
        tombstone: deletes ? clock : null,
        fields: {
          for (final MapEntry(:key, :value) in values.entries)
            key: ClockedValue(value, clock),
        },
      );
    }

    Future<void> apply(Change change) => host.applyRemote('peer', [change]);
    const identity = {
      'user_id': _userId,
      'key': 'planning_snoozed_until',
      'updated_at': '2026-01-01T00:00:00Z',
    };

    await apply(change({...identity, 'value': '"2026-01-02T00:00:00Z"'}));
    await apply(change(identity, deletes: true));
    final refused = await host.applyRemote('peer', [
      change({
        'key': 'planning_snoozed_until',
        'value': '"2026-01-03T00:00:00Z"',
      }),
    ]);
    expect(refused, isEmpty);

    final rows = await domainRows(device.domain, 'user_preferences');
    expect(rows.single['value'], isNull);
  });

  Change preference(
    SyncHostService host,
    String entityId,
    Map<String, Object?> values, {
    bool deletes = false,
  }) {
    final clock = host.mintClock();
    return Change(
      collection: 'user_preferences',
      entityId: entityId,
      tombstone: deletes ? clock : null,
      fields: {
        for (final MapEntry(:key, :value) in values.entries)
          key: ClockedValue(value, clock),
      },
    );
  }

  Map<String, Object?> preferenceFields(String key, String value) => {
        'user_id': _userId,
        'key': key,
        'value': value,
        'updated_at': '2026-01-01T00:00:00Z',
      };

  test('a late edit to a retired snooze ID keeps the live snooze on its pair',
      () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final retired = _id('retired-snooze');
    const key = 'planning_snoozed_until';
    Future<void> apply(Change change) => host.applyRemote('peer', [change]);

    await apply(preference(
        host, retired, preferenceFields(key, '"2026-01-02T00:00:00Z"')));
    await apply(preference(host, retired, {'user_id': _userId, 'key': key},
        deletes: true));
    await apply(preference(host, _id('live-snooze'),
        preferenceFields(key, '"2026-01-03T00:00:00Z"')));
    final before = await domainRows(device.domain, 'user_preferences');
    expect(before.single['id'], _id('live-snooze'));

    await apply(preference(host, retired, {'key': key}));

    expect(await domainRows(device.domain, 'user_preferences'), before);
  });

  test('a fully deleted snooze ID keeps the live snooze on its pair', () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final retired = _id('retired-snooze');
    const key = 'planning_snoozed_until';
    Future<void> apply(Change change) => host.applyRemote('peer', [change]);

    await apply(preference(
        host, retired, preferenceFields(key, '"2026-01-02T00:00:00Z"')));
    await apply(preference(host, _id('live-snooze'),
        preferenceFields(key, '"2026-01-03T00:00:00Z"')));
    final before = await domainRows(device.domain, 'user_preferences');
    expect(before.single['id'], _id('live-snooze'));

    await apply(preference(host, retired, {'user_id': _userId, 'key': key},
        deletes: true));

    expect(await domainRows(device.domain, 'user_preferences'), before);
  });

  for (final lateEdit in [true, false]) {
    final edited = lateEdit ? 'edited late' : 'fully deleted';

    test(
        'a rebuild keeps a live row on the pair that has not merged yet '
        '(retired ID $edited)', () async {
      final device = HostDevice.open('a');
      addTearDown(device.close);
      final host = await device.startHost();
      final retired = _id('retired-setting');
      const key = 'theme';
      Future<void> apply(Change change) => host.applyRemote('peer', [change]);

      await apply(preference(host, retired, preferenceFields(key, '"light"')));
      await apply(preference(host, retired, const {}, deletes: true));
      if (lateEdit) await apply(preference(host, retired, {'key': key}));
      // With no host attached the successor stays in the outbox.
      device.capture.detach();
      await device.domain.userPreferencesDao.set(_userId, key, '"dark"');
      final before = await domainRows(device.domain, 'user_preferences');
      expect(before, hasLength(1));

      await rebuildDomainFromOpLog(sync: device.sync, domain: device.domain);

      expect(await domainRows(device.domain, 'user_preferences'), before);
    });
  }

  test('a row is left alone when fields are missing and nothing was deleted',
      () async {
    final device = HostDevice.open('a');
    addTearDown(device.close);
    final host = await device.startHost();
    final outcome = _id('partly-arrived');
    await device.domain.uncapturedTransaction(() async {
      await device.domain.into(device.domain.todos).insert(TodosCompanion(
            id: Value(outcome),
            title: const Value('Held'),
            userId: const Value(_userId),
            createdAt: Value(DateTime.utc(2026)),
          ));
    });
    final before = await domainRows(device.domain, 'todos');

    await host.applyRemote('peer', [
      Change(
        collection: 'todos',
        entityId: outcome,
        fields: {'notes': ClockedValue('only the notes', host.mintClock())},
      ),
    ]);

    expect(await domainRows(device.domain, 'todos'), before);
  });
}
