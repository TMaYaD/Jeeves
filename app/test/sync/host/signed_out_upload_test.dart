/// What a device wrote while nobody was signed in reaches the op log when the
/// account that already uploaded signs back in.
///
/// Driven through two hosted phones over one fake server: the second device is the
/// witness that the ops really left the first.
@TestOn('!browser')
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/daos/habit_dao.dart'
    show defaultNewHabitCommitment;
import 'package:jeeves/sync/collection_codecs.dart'
    show vaultOutcomePageNamesCollection;
import 'package:jeeves/sync/envelope.dart'
    show opClassCompaction, opClassContent, parseBody, splitEnvelope;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/op_payload.dart' show OpPayload;
import 'package:jeeves/sync/signed_out_upload.dart';
import 'package:jeeves/sync/sync_lifecycle.dart';
import 'package:jeeves/sync/sync_rejection.dart' show SyncRejection;

import '../../test_helpers.dart';
import '../harness/fake_sync_server.dart';
import '../harness/sim_device.dart' show FakeClock;
import '../harness/sim_workspace.dart' show simulationStartWallMs;
import '../harness/stack_phone.dart';

const String _userId = 'signed-out-user';
const String _passphrase = 'correct horse battery staple';
const String _editedId = '61111111-1111-4111-8111-111111111111';
const String _deletedId = '62222222-2222-4222-8222-222222222222';
const String _createdId = '63333333-3333-4333-8333-333333333333';

int _contentOpCount(FakeSyncServer server) => server.storedOps
    .where((op) => op.header?.opClass == opClassContent)
    .length;

/// The clock the device stamped a removal with, as the device's own merge state
/// holds it — the clock the deletion was made at.
Future<Hlc?> _deviceTombstoneClock(StackPhone phone, String entityId) async {
  for (final change in await phone.host!.visibleChangesStampedByDeviceAfter(0)) {
    if (change.entityId == entityId && change.tombstone != null) {
      return change.tombstone;
    }
  }
  return null;
}

/// The tombstone a device's merge state holds for an entity.
Future<Hlc?> _tombstoneOf(StackPhone phone, String entityId) async {
  final row = await phone.syncStore
      .customSelect(
        'SELECT wall_ms, counter, member_id_hex FROM row_tombstones '
        "WHERE collection = 'todos' AND entity_id = ?",
        variables: [Variable<String>(entityId)],
      )
      .getSingleOrNull();
  if (row == null) return null;
  return Hlc(
    row.read<int>('wall_ms'),
    row.read<int>('counter'),
    row.read<String>('member_id_hex'),
  );
}

/// The value the merge state holds for a field, as it was reduced.
Future<Object?> _reducedField(
    StackPhone phone, String entityId, String field) async {
  final row = await phone.syncStore
      .customSelect(
        'SELECT value_json FROM reduced_fields '
        "WHERE collection = 'todos' AND entity_id = ? AND field = ?",
        variables: [Variable<String>(entityId), Variable<String>(field)],
      )
      .getSingleOrNull();
  if (row == null) return null;
  return jsonDecode(row.read<String>('value_json'));
}

