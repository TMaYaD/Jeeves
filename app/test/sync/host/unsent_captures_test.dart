/// Which Captures on a device were never sent, and which of their fields.
///
/// A stuck Capture is written straight into the domain store: the DAO reports
/// every insert, so it can no longer make one.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';

import '../../test_helpers.dart';
import 'host_harness.dart';

const String _userId = 'unsent-capture-user';
const String _captureId = '71111111-1111-4111-8111-111111111111';
const String _createdAt = '2026-01-01T10:00:00.000Z';

void main() {
  setUpAll(configureSqliteForTests);

  late HostDevice device;
  late SyncHostService host;

  setUp(() async {
    device = HostDevice.open('A');
    host = await device.startHost();
  });
  tearDown(() async => device.close());

  Future<void> insertStuck({
    String id = _captureId,
    String userId = _userId,
  }) =>
      device.domain.customInsert(
        'INSERT INTO captures (id, title, user_id, created_at) '
        "VALUES (?, 'Buy milk', ?, ?)",
        variables: [
          Variable<String>(id),
          Variable<String>(userId),
          const Variable<String>(_createdAt),
        ],
      );

  Future<List<UnsentCapture>> unsent() => host.unsentCaptures(userId: _userId);

  /// Merge a Capture from elsewhere, carrying exactly [fields].
  Future<void> applyRemoteCapture(Map<String, Object?> fields) {
    final clock = Hlc(device.wall.nowMs, 0, '1' * 32);
    return host.applyRemote('peer', [
      Change(
        collection: capturesCollection,
        entityId: _captureId,
        fields: {
          for (final field in fields.entries)
            field.key: ClockedValue(field.value, clock),
        },
      ),
    ]);
  }

  Set<String> allColumns() =>
      collectionCodecs[capturesCollection]!.columns.keys.toSet();

  void expectWholeCapture(List<UnsentCapture> captures) {
    final capture = captures.single;
    expect(capture.entityId, _captureId);
    expect(capture.createdAtMs,
        DateTime.parse(_createdAt).millisecondsSinceEpoch);
    expect(capture.fields.keys.toSet(), allColumns());
    expect(capture.fields['title'], 'Buy milk');
    expect(capture.fields['created_at'], _createdAt);
    expect(capture.fields['clarified_at'], isNull);
    expect(capture.fields['user_id'], _userId);
  }

  group('returned whole', () {
    test('a stuck Capture before the merge state is seeded', () async {
      await insertStuck();
      expectWholeCapture(await unsent());
    });

    test('a stuck Capture after the merge state is seeded', () async {
      await insertStuck();
      await host.ensureMergeStateSeeded();
      expectWholeCapture(await unsent());
    });

    test('a stuck Capture typed signed out, owned by the account', () async {
      await insertStuck(userId: 'local');
      expectWholeCapture(await unsent());
    });
  });

  group('returned without the fields already sent', () {
    test('one whose title was edited', () async {
      await insertStuck();
      await host.ensureMergeStateSeeded();
      await device.domain.captureDao
          .updateFields(_captureId, title: 'Buy oat milk');

      expect((await unsent()).single.fields.keys.toSet(),
          allColumns()..removeAll(['title', 'updated_at']));
    });

    test('one that was clarified', () async {
      await insertStuck();
      await host.ensureMergeStateSeeded();
      await device.domain.captureDao.stampClarified(_captureId);

      expect((await unsent()).single.fields.keys.toSet(),
          allColumns()..removeAll(['clarified_at', 'updated_at']));
    });
  });

  group('not returned', () {
    test('a Capture inserted through the DAO', () async {
      await device.domain.captureDao.insertCapture(CapturesCompanion(
        title: const Value('Buy milk'),
        userId: const Value(_userId),
        createdAt: Value(DateTime.utc(2026, 1, 1, 10)),
      ));

      expect(await unsent(), isEmpty);
    });

    test('a pushed Capture, which never says clarified_at', () async {
      await device.domain.captureDao.insertPushedCapture(CapturesCompanion(
        id: const Value(_captureId),
        title: const Value('Reply to Priya'),
        captureSource: const Value('app_push'),
        userId: const Value(_userId),
        createdAt: Value(DateTime.utc(2026, 1, 1, 10)),
      ));

      expect(await unsent(), isEmpty);
    });

    test('a sent Capture with no clock for a column added later', () async {
      await applyRemoteCapture({
        'title': 'Buy milk',
        'created_at': _createdAt,
        'user_id': _userId,
      });
      await host.ensureMergeStateSeeded();
      expect(await device.domain.captureDao.getCapture(_captureId), isNotNull);

      expect(await unsent(), isEmpty);
    });

    test('a Capture carried in at another device\'s floor clock', () async {
      final floor = Hlc(0, 0, '1' * 32);
      await host.applyRemote('vault', [
        Change(
          collection: capturesCollection,
          entityId: _captureId,
          fields: {
            'title': ClockedValue('Buy milk', floor),
            'created_at': ClockedValue(_createdAt, floor),
            'user_id': ClockedValue('local', floor),
          },
        ),
      ]);
      await host.ensureMergeStateSeeded();
      expect(await device.domain.captureDao.getCapture(_captureId), isNotNull,
          reason: 'precondition: the row was projected');

      expect(await unsent(), isEmpty);
    });

    test("another account's Capture", () async {
      await insertStuck(userId: 'somebody-else');

      expect(await unsent(), isEmpty);
    });

    test('a Capture with a deletion in merge state', () async {
      await host.applyRemote('peer', [
        Change(
          collection: capturesCollection,
          entityId: _captureId,
          tombstone: Hlc(device.wall.nowMs, 0, '1' * 32),
        ),
      ]);
      await insertStuck();

      expect(await unsent(), isEmpty);
    });
  });
}
