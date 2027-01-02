/// The op-log client riding on the sync host until it becomes a plugin.
///
/// A real [SyncStack] over the harness's platform doubles, with the domain store
/// wired as production wires it: writes stage into the outbox, the host drains
/// them, and the op-log bridge authors from what the host merged.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show BooleanExpressionOperators, Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/alarm_resolution.dart' show AlarmResolution;
import 'package:jeeves/database/gtd_database.dart' show TagsCompanion;
import 'package:jeeves/sync/collection_codecs.dart'
    show todoTagsCollection, vaultOutcomePageNamesCollection;
import 'package:jeeves/sync/domain_reconciler.dart' show DomainReconciler;
import 'package:jeeves/sync/envelope.dart'
    show
        OpHeader,
        opClassCompaction,
        opClassContent,
        openBody,
        parseBody,
        splitEnvelope,
        suiteAeadV1;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/merge_state.dart' show CollectionRegistry;
import 'package:jeeves/sync/ids.dart'
    show preferenceEntityId, todoTagIdFor, userPreferencesWorkspaceId;
import 'package:jeeves/sync/op_payload.dart' show OpPayload;
import 'package:jeeves/sync/sync_database.dart'
    show
        OpLogCompanion,
        OpLogRow,
        QuarantinedOpsCompanion,
        SyncCursorsCompanion;
import 'package:jeeves/sync/sync_lifecycle.dart';
import 'package:jeeves/sync/sync_rejection.dart' show SyncRejectionReason;
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../test_helpers.dart';
import '../harness/fake_sync_server.dart';
import '../harness/sim_device.dart' show FakeClock;
import '../harness/sim_workspace.dart' show simulationStartWallMs;
import '../harness/stack_phone.dart';
import 'pre_host_rows.dart';

const String _userId = 'bridge-user';
const String _outcomeBeforeEnrolment = '33333333-3333-4333-8333-333333333333';
const String _outcomeAfterEnrolment = '44444444-4444-4444-8444-444444444444';
const String _tagId = '55555555-5555-4555-8555-555555555555';
const String _ownTagId = '66666666-6666-4666-8666-666666666666';

int _contentOpCount(FakeSyncServer server) => server.storedOps
    .where((op) => op.header?.opClass == opClassContent)
    .length;

