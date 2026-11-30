/// The journey: the server holds a position under this device's key that this
/// device never wrote, and the device is set up again under a new key.
///
/// **The fault is planted on the serving side.** The server's own log is given
/// two ops this device's key signed, ahead of anything the device authored —
/// because that is the fault the client has to survive, and because the whole
/// slice is about what the device does next. Nothing here reaches into
/// [SyncClient] to provoke a verdict.
///
/// **The device pulls what the server holds, as a device does.** The planted
/// ops are at the end of the server's log, so the next pull serves them: a
/// device that holds what the server holds is the ordinary case, and the
/// accepted plan's recipe is written that way. Both orders are here, because
/// they end differently — a device that pulled first raises one accusation, and
/// a device that flushed first raises three. The extra two are the stated limit
/// the CTO recorded, and pinning them is what keeps the limit a limit.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show BooleanExpressionOperators, OrderingMode, OrderingTerm;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/alarm_resolution.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/device_re_enrolment.dart';
import 'package:jeeves/sync/enrolment_state.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/recovery_escrow.dart';
import 'package:jeeves/sync/sync_client.dart';
import 'package:jeeves/sync/sync_lifecycle.dart';
import 'package:jeeves/sync/sync_transport.dart';

import 'harness/fake_sync_server.dart';
import 'harness/sim_device.dart';
import 'harness/stack_phone.dart';

const String _userId = 're-enrolment-user';
const String _collection = 'harness_docs';
const String _entityId = '5f2a9c3e-8d41-4b7a-9e26-0c1d3f5b7a92';

/// A key store whose write fails, standing in for a keychain that cannot be
/// written to.
///
/// [writeFirst] is the whole of the difference between the two ways a write
/// can fail: a store that refuses before it stores leaves the old key alone,
/// and a store that stores and *then* fails leaves the device set up again
/// under the new key while saying it did not.
class _FailingKeyStore implements DeviceKeyStore {
  _FailingKeyStore(this.inner, {required this.writeFirst});

  final DeviceKeyStore inner;

  /// Whether the new key reaches the store before the failure.
  final bool writeFirst;

  @override
  Future<StoredDeviceKeys?> read(String workspaceId) => inner.read(workspaceId);

  @override
  Future<void> write(String workspaceId, StoredDeviceKeys keys) async {
    if (writeFirst) await inner.write(workspaceId, keys);
    throw const _KeyStoreWriteFailed();
  }

  @override
  Future<void> clear(String workspaceId) => inner.clear(workspaceId);
}

/// The failure a key store that cannot be written to reports.
class _KeyStoreWriteFailed implements Exception {
  const _KeyStoreWriteFailed();

  @override
  String toString() => 'the key store could not be written to';
}

