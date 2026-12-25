/// A peer's change to an entity that has a local change in the outbox is
/// projected, and reconciled, when it arrives.
///
/// Each Project link is its own sync entity, so last-write-wins never compares
/// two of them: the one-Project rule is a convergence pass, and it runs on what
/// a remote projection changed. The outbox drain projects too, and runs the
/// exclusive-link pass when it changed a link. So a remote assignment left for
/// the drain to project is repaired when the drain runs, not by the remote
/// apply that skipped it.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/merge_state.dart';

import 'host_harness.dart';

void main() {
  test(
      'an Outcome a peer assigns to a Project while a local reassignment is '
      'in the outbox holds one Project once the outbox drains', () async {
    final device = HostDevice.open('pending-project');
    addTearDown(device.close);
    final host = await device.startHost();
    const outcome = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
    const user = 'review-user';
    await device.domain.todoDao.insertOutcome(id: outcome, title: 'Outcome', userId: user);
    final a = await device.domain.tagDao.findOrCreateTag('Project A', 'project', user);
    final b = await device.domain.tagDao.findOrCreateTag('Project B', 'project', user);
    await device.domain.tagDao.enforceSingleProject(outcome, user, b);
    device.wall.advance();
    await device.domain.tagDao.enforceSingleProject(outcome, user, a);

    // Hold the ordinary durable outbox, as when startup has not attached its
    // drainer yet, or another drain is queued behind work already in flight.
    device.capture.detach();
    device.wall.advance();
    await device.domain.tagDao.enforceSingleProject(outcome, user, b);
    expect(await device.domain.tagDao.outcomesWithMultipleProjects(), isEmpty);
    expect(await device.domain.customSelect('SELECT * FROM pending_changes').get(), isNotEmpty);

    // A peer reassigns A after our switch to B. Its link wins over our pending
    // tombstone, so the Outcome now has a link to A in merge state and a link
    // to B in the domain store.
    final remoteClock = Hlc(device.wall.nowMs + 10000, 0, 'f' * 32);
    await host.applyRemote('peer', [Change(
      collection: 'todo_tags',
      entityId: todoTagIdFor(outcome, a),
      fields: {
        'todo_id': ClockedValue(outcome, remoteClock),
        'tag_id': ClockedValue(a, remoteClock),
        'user_id': ClockedValue(user, remoteClock),
      },
    )]);

    device.capture.attach(host);
    await host.drain();
    expect(await device.domain.customSelect('SELECT * FROM pending_changes').get(), isEmpty);
    expect(await device.domain.tagDao.outcomesWithMultipleProjects(), isEmpty,
        reason: 'the one-Project pass must have run on the remote assignment');
    final links = await device.domain.customSelect(
      'SELECT tag_id FROM todo_tags WHERE todo_id = ?',
      variables: [Variable<String>(outcome)],
    ).get();
    expect([for (final link in links) link.read<String>('tag_id')], [a],
        reason: 'the later assignment, the peer\'s, is the one that stands');
  });

  test(
      'the link the user filed last stands when its assignment is still in the '
      'outbox', () async {
    final device = HostDevice.open('pending-project-local-wins');
    addTearDown(device.close);
    final host = await device.startHost();
    const outcome = '7c4e2a19-6b3d-4f5a-8e1c-0d9b8a7f6e5d';
    const user = 'review-user';
    await device.domain.todoDao.insertOutcome(id: outcome, title: 'Outcome', userId: user);
    final a = await device.domain.tagDao.findOrCreateTag('Project A', 'project', user);
    final b = await device.domain.tagDao.findOrCreateTag('Project B', 'project', user);

    // The device files the Outcome under B, then under A.
    await device.domain.tagDao.enforceSingleProject(outcome, user, b);
    device.wall.advance();
    await device.domain.tagDao.enforceSingleProject(outcome, user, a);

    // The user files it under B again, and the outbox holds that change: it
    // waits for the drain.
    device.capture.detach();
    device.wall.advance();
    await device.domain.tagDao.enforceSingleProject(outcome, user, b);

    // A peer files it under A, at a clock older than the user's last filing.
    final remoteClock = Hlc(device.wall.nowMs - 1, 0, 'f' * 32);
    await host.applyRemote('peer', [Change(
      collection: 'todo_tags',
      entityId: todoTagIdFor(outcome, a),
      fields: {
        'todo_id': ClockedValue(outcome, remoteClock),
        'tag_id': ClockedValue(a, remoteClock),
        'user_id': ClockedValue(user, remoteClock),
      },
    )]);

    device.capture.attach(host);
    await host.drain();
    expect(await device.domain.customSelect('SELECT * FROM pending_changes').get(), isEmpty);
    expect(await device.domain.tagDao.outcomesWithMultipleProjects(), isEmpty,
        reason: 'the one-Project pass must have run on the remote assignment');

    // The user's newest filing stands. The repair ranked it above the peer's
    // link — its assignment was still in the outbox, and the reduced state
    // could not see it — and removed the peer's link at the peer's own clock.
    final links = await device.domain.customSelect(
      'SELECT tag_id FROM todo_tags WHERE todo_id = ?',
      variables: [Variable<String>(outcome)],
    ).get();
    expect([for (final link in links) link.read<String>('tag_id')], [b],
        reason: 'the user\'s newest assignment stands');

    // Merge state says the same: the link the user filed last is live, and the
    // peer\'s is gone.
    final view = CollectionRegistry(device.sync).register('todo_tags');
    expect(await view.readEntity(todoTagIdFor(outcome, b)), isNotNull,
        reason: 'the link the user filed last is live in merge state');
    expect(await view.readEntity(todoTagIdFor(outcome, a)), isNull,
        reason: 'the peer\'s link is gone from merge state');
  });

  test(
      'the repair ranks a link by an assignment that is still in the outbox, '
      'so the Outcome holds one Project', () async {
    final device = HostDevice.open('pending-project-outbox-rank');
    addTearDown(device.close);
    final host = await device.startHost();
    const outcome = '5b8e0d14-9f3c-4a67-b2d8-0c1e4f6a9b23';
    const user = 'review-user';
    await device.domain.todoDao.insertOutcome(id: outcome, title: 'Outcome', userId: user);
    final a = await device.domain.tagDao.findOrCreateTag('Project A', 'project', user);
    final b = await device.domain.tagDao.findOrCreateTag('Project B', 'project', user);
    final c = await device.domain.tagDao.findOrCreateTag('Project C', 'project', user);

    // The device files the Outcome under A, then under B. The second filing
    // waits in the outbox, so the reduced state still holds A alone.
    await device.domain.tagDao.enforceSingleProject(outcome, user, a);
    device.capture.detach();
    device.wall.advance();
    await device.domain.tagDao.enforceSingleProject(outcome, user, b);

    // A peer files it under C, at a clock older than the user's last filing.
    final remoteClock = Hlc(device.wall.nowMs - 1, 0, 'f' * 32);
    await host.applyRemote('peer', [Change(
      collection: 'todo_tags',
      entityId: todoTagIdFor(outcome, c),
      fields: {
        'todo_id': ClockedValue(outcome, remoteClock),
        'tag_id': ClockedValue(c, remoteClock),
        'user_id': ClockedValue(user, remoteClock),
      },
    )]);

    device.capture.attach(host);
    await host.drain();
    expect(await device.domain.customSelect('SELECT * FROM pending_changes').get(), isEmpty);
    expect(await device.domain.tagDao.outcomesWithMultipleProjects(), isEmpty,
        reason: 'the one-Project pass must have run on the remote assignment');

    // The user's filing of B is the newest assignment, and the repair ranked
    // it there even though it was still in the outbox. The peer's link is
    // gone: only the repair removed it, and it removed it at the peer's own
    // clock.
    final links = await device.domain.customSelect(
      'SELECT tag_id FROM todo_tags WHERE todo_id = ?',
      variables: [Variable<String>(outcome)],
    ).get();
    expect([for (final link in links) link.read<String>('tag_id')], [b],
        reason: 'the link filed last stands, and the peer\'s is gone');

    final view = CollectionRegistry(device.sync).register('todo_tags');
    expect(await view.readEntity(todoTagIdFor(outcome, b)), isNotNull,
        reason: 'the link filed last is live in merge state');
    expect(await view.readEntity(todoTagIdFor(outcome, c)), isNull,
        reason: 'the peer\'s link is gone from merge state');
  });
}
