/// A repair the exclusive-link pass skipped is retried when the cause clears.
///
/// An Outcome two Devices filed under different Folders (type `project`) or
/// Sublists is repaired by a pass that skips an Outcome whose link has no clock
/// in merge state yet. That link is a local write still in the outbox, or a
/// row older than the host that seeding has not reached. The pass runs on what
/// a remote apply projected, so nothing ran it again once the outbox drained
/// or seeding finished: a quiet workspace kept the Outcome in two lists.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/sync/domain_projector.dart'
    show projectionChunkEntityCount;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';

import 'host_harness.dart';

const String _outcome = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
const String _user = 'repair-user';

Future<void> _assign(HostDevice device, String type, String tagId) =>
    type == 'project'
        ? device.domain.tagDao.enforceSingleProject(_outcome, _user, tagId)
        : device.domain.tagDao.setSublistOfOutcome(_outcome, _user, tagId);

Future<void> _applyPeerLink(
    HostDevice device, String tagId, int offsetMs) async {
  final clock = Hlc(device.wall.nowMs + offsetMs, 0, 'f' * 32);
  await device.host!.applyRemote('peer', [
    Change(
      collection: 'todo_tags',
      entityId: todoTagIdFor(_outcome, tagId),
      fields: {
        'todo_id': ClockedValue(_outcome, clock),
        'tag_id': ClockedValue(tagId, clock),
        'user_id': ClockedValue(_user, clock),
      },
    ),
  ]);
}

Future<List<String>> _links(HostDevice device) async => [
      for (final row in await device.domain.customSelect(
        'SELECT tag_id FROM todo_tags WHERE todo_id = ?',
        variables: [Variable<String>(_outcome)],
      ).get())
        row.read<String>('tag_id'),
    ];

Future<int> _pendingCount(HostDevice device) async =>
    (await device.domain.customSelect('SELECT id FROM pending_changes').get())
        .length;

/// Leave [device] one `drain` away from two links: the Outcome is under A, and
/// the outbox holds an assignment to B that projects B back when it merges, with
/// no incoming op to run a pass. Capture stays detached.
Future<({String a, String b})> _linkTheNextDrainRevives(
    HostDevice device, String type) async {
  await device.domain.todoDao
      .insertOutcome(id: _outcome, title: 'Outcome', userId: _user);
  final a = await device.domain.tagDao.findOrCreateTag('A', type, _user);
  final b = await device.domain.tagDao.findOrCreateTag('B', type, _user);

  // B is assigned while the host is not draining: its link waits in the outbox
  // (detaching stops the drain, not the staging). A peer then files the Outcome
  // under A, later than our assignment; the pass reads B's clock from the
  // outbox, removes B, and stages the removal as a second outbox row.
  device.capture.detach();
  device.wall.advance();
  await _assign(device, type, b);
  await _applyPeerLink(device, a, 10000);
  expect(await _links(device), [a]);
  expect(await _pendingCount(device), 2,
      reason: 'B\'s assignment and the repair\'s removal of it');

  // Drop the removal from the outbox, as when B's assignment was merged after
  // the ranking and nothing above it removes it.
  await device.domain.customStatement('DELETE FROM pending_changes WHERE id <> '
      '(SELECT MIN(id) FROM pending_changes)');
  expect(await _pendingCount(device), 1);
  return (a: a, b: b);
}

void main() {
  for (final type in ['project', 'sublist']) {
    group(type, () {
      test(
          'a link the outbox drain revives is repaired when it drains, '
          'without another pull', () async {
        final device = HostDevice.open('skipped-$type');
        addTearDown(device.close);
        final host = await device.startHost();
        final (:a, b: _) = await _linkTheNextDrainRevives(device, type);

        device.capture.attach(host);
        await host.drain().timeout(const Duration(seconds: 30),
            onTimeout: () => fail('the drain deadlocked on its own repair'));

        expect(await _links(device), [a],
            reason: 'the later assignment, the peer\'s, stands');
        expect(await _pendingCount(device), 0,
            reason: 'the repair\'s own removal drained');
        await host.drain();
        expect(await _pendingCount(device), 0,
            reason: 'a second drain has nothing left to author');
      });

      test('a drain that fails handing changes to the bridge still repairs',
          () async {
        final device = HostDevice.open('handoff-$type');
        addTearDown(device.close);
        final host = await device.startHost();
        final (:a, b: _) = await _linkTheNextDrainRevives(device, type);
        host.localChangeListener = (_) async {};
        await device.sync.customStatement(
            'ALTER TABLE unauthored_changes RENAME TO unauthored_changes_gone');

        device.capture.attach(host);
        await expectLater(host.drain(), throwsA(anything));

        expect(await _links(device), [a]);
      });

      test('a drain whose projection fails after landing a link still repairs',
          () async {
        final device = HostDevice.open('partial-$type');
        addTearDown(device.close);
        final host = await device.startHost();
        final (:a, b: _) = await _linkTheNextDrainRevives(device, type);

        // Enough further writes to push the last one into a second projection
        // chunk, so the link commits with the first before the projection fails.
        var last = '';
        for (var i = 0; i < projectionChunkEntityCount; i++) {
          last = await device.domain.tagDao
              .findOrCreateTag('Extra $i', 'context', _user);
        }
        await device.domain
            .customStatement("DELETE FROM tags WHERE id = '$last'");
        await device.domain.customStatement(
            'CREATE TRIGGER refuse_last_tag BEFORE INSERT ON tags '
            "WHEN NEW.id = '$last' "
            "BEGIN SELECT RAISE(ABORT, 'storage failure'); END");

        device.capture.attach(host);
        await expectLater(host.drain(), throwsA(anything));

        expect(await _links(device), [a]);
      });

      test('an ordinary local assignment authors nothing extra', () async {
        final device = HostDevice.open('ordinary-$type');
        addTearDown(device.close);
        final host = await device.startHost();
        await device.domain.todoDao
            .insertOutcome(id: _outcome, title: 'Outcome', userId: _user);
        final a = await device.domain.tagDao.findOrCreateTag('A', type, _user);
        await _assign(device, type, a);
        await host.drain();
        expect(await _links(device), [a]);
        expect(await _pendingCount(device), 0);
      });

      test('a link older than the host is repaired when seeding finishes',
          () async {
        final device = HostDevice.open('seeding-$type');
        addTearDown(device.close);
        // Rows that predate the host: no outbox entry, nothing in merge state.
        await device.domain.todoDao
            .insertOutcome(id: _outcome, title: 'Outcome', userId: _user);
        final a = await device.domain.tagDao.findOrCreateTag('A', type, _user);
        final b = await device.domain.tagDao.findOrCreateTag('B', type, _user);
        await _assign(device, type, b);
        await device.domain.customStatement('DELETE FROM pending_changes');

        final host = await device.startHost();
        await _applyPeerLink(device, a, 10000);
        expect(await _links(device), unorderedEquals([a, b]),
            reason: 'the pass skipped the Outcome: the link to B has no clock');

        await host.ensureMergeStateSeeded();
        expect(await _links(device), [a]);
      });
    });
  }
}