void main() {
  late FakeSyncServer server;
  late FakeClock clock;

  setUp(() {
    server = FakeSyncServer();
    clock = FakeClock(1700000000000);
  });

  Future<StackPhone> phone(String label, {bool fileBacked = false}) async {
    final built = await StackPhone.create(
      label: label,
      userId: _userId,
      server: server,
      clock: clock,
      fileBacked: fileBacked,
    );
    addTearDown(built.close);
    return built;
  }

  /// Two positions under this device's key that this device never wrote.
  ///
  /// **The server's log, not the device's.** The device's own write is *not*
  /// among them: an op the server already holds byte for byte is a duplicate
  /// when the device posts it, and a duplicate is acknowledged rather than
  /// refused, so it would never produce the state under test.
  ///
  /// **Straight after the position the server and this device last agreed
  /// on**, and chained to it, so the server's copy of this device's chain is
  /// contiguous — and so a device that wrote before it pulled finds a
  /// *different* op at the position it wrote, which is what "a different copy
  /// of something you changed here" means.
  ///
  /// At the end of the log, so the device's next pull serves them.
  Future<void> plantServerAhead(StackPhone device) async {
    final identity = device.stack.identity;
    final workspaceId = device.stack.defaultClient.workspaceId;
    final agreed = await (device.syncStore.select(device.syncStore.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(identity.memberId) &
              row.sentAt.isNotNull())
          ..orderBy([
            (row) =>
                OrderingTerm(expression: row.authorSeq, mode: OrderingMode.desc),
          ]))
        .get();
    final base = agreed.first;
    final head = OpHeader.parse(splitEnvelope(base.envelope).header);
    Uint8List body(String value) => frameBody(
          Uint8List.fromList(utf8.encode(jsonEncode({
            'collection': _collection,
            'id': _entityId,
            'fields': {
              'step': {'v': value},
            },
            'hlc': [clock.nowMs, 0, identity.memberIdHex],
          }))),
        );
    final first = await identity.signer.buildEnvelope(
      OpHeader(
        workspaceId: workspaceId,
        opClass: opClassContent,
        opId: '33333333-3333-4333-8333-333333333333',
        authorMemberId: identity.memberId,
        authorKeyId: identity.keyId,
        authorSeq: head.authorSeq + 1,
        prevAuthorHash: envelopeHash(base.envelope),
      ),
      body('written elsewhere'),
    );
    final second = await identity.signer.buildEnvelope(
      OpHeader(
        workspaceId: workspaceId,
        opClass: opClassContent,
        opId: '44444444-4444-4444-8444-444444444444',
        authorMemberId: identity.memberId,
        authorKeyId: identity.keyId,
        authorSeq: head.authorSeq + 2,
        prevAuthorHash: envelopeHash(first),
      ),
      body('written elsewhere too'),
    );
    server.injectUnchecked(workspaceId, first);
    server.injectUnchecked(workspaceId, second);
  }

  /// The positions the server holds under one Member, in order.
  List<int> serverAuthorSeqs(String workspaceId, String memberId) => [
        for (final op in server.storedOps)
          if (op.workspaceId == workspaceId &&
              op.header?.authorMemberId == memberId)
            op.header!.authorSeq,
      ]..sort();

  /// The value one device holds for the field this journey writes.
  Future<String?> heldValue(StackPhone device) async {
    final rows = await (device.syncStore.select(device.syncStore.reducedFields)
          ..where((row) =>
              row.collection.equals(_collection) &
              row.entityId.equals(_entityId) &
              row.field.equals('step')))
        .get();
    return rows.isEmpty ? null : rows.single.valueJson;
  }

  /// Put the device in the state under test: the server holds two positions
  /// under this device's key that this device never wrote.
  ///
  /// [flushFirst] is the order the two journeys differ in. A device that
  /// pulled first holds what the server holds and accuses the server of
  /// holding a position it never wrote; a device that flushed first also
  /// finds a *different* copy of its own write, and the changes after it.
  Future<StackPhone> deviceWithTheServerAhead(
    StackPhone device, {
    required bool flushFirst,
  }) async {
    final client = device.stack.defaultClient;
    if (flushFirst) {
      // The device's own write, which it has not sent.
      await client.capture(
        collection: _collection,
        entityId: _entityId,
        fields: {'step': 'mine'},
      );
    }
    await plantServerAhead(device);
    await client.sync();
    if (!flushFirst) {
      // The device writes after it has pulled: the server refuses the write,
      // because the server is holding positions this device never wrote.
      await client.capture(
        collection: _collection,
        entityId: _entityId,
        fields: {'step': 'mine'},
      );
      await client.sync();
    }
    return device;
  }

  test('a server ahead of this device settles by setting the device up again',
      () async {
    final a = await phone('A', fileBacked: true);
    final outcome = await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);
    final b = await phone('B');
    await b.enrolWithPassphrase(outcome.passphrase);
    expect(await b.activate(), SyncActivation.active);

    final memberId = a.stack.identity.memberId;
    final workspaceId = a.stack.defaultClient.workspaceId;

    await deviceWithTheServerAhead(a, flushFirst: false);

    // The alarm stands, with no position to repost from, and it offers
    // re-enrolment and nothing else.
    final alarms = await a.stack.defaultClient.integrityAlarms();
    final rollback = alarms.firstWhere(
      (row) => row.kind == IntegrityAlarmKind.ownWritesRollback.code,
    );
    expect(rollback.repostFromAuthorSeq, isNull);
    expect(rollback.resolution, isNull);
    expect(
      resolutionsOfferedForAlarmRow(rollback),
      [AlarmResolution.reEnrolled],
    );
    expect(
      alarms.where((row) => row.kind != IntegrityAlarmKind.ownWritesRollback.code),
      isEmpty,
      reason: 'the device pulled what the server holds before it wrote, so '
          'nothing else is wrong with it',
    );

    // The old key's unsent writes, and the bytes they carry: the carry-over
    // must not change them.
    final oldRowsBefore = await (a.syncStore.select(a.syncStore.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(memberId) &
              row.sentAt.isNull()))
        .get();
    expect(oldRowsBefore, isNotEmpty);
    final oldBytes = {
      for (final row in oldRowsBefore) row.opId: row.envelope,
    };

    // The positions the server holds under the old Member, read **before**
    // the device is set up again. The read after the change is compared with
    // this one: the old Member's chain must not move.
    final oldSeqsBefore = serverAuthorSeqs(workspaceId, memberId);
    expect(oldSeqsBefore, isNotEmpty);

    // The device is set up again under a new key.
    await a.reEnrol(outcome.passphrase);
    expect(
      a.stack.identity.memberId,
      isNot(memberId),
      reason: 'the device is a different Member now',
    );

    // The activation carries the old write over and sends it.
    expect(await a.activate(), SyncActivation.active);

    final settled = await a.stack.defaultClient.integrityAlarms();
    final after = settled.firstWhere((row) => row.id == rollback.id);
    expect(after.resolution, AlarmResolution.reEnrolled.code);
    expect(after.resolvedAt, isNotNull);

    final health = await a.stack.defaultClient.health();
    expect(health.pendingOpCount, 0);
    expect(health.unresolvedAlarmCount, 0);
    expect(health.clean, isTrue);

    // The old key's unsent rows are still there, with their bytes unchanged
    // and the carry-over recorded. Nothing is deleted.
    final oldUnsent = await (a.syncStore.select(a.syncStore.outbox)
          ..where((row) =>
              row.workspaceId.equals(workspaceId) &
              row.authorMemberId.equals(memberId) &
              row.sentAt.isNull()))
        .get();
    expect(oldUnsent, hasLength(oldRowsBefore.length));
    expect(
      oldUnsent.every((row) => row.carriedOverAt != null),
      isTrue,
      reason: 'every former key\'s unsent write was carried over',
    );
    expect(
      oldUnsent.every((row) => row.sentAt == null),
      isTrue,
      reason: 'and none of them was sent under the old key',
    );
    for (final row in oldUnsent) {
      final before = oldBytes[row.opId];
      expect(before, isNotNull, reason: 'the old write is still on the row');
      expect(
        sameBytes(row.envelope, before!),
        isTrue,
        reason: 'and none of them was re-signed or rebuilt',
      );
    }

    // The server holds the old Member's positions unchanged, and the new
    // Member's from 1 with no gap.
    final oldSeqs = serverAuthorSeqs(workspaceId, memberId);
    final newSeqs = serverAuthorSeqs(workspaceId, a.stack.identity.memberId);
    expect(newSeqs.first, 1);
    expect(
      newSeqs,
      [for (var position = 1; position <= newSeqs.length; position++) position],
      reason: 'the new Member\'s chain starts at 1 and has no gap in it',
    );
    expect(
      oldSeqs,
      oldSeqsBefore,
      reason: 'the old Member\'s positions on the server are unchanged',
    );

    // The other device sees the write, under the new Member — and sees the
    // value this device wrote, not merely one of its ops.
    await b.stack.defaultClient.sync();
    final peerRows = await (b.syncStore.select(b.syncStore.opLog)
          ..where((row) =>
              row.authorMemberId.equals(a.stack.identity.memberId)))
        .get();
    expect(peerRows, isNotEmpty);
    expect(
      await heldValue(b),
      '"mine"',
      reason: 'the write that reached the other device is the one this '
          'device wrote',
    );

    // A further edit on the re-enrolled device syncs.
    await a.stack.defaultClient.capture(
      collection: _collection,
      entityId: _entityId,
      fields: {'step': 'mine again'},
    );
    await a.stack.defaultClient.sync();
    await b.stack.defaultClient.sync();
    expect(await heldValue(b), '"mine again"');
  });

  test('the new key\'s clock is past the clocks this device holds', () async {
    // The merge rule is last-writer-wins by clock: a write whose clock is not
    // newer than the value it replaces is dropped — here and on every peer —
    // and nothing says so when it happens. A new key starts with a fresh
    // clock, while the values this device holds were written under the old
    // key's clock, so the new clock has to start past them. Otherwise the
    // first edit the user makes after the change is lost, silently.
    final a = await phone('A', fileBacked: true);
    final outcome = await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);

    await a.stack.defaultClient.capture(
      collection: _collection,
      entityId: _entityId,
      fields: {'step': 'mine'},
    );
    await a.stack.defaultClient.sync();

    // The clock this device holds: the write it has just made.
    final floor = await a.stack.defaultClient.clockFloor();
    expect(floor, isNotNull, reason: 'the device holds a clock of its own');

    await a.reEnrol(outcome.passphrase);

    // The new key's clock starts past that floor, so the next edit is newer
    // than the value it replaces — and lands.
    await a.stack.defaultClient.capture(
      collection: _collection,
      entityId: _entityId,
      fields: {'step': 'mine again'},
    );
    expect(
      await heldValue(a),
      '"mine again"',
      reason: 'the edit after the change is not dropped by the merge rule',
    );
  });

  test('a refusal from the former key that lands after the decision does not '
      'take it back', () async {
    // The flush that is already in the air when the user answers. It has read
    // its queue and is holding the batch, and the refusal it comes back with —
    // the server holds a position under this device's key that this device
    // never wrote — names that queue.
    final a = await phone('A', fileBacked: true);
    await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);

    await deviceWithTheServerAhead(a, flushFirst: false);
    final client = a.stack.defaultClient;
    final rollback = (await client.integrityAlarms()).firstWhere(
      (row) => row.kind == IntegrityAlarmKind.ownWritesRollback.code,
    );
    expect(rollback.resolution, isNull, reason: 'the accusation is unanswered');

    a.link.postGate = Completer<void>();
    final flush = client.sync();
    await a.link.postGateReached.future;

    // The user answers while that flush is in the air.
    await client.recordReEnrolmentDecision();
    expect(
      (await client.integrityAlarms())
          .firstWhere((row) => row.id == rollback.id)
          .resolution,
      AlarmResolution.reEnrolled.code,
    );

    // The refusal lands. It names a queue the re-enrolment has replaced, so it
    // is stale: the accusation stands and the decision stands with it.
    a.link.postGate!.complete();
    await flush;

    final after = await client.integrityAlarms();
    expect(
      after.firstWhere((row) => row.id == rollback.id).resolution,
      AlarmResolution.reEnrolled.code,
      reason: 'a refusal from a flush that started before the decision does '
          'not take the decision back',
    );
    expect(
      after.firstWhere((row) => row.id == rollback.id).resolvedAt,
      isNull,
      reason: 'and the accusation is still waiting for the upload',
    );
  });

  test('a commit that fails before the key is stored leaves the old key and '
      'offers the choice again', () async {
    final a = await phone('A', fileBacked: true);
    final outcome = await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);

    final memberId = a.stack.identity.memberId;
    await deviceWithTheServerAhead(a, flushFirst: false);

    // The commit fails and the store never took the new key.
    await expectLater(
      a.reEnrol(
        outcome.passphrase,
        commitKeyStore: _FailingKeyStore(a.keyStore, writeFirst: false),
      ),
      throwsA(isA<_KeyStoreWriteFailed>()),
    );

    // The stored key is the one it was.
    expect(a.stack.identity.memberId, memberId);
    final stored = await a.keyStore.read(a.stack.defaultClient.workspaceId);
    expect(stored?.memberId, memberId);

    // The decision is withdrawn, so the choice is offered again: the device
    // is still the Member it was, so the accusation stands unanswered.
    final alarms = await a.stack.defaultClient.integrityAlarms();
    final rollback = alarms.firstWhere(
      (row) => row.kind == IntegrityAlarmKind.ownWritesRollback.code,
    );
    expect(rollback.resolution, isNull);
    expect(
      resolutionsOfferedForAlarmRow(rollback),
      [AlarmResolution.reEnrolled],
    );
  });

  test('a commit that fails after the key is stored leaves the device set up '
      'again', () async {
    final a = await phone('A', fileBacked: true);
    final outcome = await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);

    final memberId = a.stack.identity.memberId;
    await deviceWithTheServerAhead(a, flushFirst: false);

    // The commit stores the new key and *then* fails. The device is set up
    // again, so the attempt has done what it was asked to do and the decision
    // must stand: withdrawing it would leave a device that was set up again
    // behind an alarm nobody can settle.
    await a.reEnrol(
      outcome.passphrase,
      commitKeyStore: _FailingKeyStore(a.keyStore, writeFirst: true),
    );

    expect(a.stack.identity.memberId, isNot(memberId),
        reason: 'the device is a different Member now');

    final alarms = await a.stack.defaultClient.integrityAlarms();
    final rollback = alarms.firstWhere(
      (row) => row.kind == IntegrityAlarmKind.ownWritesRollback.code,
    );
    expect(
      rollback.resolution,
      AlarmResolution.reEnrolled.code,
      reason: 'the decision stands: the device was set up again',
    );
  });

  test('the new key\'s clock is past a floor the wall clock is behind of',
      () async {
    // The same trap as the test above, with the drift that any pull of a
    // peer's clock leaves behind: the clock this device holds is a
    // millisecond ahead of its own wall clock. The floor is still one the
    // reducer would accept a write at, so it is seeded — and the edit after
    // the change is not the one that is lost.
    final a = await phone('A', fileBacked: true);
    final outcome = await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);

    await a.stack.defaultClient.capture(
      collection: _collection,
      entityId: _entityId,
      fields: {'step': 'mine'},
    );
    await a.stack.defaultClient.sync();

    // The wall clock is a millisecond behind the clock this device holds.
    clock.nowMs -= 1;

    await a.reEnrol(outcome.passphrase);

    await a.stack.defaultClient.capture(
      collection: _collection,
      entityId: _entityId,
      fields: {'step': 'mine again'},
    );
    expect(
      await heldValue(a),
      '"mine again"',
      reason: 'the edit after the change is not dropped by the merge rule',
    );
  });

  test('a second re-enrolment is refused while the first is running', () async {
    // The re-enrolment writes the device's key store, so two attempts at once
    // would leave the last write standing and the other identity registered on
    // the server with no key to answer for it.
    final gate = ReEnrolmentGate();
    final release = Completer<void>();
    final first = gate.run(() => release.future);

    await expectLater(
      gate.run(() async {}),
      throwsA(isA<ReEnrolmentAlreadyRunning>()),
      reason: 'the second attempt is told, not let into a race',
    );

    release.complete();
    await first;

    // And the gate opens again once the attempt is over: a failed attempt has
    // left the device as it was, and the choice is still there.
    await gate.run(() async {});
  });

  test('a wrong passphrase changes nothing', () async {
    final a = await phone('A');
    await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);

    final memberId = a.stack.identity.memberId;
    await deviceWithTheServerAhead(a, flushFirst: false);

    await expectLater(
      a.reEnrol('not the passphrase'),
      throwsA(isA<RecoveryEscrowException>()),
    );

    // The stored key is the one it was, the outbox is as it was, and the
    // choice is still on offer.
    expect(a.stack.identity.memberId, memberId);
    final alarms = await a.stack.defaultClient.integrityAlarms();
    final rollback = alarms.firstWhere(
      (row) => row.kind == IntegrityAlarmKind.ownWritesRollback.code,
    );
    expect(rollback.resolution, isNull);
    expect(
      resolutionsOfferedForAlarmRow(rollback),
      [AlarmResolution.reEnrolled],
    );
    final stored = await a.keyStore.read(a.stack.defaultClient.workspaceId);
    expect(stored?.memberId, memberId);
  });

  test('an enrolment that fails part-way leaves the old key and offers the '
      'choice again', () async {
    final a = await phone('A', fileBacked: true);
    final outcome = await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);

    final memberId = a.stack.identity.memberId;
    await deviceWithTheServerAhead(a, flushFirst: false);

    // The attempt fails **after the registration**: the ceremony has written
    // the record of an unfinished key adoption and claimed its place in the
    // Workspace, and the POST that claims it never reaches the server.
    //
    // The record is the device key's, so the failure must leave this device
    // reading as the enrolled Member it was. A record that named only the
    // Workspace would leave it reading as half-enrolled, with sync switched
    // off and nothing on the screen to say why.
    a.link.failNextPostForWorkspaceId = a.stack.defaultClient.workspaceId;

    await expectLater(
      a.reEnrol(outcome.passphrase),
      throwsA(isA<SyncTransportException>()),
    );

    // The stored key is the one it was.
    expect(a.stack.identity.memberId, memberId);
    final stored = await a.keyStore.read(a.stack.defaultClient.workspaceId);
    expect(stored?.memberId, memberId);

    // The device is still the enrolled Member it was: the record the failed
    // ceremony left behind is the *candidate* key's, not this device's.
    final status = await a.stack.readEnrolmentStatus();
    expect(status.state, EnrolmentState.enrolled);
    expect(status.memberId, memberId);

    // The decision is withdrawn, so the choice is offered again.
    final alarms = await a.stack.defaultClient.integrityAlarms();
    final rollback = alarms.firstWhere(
      (row) => row.kind == IntegrityAlarmKind.ownWritesRollback.code,
    );
    expect(rollback.resolution, isNull);
    expect(
      resolutionsOfferedForAlarmRow(rollback),
      [AlarmResolution.reEnrolled],
    );

    // And the device syncs as it did before: the activation re-mints the
    // credential for the Member it is, and the accusation stands unanswered.
    expect(await a.activate(), SyncActivation.active);
    final after = await a.stack.defaultClient.integrityAlarms();
    expect(
      after.firstWhere((row) => row.id == rollback.id).resolution,
      isNull,
      reason: 'the accusation is still unanswered',
    );

    // A later attempt succeeds.
    await a.reEnrol(outcome.passphrase);
    expect(a.stack.identity.memberId, isNot(memberId));
    expect(await a.activate(), SyncActivation.active);
    final settled = await a.stack.defaultClient.integrityAlarms();
    expect(
      settled.firstWhere((row) => row.id == rollback.id).resolvedAt,
      isNotNull,
      reason: 'the second attempt settles what the first one did not',
    );
  });

  test('a relaunch after the new key is stored finishes the carry-over',
      () async {
    final a = await phone('A', fileBacked: true);
    final outcome = await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);
    final b = await phone('B');
    await b.enrolWithPassphrase(outcome.passphrase);
    expect(await b.activate(), SyncActivation.active);

    await deviceWithTheServerAhead(a, flushFirst: false);
    final rollback = (await a.stack.defaultClient.integrityAlarms()).firstWhere(
      (row) => row.kind == IntegrityAlarmKind.ownWritesRollback.code,
    );

    // The device is set up again, and the process dies before the carry-over
    // runs: the new key is stored, the old write is still owed.
    await a.reEnrol(outcome.passphrase);
    await a.relaunch();

    // The next launch picks the new key up and finishes the job.
    expect(await a.activate(), SyncActivation.active);

    final settled = await a.stack.defaultClient.integrityAlarms();
    final after = settled.firstWhere((row) => row.id == rollback.id);
    expect(after.resolution, AlarmResolution.reEnrolled.code);
    expect(after.resolvedAt, isNotNull);

    await b.stack.defaultClient.sync();
    expect(
      await heldValue(b),
      '"mine"',
      reason: 'the write the device was holding reached the other device',
    );
  });

  test('when this device flushed first, the two older conditions stay listed',
      () async {
    // The other order: the device wrote and flushed before it pulled what the
    // server holds. It then finds a *different* copy of its own write, and
    // the changes that came after it — two conditions the re-enrolment does
    // not answer, and the limit the CTO recorded.
    final a = await phone('A', fileBacked: true);
    final outcome = await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);
    final b = await phone('B');
    await b.enrolWithPassphrase(outcome.passphrase);
    expect(await b.activate(), SyncActivation.active);

    await deviceWithTheServerAhead(a, flushFirst: true);

    final alarms = await a.stack.defaultClient.integrityAlarms();
    final rollback = alarms.firstWhere(
      (row) => row.kind == IntegrityAlarmKind.ownWritesRollback.code,
    );
    expect(
      alarms.any(
        (row) => row.kind == IntegrityAlarmKind.ownWritesDivergence.code,
      ),
      isTrue,
      reason: 'the server holds a different copy of the write this device '
          'made',
    );
    expect(
      alarms.any((row) => row.kind == IntegrityAlarmKind.authorChainGap.code),
      isTrue,
      reason: 'and the changes after it never reached this device',
    );

    await a.reEnrol(outcome.passphrase);
    expect(await a.activate(), SyncActivation.active);

    final settled = await a.stack.defaultClient.integrityAlarms();
    expect(
      settled.firstWhere((row) => row.id == rollback.id).resolvedAt,
      isNotNull,
      reason: 'the rollback the re-enrolment answers is answered',
    );
    for (final kind in [
      IntegrityAlarmKind.ownWritesDivergence.code,
      IntegrityAlarmKind.authorChainGap.code,
    ]) {
      final rows = settled.where((row) => row.kind == kind).toList();
      expect(rows, isNotEmpty, reason: 'the $kind condition is still listed');
      expect(
        rows.every((row) => row.resolvedAt == null),
        isTrue,
        reason: 'the $kind condition belongs to the former key, and the '
            're-enrolment does not answer it',
      );
    }

    // The device's own new writes still sync.
    await a.stack.defaultClient.capture(
      collection: _collection,
      entityId: _entityId,
      fields: {'step': 'mine again'},
    );
    await a.stack.defaultClient.sync();
    await b.stack.defaultClient.sync();
    expect(await heldValue(b), '"mine again"');
  });
}
