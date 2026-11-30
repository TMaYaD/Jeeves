/// The journey: the server holds a position under this device's key that this
/// device never wrote, and the device is set up again under a new key.
///
/// **The fault is planted on the serving side.** The server's own log is given
/// two ops this device's key signed, ahead of anything the device authored —
/// because that is the fault the client has to survive, and because the whole
/// slice is about what the device does next. Nothing here reaches into
/// [SyncClient] to provoke a verdict.
///
/// The device's own copy of the first op is the *same bytes* the server holds.
/// That is what keeps the device's echo from reading as a divergence: the
/// server's copy and the device's copy are the same write, and only the
/// positions behind it are the server's own.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/alarm_resolution.dart';
import 'package:jeeves/sync/chain_verifier.dart';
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

void main() {
  late FakeSyncServer server;
  late FakeClock clock;

  setUp(() {
    server = FakeSyncServer();
    clock = FakeClock(1700000000000);
  });

  Future<StackPhone> phone(
    String label, {
    bool fileBacked = false,
    UserTransport Function(DeviceLink)? userTransport,
  }) async {
    final built = await StackPhone.create(
      label: label,
      userId: _userId,
      server: server,
      clock: clock,
      fileBacked: fileBacked,
      userTransport: userTransport,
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
  /// They are planted at a transport seq the device has already pulled past,
  /// so the device's pull never sees them. The state under test is *the server
  /// being ahead*, not the device being behind: a device that had pulled them
  /// would raise a different accusation about the same two ops.
  Future<void> plantServerAhead(StackPhone device) async {
    final identity = device.stack.identity;
    final workspaceId = device.stack.defaultClient.workspaceId;
    final authored = await device.stack.defaultClient.authoredEnvelopes();
    final head = OpHeader.parse(splitEnvelope(authored.last).header);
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
        prevAuthorHash: envelopeHash(authored.last),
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
    server.injectUnchecked(workspaceId, first, atSeq: 1);
    server.injectUnchecked(workspaceId, second, atSeq: 2);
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

    // This device's own write, which it has not sent.
    await a.stack.defaultClient.capture(
      collection: _collection,
      entityId: _entityId,
      fields: {'step': 'mine'},
    );
    await plantServerAhead(a);
    await a.stack.defaultClient.sync();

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
      reason: 'the server\'s copies of the device\'s own write are not a '
          'divergence and not a hole',
    );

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
              row.workspaceId.equals(a.stack.defaultClient.workspaceId) &
              row.authorMemberId.equals(memberId) &
              row.sentAt.isNull()))
        .get();
    expect(oldUnsent, isNotEmpty);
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

    // The other device sees the write, under the new Member.
    await b.stack.defaultClient.sync();
    final peerRows = await (b.syncStore.select(b.syncStore.opLog)
          ..where((row) => row.authorMemberId.equals(a.stack.identity.memberId)))
        .get();
    expect(peerRows, isNotEmpty);
  });

  test('a wrong passphrase changes nothing', () async {
    final a = await phone('A');
    await a.enrolAsFirstDevice();
    expect(await a.activate(), SyncActivation.active);

    final memberId = a.stack.identity.memberId;
    await a.stack.defaultClient.capture(
      collection: _collection,
      entityId: _entityId,
      fields: {'step': 'mine'},
    );
    await plantServerAhead(a);
    await a.stack.defaultClient.sync();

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
}
