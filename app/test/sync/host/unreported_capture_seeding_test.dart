/// Captures whose creation never reached merge state are seeded at each launch.
///
/// A stuck Capture is written straight into the domain store: the DAO reports
/// every insert, so it can no longer make one. A second [HostDevice.startHost]
/// on the same stores stands for the next launch.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/hosted_capture.dart' show readClockIdentity;
import 'package:jeeves/sync/host/sync_host_service.dart';

import '../../test_helpers.dart';
import 'host_harness.dart';

const String _userId = 'unreported-capture-user';
const String _captureId = '72222222-2222-4222-8222-222222222222';
const String _createdAt = '2026-01-01T10:00:00.000Z';
const String _pluginId = 'relay';

void main() {
  setUpAll(configureSqliteForTests);

  late HostDevice device;
  late SyncHostService firstLaunch;
  late Hlc floor;

  setUp(() async {
    device = HostDevice.open('A');
    firstLaunch = await device.startHost();
    await firstLaunch.ensureMergeStateSeeded();
    final identity = await readClockIdentity(device.domain);
    floor = Hlc(0, 0, identity.deviceNodeId);
  });
  tearDown(() async => device.close());

  Future<void> insertStuck() => device.domain.customInsert(
        'INSERT INTO captures (id, title, user_id, created_at) '
        "VALUES (?, 'Buy milk', ?, ?)",
        variables: [
          const Variable<String>(_captureId),
          const Variable<String>(_userId),
          const Variable<String>(_createdAt),
        ],
      );

  /// Give [_pluginId] a cursor, as a plugin that was on before the update has.
  Future<void> leaveCursor() async {
    await firstLaunch.attach(RelayPlugin(_pluginId, []));
    await firstLaunch.detach(_pluginId);
  }

  Future<SyncHostService> nextLaunch() async {
    final host = await device.startHost();
    await host.ensureMergeStateSeeded();
    return host;
  }

  Future<List<Change>> merged(SyncHostService host) => host.snapshot().toList();

  Future<int> sequencedCount() async => (await device.sync
          .customSelect('SELECT COUNT(*) AS n FROM change_sequence')
          .getSingle())
      .read<int>('n');

  /// Attach a fresh plugin under the kept cursor and return what it is handed.
  Future<List<Change>> deliveredTo(SyncHostService host) async {
    final relay = <({String origin, Change change})>[];
    await host.attach(RelayPlugin(_pluginId, relay));
    await host.deliverAll();
    return [for (final entry in relay) entry.change];
  }

  Set<String> allColumns() =>
      collectionCodecs[capturesCollection]!.columns.keys.toSet();

  test('a stuck Capture enters merge state whole, at the floor clock', () async {
    await insertStuck();

    final host = await nextLaunch();

    final capture = (await merged(host)).single;
    expect(capture.entityId, _captureId);
    expect(capture.fields.keys.toSet(), allColumns());
    expect(capture.fields['title']!.value, 'Buy milk');
    expect(capture.fields['created_at']!.value, _createdAt);
    expect(capture.fields.values.map((field) => field.hlc), everyElement(floor));
    expect(await sequencedCount(), 0, reason: 'no plugin is owed anything');
  });

  test('a plugin that was already on receives it exactly once', () async {
    await leaveCursor();
    await insertStuck();

    final host = await nextLaunch();
    final delivered = await deliveredTo(host);

    expect(delivered.map((change) => change.entityId), [_captureId]);
    expect(delivered.single.fields.keys.toSet(), allColumns());
  });

  test('a later launch changes nothing', () async {
    await leaveCursor();
    await insertStuck();
    final second = await nextLaunch();
    final stateBefore = [for (final c in await merged(second)) c.toJson()];
    final sequencedBefore = await sequencedCount();

    final third = await nextLaunch();

    expect([for (final c in await merged(third)) c.toJson()], stateBefore);
    expect(await sequencedCount(), sequencedBefore);
  });

  test('a newer edit keeps its value and clock, and is not resent', () async {
    await leaveCursor();
    await insertStuck();
    await device.domain.captureDao
        .updateFields(_captureId, title: 'Buy oat milk');

    final host = await nextLaunch();

    final title = (await merged(host)).single.fields['title']!;
    expect(title.value, 'Buy oat milk');
    expect(title.hlc.wallMs, device.wall.nowMs);
    final seeded = (await deliveredTo(host))
        .singleWhere((change) => change.fields.containsKey('created_at'));
    expect(seeded.fields, isNot(contains('title')));
  });

  test('a deleted Capture is left alone', () async {
    await leaveCursor();
    await firstLaunch.applyRemote('peer', [
      Change(
        collection: capturesCollection,
        entityId: _captureId,
        tombstone: Hlc(device.wall.nowMs, 0, '1' * 32),
      ),
    ]);
    await insertStuck();
    final sequencedBefore = await sequencedCount();

    final host = await nextLaunch();

    final capture = (await merged(host)).single;
    expect(capture.fields, isEmpty);
    expect(capture.tombstone, isNotNull);
    expect(await sequencedCount(), sequencedBefore);
  });

  test('a failed sequence entry leaves nothing inserted, and is retried',
      () async {
    await leaveCursor();
    await insertStuck();
    await device.sync.customStatement(
      'CREATE TRIGGER refuse_sequence BEFORE INSERT ON change_sequence '
      "BEGIN SELECT RAISE(ABORT, 'refused'); END",
    );
    final host = await device.startHost();

    await expectLater(host.ensureMergeStateSeeded(), throwsA(anything));
    expect(await merged(host), isEmpty);

    await device.sync.customStatement('DROP TRIGGER refuse_sequence');
    await host.ensureMergeStateSeeded();

    expect((await merged(host)).single.fields.keys.toSet(), allColumns());
    expect((await deliveredTo(host)).map((change) => change.entityId),
        [_captureId]);
  });

  test('the account repair still sends the whole Capture', () async {
    await insertStuck();

    final host = await nextLaunch();

    final unsent = (await host.unsentCaptures(userId: _userId)).single;
    expect(unsent.entityId, _captureId);
    expect(unsent.fields.keys.toSet(), allColumns());
  });
}
