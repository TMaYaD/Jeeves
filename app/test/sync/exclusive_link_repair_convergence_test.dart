/// The exclusive-link repair converges on the link assigned last (#1402).
///
/// An Outcome holds one Folder and one Sublist. Two devices filing it in
/// different ones, while apart, leave every device holding two links, and the
/// repair drops all but one of them. The removal used to be stamped with the
/// repairing device's own clock, which says "nothing happened after this" as
/// well as "this link is gone" — and so buried a link another device filed
/// later, before it had been delivered.
///
/// The removal now carries the clock of the link it removes, so a filing made
/// after that link beats it, and the devices converge on the link filed last.
///
/// The journey runs for both exclusive types: a Folder (`project`) and a
/// Sublist (`sublist`).
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace;

import '../test_helpers.dart';
import 'harness/permutations.dart';
import 'harness/reduced_state.dart' show domainRows;
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const String _userId = 'sim-user';

String _id(String label) =>
    const Uuid().v5(jeevesWorkspaceNamespace, 'repair/$label');

/// The two exclusive link types, in the order they are tried.
const List<String> _types = ['project', 'sublist'];

String _typeName(String type) => type == 'project' ? 'Folder' : 'Sublist';

/// A Tag of the exclusive type: a Folder or a Sublist.
Future<void> _tag(SimDevice device, String id, String name, String type) =>
    device.domain.tagDao.upsertTag(TagsCompanion(
      id: Value(id),
      name: Value(name),
      type: Value(type),
      userId: const Value(_userId),
    ));

/// Files the Outcome under the Tag — the user-side writer for the exclusive
/// type, and the thing that makes the link.
Future<void> _file(
  SimDevice device,
  String outcome,
  String tagId,
  String type,
) async {
  if (type == 'project') {
    await device.domain.tagDao.enforceSingleProject(outcome, _userId, tagId);
  } else {
    await device.domain.tagDao.setSublistOfOutcome(outcome, _userId, tagId);
  }
}

/// The exclusive links the Outcome holds on this device.
Future<Set<String>> _links(SimDevice device, String outcome) async =>
    (await domainRows(device.domain, 'todo_tags'))
        .where((row) => row['todo_id'] == outcome)
        .map((row) => row['tag_id'] as String)
        .toSet();

/// Sync every device [rounds] times over, in [order] when one is named.
///
/// A repair runs on a pull, and the removal it authors is pushed by the next
/// push — so convergence takes more than one turn of the wheel, and the order
/// the devices take their turn in is the variable under test.
Future<void> _rounds(
  SimWorkspace workspace, {
  List<int>? order,
  int rounds = 6,
}) async {
  for (var round = 0; round < rounds; round++) {
    for (final index in order ?? const [0, 1, 2]) {
      await workspace.devices[index].syncIfOnline();
    }
  }
}

/// The three filings of the #1402 reproduction, made while the devices are
/// apart: B files the Outcome under *Trips*, A under *Books*, and C under
/// *Trips* again — the latest filing.
class _Apart {
  _Apart(this.workspace, this.outcome, this.trips, this.books);

  final SimWorkspace workspace;
  final String outcome;
  final String trips;
  final String books;
}

/// Sets the scene: the Outcome and both Tags exist on every device, and the
/// three filings are made with the devices apart.
///
/// [aOnline] says whether A is online when it files: the reproduction has it
/// online (its filing reaches the server at once), while the arrival-order
/// case keeps all three apart so the three filings are delivered in every
/// order.
Future<_Apart> _apart(SimWorkspace workspace, String type,
    {bool aOnline = true}) async {
  final a = workspace.a;
  final b = workspace.b;
  final c = workspace.devices[2];
  final outcome = _id('outcome-$type');
  final trips = _id('trips-$type');
  final books = _id('books-$type');

  await a.domain.todoDao.insertOutcome(
    id: outcome,
    title: 'Outcome',
    userId: _userId,
    now: a.clock.asDateTime,
  );
  await _tag(a, trips, 'Trips', type);
  await _tag(a, books, 'Books', type);
  await workspace.syncAll();

  b.goOffline();
  c.goOffline();
  if (!aOnline) a.goOffline();

  // 1. B, offline, files the Outcome under *Trips*.
  workspace.clock.advance(1000);
  await _file(b, outcome, trips, type);

  // 2. A, online, files it under *Books*.
  workspace.clock.advance(1000);
  await _file(a, outcome, books, type);
  if (aOnline) await workspace.syncAll();

  // 3. C, offline, files it under *Trips* again: the latest filing.
  workspace.clock.advance(1000);
  await _file(c, outcome, trips, type);

  return _Apart(workspace, outcome, trips, books);
}

void main() {
  setUpAll(configureSqliteForTests);

  for (final type in _types) {
    final name = _typeName(type);

    test('the $name assigned last survives the repair on every device',
        () async {
      final workspace = await SimWorkspace.create(deviceCount: 3);
      addTearDown(workspace.close);
      final apart = await _apart(workspace, type);

      // B comes back: A now holds two links, and the repair drops one of them.
      workspace.b.goOnline();
      await _rounds(workspace);

      // C comes back with the latest filing.
      workspace.devices[2].goOnline();
      await _rounds(workspace);

      for (final device in workspace.devices) {
        expect(
          await _links(device, apart.outcome),
          {apart.trips},
          reason: 'the $name filed last stands on ${device.label}',
        );
      }
    });

    test('the $name assigned last survives the repair in every arrival order',
        () async {
      for (final order in permutations([0, 1, 2])) {
        final workspace = await SimWorkspace.create(deviceCount: 3);
        addTearDown(workspace.close);
        final apart = await _apart(workspace, type, aOnline: false);

        // Every device comes back at once, and the three filings are delivered
        // in this order.
        for (final device in workspace.devices) {
          device.goOnline();
        }
        await _rounds(workspace, order: order);

        for (final device in workspace.devices) {
          expect(
            await _links(device, apart.outcome),
            {apart.trips},
            reason: 'the $name filed last stands on ${device.label} '
                'when the filings arrive in the order $order',
          );
        }
      }
    });

    test('a later $name assignment still wins after the repair', () async {
      final workspace = await SimWorkspace.create(deviceCount: 3);
      addTearDown(workspace.close);
      final apart = await _apart(workspace, type);

      workspace.b.goOnline();
      await _rounds(workspace);
      workspace.devices[2].goOnline();
      await _rounds(workspace);

      // The repair must not re-assert the winner: a filing made after it has
      // to beat it, and the link the repair left standing must give way.
      final papers = _id('papers-$type');
      await _tag(workspace.a, papers, 'Papers', type);
      await _rounds(workspace);
      workspace.clock.advance(1000);
      await _file(workspace.b, apart.outcome, papers, type);
      await _rounds(workspace);

      for (final device in workspace.devices) {
        expect(
          await _links(device, apart.outcome),
          {papers},
          reason: 'the $name filed after the repair wins on ${device.label}',
        );
      }
    });
  }
}