void main() {
  setUpAll(configureSqliteForTests);

  late FakeSyncServer server;
  late FakeClock clock;

  setUp(() {
    server = FakeSyncServer();
    clock = FakeClock(simulationStartWallMs);
  });

  Future<StackPhone> hostedPhone() async {
    final built = await StackPhone.create(
      label: 'A',
      userId: _userId,
      server: server,
      clock: clock,
      hosted: true,
    );
    addTearDown(built.close);
    return built;
  }

  Future<void> writeOutcome(StackPhone phone, String id) async {
    clock.advance(1000);
    await phone.domain.todoDao.insertOutcome(
      id: id,
      title: 'Write the thing',
      userId: _userId,
      now: clock.asDateTime,
    );
  }

  Future<List<Object?>> titleClock(StackPhone phone, String id) async {
    final row = await phone.syncStore.customSelect(
      "SELECT wall_ms, counter, member_id_hex FROM field_clocks "
      "WHERE entity_id = ? AND field = 'title'",
      variables: [Variable<String>(id)],
    ).getSingle();
    return [
      row.read<int>('wall_ms'),
      row.read<int>('counter'),
      row.read<String>('member_id_hex'),
    ];
  }

  /// The clock merge state holds for one link.
  Future<Hlc> linkClock(StackPhone phone, String junctionId) async {
    final row = await phone.syncStore.customSelect(
      'SELECT wall_ms, counter, member_id_hex FROM field_clocks '
      "WHERE entity_id = ? AND field = 'todo_id' LIMIT 1",
      variables: [Variable<String>(junctionId)],
    ).getSingle();
    return Hlc(
      row.read<int>('wall_ms'),
      row.read<int>('counter'),
      row.read<String>('member_id_hex'),
    );
  }

  /// The clock merge state holds for a removal, or null when it holds none.
  Future<Hlc?> tombstoneClock(StackPhone phone, String junctionId) async {
    final row = await phone.syncStore.customSelect(
      'SELECT wall_ms, counter, member_id_hex FROM row_tombstones '
      'WHERE entity_id = ? LIMIT 1',
      variables: [Variable<String>(junctionId)],
    ).getSingleOrNull();
    if (row == null) return null;
    return Hlc(
      row.read<int>('wall_ms'),
      row.read<int>('counter'),
      row.read<String>('member_id_hex'),
    );
  }

  /// The Folders the Outcome is filed under on the device.
  Future<List<String>> filedUnder(StackPhone phone, String outcome) async {
    final rows = await phone.domain
        .customSelect('SELECT tag_id FROM todo_tags WHERE todo_id = ? '
            'ORDER BY tag_id',
            variables: [Variable<String>(outcome)])
        .get();
    return [for (final row in rows) row.read<String>('tag_id')];
  }

  /// The payload of an op the server holds, opened with the phone's own key.
  Future<OpPayload> payloadOf(StackPhone phone, StoredOp op) async {
    final parts = splitEnvelope(op.envelope);
    final header = OpHeader.parse(parts.header);
    final key = await phone.workspaceKeys
        .keyFor(phone.stack.defaultClient.workspaceId, header.keyEpoch);
    final body = header.suite == suiteAeadV1
        ? await openBody(
            headerBytes: parts.header,
            body: parts.body,
            workspaceKey: key!,
          )
        : parts.body;
    return OpPayload.decode(parseBody(body));
  }

  /// The seq of the op in the device's log that carries the removal.
  ///
  /// Only a class-4 op can carry a tombstone clock beside the op's own, so the
  /// removal is the last class-4 op the log holds.
  Future<int> removalOpSeq(StackPhone phone) async {
    final rows = await phone.syncStore.select(phone.syncStore.opLog).get();
    final compaction = [
      for (final row in rows)
        if (OpHeader.parse(splitEnvelope(row.envelope).header).opClass ==
            opClassCompaction)
          row.seq
    ];
    expect(compaction, isNotEmpty, reason: 'the log holds the removal');
    return compaction.last;
  }

  /// The records the sync store still holds of changes that need an op.
  Future<List<Map<String, Object?>>> unauthoredRecords(StackPhone phone) async {
    final rows = await phone.syncStore
        .customSelect('SELECT collection, entity_id, wall_ms, counter, '
            'member_id_hex FROM unauthored_changes')
        .get();
    return [
      for (final row in rows)
        {
          'collection': row.read<String>('collection'),
          'entity_id': row.read<String>('entity_id'),
          'wall_ms': row.read<int>('wall_ms'),
          'counter': row.read<int>('counter'),
          'member_id_hex': row.read<String>('member_id_hex'),
        }
    ];
  }

  /// One collection's merge state, table by table.
  Future<List<Object?>> mergeStateOf(StackPhone phone, String collection) async {
    final rows = <String>[];
    for (final table in ['reduced_fields', 'field_clocks', 'row_tombstones']) {
      final found = await phone.syncStore
          .customSelect('SELECT * FROM $table WHERE collection = ? ORDER BY 1, 2, 3',
              variables: [Variable<String>(collection)])
          .get();
      rows.add('$table:${found.map((row) => jsonEncode(row.data)).join('|')}');
    }
    return rows;
  }

  test('an activation abandoned during its first read stops before the '
      'enrolment decision', () async {
    final phone = await hostedPhone();

    final activation = phone.activate();
    await phone.lifecycle!.deactivate();

    expect(await activation, SyncActivation.deactivated);
  });

  test('an un-enrolled device keeps merge state and authors no op', () async {
    final phone = await hostedPhone();

    await writeOutcome(phone, _outcomeBeforeEnrolment);
    expect(await phone.activate(), SyncActivation.notEnrolled);

    expect(_contentOpCount(server), 0);
    final clockBefore = await titleClock(phone, _outcomeBeforeEnrolment);
    expect(clockBefore[2], phone.host!.deviceNodeId,
        reason: 'clocked under the device node id, since there is no member');
    final op = await phone.syncStore.customSelect('SELECT COUNT(*) AS c FROM op_log').getSingle();
    expect(op.read<int>('c'), 0);
  });

  test('a write made before enrolling reaches the log when the device enrols',
      () async {
    final phone = await hostedPhone();
    await writeOutcome(phone, _outcomeBeforeEnrolment);
    // The very state the old equal-to-merge-state skip would have mistaken for
    // "already uploaded".
    expect((await titleClock(phone, _outcomeBeforeEnrolment))[2],
        phone.host!.deviceNodeId);

    await phone.enrolAsFirstDevice();
    expect(await phone.activate(), SyncActivation.active);

    expect(_contentOpCount(server), greaterThan(0),
        reason: 'the enrolment upload authored the pre-enrolment write');
    final memberHex = phone.stack.identity.memberIdHex;
    expect((await titleClock(phone, _outcomeBeforeEnrolment))[2], memberHex,
        reason: 'the upload re-asserted it under the member id');
  });

  test('once enrolled, a write is clocked with the member id and authored',
      () async {
    final phone = await hostedPhone();
    await phone.enrolAsFirstDevice();
    expect(await phone.activate(), SyncActivation.active);
    final authoredBefore = _contentOpCount(server);

    await writeOutcome(phone, _outcomeAfterEnrolment);
    await phone.stack.defaultClient.flushOutbox();

    expect((await titleClock(phone, _outcomeAfterEnrolment))[2],
        phone.stack.identity.memberIdHex);
    expect(_contentOpCount(server), greaterThan(authoredBefore));
  });

  group('a removal re-asserted at the clock of the link it removes', () {
    Future<StackPhone> enrolledPhone() async {
      final phone = await hostedPhone();
      await phone.enrolAsFirstDevice();
      expect(await phone.activate(), SyncActivation.active);
      return phone;
    }

    Future<String> linkedPhone(StackPhone phone) async {
      await writeOutcome(phone, _outcomeAfterEnrolment);
      await phone.domain.tagDao.upsertTag(TagsCompanion(
        id: const Value(_tagId),
        name: const Value('Folder'),
        type: const Value('project'),
        userId: const Value(_userId),
      ));
      await phone.domain.tagDao
          .assignTag(_outcomeAfterEnrolment, _tagId, _userId);
      await phone.stack.defaultClient.flushOutbox();
      return todoTagIdFor(_outcomeAfterEnrolment, _tagId);
    }

    test('is authored as a class-4 op carrying the link\'s own clock',
        () async {
      final phone = await enrolledPhone();
      final junctionId = await linkedPhone(phone);
      final link = await linkClock(phone, junctionId);

      clock.advance(1000);
      await phone.domain.capturing(() async {
        await phone.domain.tagDao
            .unassignTag(_outcomeAfterEnrolment, _tagId, reassertAt: link);
      });
      await phone.stack.defaultClient.flushOutbox();

      final compaction = server.storedOps
          .where((op) => op.header?.opClass == opClassCompaction)
          .toList();
      expect(compaction, isNotEmpty,
          reason: 'only a class-4 op can carry a tombstone clock beside the '
              'op\'s own');
      final payload = await payloadOf(phone, compaction.last);
      expect(payload.collection, todoTagsCollection);
      expect(payload.entityId, junctionId);
      expect(payload.tombstone, isTrue);
      expect(payload.tombstoneHlc, link,
          reason: 'the removal carries the clock of the link it removes');
      expect(payload.hlc > link, isTrue,
          reason: 'the op\'s own clock is when the removal happened');
    });

    test('a moved link is authored by this member, its fields at the clock it '
        'was chosen at', () async {
      final phone = await enrolledPhone();
      final junctionId = await linkedPhone(phone);
      final link = await linkClock(phone, junctionId);
      await phone.domain.tagDao.upsertTag(const TagsCompanion(
        id: Value(_ownTagId),
        name: Value('Other Folder'),
        type: Value('project'),
        userId: Value(_userId),
      ));

      // Another member chose it; the op still has to name this one.
      final chosen =
          Hlc(link.wallMs, link.counter, 'f' * link.memberIdHex.length);
      clock.advance(1000);
      await phone.domain.tagDao.repointTagReferences(
        from: _tagId,
        to: _ownTagId,
        linkClocks: {_outcomeAfterEnrolment: chosen},
      );
      await phone.stack.defaultClient.flushOutbox();

      final movedId = todoTagIdFor(_outcomeAfterEnrolment, _ownTagId);
      expect(await linkClock(phone, movedId), chosen);
      final authored = [
        for (final op in server.storedOps)
          if (op.header?.opClass == opClassCompaction)
            await payloadOf(phone, op),
      ].singleWhere((payload) => payload.entityId == movedId);
      expect(authored.hlc.memberIdHex, link.memberIdHex);
      expect(authored.hlc > chosen, isTrue);
      expect(authored.tombstone, isFalse);
      for (final field in authored.fields.keys) {
        expect(authored.clockFor(field), chosen, reason: field);
      }
      expect(await tombstoneClock(phone, junctionId), chosen);

      // The log gets the op when it is pulled back, not when it is pushed.
      await phone.stack.defaultClient.pull();
      final affected = await phone.stack.defaultClient.rebuildFromOpLog();
      await phone.host!.projector.project(affected);
      expect(await linkClock(phone, movedId), chosen,
          reason: 'the log holds the moved link at the clock it was chosen at');
    });

    test('a removal made after a link moved still removes it', () async {
      final phone = await enrolledPhone();
      final junctionId = await linkedPhone(phone);
      final link = await linkClock(phone, junctionId);
      await phone.domain.tagDao.upsertTag(const TagsCompanion(
        id: Value(_ownTagId),
        name: Value('Other Folder'),
        type: Value('project'),
        userId: Value(_userId),
      ));

      // Chosen by a Device whose clock is ahead of this one's.
      final chosen = Hlc(
          link.wallMs + 60000, 0, 'f' * link.memberIdHex.length);
      await phone.domain.tagDao.repointTagReferences(
        from: _tagId,
        to: _ownTagId,
        linkClocks: {_outcomeAfterEnrolment: chosen},
      );
      await phone.domain.capturing(() => phone.domain.tagDao
          .unassignTag(_outcomeAfterEnrolment, _ownTagId));
      await phone.stack.defaultClient.flushOutbox();

      final movedId = todoTagIdFor(_outcomeAfterEnrolment, _ownTagId);
      expect(
        (await tombstoneClock(phone, movedId))! >
            await linkClock(phone, movedId),
        isTrue,
      );
    });

    test('leaves no record behind once it has been authored', () async {
      final phone = await enrolledPhone();
      final junctionId = await linkedPhone(phone);
      final link = await linkClock(phone, junctionId);

      clock.advance(1000);
      await phone.domain.capturing(() async {
        await phone.domain.tagDao
            .unassignTag(_outcomeAfterEnrolment, _tagId, reassertAt: link);
      });
      await phone.stack.defaultClient.flushOutbox();

      final records = await unauthoredRecords(phone);
      expect(
        records.where((r) => r['entity_id'] == junctionId),
        isEmpty,
        reason: 'the change has an op, so it needs no record',
      );
    });

    test('a removal no stamp of this device can carry is settled, not offered '
        'again', () async {
      final phone = await enrolledPhone();
      final junctionId = await linkedPhone(phone);

      // The link's clock is beyond the reducer's skew bound: this device's
      // wall clock has fallen more than the bound behind the clock it stored,
      // so no stamp it could mint sorts after that clock.
      final beyond = Hlc(
        clock.nowMs + defaultFutureSkewBoundMs * 2,
        0,
        phone.stack.identity.memberIdHex,
      );

      await phone.domain.capturing(() async {
        await phone.domain.tagDao.unassignTag(
            _outcomeAfterEnrolment, _tagId, reassertAt: beyond);
      });
      await phone.stack.defaultClient.flushOutbox();

      final records = await unauthoredRecords(phone);
      expect(
        records.where((r) => r['entity_id'] == junctionId),
        isEmpty,
        reason: 'no op will ever carry this removal from this device, so the '
            'record that says it still needs one is settled rather than '
            'offered again — and failed again — on every start',
      );
      expect(
        server.storedOps
            .where((op) => op.header?.opClass == opClassCompaction),
        isEmpty,
        reason: 'the removal is not authored',
      );
    });

    test(
        'the link stays hidden across a rebuild when no op carries the removal',
        () async {
      final phone = await enrolledPhone();
      final junctionId = await linkedPhone(phone);
      final link = await linkClock(phone, junctionId);

      // The log learns of the device's own upload when the device pulls it
      // back, so the rebuild below replays the link.
      await phone.stack.defaultClient.pull();

      // The device signs out, so the removal it makes now cannot be authored:
      // the bridge hands it back, and the clock it is about travels with it.
      phone.capture.unbind();

      clock.advance(1000);
      await phone.domain.capturing(() async {
        await phone.domain.tagDao
            .unassignTag(_outcomeAfterEnrolment, _tagId, reassertAt: link);
      });
      await phone.capture.unauthoredHandedBack;

      expect(await tombstoneClock(phone, junctionId), link,
          reason: 'the removal keeps the clock it is about, whole');
      expect(await filedUnder(phone, _outcomeAfterEnrolment), isEmpty,
          reason: 'the link is hidden');

      final affected = await phone.stack.defaultClient.rebuildFromOpLog();
      await phone.host!.projector.project(affected);

      expect(await linkClock(phone, junctionId), link,
          reason: 'the replay restored the link the removal hides');
      expect(await tombstoneClock(phone, junctionId), link,
          reason: 'no op carries the removal, so the rebuild carries it across');
      expect(await filedUnder(phone, _outcomeAfterEnrolment), isEmpty,
          reason: 'the link stays hidden across the rebuild');
    });

    test(
        'a repair handed back, and the link it beats removed before any op '
        'carries it, stays removed across the rebuild', () async {
      const passphrase = 'correct horse battery staple';
      final phone = await hostedPhone();
      await phone.enrolAsFirstDevice(passphrase: passphrase);
      expect(await phone.activate(), SyncActivation.active);

      final peer = await StackPhone.create(
        label: 'B',
        userId: _userId,
        server: server,
        clock: clock,
        hosted: true,
      );
      addTearDown(peer.close);
      await peer.enrolWithPassphrase(passphrase);
      expect(await peer.activate(), SyncActivation.active);

      // The peer's link to the Outcome, made on the peer's own device.
      clock.advance(1000);
      await peer.domain.todoDao.insertOutcome(
        id: _outcomeAfterEnrolment,
        title: 'Write the thing',
        userId: _userId,
        now: clock.asDateTime,
      );
      await peer.stack.defaultClient.flushOutbox();
      await phone.stack.defaultClient.pull();

      await peer.domain.tagDao.upsertTag(TagsCompanion(
        id: const Value(_tagId),
        name: const Value('Peer folder'),
        type: const Value('project'),
        userId: const Value(_userId),
      ));
      await peer.domain.tagDao
          .assignTag(_outcomeAfterEnrolment, _tagId, _userId);

      final peerLink = todoTagIdFor(_outcomeAfterEnrolment, _tagId);
      final peerClock = await linkClock(peer, peerLink);

      // The peer's link stays in the peer's outbox for now. This device files
      // the Outcome under its own folder, made later: it wins the Outcome's one
      // project, so the peer's link is the one the repair removes. The two
      // links meet only after sign-out, because a signed-in device repairs the
      // moment they do.
      clock.advance(1000);
      await phone.domain.tagDao.upsertTag(TagsCompanion(
        id: const Value(_ownTagId),
        name: const Value('Own folder'),
        type: const Value('project'),
        userId: const Value(_userId),
      ));
      await phone.domain.tagDao
          .assignTag(_outcomeAfterEnrolment, _ownTagId, _userId);
      await phone.stack.defaultClient.flushOutbox();
      final ownLink = todoTagIdFor(_outcomeAfterEnrolment, _ownTagId);
      final ownClock = await linkClock(phone, ownLink);
      expect(ownClock > peerClock, isTrue,
          reason: 'this device\'s link is the newer one, so it wins');

      // The device signs out, so the repair it is about to make cannot be
      // authored: the bridge hands it back, and the clock the removal is about
      // travels with it. Pulling brings the peer's link in, and the pull's own
      // repair is the one handed back. The log also learns of this device's
      // upload, so the rebuild below replays the link the removal is about.
      phone.capture.unbind();
      await peer.stack.defaultClient.flushOutbox();
      await phone.stack.defaultClient.pull();
      expect(await linkClock(phone, peerLink), peerClock,
          reason: 'this device holds the peer\'s link, at the peer\'s clock');

      final registry = CollectionRegistry(phone.syncStore)
        ..register(todoTagsCollection);
      await DomainReconciler(registry: registry, domain: phone.domain)
          .resolveMultipleExclusiveLinks();
      await phone.capture.unauthoredHandedBack;

      expect(await tombstoneClock(phone, peerLink), peerClock,
          reason: 'the removal keeps the clock it is about, whole');
      expect(await filedUnder(phone, _outcomeAfterEnrolment), [_ownTagId],
          reason: 'the peer\'s link is hidden, and this device\'s link is not');

      // The winning link goes too, before any device has authored the repair:
      // this removal is handed back as well.
      clock.advance(1000);
      await phone.domain.capturing(() async {
        await phone.domain.tagDao
            .unassignTag(_outcomeAfterEnrolment, _ownTagId);
      });
      await phone.capture.unauthoredHandedBack;

      expect(await filedUnder(phone, _outcomeAfterEnrolment), isEmpty,
          reason: 'both links are gone from the domain store');
      expect(
        server.storedOps
            .where((op) => op.header?.opClass == opClassCompaction),
        isEmpty,
        reason: 'no device has authored the repair',
      );

      final affected = await phone.stack.defaultClient.rebuildFromOpLog();
      await phone.host!.projector.project(affected);

      expect(await tombstoneClock(phone, peerLink), peerClock,
          reason: 'no op carries the removal, so the rebuild carries it across');
      expect(await filedUnder(phone, _outcomeAfterEnrolment), isEmpty,
          reason: 'the peer\'s link stays hidden across the rebuild');
      expect(await linkClock(phone, ownLink), ownClock,
          reason: 'the replay restored the link the removal hides');
      expect(await tombstoneClock(phone, ownLink), isNotNull,
          reason: 'the removal of the winning link survived the rebuild');
    });

    test(
        'a removal the op log carries is the replay\'s to decide, not the '
        'rebuild\'s', () async {
      final phone = await enrolledPhone();
      final junctionId = await linkedPhone(phone);
      final link = await linkClock(phone, junctionId);

      clock.advance(1000);
      await phone.domain.capturing(() async {
        await phone.domain.tagDao
            .unassignTag(_outcomeAfterEnrolment, _tagId, reassertAt: link);
      });
      await phone.stack.defaultClient.flushOutbox();

      // The log learns of the device's own upload when the device pulls it
      // back, so the rebuild below replays the removal.
      await phone.stack.defaultClient.pull();

      expect(await tombstoneClock(phone, junctionId), link,
          reason: 'the removal is in merge state');

      // The verdict on the op that carries the removal changes: the op is
      // refused. A reducer-guard refusal is honoured verbatim, so this is the
      // verdict the replay reaches.
      await phone.syncStore.customStatement(
        'UPDATE op_log SET refused_reason = ?, applied_at = NULL '
        'WHERE workspace_id = ? AND seq = ?',
        [
          SyncRejectionReason.hlcInTheFuture.code,
          phone.stack.defaultClient.workspaceId,
          await removalOpSeq(phone),
        ],
      );

      final affected = await phone.stack.defaultClient.rebuildFromOpLog();
      await phone.host!.projector.project(affected);

      expect(await tombstoneClock(phone, junctionId), isNull,
          reason: 'the op that carries the removal is refused, so the removal '
              'does not survive the rebuild');
      expect(await filedUnder(phone, _outcomeAfterEnrolment), [_tagId],
          reason: 'the link is live again, as it is on a device that never '
              'applied the removal');
    });

    test('a removal the op log carries stays hidden across the rebuild',
        () async {
      final phone = await enrolledPhone();
      final junctionId = await linkedPhone(phone);
      final link = await linkClock(phone, junctionId);

      clock.advance(1000);
      await phone.domain.capturing(() async {
        await phone.domain.tagDao
            .unassignTag(_outcomeAfterEnrolment, _tagId, reassertAt: link);
      });
      await phone.stack.defaultClient.flushOutbox();
      await phone.stack.defaultClient.pull();

      final affected = await phone.stack.defaultClient.rebuildFromOpLog();
      await phone.host!.projector.project(affected);

      expect(await tombstoneClock(phone, junctionId), link,
          reason: 'the op that carries the removal is applied, so the replay '
              'restores the removal');
      expect(await filedUnder(phone, _outcomeAfterEnrolment), isEmpty,
          reason: 'the link stays hidden');
    });
  });

  test('a rebuild from the log keeps what the log never held', () async {
    final phone = await hostedPhone();
    await writeOutcome(phone, _outcomeBeforeEnrolment);

    final client = phone.stack.defaultClient;
    final affected = await client.rebuildFromOpLog();
    await phone.host!.projector.project(affected);

    expect((await titleClock(phone, _outcomeBeforeEnrolment))[2],
        phone.host!.deviceNodeId,
        reason: 'merge state stamped by the device node id was carried across');
    final todo = await phone.domain
        .customSelect('SELECT title FROM todos WHERE id = ?',
            variables: [Variable<String>(_outcomeBeforeEnrolment)])
        .get();
    expect(todo, hasLength(1),
        reason: 'the projector must not delete a row the user wrote');
    expect(jsonEncode(todo.single.read<String>('title')), '"Write the thing"');
  });

  group('a replay that fails after its wipe loses nothing (#1120)', () {
    const retitled = _outcomeAfterEnrolment;
    const created = '77777777-7777-4777-8777-777777777777';
    const deleted = '88888888-8888-4888-8888-888888888888';

    /// A phone whose log holds [retitled], [deleted] and a preference, and
    /// which then signed out and retitled, created and deleted an Outcome:
    /// three changes that are in merge state and in no op. A rebuild is owed.
    Future<StackPhone> phoneOwingARebuild() async {
      final phone = await hostedPhone();
      await phone.enrolAsFirstDevice();
      expect(await phone.activate(), SyncActivation.active);
      await writeOutcome(phone, retitled);
      await writeOutcome(phone, deleted);
      await phone.domain.userPreferencesDao.set(_userId, 'theme', '"dark"');
      await phone.stack.defaultClient.flushOutbox();
      await (await phone.preferencesClient).flushOutbox();
      await phone.stack.defaultClient.pull();
      await (await phone.preferencesClient).pull();

      phone.capture.unbind();
      clock.advance(1000);
      await phone.domain.todoDao.updateFields(retitled,
          title: 'Retitled while signed out', now: clock.asDateTime);
      await phone.capture.unauthoredHandedBack;
      await writeOutcome(phone, created);
      await phone.capture.unauthoredHandedBack;
      clock.advance(1000);
      await phone.domain.todoDao.deleteOutcome(deleted);
      await phone.capture.unauthoredHandedBack;

      final nodeId = phone.host!.deviceNodeId;
      expect((await titleClock(phone, retitled))[2], nodeId,
          reason: 'precondition: the retitle is in no op');
      expect((await titleClock(phone, created))[2], nodeId,
          reason: 'precondition: the new Outcome is in no op');
      expect((await tombstoneClock(phone, deleted))?.memberIdHex, nodeId,
          reason: 'precondition: the deletion is in no op');

      await (phone.syncStore.update(phone.syncStore.syncCursors)
            ..where((row) => row.workspaceId
                .equals(phone.stack.defaultClient.workspaceId)))
          .write(SyncCursorsCompanion(
              rebuildRequiredAt: Value(clock.asDateTime)));
      return phone;
    }

    Future<List<Object?>> stateOf(StackPhone phone) async => [
          await mergeStateOf(phone, 'todos'),
          await mergeStateOf(phone, 'user_preferences'),
          [
            for (final row in await phone.domain
                .customSelect('SELECT * FROM todos ORDER BY id')
                .get())
              row.data,
          ],
        ];

    Future<DateTime?> rebuildOwedSince(StackPhone phone) async =>
        (await (phone.syncStore.select(phone.syncStore.syncCursors)
                  ..where((row) => row.workspaceId
                      .equals(phone.stack.defaultClient.workspaceId)))
                .getSingle())
            .rebuildRequiredAt;

    /// Fails one pull's rebuild on the first `field_clocks` row [faultWhen]
    /// matches, then pulls again without the fault. Nothing may move.
    Future<void> expectNothingLost(
      StackPhone phone,
      String faultWhen,
    ) async {
      final before = await stateOf(phone);
      await phone.syncStore.customStatement(
          'CREATE TRIGGER storage_fault BEFORE INSERT ON field_clocks '
          'WHEN $faultWhen '
          "BEGIN SELECT RAISE(ABORT, 'storage fault'); END");

      await expectLater(
          phone.stack.defaultClient.pull(), throwsA(isA<SqliteException>()));
      expect(await stateOf(phone), before, reason: 'after the failed replay');
      expect(await rebuildOwedSince(phone), isNotNull);

      await phone.syncStore.customStatement('DROP TRIGGER storage_fault');
      await phone.stack.defaultClient.pull();
      expect(await stateOf(phone), before, reason: 'after the next replay');
      expect(await rebuildOwedSince(phone), isNull);
    }

    test('when it fails during the replay', () async {
      final phone = await phoneOwingARebuild();
      await expectNothingLost(phone, "NEW.entity_id = '$retitled'");
    });

    test('when it fails while restoring what the log never held', () async {
      final phone = await phoneOwingARebuild();
      await expectNothingLost(
          phone, "NEW.member_id_hex = '${phone.host!.deviceNodeId}'");
    });
  });

  group('a rebuild of one Workspace leaves the other alone', () {
    Future<StackPhone> enrolledPhoneWithBothWorkspaces() async {
      final phone = await hostedPhone();
      await phone.enrolAsFirstDevice();
      expect(await phone.activate(), SyncActivation.active);
      await writeOutcome(phone, _outcomeAfterEnrolment);
      await phone.domain.userPreferencesDao.set(_userId, 'theme', '"dark"');
      await phone.stack.defaultClient.flushOutbox();
      await (await phone.preferencesClient).flushOutbox();
      // The log learns of an upload when the device pulls it back, so the
      // rebuild below replays what this device wrote instead of racing the
      // pull that the upload's signal starts.
      await phone.stack.defaultClient.pull();
      await (await phone.preferencesClient).pull();
      return phone;
    }

    Future<int> todoCount(StackPhone phone) async => (await phone.domain
            .customSelect('SELECT id FROM todos WHERE id = ?',
                variables: [Variable<String>(_outcomeAfterEnrolment)])
            .get())
        .length;

    Future<int> todoCountFor(StackPhone phone, String id) async => (await phone
            .domain
            .customSelect('SELECT id FROM todos WHERE id = ?',
                variables: [Variable<String>(id)])
            .get())
        .length;

    Future<String?> theme(StackPhone phone) =>
        phone.domain.userPreferencesDao.get(_userId, 'theme');

    test('device-node state of both Workspaces survives a rebuild of either',
        () async {
      final phone = await hostedPhone();
      await writeOutcome(phone, _outcomeBeforeEnrolment);
      await phone.domain.userPreferencesDao.set(_userId, 'theme', '"dark"');

      Future<List<Object?>> themeClock() async {
        final row = await phone.syncStore.customSelect(
          "SELECT DISTINCT member_id_hex FROM field_clocks "
          "WHERE collection = 'user_preferences'",
        ).get();
        return row.map((r) => r.read<String>('member_id_hex')).toList();
      }

      final nodeId = phone.host!.deviceNodeId;
      expect(await themeClock(), [nodeId],
          reason: 'precondition: the preference is clocked by the device node');

      for (final client in [
        phone.stack.defaultClient,
        await phone.preferencesClient,
      ]) {
        final affected = await client.rebuildFromOpLog();
        await phone.host!.projector.project(affected);

        expect((await titleClock(phone, _outcomeBeforeEnrolment))[2], nodeId);
        expect(await themeClock(), [nodeId]);
        expect(await todoCountFor(phone, _outcomeBeforeEnrolment), 1);
        expect(await theme(phone), '"dark"');
      }
    });

    test('a page name another device minted survives a rebuild', () async {
      final phone = await enrolledPhoneWithBothWorkspaces();
      await phone.host!.applyRemote('vault', [
        Change(
          collection: vaultOutcomePageNamesCollection,
          entityId: _outcomeAfterEnrolment,
          fields: {
            'file_stem':
                ClockedValue('call-sam', Hlc(clock.asDateTime.millisecondsSinceEpoch, 0, 'a' * 32)),
          },
        ),
      ]);
      final before =
          await mergeStateOf(phone, vaultOutcomePageNamesCollection);
      expect(before.join(), contains('call-sam'));

      final affected = await phone.stack.defaultClient.rebuildFromOpLog();
      await phone.host!.projector.project(affected);

      expect(
          await mergeStateOf(phone, vaultOutcomePageNamesCollection), before);
    });

    test('rebuilding preferences keeps the GTD merge state and rows', () async {
      final phone = await enrolledPhoneWithBothWorkspaces();
      final gtdBefore = await mergeStateOf(phone, 'todos');
      expect(gtdBefore.join(), contains(_outcomeAfterEnrolment));

      final affected = await (await phone.preferencesClient).rebuildFromOpLog();
      await phone.host!.projector.project(affected);

      expect(affected.map((entity) => entity.collection).toSet(),
          {'user_preferences'});
      expect(await mergeStateOf(phone, 'todos'), gtdBefore);
      expect(await todoCount(phone), 1);
      expect(await theme(phone), '"dark"');
    });

    test('rebuilding GTD keeps the preferences merge state and rows', () async {
      final phone = await enrolledPhoneWithBothWorkspaces();
      final preferencesBefore = await mergeStateOf(phone, 'user_preferences');
      expect(preferencesBefore.join(), contains('theme'));

      final affected = await phone.stack.defaultClient.rebuildFromOpLog();
      await phone.host!.projector.project(affected);

      expect(affected.map((entity) => entity.collection),
          isNot(contains('user_preferences')));
      expect(await mergeStateOf(phone, 'user_preferences'), preferencesBefore);
      expect(await theme(phone), '"dark"');
      expect(await todoCount(phone), 1);
    });

    group('keeps what no op names, whichever device stamped it (#1629)', () {
      /// Another device's node id: what a vault page carries.
      final otherDevice = 'f' * 32;
      const imported = '99999999-9999-4999-8999-999999999999';

      Hlc otherClock() {
        clock.advance(1000);
        return Hlc(clock.asDateTime.millisecondsSinceEpoch, 0, otherDevice);
      }

      Change importedOutcome() {
        final hlc = otherClock();
        return Change(
          collection: 'todos',
          entityId: imported,
          fields: {
            'title': ClockedValue('From the vault', hlc),
            'user_id': ClockedValue(_userId, hlc),
            'created_at':
                ClockedValue(clock.asDateTime.toUtc().toIso8601String(), hlc),
          },
        );
      }

      Future<void> importFromVault(StackPhone phone, Change change) async {
        expect(await phone.host!.applyRemote('vault', [change]), isEmpty);
      }

      Future<void> rebuild(StackPhone phone) async {
        final affected = await phone.stack.defaultClient.rebuildFromOpLog();
        await phone.host!.projector.project(affected);
      }

      Future<List<String>> titles(StackPhone phone, String id) async => [
            for (final row in await phone.domain
                .customSelect('SELECT title FROM todos WHERE id = ?',
                    variables: [Variable<String>(id)])
                .get())
              row.read<String>('title'),
          ];

      /// The `op_log` rows of the default Workspace.
      Future<List<OpLogRow>> loggedRows(StackPhone phone) =>
          (phone.syncStore.select(phone.syncStore.opLog)
                ..where((row) => row.workspaceId
                    .equals(phone.stack.defaultClient.workspaceId)))
              .get();

      test('an imported Outcome survives', () async {
        final phone = await enrolledPhoneWithBothWorkspaces();
        await importFromVault(phone, importedOutcome());
        final before = await mergeStateOf(phone, 'todos');

        await rebuild(phone);

        expect(await mergeStateOf(phone, 'todos'), before);
        expect(await titles(phone, imported), ['From the vault']);
      });

      test('an imported retitle, then an imported removal, of a logged '
          'Outcome both survive', () async {
        final phone = await enrolledPhoneWithBothWorkspaces();
        await importFromVault(
          phone,
          Change(
            collection: 'todos',
            entityId: _outcomeAfterEnrolment,
            fields: {
              'title': ClockedValue('Retitled in the vault', otherClock()),
            },
          ),
        );
        var before = await mergeStateOf(phone, 'todos');

        await rebuild(phone);

        expect(await mergeStateOf(phone, 'todos'), before);
        expect(await titles(phone, _outcomeAfterEnrolment),
            ['Retitled in the vault']);

        await importFromVault(
          phone,
          Change(
            collection: 'todos',
            entityId: _outcomeAfterEnrolment,
            tombstone: otherClock(),
          ),
        );
        before = await mergeStateOf(phone, 'todos');

        await rebuild(phone);

        expect(await mergeStateOf(phone, 'todos'), before);
        expect(await titles(phone, _outcomeAfterEnrolment), isEmpty);
      });

      test('a signed-in write that was not pulled back survives', () async {
        final phone = await enrolledPhoneWithBothWorkspaces();
        await writeOutcome(phone, _outcomeBeforeEnrolment);
        await phone.host!.drain();
        final before = await mergeStateOf(phone, 'todos');
        expect(
            (await titleClock(phone, _outcomeBeforeEnrolment))[2],
            isNot(phone.host!.deviceNodeId),
            reason: 'precondition: stamped by the member id');

        await rebuild(phone);

        expect(await mergeStateOf(phone, 'todos'), before);
        expect(await titles(phone, _outcomeBeforeEnrolment),
            ['Write the thing']);
      });

      test('a refused op is dropped while an import beside it is kept',
          () async {
        final phone = await enrolledPhoneWithBothWorkspaces();
        await (phone.syncStore.update(phone.syncStore.opLog)
              ..where((row) => row.workspaceId
                  .equals(phone.stack.defaultClient.workspaceId)))
            .write(OpLogCompanion(
          refusedReason: Value(SyncRejectionReason.hlcInTheFuture.code),
          appliedAt: const Value(null),
        ));
        await importFromVault(phone, importedOutcome());

        await rebuild(phone);

        expect(await titles(phone, _outcomeAfterEnrolment), isEmpty);
        expect(await titles(phone, imported), ['From the vault']);
      });

      test('plaintext content whose epoch key is learned later is dropped',
          () async {
        final phone = await enrolledPhoneWithBothWorkspaces();
        final workspaceId = phone.stack.defaultClient.workspaceId;
        final keys = await phone.workspaceKeys.read(workspaceId);
        await phone.workspaceKeys.clear(workspaceId);
        await writeOutcome(phone, _outcomeBeforeEnrolment);
        await phone.stack.defaultClient.flushOutbox();
        await phone.stack.defaultClient.pull();
        expect(await titles(phone, _outcomeBeforeEnrolment), hasLength(1),
            reason: 'precondition: the plaintext write was applied');
        await phone.workspaceKeys.write(
            workspaceId, keys.isEmpty ? {0: Uint8List(32)} : keys);

        await rebuild(phone);

        expect(await titles(phone, _outcomeBeforeEnrolment), isEmpty);
      });

      test('a change taken upstream is judged again', () async {
        final phone = await enrolledPhoneWithBothWorkspaces();
        final store = phone.syncStore;
        final logged = (await loggedRows(phone)).where((row) =>
            OpHeader.parse(splitEnvelope(row.envelope).header).opClass ==
            opClassContent);
        final row = logged.single;
        final header = OpHeader.parse(splitEnvelope(row.envelope).header);
        await (store.delete(store.opLog)
              ..where((r) =>
                  r.workspaceId.equals(row.workspaceId) &
                  r.seq.equals(row.seq)))
            .go();
        await store.into(store.quarantinedOps).insert(
              QuarantinedOpsCompanion.insert(
                workspaceId: row.workspaceId,
                seq: Value(row.seq),
                reason: SyncRejectionReason.noLiveGrant.code,
                detail: 'taken upstream',
                envelope: row.envelope,
                detectedAt: clock.asDateTime,
                authorMemberId: Value(header.authorMemberId),
                authorSeq: Value(header.authorSeq),
                resolution: Value(AlarmResolution.tookUpstream.code),
              ),
            );

        await rebuild(phone);

        expect(await titles(phone, _outcomeAfterEnrolment),
            ['Write the thing']);

        // Before any Grant: the replay refuses the change now.
        await store.update(store.quarantinedOps)
            .write(const QuarantinedOpsCompanion(seq: Value(0)));

        await rebuild(phone);

        expect(await titles(phone, _outcomeAfterEnrolment), isEmpty);
      });

      // A preference's `key` picks its merge rule, and a change that carries a
      // `value` without one is refused. A rebuild must not carry one that way.
      group('a preference value whose key an op names', () {
        const snooze = 'planning_notification_snoozed_until';
        const at18 = '"2027-06-01T18:00:00.000Z"';
        const at20 = '"2027-06-01T20:00:00.000Z"';

        /// Set the snooze here, and let the log learn of it.
        Future<void> setSnooze(StackPhone phone, String? value) async {
          clock.advance(1000);
          await phone.domain.userPreferencesDao.set(_userId, snooze, value);
          await (await phone.preferencesClient).flushOutbox();
          await (await phone.preferencesClient).pull();
        }

        Future<String> snoozeEntityId(StackPhone phone) async =>
            (await phone.syncStore.customSelect(
              'SELECT entity_id FROM reduced_fields '
              "WHERE collection = 'user_preferences' AND field = 'key' "
              'AND value_json = ?',
              variables: [Variable<String>(jsonEncode(snooze))],
            ).getSingle())
                .read<String>('entity_id');

        /// Another device's later snooze, from a page.
        Future<void> importSnooze(StackPhone phone) async {
          final entityId = await snoozeEntityId(phone);
          final hlc = otherClock();
          await importFromVault(
            phone,
            Change(
              collection: 'user_preferences',
              entityId: entityId,
              fields: {
                'key': ClockedValue(snooze, hlc),
                'value': ClockedValue(at20, hlc),
              },
            ),
          );
        }

        Future<void> rebuildPreferences(StackPhone phone) async {
          final client = await phone.preferencesClient;
          await phone.host!.projector.project(await client.rebuildFromOpLog());
        }

        Future<String?> snoozedUntil(StackPhone phone) =>
            phone.domain.userPreferencesDao.get(_userId, snooze);

        test('is kept under a cleared snooze, which stays cleared', () async {
          final phone = await enrolledPhoneWithBothWorkspaces();
          await setSnooze(phone, at18);
          await importSnooze(phone);
          await setSnooze(phone, null);
          final before = await mergeStateOf(phone, 'user_preferences');

          await rebuildPreferences(phone);

          expect(await mergeStateOf(phone, 'user_preferences'), before);
          expect(await snoozedUntil(phone), isNull);
        });

        test('is left out when every op naming the key is refused', () async {
          final phone = await enrolledPhoneWithBothWorkspaces();
          await setSnooze(phone, at18);
          await importSnooze(phone);
          await setSnooze(phone, null);
          final preferences = (await phone.preferencesClient).workspaceId;
          await (phone.syncStore.update(phone.syncStore.opLog)
                ..where((row) => row.workspaceId.equals(preferences)))
              .write(OpLogCompanion(
            refusedReason: Value(SyncRejectionReason.hlcInTheFuture.code),
            appliedAt: const Value(null),
          ));

          await rebuildPreferences(phone);
          final rebuilt = await mergeStateOf(phone, 'user_preferences');

          expect(rebuilt.join(), isNot(contains(snooze)));
          expect(rebuilt.join(), isNot(contains('2027-06-01T20')));
          expect(await snoozedUntil(phone), isNull);
          await rebuildPreferences(phone);
          expect(await mergeStateOf(phone, 'user_preferences'), rebuilt);
        });
      });
    });
  });

  group('rows that predate the host', () {
    Future<List<List<Object?>>> realClocks(StackPhone phone) async => [
          for (final row in await phone.syncStore
              .customSelect('SELECT collection, entity_id, field, wall_ms, '
                  'counter, member_id_hex FROM field_clocks WHERE wall_ms > 0 '
                  'ORDER BY collection, entity_id, field')
              .get())
            [
              row.read<String>('collection'),
              row.read<String>('entity_id'),
              row.read<String>('field'),
              row.read<int>('wall_ms'),
              row.read<int>('counter'),
              row.read<String>('member_id_hex'),
            ],
        ];

    test('seeded, then enrolled: every row reaches the log, once', () async {
      final phone = await hostedPhone();
      await writeRowInEveryCollection(phone.domain);
      await phone.host!.ensureMergeStateSeeded();
      expect(_contentOpCount(server), 0, reason: 'seeding authors nothing');

      await phone.enrolAsFirstDevice();
      expect(await phone.activate(), SyncActivation.active);

      final afterEnrolment = _contentOpCount(server);
      expect(afterEnrolment, greaterThan(0));
      expect(
          (await titleClock(phone, preHostOutcomeId))[2],
          phone.stack.identity.memberIdHex,
          reason: 'the upload re-asserted the seeded row under the member id');

      await phone.stack.defaultClient.flushOutbox();
      expect(_contentOpCount(server), afterEnrolment,
          reason: 'nothing is authored a second time');
    });

    test('a value the log already holds beats the device\'s seeded one',
        () async {
      const passphrase = 'correct horse battery staple';
      final first = await hostedPhone();
      await first.enrolAsFirstDevice(passphrase: passphrase);
      expect(await first.activate(), SyncActivation.active);
      await first.domain.userPreferencesDao.set(_userId, 'theme', '"dark"');
      await (await first.preferencesClient).flushOutbox();

      final second = await StackPhone.create(
        label: 'B',
        userId: _userId,
        server: server,
        clock: clock,
        hosted: true,
      );
      addTearDown(second.close);
      final entityId = preferenceEntityId(
          userPreferencesWorkspaceId(_userId), 'theme');
      await second.domain.customInsert(
        'INSERT INTO user_preferences (id, user_id, "key", value, updated_at) '
        "VALUES (?, ?, 'theme', '\"light\"', '2026-01-01T00:00:00.000Z')",
        variables: [Variable<String>(entityId), Variable<String>(_userId)],
      );
      await second.host!.ensureMergeStateSeeded();

      await second.enrolWithPassphrase(passphrase);
      expect(await second.activate(), SyncActivation.active);

      Future<String> storedValue(StackPhone phone) async => (await phone
              .syncStore
              .customSelect("SELECT value_json FROM reduced_fields "
                  "WHERE entity_id = ? AND field = 'value'",
                  variables: [Variable<String>(entityId)])
              .getSingle())
          .read<String>('value_json');
      expect(await storedValue(second), await storedValue(first),
          reason: 'the account\'s value won; the floor-clock seed lost');
      expect(
          (await second.domain.customSelect(
                  "SELECT value FROM user_preferences WHERE \"key\" = 'theme'")
              .getSingle())
              .read<String>('value'),
          '"dark"');
    });

    test('on an enrolled device the pass changes no existing clock and authors '
        'no op', () async {
      final phone = await hostedPhone();
      await phone.enrolAsFirstDevice();
      expect(await phone.activate(), SyncActivation.active);
      await writeOutcome(phone, _outcomeAfterEnrolment);
      await phone.stack.defaultClient.flushOutbox();
      // A second flush settles any housekeeping the first one leaves behind, so
      // the baseline below is what the pass is compared against.
      await phone.stack.defaultClient.flushOutbox();
      final clocksBefore = await realClocks(phone);
      final opsBefore = _contentOpCount(server);
      // `op_log` also records ops pulled back from the server, so it can grow
      // with no authoring on this device; the server's own count cannot.
      final storedOpsBefore = server.storedOps.length;
      expect(clocksBefore, isNotEmpty);

      await phone.host!.ensureMergeStateSeeded();
      await phone.stack.defaultClient.flushOutbox();

      expect(await realClocks(phone), clocksBefore);
      expect(_contentOpCount(server), opsBefore);
      expect(server.storedOps.length, storedOpsBefore,
          reason: 'no op of any class was authored');
    });
  });
}
