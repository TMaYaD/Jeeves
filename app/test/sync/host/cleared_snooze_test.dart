/// Clearing a snooze stays cleared, on the device that did it and on every other
/// device of the account (#1121).
///
/// Driven through hosted phones over one fake server: the second device is the
/// witness that the clear really left the first.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart'
    show userPreferencesCollection;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_lifecycle.dart';

import '../../test_helpers.dart';
import '../harness/fake_sync_server.dart';
import '../harness/sim_device.dart' show FakeClock;
import '../harness/sim_workspace.dart' show simulationStartWallMs;
import '../harness/stack_phone.dart';

const String _userId = 'cleared-snooze-user';
const String _passphrase = 'correct horse battery staple';
const String _key = 'planning_notification_snoozed_until';

const String _at18 = '"2027-06-01T18:00:00.000Z"';
const String _at19 = '"2027-06-01T19:00:00.000Z"';
const String _at20 = '"2027-06-01T20:00:00.000Z"';

/// The stored row for [key], or null when there is none.
Future<Map<String, Object?>?> _rowOf(GtdDatabase domain, String key) async {
  final row = await domain.customSelect(
    'SELECT value FROM user_preferences WHERE user_id = ? AND "key" = ?',
    variables: [Variable<String>(_userId), Variable<String>(key)],
  ).getSingleOrNull();
  return row?.data;
}

void main() {
  setUpAll(configureSqliteForTests);

  late FakeSyncServer server;
  late FakeClock clock;

  setUp(() {
    server = FakeSyncServer();
    clock = FakeClock(simulationStartWallMs);
  });

  Future<StackPhone> phoneNamed(String label) async {
    final phone = await StackPhone.create(
      label: label,
      userId: _userId,
      server: server,
      clock: clock,
      hosted: true,
    );
    addTearDown(phone.close);
    return phone;
  }

  Future<StackPhone> firstDevice() async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    return phone;
  }

  Future<StackPhone> secondDevice() async {
    final phone = await phoneNamed('B');
    await phone.enrolWithPassphrase(_passphrase);
    expect(await phone.activate(), SyncActivation.active);
    return phone;
  }

  Future<void> write(StackPhone phone, String? value) async {
    clock.advance(1000);
    await phone.domain.userPreferencesDao.set(_userId, _key, value);
  }

  Future<String?> read(StackPhone phone) =>
      phone.domain.userPreferencesDao.get(_userId, _key);

  Future<void> push(StackPhone phone) async =>
      (await phone.preferencesClient).flushOutbox();

  Future<void> pull(StackPhone phone) async =>
      (await phone.preferencesClient).pull();

  test('set, clear, read no snooze on an un-enrolled phone', () async {
    final phone = await phoneNamed('A');
    await write(phone, _at18);
    await write(phone, null);

    expect(await read(phone), isNull);
    expect(await _rowOf(phone.domain, _key), {'value': null},
        reason: 'the cleared setting keeps its row');
  });

  test('a clear reaches a device that joins afterwards', () async {
    final phone = await firstDevice();
    await write(phone, _at18);
    await write(phone, null);
    await push(phone);

    expect(await read(phone), isNull);
    final witness = await secondDevice();
    expect(await read(witness), isNull);
    expect(await _rowOf(witness.domain, _key), {'value': null});
  });

  /// Activate again and check that nothing further reached the log.
  Future<void> expectNoFurtherOp(StackPhone phone) async {
    await push(phone);
    final opsBefore = server.storedOps.length;
    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
    expect(await phone.activate(), SyncActivation.active);
    await push(phone);
    expect(server.storedOps.length, opsBefore);
  }

  test('a clear made before enrolling reaches the account', () async {
    final phone = await phoneNamed('A');
    await write(phone, _at18);
    await write(phone, null);
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    await push(phone);

    expect(await read(phone), isNull);
    final witness = await secondDevice();
    expect(await read(witness), isNull);
    await expectNoFurtherOp(phone);
  });

  test('a clear made enrolled but never authored reaches the account',
      () async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    // Silent: the bridge authors nothing and hands the clocks back to the
    // device's own.
    phone.capture.unbind();
    await write(phone, _at18);
    await write(phone, null);
    await phone.capture.unauthoredHandedBack;
    expect(await phone.activate(), SyncActivation.active);
    await push(phone);

    expect(await read(phone), isNull);
    final witness = await secondDevice();
    expect(await read(witness), isNull);
    await expectNoFurtherOp(phone);
  });

  test('a clear reaches a device that already showed the snooze', () async {
    final phone = await firstDevice();
    await write(phone, _at18);
    await push(phone);
    final witness = await secondDevice();
    expect(await read(witness), _at18);

    await write(phone, null);
    await push(phone);
    await pull(witness);

    expect(await read(phone), isNull);
    expect(await read(witness), isNull);
    expect(await _rowOf(witness.domain, _key), {'value': null});
  });

  test('a snooze set after the clear is read back on both devices', () async {
    final phone = await firstDevice();
    final witness = await secondDevice();
    await write(phone, _at18);
    await write(phone, null);
    await write(phone, _at20);
    await push(phone);
    await pull(witness);

    expect(await read(phone), _at20);
    expect(await read(witness), _at20);
  });

  test('a smaller value arriving late does not shorten an active snooze',
      () async {
    final phone = await firstDevice();
    final offline = await secondDevice();
    await write(offline, _at19);
    await write(phone, _at20);
    await push(phone);
    await push(offline);
    await pull(phone);
    await pull(offline);

    expect(await read(phone), _at20);
    expect(await read(offline), _at20);
  });

  test('settings stored before the host first starts are unchanged', () async {
    final domain = GtdDatabase(NativeDatabase.memory());
    addTearDown(domain.close);
    final sync = SyncDatabase(NativeDatabase.memory());
    addTearDown(sync.close);
    const stored = <String, String?>{
      _key: _at18,
      'theme': '"dark"',
      'clarify_mode': null,
    };
    var index = 0;
    for (final setting in stored.entries) {
      await domain.customStatement(
        'INSERT INTO user_preferences (id, user_id, "key", value, updated_at) '
        'VALUES (?, ?, ?, ?, ?)',
        [
          'stored-${index++}',
          _userId,
          setting.key,
          setting.value,
          '2027-01-01T09:00:00.000Z',
        ],
      );
    }

    final host = SyncHostService(
      sync: sync,
      domain: domain,
      clock: HlcClock(memberIdHex: '0' * 32, nowMs: () => clock.nowMs),
    );
    await host.start();
    await host.ensureMergeStateSeeded();
    final seeded = await host.registry
        .register(userPreferencesCollection)
        .readAll();
    expect(seeded, hasLength(stored.length));
    await host.projector.project([
      for (final entityId in seeded.keys)
        (collection: userPreferencesCollection, entityId: entityId),
    ]);

    for (final setting in stored.entries) {
      expect(await _rowOf(domain, setting.key), {'value': setting.value});
    }
  });
}
