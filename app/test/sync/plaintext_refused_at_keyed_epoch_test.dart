/// A device whose unsent plaintext content is refused because epoch 0 is now
/// keyed seals that content and sends it again (#1221).
///
/// Every case starts the same way: A's founding stops before it keys the default
/// Workspace, B joins it, goes offline and writes in the clear, A resumes and
/// keys it, and B comes back.
library;


import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/screens/enrolment/enrolment_ceremony_runner.dart';
import 'package:jeeves/sync/enrolment_state.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/op_payload.dart';
import 'package:jeeves/sync/prune_payload.dart';
import 'package:jeeves/sync/sync_client.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_transport.dart';
import 'package:uuid/uuid.dart';

import 'harness/fake_sync_server.dart';
import 'harness/reduced_state.dart' show canonicalReducedState;
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart' show simulationStartWallMs;
import 'harness/stack_phone.dart';

const String _userId = 'user-1221';
const String _collection = 'todo';

String _entityId(String label) => const Uuid().v5(jeevesWorkspaceNamespace, label);

void main() {
  late FakeSyncServer server;
  late FakeClock clock;
  late StackPhone a;
  late StackPhone b;
  late String passphrase;
  final workspaceId = defaultWorkspaceId(_userId);
  final preferencesId = userPreferencesWorkspaceId(_userId);

  setUp(() async {
    server = FakeSyncServer();
    clock = FakeClock(simulationStartWallMs);
    a = await StackPhone.create(
        label: 'A', userId: _userId, server: server, clock: clock);
    b = await StackPhone.create(
        label: 'B', userId: _userId, server: server, clock: clock);
    addTearDown(a.close);
    addTearDown(b.close);
    passphrase = await StackEnrolmentCeremonyRunner(() async => a.stack)
        .generatePassphrase();
  });

  Future<void> resume(StackPhone phone) =>
      StackEnrolmentCeremonyRunner(() async => phone.stack).resume(passphrase);

  /// B joins the default Workspace and stops before the preferences one.
  Future<void> joinB() async {
    b.link.failNextPullForWorkspaceId = preferencesId;
    await expectLater(resume(b), throwsA(isA<SyncTransportException>()));
  }

  /// A claims the default Workspace and dies before keying it.
  Future<void> stopABeforeKeying() async {
    a.link.beforeKeyWraps = (_) async =>
        throw const SyncTransportException(500, 'the founder died here');
    await expectLater(
      a.stack.enrolment.enrolFirstDevice(
        passphrase: passphrase,
        encryptFromGenesis: true,
      ),
      throwsA(isA<SyncTransportException>()),
    );
  }

  Future<void> resumeA() async {
    await resume(a);
    expect(server.keyedEpochs(workspaceId), [0]);
  }

  Future<String> write(StackPhone phone, String label) =>
      phone.stack.defaultClient.capture(
        collection: _collection,
        entityId: _entityId(label),
        fields: {'title': label},
      );

  Future<List<OutboxRow>> queue(StackPhone phone) =>
      (phone.syncStore.select(phone.syncStore.outbox)
            ..where((row) => row.workspaceId.equals(workspaceId))
            ..orderBy([(row) => OrderingTerm(expression: row.authorSeq)]))
          .get();

  Future<List<OutboxRow>> unsent(StackPhone phone) async =>
      [for (final row in await queue(phone)) if (row.sentAt == null) row];

  List<List<int>> bytes(List<OutboxRow> rows) =>
      [for (final row in rows) row.envelope];

  List<StoredOp> storedFrom(StackPhone phone, int opClass) => [
        for (final op in server.storedOps)
          if (op.workspaceId == workspaceId &&
              op.header?.authorMemberId == phone.stack.identity.memberId &&
              op.header?.opClass == opClass)
            op,
      ];

  Future<void> expectReads(StackPhone phone, List<String> labels) async {
    await phone.stack.defaultClient.sync();
    final state = await canonicalReducedState(phone.syncStore);
    for (final label in labels) {
      expect(state, contains(_entityId(label)), reason: '$label did not arrive');
    }
  }

  Future<void> expectNoAlarm(StackPhone phone) async {
    final health = await phone.stack.defaultClient.health();
    expect(health.unresolvedAlarmCount, 0, reason: '${health.alarmKinds}');
  }

  /// The common start, with B registered before A keys, so B has a wrap.
  Future<void> keyWhileBIsOffline(Future<void> Function() writeOffline) async {
    await stopABeforeKeying();
    await joinB();
    b.goOffline();
    await writeOffline();
    await resumeA();
    b.goOnline();
  }

  /// The common start, with B joining after A's last pull, so B has no wrap.
  Future<void> keyWithoutAWrapForB(Future<void> Function() writeOffline) async {
    await stopABeforeKeying();
    a.link.beforeKeyWraps = (_) async {
      await joinB();
      await writeOffline();
    };
    await resumeA();
  }

  test('refused content is sealed and sent under the same op id and position, '
      'and a later write arrives too', () async {
    await keyWhileBIsOffline(() => write(b, 'first'));
    final before = OpHeader.parse((await unsent(b)).single.envelope);
    expect(before.suite, suitePlaintextV1);

    await b.stack.defaultClient.sync();

    final sent = storedFrom(b, opClassContent).single.header!;
    expect(sent.suite, suiteAeadV1);
    expect(sent.opId, before.opId);
    expect(sent.authorSeq, before.authorSeq);
    expect(await unsent(b), isEmpty);

    await write(b, 'second');
    await b.stack.defaultClient.sync();
    await expectReads(a, ['first', 'second']);
    await expectNoAlarm(a);
    await expectNoAlarm(b);
  });

  test('a queue of content, compaction, its prune and more content all lands',
      () async {
    await keyWhileBIsOffline(() async {
      await write(b, 'first');
    });
    // The op B's prune names has to be at the server already, so A writes it
    // once the Workspace is keyed. Only the queue's handling is under test, not
    // whether the snapshot covers it.
    await write(a, 'compacted');
    await a.stack.defaultClient.sync();
    final target = storedFrom(a, opClassContent).single;

    // B's snapshot is of its own entity, at the clock that wrote it, so it
    // changes nothing on B.
    final client = b.stack.defaultClient;
    final clockRow = await (b.syncStore.select(b.syncStore.fieldClocks)
          ..where((row) => row.entityId.equals(_entityId('first'))))
        .getSingle();
    final writtenAt =
        Hlc(clockRow.wallMs, clockRow.counter, clockRow.memberIdHex);
    final compactionOpId = await client.captureCompaction(OpPayload(
      collection: _collection,
      entityId: _entityId('first'),
      hlc: writtenAt,
      fields: {'title': FieldWrite('first', hlc: writtenAt)},
    ));
    await client.capturePrune(PrunePayload(
      compactionOpId: compactionOpId,
      targets: [
        PruneTarget(
          seq: target.seq,
          authorMemberId: target.header!.authorMemberId,
          authorSeq: target.header!.authorSeq,
          envelopeHash: envelopeHash(target.envelope),
        ),
      ],
    ));
    await write(b, 'last');
    final queued = await unsent(b);
    expect(
      [for (final row in queued) OpHeader.parse(row.envelope).suite],
      everyElement(suitePlaintextV1),
    );

    await client.sync();

    expect(await unsent(b), isEmpty);
    expect(storedFrom(b, opClassCompaction).single.header!.suite, suiteAeadV1);
    expect(storedFrom(b, opClassPrune).single.header!.suite, suitePlaintextV1);
    await expectReads(a, ['first', 'compacted', 'last']);
    // The server hides a pruned op from a pull, so B never receives A's.
    await expectReads(b, ['first', 'last']);
    await expectNoAlarm(a);
    await expectNoAlarm(b);
  });

  test('an op the server stored before the refused content keeps its bytes',
      () async {
    await stopABeforeKeying();
    // B's registration is stored and the answer is lost, so it stays queued.
    b.link.dropPostResponse = true;
    await expectLater(resume(b), throwsA(isA<SyncTransportException>()));
    final registration = bytes(await unsent(b));
    expect(registration, isNotEmpty);
    b.goOffline();
    await write(b, 'first');
    await resumeA();
    b.goOnline();

    await b.stack.defaultClient.sync();

    final kept = (await queue(b)).take(registration.length).toList();
    expect(bytes(kept), registration);
    expect(storedFrom(b, opClassContent).single.header!.suite, suiteAeadV1);
    expect(await unsent(b), isEmpty);
    await expectReads(a, ['first']);
    await expectNoAlarm(a);
  });

  test('a device with no wrap keeps its queue, still pulls, and sends after the '
      'passphrase resume', () async {
    Future<bool> adoptionPending() async =>
        (await (b.syncStore.select(b.syncStore.pendingKeyAdoptions)
                  ..where((row) => row.workspaceId.equals(workspaceId)))
                .get())
            .isNotEmpty;
    await keyWithoutAWrapForB(() => write(b, 'first'));
    final before = bytes(await unsent(b));
    expect(await adoptionPending(), isFalse);
    await write(a, 'from-a');
    await a.stack.defaultClient.sync();

    await b.stack.defaultClient.sync();

    expect(bytes(await unsent(b)), before);
    expect(await adoptionPending(), isTrue);
    expect(
      (await b.stack.readEnrolmentStatus()).state,
      EnrolmentState.foundingIncomplete,
    );
    expect(await b.stack.defaultClient.quarantined(), isNotEmpty,
        reason: 'the pull ran: A\'s sealed content waits for the key');

    await resume(b);
    await b.stack.defaultClient.sync();

    expect(await unsent(b), isEmpty);
    expect(storedFrom(b, opClassContent).single.header!.suite, suiteAeadV1);
    await expectReads(a, ['first']);
    await expectReads(b, ['from-a']);
    await expectNoAlarm(a);
  });

  test('a sealed op queued behind refused plaintext is sealed again under a new '
      'nonce', () async {
    await keyWithoutAWrapForB(() => write(b, 'first'));
    await b.stack.defaultClient.sync();
    await resume(b);
    await write(b, 'second');
    final sealed = OpHeader.parse((await unsent(b)).last.envelope);
    expect(sealed.suite, suiteAeadV1);

    await b.stack.defaultClient.sync();

    expect(await unsent(b), isEmpty);
    final resent = [
      for (final op in storedFrom(b, opClassContent))
        if (op.header!.opId == sealed.opId) op.header!,
    ].single;
    expect(resent.nonce, isNot(sealed.nonce));
    await expectReads(a, ['first', 'second']);
    await expectNoAlarm(a);
  });

  test('a sealed op that cannot be opened leaves the whole queue unchanged',
      () async {
    await keyWithoutAWrapForB(() => write(b, 'first'));
    await b.stack.defaultClient.sync();
    await resume(b);
    await write(b, 'second');
    final damaged = (await unsent(b)).last;
    final envelope = Uint8List.fromList(damaged.envelope);
    envelope[headerLengthBytes] ^= 1;
    await (b.syncStore.update(b.syncStore.outbox)
          ..where((row) => row.id.equals(damaged.id)))
        .write(OutboxCompanion(envelope: Value(envelope)));
    final before = bytes(await unsent(b));

    expect(await b.stack.defaultClient.flushOutbox(), FlushOutcome.retained);

    expect(bytes(await unsent(b)), before);
    expect(storedFrom(b, opClassContent), isEmpty);
  });

  test('a position the log already holds is never sealed again', () async {
    await keyWhileBIsOffline(() => write(b, 'first'));
    final row = (await unsent(b)).single;
    await b.syncStore.into(b.syncStore.opLog).insert(OpLogCompanion.insert(
          seq: 1000000,
          workspaceId: workspaceId,
          envelope: row.envelope,
          opId: row.opId,
          authorMemberId: b.stack.identity.memberId,
          authorSeq: row.authorSeq,
          receivedAt: clock.asDateTime,
          appliedAt: Value(clock.asDateTime),
        ));

    expect(await b.stack.defaultClient.flushOutbox(), FlushOutcome.retained);

    expect(bytes(await unsent(b)), [row.envelope]);
  });
}