/// The op the log holds that carries the removal of [entityId].
StoredOp? _removalOpFor(FakeSyncServer server, String entityId) {
  for (final op in server.storedOps) {
    if (op.header?.opClass != opClassCompaction) continue;
    final OpPayload payload;
    try {
      payload = OpPayload.decode(parseBody(splitEnvelope(op.envelope).body));
    } on SyncRejection catch (_) {
      continue;
    }
    if (payload.tombstone && payload.entityId == entityId) return op;
  }
  return null;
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

  Future<void> insert(StackPhone phone, String id, String userId) async {
    clock.advance(1000);
    await phone.domain.todoDao.insertOutcome(
      id: id,
      title: 'Original title',
      userId: userId,
      now: clock.asDateTime,
    );
  }

  Future<void> flush(StackPhone phone) => phone.stack.defaultClient.flushOutbox();

  /// Enrolled, activated, with the edited and the deleted Outcome on the log and
  /// then signed out the way the provider signs out.
  Future<StackPhone> signedOutPhone() async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    await insert(phone, _editedId, _userId);
    await insert(phone, _deletedId, _userId);
    await flush(phone);
    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
    return phone;
  }

  Future<void> writeSignedOut(StackPhone phone) async {
    await insert(phone, _createdId, 'local');
    clock.advance(1000);
    await phone.domain.todoDao.updateFields(_editedId, title: 'Edited signed out');
    clock.advance(1000);
    await phone.domain.todoDao.deleteOutcome(_deletedId);
  }

  Future<List<Map<String, Object?>>> todosOf(StackPhone phone) async => [
        for (final row in await phone.domain
            .customSelect('SELECT id, title, user_id FROM todos ORDER BY id')
            .get())
          row.data,
      ];

  test('creates, edits and deletes made signed out reach another device',
      () async {
    final phone = await signedOutPhone();
    await writeSignedOut(phone);
    final opsBefore = _contentOpCount(server);

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    expect(_contentOpCount(server), greaterThan(opsBefore));

    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);

    final todos = await todosOf(witness);
    expect(todos.map((row) => row['id']), [_editedId, _createdId]);
    expect(todos.firstWhere((row) => row['id'] == _editedId)['title'],
        'Edited signed out');
    expect(todos.firstWhere((row) => row['id'] == _createdId)['user_id'], _userId,
        reason: 'the account owns a row created signed out');
  });

  test('a vault page-name record made signed out stays off the log', () async {
    final phone = await signedOutPhone();
    final host = phone.host!;
    clock.advance(1000);
    expect(
      await host.applyRemote('vault', [
        Change(
          collection: vaultOutcomePageNamesCollection,
          entityId: _editedId,
          fields: {'file_stem': ClockedValue('original-title', host.mintClock())},
        ),
      ]),
      isEmpty,
    );
    final opsBefore = _contentOpCount(server);

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);

    expect(_contentOpCount(server), opsBefore);
  });

  test('a second sign-in authors nothing further', () async {
    final phone = await signedOutPhone();
    await writeSignedOut(phone);
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    final opsAfterFirst = server.storedOps.length;

    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);

    expect(server.storedOps.length, opsAfterFirst);
  });

  test('state from before the account uploaded is not authored again',
      () async {
    final phone = await phoneNamed('A');
    await insert(phone, _editedId, 'local');
    await phone.domain.todoDao.deleteOutcome(_editedId);
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    final opsAfterEnrolment = server.storedOps.length;

    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);

    expect(server.storedOps.length, opsAfterEnrolment);
  });

  test('a preference changed signed out is not authored', () async {
    final phone = await signedOutPhone();
    await phone.domain.userPreferencesDao.set('local', 'theme', '"dark"');
    final preferences = await phone.preferencesClient;
    final storedBefore = server.storedOps.length;

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    await preferences.flushOutbox();

    expect(server.storedOps.length, storedBefore);
  });

  test('a setting carried into the account reaches another device', () async {
    final phone = await signedOutPhone();
    // The row the carry leaves behind: stored under the account, written while
    // the account was signed out, so clocked under the device.
    await phone.domain.userPreferencesDao.set(_userId, 'theme', '"dark"');
    final preferences = await phone.preferencesClient;

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    await preferences.flushOutbox();

    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);

    expect(await witness.domain.userPreferencesDao.get(_userId, 'theme'),
        '"dark"');
  });

  test('a snooze set while signed out reaches the account and a second device',
      () async {
    const key = 'planning_notification_snoozed_until';
    final phone = await signedOutPhone();
    await phone.domain.userPreferencesDao.set('local', key,
        '"2026-01-01T18:00:00.000Z"', updatedAt: '2026-01-01T09:00:00.000Z');
    await phone.domain.userPreferencesDao.carryNewestPreferencesInto(_userId);
    final preferences = await phone.preferencesClient;

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    await preferences.flushOutbox();

    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    expect(await witness.domain.userPreferencesDao.get(_userId, key),
        '"2026-01-01T18:00:00.000Z"');
  });

  group('a snooze cleared signed out and carried across the user switch', () {
    const key = 'planning_notification_snoozed_until';
    const at18 = '"2027-06-01T18:00:00.000Z"';
    const at20 = '"2027-06-01T20:00:00.000Z"';

    Future<void> write(StackPhone phone, String userId, String? value) async {
      clock.advance(1000);
      await phone.domain.userPreferencesDao.set(userId, key, value,
          updatedAt: clock.asDateTime.toIso8601String());
    }

    Future<void> carry(StackPhone phone, String userId) async {
      clock.advance(1000);
      await phone.domain.userPreferencesDao.carryNewestPreferencesInto(userId);
    }

    Future<String?> read(StackPhone phone, [String userId = _userId]) =>
        phone.domain.userPreferencesDao.get(userId, key);

    Future<void> push(StackPhone phone) async =>
        (await phone.preferencesClient).flushOutbox();

    Future<StackPhone> secondDevice() async {
      final witness = await phoneNamed('B');
      await witness.enrolWithPassphrase(_passphrase);
      expect(await witness.activate(), SyncActivation.active);
      return witness;
    }

    /// Account A holds a synced snooze to 18:00, signs out, and the signed-out
    /// copy is cleared.
    Future<StackPhone> clearedCopy() async {
      final phone = await phoneNamed('A');
      await phone.enrolAsFirstDevice(passphrase: _passphrase);
      expect(await phone.activate(), SyncActivation.active);
      await write(phone, _userId, at18);
      await push(phone);
      await phone.lifecycle!.deactivate();
      phone.lifecycle = null;
      await write(phone, 'local', null);
      return phone;
    }

    test('reaches the account and a second device, and stays cleared',
        () async {
      final phone = await clearedCopy();
      await carry(phone, 'local');
      await carry(phone, _userId);
      expect(await phone.activate(), SyncActivation.active);
      await push(phone);

      final witness = await secondDevice();
      expect(await read(phone), isNull);
      expect(await read(witness), isNull);

      final opsAfterFirst = server.storedOps.length;
      for (var round = 0; round < 2; round++) {
        await carry(phone, 'local');
        await carry(phone, _userId);
      }
      await push(phone);
      await (await witness.preferencesClient).pull();

      expect(await read(phone), isNull);
      expect(await read(phone, 'local'), isNull);
      expect(await read(witness), isNull);
      expect(server.storedOps.length, opsAfterFirst);
    });

    test('leaves a snooze a second device set after the clear', () async {
      final phone = await clearedCopy();
      final witness = await secondDevice();
      await write(witness, _userId, at20);
      await push(witness);

      await carry(phone, 'local');
      await carry(phone, _userId);
      expect(await phone.activate(), SyncActivation.active);
      await push(phone);
      await (await witness.preferencesClient).pull();
      await (await phone.preferencesClient).pull();

      expect(await read(phone), at20);
      expect(await read(witness), at20);
    });
  });

  /// A signed-out phone whose account snooze was set while enrolled and then
  /// cleared, on the account's own row, after signing out.
  Future<StackPhone> clearedSignedOutPhone(String key) async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    clock.advance(1000);
    await phone.domain.userPreferencesDao
        .set(_userId, key, '"2027-06-01T18:00:00.000Z"');
    await (await phone.preferencesClient).flushOutbox();
    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
    clock.advance(1000);
    await phone.domain.userPreferencesDao.set(_userId, key, null);
    return phone;
  }

  test('a snooze cleared while signed out reaches another device', () async {
    const key = 'planning_notification_snoozed_until';
    final phone = await clearedSignedOutPhone(key);
    final preferences = await phone.preferencesClient;

    expect(await phone.activate(), SyncActivation.active);
    await preferences.flushOutbox();
    expect(await phone.domain.userPreferencesDao.get(_userId, key), isNull);

    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    expect(await witness.domain.userPreferencesDao.get(_userId, key), isNull);

    final opsAfterFirst = server.storedOps.length;
    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
    expect(await phone.activate(), SyncActivation.active);
    await preferences.flushOutbox();
    expect(server.storedOps.length, opsAfterFirst);
  });

  test('a snooze cleared while signed out survives a rebuild from the op log',
      () async {
    const key = 'planning_notification_snoozed_until';
    final phone = await clearedSignedOutPhone(key);
    final preferences = await phone.preferencesClient;

    final affected = await preferences.rebuildFromOpLog();
    await phone.host!.projector.project(affected);

    expect(await phone.domain.userPreferencesDao.get(_userId, key), isNull);
  });

  test('a second activation authors nothing further', () async {
    final phone = await signedOutPhone();
    await phone.domain.userPreferencesDao.set(_userId, 'theme', '"dark"');
    clock.advance(1000);
    await phone.domain.todoDao.deleteOutcome(_deletedId);
    final preferences = await phone.preferencesClient;

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    await preferences.flushOutbox();
    final opsAfterFirst = server.storedOps.length;

    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    await preferences.flushOutbox();

    expect(server.storedOps.length, opsAfterFirst,
        reason: 'the removal is published at its own clock, so the merge state '
            'still holds it device-stamped and a second pass finds it again; '
            'the outbox is what says this device already published it');
  });

  test('a deletion made signed out reaches the log at the clock it was made at',
      () async {
    final phone = await signedOutPhone();
    await writeSignedOut(phone);
    // The clock the deletion was made at, as the device's own merge state holds
    // it while it is still device-stamped.
    final deletionClock = await _deviceTombstoneClock(phone, _deletedId);
    expect(deletionClock, isNotNull,
        reason: 'a deletion made signed out is clocked under the device');

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);

    final removal = _removalOpFor(server, _deletedId);
    expect(removal, isNotNull, reason: 'the removal reached the log');
    expect(removal!.header!.opClass, opClassCompaction,
        reason: 'only a class-4 op carries a removal clock, so a removal that '
            'keeps the clock it was made at travels as one');
    final payload =
        OpPayload.decode(parseBody(splitEnvelope(removal.envelope).body));
    expect(payload.tombstone, isTrue);
    expect(payload.tombstoneHlc, deletionClock,
        reason: 'the removal travels at the clock the deletion was made at, '
            'whole — wall time, counter and the device node id');

    // A device that enrols after the fact pulls the removal at that clock.
    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    expect(await _tombstoneOf(witness, _deletedId), deletionClock,
        reason: 'the removal reached the log at the clock it was made at');
  });

  test('a removal re-asserted at a link clock reaches the log at that clock',
      () async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    await insert(phone, _editedId, _userId);
    await flush(phone);
    // The clock of a link asserted on this device while nobody was signed in.
    // A removal re-asserted at that clock is about the link, so it travels at
    // that clock and not at a fresh one.
    final linkClock = Hlc(clock.nowMs, 0, phone.host!.deviceNodeId);

    await runSignedOutUpload(
      readChanges: () async => [
        Change(
          collection: 'todos',
          entityId: _editedId,
          tombstone: linkClock,
        ),
      ],
      mintClock: phone.host!.clockForMember(phone.stack.identity.memberIdHex).send,
      gtdClient: phone.stack.defaultClient,
      preferencesClient: await phone.preferencesClient,
      userId: _userId,
    );
    await flush(phone);

    final removal = _removalOpFor(server, _editedId);
    expect(removal, isNotNull, reason: 'the removal reached the log');
    final payload =
        OpPayload.decode(parseBody(splitEnvelope(removal!.envelope).body));
    expect(payload.tombstoneHlc, linkClock,
        reason: 'the removal travels at the clock of the link it removes, whole '
            '— wall time, counter and the device node id');
  });

  test('a write made after a signed-out deletion survives the merge', () async {
    final phone = await signedOutPhone();
    // The deletion, made while nobody was signed in: clocked under the device.
    clock.advance(1000);
    await phone.domain.todoDao.deleteOutcome(_editedId);
    final deletionClock = await _deviceTombstoneClock(phone, _editedId);
    expect(deletionClock, isNotNull,
        reason: 'a deletion made signed out is clocked under the device');

    // A peer that enrolled after the fact holds the Outcome, and writes to it
    // after the deletion was made.
    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    clock.advance(1000);
    await witness.domain.todoDao
        .updateFields(_editedId, title: 'Edited remotely');
    await flush(witness);

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);

    final reloaded = await phoneNamed('C');
    await reloaded.enrolWithPassphrase(_passphrase);
    expect(await reloaded.activate(), SyncActivation.active);

    for (final device in [phone, witness, reloaded]) {
      expect(await _tombstoneOf(device, _editedId), deletionClock,
          reason: 'the removal reaches every device at the clock it was made '
              'at');
      expect(await _reducedField(device, _editedId, 'title'), 'Edited remotely',
          reason: 'a write made after the removal wins the merge against it');
    }
  });

  test('an Outcome another device deleted is not revived by a signed-out edit',
      () async {
    final phone = await signedOutPhone();
    clock.advance(1000);
    await phone.domain.todoDao.updateFields(_editedId, title: 'Edited signed out');
    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    // The delete is the later write, so it wins wherever the two meet.
    clock.advance(1000);
    await witness.domain.todoDao.deleteOutcome(_editedId);
    await flush(witness);

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);

    expect((await todosOf(phone)).map((row) => row['id']), [_deletedId]);
    final reloaded = await phoneNamed('C');
    await reloaded.enrolWithPassphrase(_passphrase);
    expect(await reloaded.activate(), SyncActivation.active);
    expect((await todosOf(reloaded)).map((row) => row['id']), [_deletedId]);
  });

  test('a newer edit from another device wins and is not re-authored',
      () async {
    final phone = await signedOutPhone();
    clock.advance(1000);
    await phone.domain.todoDao.updateFields(_editedId, title: 'Edited signed out');
    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    clock.advance(1000);
    await witness.domain.todoDao.updateFields(_editedId, title: 'Edited remotely');
    await flush(witness);
    final opsBeforeSignIn = server.storedOps.length;

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);

    expect(server.storedOps.length, opsBeforeSignIn,
        reason: 'the pull replaced the device-stamped field, so nothing is left '
            'to author');
    for (final device in [phone, witness]) {
      final todos = await todosOf(device);
      expect(
          todos.firstWhere((row) => row['id'] == _editedId)['title'],
          'Edited remotely');
    }
  });

  test('a tag removed and put back while signed out ends assigned', () async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    await insert(phone, _editedId, _userId);
    final tagId =
        await phone.domain.tagDao.findOrCreateTag('errands', 'context', _userId);
    await phone.domain.tagDao.assignTag(_editedId, tagId, _userId);
    await flush(phone);
    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;

    clock.advance(1000);
    await phone.domain.capturing(
        () => phone.domain.tagDao.unassignTag(_editedId, tagId));
    clock.advance(1000);
    await phone.domain.tagDao.assignTag(_editedId, tagId, 'local');

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);

    final links = await witness.domain
        .customSelect('SELECT todo_id, tag_id FROM todo_tags')
        .get();
    expect([for (final row in links) row.data],
        [
      {'todo_id': _editedId, 'tag_id': tagId}
    ]);
  });

  test('a merge made while signed out moves another device\'s links', () async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    final garden = await phone.domain.tagDao
        .findOrCreateTag('Garden', 'context', _userId);
    final yard =
        await phone.domain.tagDao.findOrCreateTag('Yard', 'context', _userId);
    await flush(phone);

    // The Habit link is never sent, so only the merge record can move it.
    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    await witness.stack.defaultClient.pull();
    final habitId = await witness.domain.habitDao.createHabit(
      userId: _userId,
      title: 'Water the plants',
      today: '2026-12-30',
      now: clock.asDateTime,
      firstCommitment: defaultNewHabitCommitment,
    );
    await witness.domain.habitDao
        .assignLabel(habitId: habitId, userId: _userId, tagId: garden);

    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
    clock.advance(1000);
    await phone.domain.tagDao.merge(garden, yard);

    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    await witness.stack.defaultClient.pull();

    final links =
        await witness.domain.customSelect('SELECT tag_id FROM habit_tags').get();
    expect([for (final row in links) row.data['tag_id']], [yard]);
  });

  test('a write made while the pass reads stays newer than what was read',
      () async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    await insert(phone, _editedId, _userId);
    await flush(phone);
    final gtdClient = phone.stack.defaultClient;

    await runSignedOutUpload(
      readChanges: () async {
        // The read has already sampled the old value; the user writes now.
        clock.advance(1000);
        await phone.domain.todoDao.updateFields(_editedId, title: 'Typed meanwhile');
        return [
          Change(
            collection: 'todos',
            entityId: _editedId,
            fields: {
              'title': ClockedValue(
                  'Read before the write', Hlc(0, 0, phone.host!.deviceNodeId)),
            },
          ),
        ];
      },
      mintClock: phone.host!.clockForMember(phone.stack.identity.memberIdHex).send,
      gtdClient: gtdClient,
      preferencesClient: await phone.preferencesClient,
      userId: _userId,
    );
    await flush(phone);

    final witness = await phoneNamed('B');
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    expect(
        (await todosOf(witness)).single['title'], 'Typed meanwhile');
  });

  test('device-stamped merge state is re-stamped under the member id',
      () async {
    final phone = await signedOutPhone();
    await writeSignedOut(phone);
    Future<int> deviceStamped() async => (await phone.syncStore.customSelect(
            'SELECT COUNT(*) AS c FROM field_clocks WHERE member_id_hex = ? '
            "AND collection = 'todos'",
            variables: [Variable<String>(phone.host!.deviceNodeId)])
        .getSingle())
        .read<int>('c');
    expect(await deviceStamped(), greaterThan(0));

    expect(await phone.activate(), SyncActivation.active);

    expect(await deviceStamped(), 0);
  });
}
