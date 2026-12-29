/// A removal re-asserted at the clock of the link it removes (issue #1402).
///
/// The exclusive-link repair drops the losing link and authors a tombstone for
/// it. Stamped with the repairing device's fresh clock, that tombstone would
/// bury a later assignment made elsewhere while the repair was in flight — so
/// the removal carries the removed link's *own* clock, and a later assignment
/// beats it.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart' show todoTagsCollection;
import 'package:jeeves/sync/envelope.dart'
    show OpHeader, opClassCompaction, parseBody, splitEnvelope;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace, todoTagIdFor;
import 'package:jeeves/sync/op_payload.dart';
import 'package:jeeves/sync/sync_rejection.dart'
    show SyncRejection, SyncRejectionReason;
import 'package:uuid/uuid.dart';

import '../test_helpers.dart';
import 'harness/reduced_state.dart' show domainRows;
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const String _userId = 'sim-user';

String _id(String label) =>
    const Uuid().v5(jeevesWorkspaceNamespace, 'sim/$label');

void main() {
  setUpAll(configureSqliteForTests);

  late SimWorkspace workspace;
  late SimDevice a;
  late SimDevice b;

  setUp(() async {
    workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    a = workspace.a;
    b = workspace.b;
    await workspace.syncAll();
  });

  Future<String> outcomeOn(SimDevice device, String label) async {
    final id = _id(label);
    await device.domain.todoDao.insertOutcome(
      id: id,
      title: 'Outcome $label',
      userId: _userId,
      now: device.clock.asDateTime,
    );
    return id;
  }

  Future<String> folderOn(SimDevice device, String label) async {
    final id = _id(label);
    await device.domain.tagDao.upsertTag(TagsCompanion(
      id: Value(id),
      name: Value('Folder $label'),
      type: const Value('project'),
      userId: const Value(_userId),
    ));
    return id;
  }

  /// The clock the link was asserted at, as merge state holds it.
  Future<Hlc?> linkClock(SimDevice device, String todoId, String tagId) async {
    final row = await device.syncStore
        .customSelect(
          'SELECT wall_ms, counter, member_id_hex FROM field_clocks '
          "WHERE collection = '$todoTagsCollection' AND entity_id = ? "
          'ORDER BY wall_ms DESC, counter DESC, member_id_hex DESC LIMIT 1',
          variables: [Variable<String>(todoTagIdFor(todoId, tagId))],
        )
        .getSingleOrNull();
    if (row == null) return null;
    return Hlc(
      row.read<int>('wall_ms'),
      row.read<int>('counter'),
      row.read<String>('member_id_hex'),
    );
  }

  Future<List<Map<String, Object?>>> linksOf(
    SimDevice device,
    String todoId,
  ) async =>
      (await domainRows(device.domain, 'todo_tags'))
          .where((row) => row['todo_id'] == todoId)
          .toList();

  test('a removal re-asserted at the removed link\'s own clock is a class-4 '
      'op carrying that clock', () async {
    final outcome = await outcomeOn(a, 'reassert-outcome');
    final folder = await folderOn(a, 'reassert-folder');
    await a.domain.tagDao.enforceSingleProject(outcome, _userId, folder);
    await workspace.syncAll();

    final clock = await linkClock(a, outcome, folder);
    expect(clock, isNotNull, reason: 'the link was asserted, so it has a clock');

    await b.client.captureReassertedTombstone(
      collection: todoTagsCollection,
      entityId: todoTagIdFor(outcome, folder),
      tombstoneClock: clock!,
    );

    final authored = await b.client.authoredEnvelopes();
    final parts = splitEnvelope(authored.last);
    expect(
      OpHeader.parse(parts.header).opClass,
      opClassCompaction,
      reason: 'only a class-4 op carries a tombstone clock of its own',
    );
    final payload = OpPayload.decode(parseBody(parts.body));
    expect(payload.tombstone, isTrue);
    expect(
      payload.tombstoneHlc,
      clock,
      reason: 'the removal carries the clock of the link it removes, not the '
          'clock of the device that repairs it',
    );
  });

  test('a removal\'s fields each carry the removal\'s clock', () async {
    final outcome = await outcomeOn(a, 'reassert-fields');
    final folder = await folderOn(a, 'reassert-fields-folder');
    await a.domain.tagDao.enforceSingleProject(outcome, _userId, folder);
    await workspace.syncAll();
    final clock = (await linkClock(a, outcome, folder))!;

    await b.client.captureReassertedTombstone(
      collection: todoTagsCollection,
      entityId: todoTagIdFor(outcome, folder),
      tombstoneClock: clock,
      fields: {'todo_id': outcome},
    );

    final authored = await b.client.authoredEnvelopes();
    final payload =
        OpPayload.decode(parseBody(splitEnvelope(authored.last).body));
    expect(payload.fields.keys, ['todo_id']);
    expect(payload.clockFor('todo_id'), clock);
  });

  test('a removal re-asserted at a clock ahead of this device\'s own clock is '
      'stamped after it', () async {
    final outcome = await outcomeOn(a, 'reassert-outcome');
    final folder = await folderOn(a, 'reassert-folder');
    await a.domain.tagDao.enforceSingleProject(outcome, _userId, folder);
    await workspace.syncAll();

    // The link's clock is ahead of this device's own clock: a peer made it, or
    // it was made before a restart that left this device's wall clock behind.
    final ahead = Hlc(
      workspace.clock.nowMs + 60000,
      0,
      '0123456789abcdef0123456789abcdef',
    );

    await b.client.captureReassertedTombstone(
      collection: todoTagsCollection,
      entityId: todoTagIdFor(outcome, folder),
      tombstoneClock: ahead,
    );

    final authored = await b.client.authoredEnvelopes();
    final parts = splitEnvelope(authored.last);
    final payload = OpPayload.decode(parseBody(parts.body));
    expect(payload.tombstoneHlc, ahead,
        reason: 'the removal is about the link, so it keeps the link\'s clock');
    expect(
      payload.hlc > ahead,
      isTrue,
      reason: 'the stamp has to sort after the clock the removal is about, or '
          'the op carries a stamp older than its own removal',
    );
  });

  test('a removal re-asserted at a clock beyond the skew bound leaves this '
      'device\'s own clock where it is', () async {
    final outcome = await outcomeOn(a, 'reassert-outcome');
    final folder = await folderOn(a, 'reassert-folder');
    await a.domain.tagDao.enforceSingleProject(outcome, _userId, folder);
    await workspace.syncAll();

    // The link's clock is beyond the reducer's skew bound: this device's wall
    // clock has fallen more than the bound behind the clock it stored.
    final beyond = Hlc(
      workspace.clock.nowMs + defaultFutureSkewBoundMs * 2,
      0,
      '0123456789abcdef0123456789abcdef',
    );

    await expectLater(
      b.client.captureReassertedTombstone(
        collection: todoTagsCollection,
        entityId: todoTagIdFor(outcome, folder),
        tombstoneClock: beyond,
      ),
      throwsA(
        isA<SyncRejection>().having(
          (rejection) => rejection.reason,
          'reason',
          SyncRejectionReason.hlcInTheFuture,
        ),
      ),
      reason: 'a removal whose stamp cannot sort after the clock it is about is '
          'not authored at all, and the refusal is one the op-log bridge can '
          'settle rather than meet again on every start',
    );
    expect(b.hlc.send().wallMs, workspace.clock.nowMs,
        reason: 'the clock is not moved past a floor beyond the skew bound: a '
            'stamp past the bound would be refused by the reducer that would '
            'apply it, and this device\'s own writes would go with it');
  });

  test('a removal re-asserted at the removed link\'s clock takes the link off '
      'both devices', () async {
    final outcome = await outcomeOn(a, 'reassert-outcome');
    final folder = await folderOn(a, 'reassert-folder');
    await a.domain.tagDao.enforceSingleProject(outcome, _userId, folder);
    await workspace.syncAll();

    final clock = await linkClock(a, outcome, folder);
    expect(clock, isNotNull);

    await b.client.captureReassertedTombstone(
      collection: todoTagsCollection,
      entityId: todoTagIdFor(outcome, folder),
      tombstoneClock: clock!,
    );
    await workspace.syncAll();

    expect(await linksOf(a, outcome), isEmpty,
        reason: 'the removal reaches the device that made the assignment');
    expect(await linksOf(b, outcome), isEmpty);
  });

  test('a later assignment beats a removal re-asserted at an earlier clock',
      () async {
    final outcome = await outcomeOn(a, 'reassert-outcome');
    final folder = await folderOn(a, 'reassert-folder');
    await a.domain.tagDao.enforceSingleProject(outcome, _userId, folder);
    await workspace.syncAll();

    final clock = await linkClock(a, outcome, folder);
    expect(clock, isNotNull);

    // The assignment is made again, later, while the repair is in flight.
    workspace.clock.advance(60000);
    await a.domain.tagDao.enforceSingleProject(outcome, _userId, folder);
    await workspace.syncAll();

    final laterClock = await linkClock(a, outcome, folder);
    expect(laterClock, isNotNull);
    expect(laterClock!, isNot(clock),
        reason: 'the second assignment is asserted at a clock of its own');

    await b.client.captureReassertedTombstone(
      collection: todoTagsCollection,
      entityId: todoTagIdFor(outcome, folder),
      tombstoneClock: clock!,
    );
    await workspace.syncAll();

    expect(await linksOf(a, outcome), hasLength(1),
        reason: 'the later assignment is not buried by the removal');
    expect(await linksOf(b, outcome), hasLength(1));
    expect(await linkClock(a, outcome, folder), laterClock,
        reason: 'the removal landed, and the link kept the later clock');
  });

  test('a removal re-asserted at a clock that is not older than the op\'s own '
      'is refused, and authors nothing', () async {
    final outcome = await outcomeOn(a, 'reassert-outcome');
    final folder = await folderOn(a, 'reassert-folder');
    await a.domain.tagDao.enforceSingleProject(outcome, _userId, folder);
    await workspace.syncAll();

    final clock = await linkClock(a, outcome, folder);
    expect(clock, isNotNull);

    final before = (await b.client.authoredEnvelopes()).length;
    await expectLater(
      b.client.captureReassertedTombstone(
        collection: todoTagsCollection,
        entityId: todoTagIdFor(outcome, folder),
        tombstoneClock: clock!,
        clock: clock,
      ),
      throwsArgumentError,
    );
    expect((await b.client.authoredEnvelopes()).length, before,
        reason: 'a refused removal authors nothing');
  });
}
