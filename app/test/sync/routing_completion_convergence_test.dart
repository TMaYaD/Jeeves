/// A completion this device has not received yet survives a later move on
/// another device.
///
/// The wire is per field and last-write-wins on the HLC, so a move that
/// asserts `done_at: null` for an Outcome that is not done is a later write
/// than the completion another Device authored while this one was offline —
/// and it erased that completion on both. Only a route that really reopens a
/// done Outcome may assert `done_at`; every other move leaves the field alone.
///
/// Both acts run through the **real DAOs** on two simulated devices: the phone
/// marks the Outcome Done, the offline tablet moves it to Someday afterwards.
@TestOn('!browser')
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/routing_kind.dart';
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

  Future<Map<String, Object?>> outcomeOn(SimDevice device, String id) async =>
      (await domainRows(device.domain, 'todos'))
          .singleWhere((row) => row['id'] == id);

  test('a move on a device that has not seen the completion leaves it Done',
      () async {
    final workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    final a = workspace.a; // phone
    final b = workspace.b; // tablet
    final clock = workspace.clock;

    final outcome = _id('unseen-completion');
    await a.domain.todoDao.insertOutcome(
      id: outcome,
      title: 'Ship it',
      userId: _userId,
      now: clock.asDateTime,
    );
    await workspace.syncAll();
    // The tablet holds the Outcome, not done.
    expect((await outcomeOn(b, outcome))['done_at'], isNull);

    b.goOffline();
    clock.advance(1000);
    await a.domain.todoDao
        .applyRouting(outcome, to: RoutingKind.done, now: clock.asDateTime);
    // The tablet's move is the later write, and it never saw the completion.
    clock.advance(60000);
    await b.domain.todoDao
        .applyRouting(outcome, to: RoutingKind.maybe, now: clock.asDateTime);

    b.goOnline();
    await settle([a, b]);

    for (final device in [a, b]) {
      final row = await outcomeOn(device, outcome);
      expect(row['done_at'], isNotNull,
          reason: 'device ${device.label} lost a completion it never saw');
      expect(row['intent'], 'maybe',
          reason: 'the later move still stands for what it did assert');
    }
    expect(await outcomeOn(b, outcome), await outcomeOn(a, outcome),
        reason: 'the two devices disagree about the Outcome');
    final canonical = <String>[
      for (final device in [a, b]) await canonicalReducedState(device.database),
    ];
    expect(canonical[1], canonical[0],
        reason: 'reduced state diverged between A and B');
  });
}
