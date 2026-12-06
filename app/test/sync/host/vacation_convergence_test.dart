/// A Vacation converges between two devices through the sync host.
///
/// Two real devices (real domain store, real sync store, real DAOs, real merge)
/// joined by the in-memory relay plugin: the merge rule is tested at the
/// sync-host level, so no concrete plugin is needed.
///
/// A Vacation is ordinary synced data — one `user_preferences` row under
/// `vacation.<id>` — so it merges like every other preference: last write wins,
/// and two devices that write it while apart end on the same value.
@TestOn('!browser')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/vacation.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';

import '../harness/reduced_state.dart';
import 'host_harness.dart';

const String _userId = 'vacation-user';
const String _id = 'a-vacation';

/// Two devices and one relay.
class _Pair {
  _Pair({
    required this.a,
    required this.b,
    required this.hostA,
    required this.hostB,
    required this.pluginA,
    required this.pluginB,
    required this.sync,
  });

  final HostDevice a;
  final HostDevice b;
  final SyncHostService hostA;
  final SyncHostService hostB;
  final RelayPlugin pluginA;
  final RelayPlugin pluginB;

  final Future<void> Function() sync;
}

Future<_Pair> _pair() async {
  final relay = <({String origin, Change change})>[];
  final a = HostDevice.open('a');
  final b = HostDevice.open('b');
  addTearDown(a.close);
  addTearDown(b.close);
  final hostA = await a.startHost();
  final hostB = await b.startHost();
  final pluginA = RelayPlugin('relay', relay)..origin = 'a';
  final pluginB = RelayPlugin('relay', relay)..origin = 'b';
  await hostA.attach(pluginA);
  await hostB.attach(pluginB);

  Future<void> sync() async {
    await hostA.deliverAll();
    await hostB.deliverAll();
    await pluginA.pull();
    await pluginB.pull();
    await hostA.deliverAll();
    await hostB.deliverAll();
  }

  return _Pair(
    a: a,
    b: b,
    hostA: hostA,
    hostB: hostB,
    pluginA: pluginA,
    pluginB: pluginB,
    sync: sync,
  );
}

Future<void> _write(HostDevice device, Vacation vacation) =>
    device.domain.userPreferencesDao
        .set(_userId, vacationKey(vacation.id), jsonEncode(vacation.toStored()));

/// The Vacation [device] holds under [_id], or null when it holds none.
Future<Vacation?> _read(HostDevice device) async {
  final raw = await device.domain.userPreferencesDao.get(_userId, vacationKey(_id));
  if (raw == null) return null;
  return Vacation.fromStored(_id, jsonDecode(raw));
}

Vacation _vacation({
  int firstDay = 24,
  int lastDay = 26,
  DateTime? endedEarlyAt,
}) =>
    Vacation(
      id: _id,
      firstDay: DateTime.utc(2026, 12, firstDay),
      lastDay: DateTime.utc(2026, 12, lastDay),
      endedEarlyAt: endedEarlyAt,
    );

void main() {
  test('a Vacation set on A is read on B after a relay round', () async {
    final pair = await _pair();
    await _write(pair.a, _vacation());
    await pair.sync();

    expect(await _read(pair.b), _vacation(),
        reason: 'the days crossed to B as ordinary synced preference data');
  });

  test('A changes the days; after a round B reads the new days', () async {
    final pair = await _pair();
    await _write(pair.a, _vacation());
    await pair.sync();

    await _write(pair.a, _vacation(firstDay: 27, lastDay: 30));
    await pair.sync();

    expect(await _read(pair.b), _vacation(firstDay: 27, lastDay: 30));
  });

  test('A changes the days and B cancels while apart; both end with no '
      'Vacation', () async {
    final pair = await _pair();
    await _write(pair.a, _vacation());
    await pair.sync();

    pair.a.wall.advance(1000);
    await _write(pair.a, _vacation(firstDay: 27, lastDay: 30));
    pair.b.wall.advance(5000);
    await pair.b.domain.userPreferencesDao
        .set(_userId, vacationKey(_id), null);
    await pair.sync();

    expect(await _read(pair.a), isNull, reason: 'the later cancel reaches A');
    expect(await _read(pair.b), isNull, reason: 'and B keeps its own');
    expect(await canonicalReducedState(pair.b.sync),
        await canonicalReducedState(pair.a.sync),
        reason: 'both devices hold the same merge state');
  });

  test('the days travel as one value, so a start and an end never mix',
      () async {
    final pair = await _pair();
    await _write(pair.a, _vacation(firstDay: 24, lastDay: 26));
    await pair.sync();

    pair.a.wall.advance(1000);
    await _write(pair.a, _vacation(firstDay: 27, lastDay: 30));
    pair.b.wall.advance(5000);
    await _write(pair.b, _vacation(firstDay: 24, lastDay: 31));
    await pair.sync();

    final onA = await _read(pair.a);
    final onB = await _read(pair.b);
    expect(onA, _vacation(firstDay: 24, lastDay: 31),
        reason: 'the later write wins whole');
    expect(onB, onA);
  });
}
