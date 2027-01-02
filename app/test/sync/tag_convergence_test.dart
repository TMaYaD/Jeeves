/// Two devices, one Tag name: the domain store converges rather than raising.
///
/// Tag ids are client-random UUIDv4 by protocol policy (`sync/ids.dart`), so two
/// devices that each create "Alice"/`person` offline fork into two *entities* by
/// design — and since People are `Tag(type='person')` (CONTEXT.md), every person
/// a user adds on two devices takes this path. Before #605 the projector's bare
/// `INSERT INTO tags` hit `UNIQUE (name, type)` and raised `SqliteException(2067)`
/// out of `SyncClient.pull()`, rolling back **every** entity in the batch and
/// leaving a permanent hole in the read model.
///
/// The convergence rule under test: the duplicate is representable, and the
/// `DomainReconciler` folds the group onto `MIN(id)` by authoring real ops, so
/// every peer converges rather than only the device that noticed. Nothing here is
/// stubbed — real DAOs, real crypto, real transport, real reduce and project
/// path — so a claim this file makes is a claim about production.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/habit_dao.dart'
    show defaultNewHabitCommitment;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/sync/domain_reconciler.dart';
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace;
import 'package:uuid/uuid.dart';

import '../test_helpers.dart';
import 'harness/reduced_state.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const String _userId = 'sim-user';

/// Entity ids are canonical lowercase UUIDs on the wire — `capture()` runs the
/// same codec a receiver does and refuses anything else — so fixture ids are
/// derived rather than hand-written.
String _id(String label) =>
    const Uuid().v5(jeevesWorkspaceNamespace, 'sim/$label');

/// Three derived ids in lexicographic order, which is the order `MIN(id)` ranks
/// them in.
///
/// Pinning the *expected winner* by construction rather than by a literal is what
/// keeps "the survivor is the minimum" a statement about the rule instead of about
/// whichever uuid the namespace happened to produce.
List<String> _idsInMinOrder(List<String> labels) =>
    [for (final label in labels) _id(label)]..sort();

void main() {
  setUpAll(configureSqliteForTests);

  /// Rows of [table] on every device, as full maps — the shape a cross-device
  /// equality assertion compares.
  Future<List<List<Map<String, Object?>>>> rowsOnEach(
    List<SimDevice> devices,
    String table, {
    String orderBy = 'id',
  }) async =>
      [
        for (final device in devices)
          await domainRows(device.domain, table, orderBy: orderBy),
      ];

  /// Assert every device in [devices] holds identical rows for [table].
  Future<List<Map<String, Object?>>> expectConverged(
    List<SimDevice> devices,
    String table, {
    String orderBy = 'id',
  }) async {
    final perDevice = await rowsOnEach(devices, table, orderBy: orderBy);
    for (var index = 1; index < perDevice.length; index++) {
      expect(perDevice[index], perDevice.first,
          reason: '$table diverged between ${devices.first.label} and '
              '${devices[index].label}');
    }
    return perDevice.first;
  }

  /// Assert the substrate agrees too, not only the read model: a projection that
  /// matched over a reduced state that did not would be a coincidence.
  Future<void> expectReducedStateAgrees(List<SimDevice> devices) async {
    final canonical = <String>[
      for (final device in devices) await canonicalReducedState(device.database),
    ];
    for (var index = 1; index < canonical.length; index++) {
      expect(canonical[index], canonical.first,
          reason: 'reduced state diverged between ${devices.first.label} and '
              '${devices[index].label}');
    }
  }

  /// Everything that can still move, per device - the fixpoint [settle] watches.
  ///
  /// Reduced state, **and** the log and outbox depths. Reduced state alone is
  /// not enough, and the gap is not academic: an op can be delivered and *lose*
  /// its LWW race, growing the receiver's log while leaving its reduced state
  /// byte-identical. Three devices each authoring the same deterministic rehome
  /// do precisely that, so a reduced-state-only fingerprint reports a fixpoint a
  /// round or two before the ops have finished propagating - and the read models
  /// already agree by then, which is what makes the miss so quiet.
  ///
  /// Both depths only grow or drain, and authoring stops once the convergence
  /// passes find nothing, so the loop terminates.
  Future<String> convergenceFingerprint(List<SimDevice> devices) async {
    final parts = <String>[];
    for (final device in devices) {
      final depths = await device.database
          .customSelect('SELECT (SELECT COUNT(*) FROM op_log) AS ops, '
              '(SELECT COUNT(*) FROM outbox WHERE sent_at IS NULL) AS unsent')
          .getSingle();
      parts.add('${device.label}='
          '${depths.read<int>('ops')}ops/'
          '${depths.read<int>('unsent')}unsent/'
          '${await canonicalReducedState(device.database)}');
    }
    return parts.join('|');
  }

  /// Sync [order] repeatedly until a whole round changes nothing anywhere.
  ///
  /// A real fixpoint, not a round count that is assumed to be enough. The fold is
  /// a *write*: its ops are authored at a pull tail, so they only leave the device
  /// on a later push, and how many rounds that takes depends on the arrival order
  /// each test is staging — which is the thing under test rather than a constant
  /// to hard-code. Stopping short would let a test assert cross-device equality
  /// over a state both devices were still part-way through, and pass.
  ///
  /// The explicit device order is preserved, because it is what makes "both
  /// arrival orders" expressible.
  ///
  /// [maxRounds] is a safety limit rather than a target: reaching it means the
  /// passes are not converging, which is a failure to report and not a longer
  /// wait to endure.
  Future<void> settle(List<SimDevice> order, {int maxRounds = 12}) async {
    var before = await convergenceFingerprint(order);
    for (var round = 1; round <= maxRounds; round++) {
      for (final device in order) {
        await device.syncIfOnline();
      }
      final after = await convergenceFingerprint(order);
      if (after == before) return;
      before = after;
    }
    fail('sync did not reach a fixpoint in $maxRounds rounds over '
        '${order.map((device) => device.label).join(", ")} — the convergence '
        'passes are still authoring, which is the failure this bound is for');
  }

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

  /// Create a tag with a **pinned** id through the ordinary DAO write path, so a
  /// test can say which id `MIN(id)` must pick.
  Future<void> tagWithId(
    SimDevice device,
    String tagId, {
    String name = 'Alice',
    String type = 'person',
  }) =>
      device.domain.tagDao.upsertTag(TagsCompanion(
        id: Value(tagId),
        name: Value(name),
        type: Value(type),
        color: const Value('#ff8800'),
        userId: const Value(_userId),
      ));

  Future<List<Map<String, Object?>>> personTags(SimDevice device) async =>
      domainRows(device.domain, 'tags')
          .then((rows) => rows.where((r) => r['type'] == 'person').toList());

  group('two devices, one Tag name', () {
    late SimWorkspace workspace;
    late SimDevice a;
    late SimDevice b;

    setUp(() async {
      workspace = await SimWorkspace.create();
      // Registered here rather than as a group `tearDown` over the `late` field:
      // `SimWorkspace.create` runs two full enrolment ceremonies and can throw,
      // and a teardown that read the unassigned `late` would die with a
      // `LateInitializationError` that buries the real failure — while two
      // devices' stores leaked.
      addTearDown(workspace.close);
      a = workspace.a;
      b = workspace.b;
      // Settle enrolment before the scenario, so the batch under test carries
      // only the scenario's own ops.
      await workspace.syncAll();
    });

    test(
        "a peer's duplicate (name, type) Tag converges, and the rest of its "
        'batch survives', () async {
      // AC-2: an unrelated Outcome rides in the *same* batch as the duplicate
      // Tag. Before #605 the projector's raise rolled the whole batch back, so
      // this Outcome is what proves the batch is no longer collateral damage.
      b.goOffline();
      final outcomeA = await outcomeOn(a, 'outcome-a');
      final unrelatedA = await outcomeOn(a, 'unrelated-a');
      final tagA =
          await a.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      await a.domain.tagDao.assignTag(outcomeA, tagA, _userId);

      final outcomeB = await outcomeOn(b, 'outcome-b');
      final unrelatedB = await outcomeOn(b, 'unrelated-b');
      final tagB =
          await b.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      await b.domain.tagDao.assignTag(outcomeB, tagB, _userId);

      // Two entities, by design (`sync/ids.dart`): random ids, same pair.
      expect(tagA, isNot(tagB));

      b.goOnline();
      // The assertion is that this does not throw. Before #605 it raised
      // SqliteException(2067) out of `pull()`.
      await settle([a, b]);

      // AC-1/AC-2: one Tag, the same one, on both devices.
      final tags = await expectConverged([a, b], 'tags');
      final alice = tags.where((row) => row['name'] == 'Alice').toList();
      expect(alice, hasLength(1), reason: 'the duplicate pair did not fold');
      final survivor = alice.single['id'];
      expect(survivor, [tagA, tagB].reduce((x, y) => x.compareTo(y) <= 0 ? x : y),
          reason: 'the survivor is MIN(id) over the group');

      // AC-3: neither device's assignment was lost, and both sit on the survivor.
      final junctions = await expectConverged([a, b], 'todo_tags');
      expect(
        junctions.map((row) => row['todo_id']).toSet(),
        {outcomeA, outcomeB},
      );
      expect(junctions.map((row) => row['tag_id']).toSet(), {survivor});

      // The rest of the batch: present on both, which it was not while the
      // projector raised.
      final outcomes = await expectConverged([a, b], 'todos');
      expect(
        outcomes.map((row) => row['id']).toSet(),
        {outcomeA, outcomeB, unrelatedA, unrelatedB},
      );

      await expectReducedStateAgrees([a, b]);
    });

    test('MIN(id) wins over reference count', () async {
      // The ranking this replaces — `ref_count DESC, id ASC` — is *device-local*:
      // two devices folding concurrently would pick different survivors, each
      // tombstone the other's, and kill both Tags. So the tag with FEWER
      // references must win when its id is smaller.
      final ids = _idsInMinOrder(['tag-small', 'tag-large']);
      final smaller = ids.first;
      final larger = ids.last;

      b.goOffline();
      // A holds the *heavily referenced* tag, under the LARGER id.
      await tagWithId(a, larger);
      for (final label in ['ref-1', 'ref-2', 'ref-3']) {
        final outcome = await outcomeOn(a, label);
        await a.domain.tagDao.assignTag(outcome, larger, _userId);
      }
      // B holds one reference, under the SMALLER id.
      await tagWithId(b, smaller);
      final loneOutcome = await outcomeOn(b, 'ref-lone');
      await b.domain.tagDao.assignTag(loneOutcome, smaller, _userId);

      b.goOnline();
      await settle([a, b]);

      final alice = await personTags(a);
      expect(alice, hasLength(1));
      expect(alice.single['id'], smaller,
          reason: 'MIN(id) must win; a ref-count ranking would pick $larger');
      await expectConverged([a, b], 'tags');

      // Every one of the four assignments landed on the survivor.
      final junctions = await expectConverged([a, b], 'todo_tags');
      expect(junctions, hasLength(4));
      expect(junctions.map((row) => row['tag_id']).toSet(), {smaller});
    });

    test('a tag hint on the losing tag is rehomed onto the survivor', () async {
      // `capture_tags` is the junction `merge`/`dedupeTags` both used to orphan
      // (#645). The fold repoints it, so a tag hint recorded against the loser is
      // still a tag hint after convergence.
      final ids = _idsInMinOrder(['hint-small', 'hint-large']);
      b.goOffline();
      await tagWithId(a, ids.first);
      await tagWithId(b, ids.last);
      final captureId = _id('capture-b');
      await b.domain.captureDao.insertCapture(CapturesCompanion(
        id: Value(captureId),
        title: const Value('ring Alice back'),
        captureSource: const Value('voice'),
        userId: const Value(_userId),
        createdAt: Value(b.clock.asDateTime),
      ));
      await b.domain.captureDao.assignTagHint(captureId, ids.last, _userId);

      b.goOnline();
      await settle([a, b]);

      final hints = await expectConverged([a, b], 'capture_tags');
      expect(hints, hasLength(1));
      expect(hints.single['tag_id'], ids.first,
          reason: 'the hint must follow the fold, not dangle on the loser');
      expect(await personTags(a), hasLength(1));
    });

    test('both arrival orders reach the same rows', () async {
      // Order independence, stated as *identical between two runs* rather than
      // merely internally consistent on each: a fold that picked a device-local
      // survivor would satisfy the weaker claim.
      Future<Map<String, List<Map<String, Object?>>>> run(
        bool aPullsFirst,
      ) async {
        final scenario = await SimWorkspace.create();
        addTearDown(scenario.close);
        await scenario.syncAll();
        final ids = _idsInMinOrder(['order-x', 'order-y']);

        scenario.b.goOffline();
        final outcomeA = await outcomeOn(scenario.a, 'order-outcome-a');
        await tagWithId(scenario.a, ids.last);
        await scenario.a.domain.tagDao.assignTag(outcomeA, ids.last, _userId);
        // A tag hint on the *loser*, so `capture_tags` carries a row the fold has
        // to repoint. Without it the cross-run comparison of that table would be
        // `[] == []` — a column of the claim that is true of any two runs at all.
        final captureA = _id('order-capture-a');
        await scenario.a.domain.captureDao.insertCapture(CapturesCompanion(
          id: Value(captureA),
          title: const Value('ring Alice back'),
          captureSource: const Value('voice'),
          userId: const Value(_userId),
          createdAt: Value(scenario.a.clock.asDateTime),
        ));
        await scenario.a.domain.captureDao
            .assignTagHint(captureA, ids.last, _userId);
        final outcomeB = await outcomeOn(scenario.b, 'order-outcome-b');
        await tagWithId(scenario.b, ids.first);
        await scenario.b.domain.tagDao.assignTag(outcomeB, ids.first, _userId);
        scenario.b.goOnline();

        await settle(aPullsFirst
            ? [scenario.a, scenario.b]
            : [scenario.b, scenario.a]);

        // Every table through `expectConverged`, which asserts the two devices
        // agree *and* hands back the rows they agree on. Reading them off
        // `scenario.a` instead would have let this run pass while `scenario.b`
        // diverged — the run-to-run comparison below only ever saw one peer.
        final rows = {
          'tags': await expectConverged([scenario.a, scenario.b], 'tags'),
          'todo_tags':
              await expectConverged([scenario.a, scenario.b], 'todo_tags'),
          'capture_tags':
              await expectConverged([scenario.a, scenario.b], 'capture_tags'),
        };
        expect(rows['capture_tags'], hasLength(1),
            reason: 'the hint fixture has to survive for its comparison to say '
                'anything');
        expect(rows['capture_tags']!.single['tag_id'], ids.first,
            reason: 'the hint follows the fold onto MIN(id)');
        return rows;
      }

      final aFirst = await run(true);
      final bFirst = await run(false);
      expect(bFirst['tags'], aFirst['tags']);
      expect(bFirst['todo_tags'], aFirst['todo_tags']);
      expect(bFirst['capture_tags'], aFirst['capture_tags']);
    });

    test('a further sync authors nothing and changes nothing', () async {
      // Quiescence, asserted rather than assumed: the fold *writes*, so a fold
      // that re-fired on its own output would author ops for ever.
      b.goOffline();
      final outcomeA = await outcomeOn(a, 'quiet-a');
      final tagA =
          await a.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      await a.domain.tagDao.assignTag(outcomeA, tagA, _userId);
      final outcomeB = await outcomeOn(b, 'quiet-b');
      final tagB =
          await b.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      await b.domain.tagDao.assignTag(outcomeB, tagB, _userId);
      b.goOnline();
      await settle([a, b]);

      Future<int> count(SimDevice device, String table) async => (await device
              .database
              .customSelect('SELECT COUNT(*) AS c FROM $table')
              .getSingle())
          .read<int>('c');

      final before = [
        for (final device in [a, b])
          [await count(device, 'op_log'), await count(device, 'outbox')],
      ];
      final rowsBefore = await rowsOnEach([a, b], 'tags');
      final junctionsBefore = await rowsOnEach([a, b], 'todo_tags');

      await settle([a, b]);

      for (var index = 0; index < 2; index++) {
        final device = [a, b][index];
        expect([await count(device, 'op_log'), await count(device, 'outbox')],
            before[index],
            reason: '${device.label} authored or received ops on a quiet sync');
      }
      expect(await rowsOnEach([a, b], 'tags'), rowsBefore);
      expect(await rowsOnEach([a, b], 'todo_tags'), junctionsBefore);
    });
  });

  group('the retired Label type is retyped on arrival', () {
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

    test("a peer's 'label' Tag becomes 'context' on both devices, link kept",
        () async {
      final outcome = await outcomeOn(a, 'errand-outcome');
      final tagId = _id('errands');
      await tagWithId(a, tagId, name: 'Errands', type: 'label');
      await a.domain.tagDao.assignTag(outcome, tagId, _userId);

      await settle([a, b]);

      final tags = await expectConverged([a, b], 'tags');
      final errands = tags.where((row) => row['name'] == 'Errands').single;
      expect(errands['id'], tagId);
      expect(errands['type'], 'context');
      final junctions = await expectConverged([a, b], 'todo_tags');
      expect(junctions.single['tag_id'], tagId);
      await expectReducedStateAgrees([a, b]);
    });

    test("a 'label' Tag meets a same-name Label: one Label keeps every link",
        () async {
      final ids = _idsInMinOrder(['home-a', 'home-b']);
      b.goOffline();
      final outcomeOne = await outcomeOn(b, 'home-one');
      await tagWithId(b, ids.last, name: 'Home', type: 'context');
      await b.domain.tagDao.assignTag(outcomeOne, ids.last, _userId);

      final outcomeTwo = await outcomeOn(a, 'home-two');
      await tagWithId(a, ids.first, name: 'Home', type: 'label');
      await a.domain.tagDao.assignTag(outcomeTwo, ids.first, _userId);
      final captureId = _id('home-capture');
      await a.domain.captureDao.insertCapture(CapturesCompanion(
        id: Value(captureId),
        title: const Value('call home'),
        captureSource: const Value('voice'),
        userId: const Value(_userId),
        createdAt: Value(a.clock.asDateTime),
      ));
      await a.domain.captureDao.assignTagHint(captureId, ids.first, _userId);

      b.goOnline();
      await settle([a, b]);

      final tags = await expectConverged([a, b], 'tags');
      final home = tags.where((row) => row['name'] == 'Home').toList();
      expect(home, hasLength(1), reason: 'the two Labels did not fold');
      expect(home.single['id'], ids.first, reason: 'MIN(id) survives');
      expect(home.single['type'], 'context');
      final junctions = await expectConverged([a, b], 'todo_tags');
      expect(junctions.map((row) => row['todo_id']).toSet(),
          {outcomeOne, outcomeTwo});
      expect(junctions.map((row) => row['tag_id']).toSet(), {ids.first});
      final hints = await expectConverged([a, b], 'capture_tags');
      expect(hints.single['tag_id'], ids.first);
      await expectReducedStateAgrees([a, b]);
    });
  });

  group('rename, merge and delete from the management screens', () {
    test('reach the other device: no reference to a merged or deleted entry',
        () async {
      final workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      final a = workspace.a;
      final b = workspace.b;
      await workspace.syncAll();

      final renamed = _id('manage-renamed');
      final mergedAway = _id('manage-merged-away');
      final survivor = _id('manage-survivor');
      final deleted = _id('manage-deleted');
      await tagWithId(a, renamed, name: 'Alise');
      await tagWithId(a, mergedAway, name: 'Garden', type: 'project');
      await tagWithId(a, survivor, name: 'Yard', type: 'project');
      await tagWithId(a, deleted, name: 'errand', type: 'context');
      final outcomeOne = await outcomeOn(a, 'manage-one');
      final outcomeTwo = await outcomeOn(a, 'manage-two');
      await a.domain.tagDao.assignTag(outcomeOne, renamed, _userId);
      await a.domain.tagDao.assignTag(outcomeOne, mergedAway, _userId);
      await a.domain.tagDao.assignTag(outcomeTwo, survivor, _userId);
      await a.domain.tagDao.assignTag(outcomeTwo, mergedAway, _userId);
      await a.domain.tagDao.assignTag(outcomeTwo, deleted, _userId);
      final captureId = _id('manage-capture');
      await a.domain.captureDao.insertCapture(CapturesCompanion(
        id: Value(captureId),
        title: const Value('A thought'),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(a.clock.asDateTime),
        updatedAt: Value(a.clock.asDateTime),
      ));
      await a.domain.captureDao.assignTagHint(captureId, mergedAway, _userId);
      await a.domain.captureDao.assignTagHint(captureId, deleted, _userId);
      await settle([a, b]);

      a.clock.advance(1000);
      await a.domain.tagDao.rename(renamed, 'Alicia');
      await a.domain.tagDao.merge(mergedAway, survivor);
      await a.domain.tagDao.deleteTag(deleted);
      await settle([a, b]);

      final tagsOnB = await domainRows(b.domain, 'tags');
      expect(tagsOnB.map((r) => r['id']).toSet(), {renamed, survivor});
      expect(tagsOnB.firstWhere((r) => r['id'] == renamed)['name'], 'Alicia');
      final junctionsOnB = await domainRows(b.domain, 'todo_tags');
      expect(junctionsOnB.map((r) => r['tag_id']).toSet(),
          {renamed, survivor});
      final hintsOnB = await domainRows(b.domain, 'capture_tags');
      expect(hintsOnB.map((r) => r['tag_id']).toList(), [survivor]);

      await expectConverged([a, b], 'tags');
      await expectConverged([a, b], 'todo_tags');
      await expectConverged([a, b], 'capture_tags');
      await expectReducedStateAgrees([a, b]);
    });

    /// Both devices hold the Labels "Garden" and "Yard". B, offline, then uses
    /// "Garden" on an Outcome, a Capture hint and a Habit, so A has never seen
    /// any of those links when it removes "Garden" with [removeGarden]. Then
    /// both devices settle.
    Future<
        ({
          SimDevice a,
          SimDevice b,
          String garden,
          String yard,
        })> removeGardenUnseen(
      Future<void> Function(SimDevice a, String garden, String yard)
          removeGarden,
    ) async {
      final workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      final a = workspace.a;
      final b = workspace.b;
      await workspace.syncAll();

      final garden = _id('unseen-garden');
      final yard = _id('unseen-yard');
      await tagWithId(a, garden, name: 'Garden', type: 'context');
      await tagWithId(a, yard, name: 'Yard', type: 'context');
      await settle([a, b]);

      b.goOffline();
      final outcome = await outcomeOn(b, 'unseen-outcome');
      await b.domain.tagDao.assignTag(outcome, garden, _userId);
      final captureId = _id('unseen-capture');
      await b.domain.captureDao.insertCapture(CapturesCompanion(
        id: Value(captureId),
        title: const Value('A thought'),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(b.clock.asDateTime),
        updatedAt: Value(b.clock.asDateTime),
      ));
      await b.domain.captureDao.assignTagHint(captureId, garden, _userId);
      final habitId = await b.domain.habitDao.createHabit(
        userId: _userId,
        title: 'Water the plants',
        today: '2026-12-30',
        now: b.clock.asDateTime,
        firstCommitment: defaultNewHabitCommitment,
      );
      await b.domain.habitDao
          .assignLabel(habitId: habitId, userId: _userId, tagId: garden);

      a.clock.advance(1000);
      await removeGarden(a, garden, yard);
      b.goOnline();
      await settle([a, b]);
      return (a: a, b: b, garden: garden, yard: yard);
    }

    Future<List<Object?>> linkedTagIds(SimDevice device, String table) async => [
          for (final row in await domainRows(device.domain, table))
            row['tag_id'],
        ];

    test(
        'a merge into a differently named Tag moves links the merging device '
        'never saw', () async {
      final (:a, :b, garden: _, :yard) = await removeGardenUnseen(
          (a, garden, yard) => a.domain.tagDao.merge(garden, yard));

      for (final table in ['todo_tags', 'capture_tags', 'habit_tags']) {
        expect(await linkedTagIds(b, table), [yard], reason: table);
      }
      await expectConverged([a, b], 'todo_tags');
      await expectConverged([a, b], 'capture_tags');
      await expectReducedStateAgrees([a, b]);
    });

    test('an outright delete does not move links to a live Tag', () async {
      final (:a, :b, :garden, yard: _) = await removeGardenUnseen(
          (a, garden, yard) => a.domain.tagDao.deleteTag(garden));

      for (final device in [a, b]) {
        final live = [
          for (final row in await domainRows(device.domain, 'tags')) row['id'],
        ];
        expect(live, isNot(contains(garden)));
        for (final table in ['todo_tags', 'capture_tags', 'habit_tags']) {
          for (final tagId in await linkedTagIds(device, table)) {
            expect(live, isNot(contains(tagId)),
                reason: '$table on ${device.label}');
          }
        }
      }
    });
  });

  group('three devices, three duplicates', () {
    test(
        'every assignment lands on the global MIN(id), including one asserted '
        'on a since-tombstoned loser', () async {
      // The §4c scenario. `MIN(id)` is order-independent for the *survivor*, but
      // the fold reads the LOCAL `tags` table, so a device folds to a local
      // minimum. With X < Y < Z:
      //
      //   A folds Z→Y, then goes offline before pushing — and while offline keeps
      //   working, tagging a new Outcome with the tag it believes is live. B and C
      //   meanwhile fold Y→X and tombstone Y. When A rejoins, that junction is an
      //   entity **no other device ever authored**, asserting a tag that is by now
      //   tombstoned under a smaller HLC than the assert. It stays live, its tag
      //   does not, and the `(Alice, person)` group is COUNT = 1 — so no
      //   duplicate-based trigger can ever see it.
      //
      // Only the rehome pass, whose condition is "a junction whose tag_id has no
      // row in tags" and therefore *durable*, recovers that assignment. Without
      // it, all three devices converge on a `todo_tags` row pointing at nothing:
      // a silently-lost Tag assignment rather than a loud failure.
      //
      // Note what the fold gets right on its own: A's *repointed* junction is the
      // derived id `todoTagIdFor(outcome, Y)`, and B — passing through the same
      // intermediate {Y, Z} state — authors and later tombstones that same derived
      // entity, so the intermediate step converges without help. The rehome pass is
      // needed for the assignment B never had a chance to author.
      final workspace = await SimWorkspace.create(deviceCount: 3);
      addTearDown(workspace.close);
      final [a, b, c] = workspace.devices;
      await workspace.syncAll();

      final ids = _idsInMinOrder(['tri-1', 'tri-2', 'tri-3']);
      final x = ids[0];
      final y = ids[1];
      final z = ids[2];

      // Each device mints its own "Alice" offline and assigns it to its own
      // Outcome — three entities for one pair, which is the ordinary multi-device
      // outcome of `findOrCreateTag`.
      b.goOffline();
      c.goOffline();
      final outcomeA = await outcomeOn(a, 'tri-outcome-a');
      await tagWithId(a, z);
      await a.domain.tagDao.assignTag(outcomeA, z, _userId);

      final outcomeB = await outcomeOn(b, 'tri-outcome-b');
      await tagWithId(b, y);
      await b.domain.tagDao.assignTag(outcomeB, y, _userId);

      final outcomeC = await outcomeOn(c, 'tri-outcome-c');
      await tagWithId(c, x);
      await c.domain.tagDao.assignTag(outcomeC, x, _userId);

      // Stage 1: B publishes Y. A pulls it and folds Z→Y — `sync()` pushes *then*
      // pulls, and the fold runs at the pull tail, so A's fold ops are authored
      // into its outbox with no push left to carry them. A then drops off, and
      // nobody else ever learns that A moved its junction onto Y.
      b.goOnline();
      await b.sync();
      await a.sync();
      expect(
        (await personTags(a)).map((row) => row['id']),
        [y],
        reason: 'A folds to the minimum of the pair it can see',
      );
      a.goOffline();

      // Still offline, A tags a new Outcome with the tag it believes is live. This
      // junction entity is A's alone — no other device will ever author it — so
      // nothing will tombstone it when Y goes away.
      final outcomeAOffline = await outcomeOn(a, 'tri-outcome-a-offline');
      await a.domain.tagDao.assignTag(outcomeAOffline, y, _userId);

      // Stage 2: C arrives with X. B and C converge without ever seeing A's fold,
      // so they fold the whole visible group — {X, Y, Z} — onto X, and tombstone Y.
      c.goOnline();
      await settle([b, c]);
      expect((await personTags(b)).map((row) => row['id']), [x]);

      // Stage 3: A rejoins and finally pushes. Its junction-on-Y assertion lands on
      // peers whose Y was tombstoned at a *later* HLC, so the junction stays live
      // while the tag it names does not — and the `(Alice, person)` group is now
      // COUNT = 1, so the fold pass is blind to it. Only the rehome pass recovers
      // this assignment.
      a.goOnline();
      await settle([a, b, c]);

      final tags = await expectConverged([a, b, c], 'tags');
      expect(tags.where((row) => row['name'] == 'Alice').map((row) => row['id']),
          [x],
          reason: 'three duplicates converge on the global MIN(id)');

      final junctions = await expectConverged([a, b, c], 'todo_tags');
      expect(
        junctions.map((row) => row['todo_id']).toSet(),
        {outcomeA, outcomeB, outcomeC, outcomeAOffline},
        reason: 'no assignment was lost on the way through two folds',
      );
      expect(junctions.map((row) => row['tag_id']).toSet(), {x},
          reason: 'no junction left stranded on a tombstoned tag');

      await expectReducedStateAgrees([a, b, c]);
    });
  });

  group('one Project per Outcome across devices', () {
    late SimWorkspace workspace;
    late SimDevice a;
    late SimDevice b;
    late String outcome;
    late String projectOne;
    late String projectTwo;

    setUp(() async {
      workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      a = workspace.a;
      b = workspace.b;
      outcome = await outcomeOn(a, 'proj-outcome');
      projectOne = _id('project-one');
      projectTwo = _id('project-two');
      await tagWithId(a, projectOne, name: 'Project One', type: 'project');
      await tagWithId(a, projectTwo, name: 'Project Two', type: 'project');
      await workspace.syncAll();
      await settle([a, b]);
    });

    Future<void> assignProject(SimDevice device, String projectId) =>
        device.domain.tagDao.enforceSingleFolder(outcome, _userId, projectId);

    Future<void> expectOneProject(
      List<SimDevice> devices, {
      required String winner,
    }) async {
      final links = await expectConverged(devices, 'todo_tags');
      final projects = links
          .where((row) =>
              row['todo_id'] == outcome &&
              (row['tag_id'] == projectOne || row['tag_id'] == projectTwo))
          .toList();
      expect(projects, hasLength(1), reason: 'an Outcome holds one Project');
      expect(projects.single['tag_id'], winner);
      // Nothing but the losing link is gone.
      final tags = await expectConverged(devices, 'tags');
      expect(tags.map((row) => row['id']), containsAll([projectOne, projectTwo]));
      final outcomes = await expectConverged(devices, 'todos');
      expect(outcomes.map((row) => row['id']), contains(outcome));
      await expectReducedStateAgrees(devices);
    }

    test('the later of two offline assignments stands', () async {
      b.goOffline();
      await assignProject(a, projectOne);
      workspace.clock.advance(60000);
      await assignProject(b, projectTwo);

      b.goOnline();
      await settle([a, b]);

      await expectOneProject([a, b], winner: projectTwo);
    });

    test('arrival order is not the rule: the first to sync can hold the later '
        'assignment', () async {
      b.goOffline();
      await assignProject(b, projectTwo);
      workspace.clock.advance(60000);
      await assignProject(a, projectOne);

      b.goOnline();
      await settle([b, a]);

      await expectOneProject([a, b], winner: projectOne);
    });

    /// Add a third Folder that every device holds. B must be online.
    Future<String> thirdFolder() async {
      final id = _id('project-three');
      await tagWithId(a, id, name: 'Project Three', type: 'project');
      await settle([a, b]);
      return id;
    }

    Future<void> expectOnlyFolder(String winner) async {
      final links = await expectConverged([a, b], 'todo_tags');
      expect(
        [
          for (final row in links)
            if (row['todo_id'] == outcome) row['tag_id'],
        ],
        [winner],
      );
      await expectReducedStateAgrees([a, b]);
    }

    test('a moved link does not beat a Folder chosen after it', () async {
      final projectThree = await thirdFolder();
      b.goOffline();
      await assignProject(b, projectOne);
      workspace.clock.advance(60000);
      await assignProject(a, projectThree);
      await a.domain.tagDao.merge(projectOne, projectTwo);

      b.goOnline();
      await settle([a, b]);

      await expectOnlyFolder(projectThree);
    });

    test('a moved link beats a Folder chosen before it', () async {
      final projectThree = await thirdFolder();
      b.goOffline();
      await assignProject(a, projectThree);
      workspace.clock.advance(60000);
      await assignProject(b, projectOne);
      await a.domain.tagDao.merge(projectOne, projectTwo);

      b.goOnline();
      await settle([a, b]);

      await expectOnlyFolder(projectTwo);
    });

    test('a further sync authors nothing', () async {
      b.goOffline();
      await assignProject(a, projectOne);
      workspace.clock.advance(60000);
      await assignProject(b, projectTwo);
      b.goOnline();
      await settle([a, b]);

      Future<int> opCount(SimDevice device) async => (await device.database
              .customSelect('SELECT COUNT(*) AS n FROM op_log')
              .getSingle())
          .read<int>('n');
      final before = [await opCount(a), await opCount(b)];
      await a.sync();
      await b.sync();
      expect([await opCount(a), await opCount(b)], before);
    });

    test('with three devices, an older assignment arriving last loses',
        () async {
      final threeWay = await SimWorkspace.create(deviceCount: 3);
      addTearDown(threeWay.close);
      final [x, y, z] = threeWay.devices;
      final threeOutcome = await outcomeOn(x, 'proj-outcome-3');
      await tagWithId(x, projectOne, name: 'Project One', type: 'project');
      await tagWithId(x, projectTwo, name: 'Project Two', type: 'project');
      await threeWay.syncAll();
      await settle([x, y, z]);

      y.goOffline();
      z.goOffline();
      await y.domain.tagDao
          .enforceSingleFolder(threeOutcome, _userId, projectOne);
      threeWay.clock.advance(60000);
      await z.domain.tagDao
          .enforceSingleFolder(threeOutcome, _userId, projectTwo);

      // The later assignment (z) syncs first; the older one (y) arrives last.
      z.goOnline();
      await settle([x, z]);
      y.goOnline();
      await settle([x, y, z]);

      final links = await expectConverged([x, y, z], 'todo_tags');
      expect(
        links
            .where((row) => row['todo_id'] == threeOutcome)
            .map((row) => row['tag_id']),
        [projectTwo],
      );
      await expectReducedStateAgrees([x, y, z]);
    });
  });

  /// [devices] in the order a tie between their clocks is broken.
  List<SimDevice> byMemberId(List<SimDevice> devices) => [...devices]
    ..sort((x, y) => x.client.identity.memberIdHex
        .compareTo(y.client.identity.memberIdHex));

  // A repair moves a link before every Device has delivered its own choice, so
  // the moved link must keep the place in time it was chosen at.
  group('a choice delivered after a merged link moved', () {
    for (final type in ['project', 'sublist']) {
      /// Three devices that hold one Outcome and three tags of [type].
      Future<
          ({
            SimWorkspace workspace,
            List<SimDevice> devices,
            String outcome,
            String merged,
            String survivor,
            String other,
          })> threeDevices({int deviceCount = 3}) async {
        final workspace =
            await SimWorkspace.create(deviceCount: deviceCount);
        addTearDown(workspace.close);
        final devices = workspace.devices;
        final outcome = await outcomeOn(devices.first, 'late-outcome');
        final merged = _id('late-merged');
        final survivor = _id('late-survivor');
        final other = _id('late-other');
        await tagWithId(devices.first, merged, name: 'Garden', type: type);
        await tagWithId(devices.first, survivor, name: 'Yard', type: type);
        await tagWithId(devices.first, other, name: 'Shed', type: type);
        await workspace.syncAll();
        await settle(devices);
        return (
          workspace: workspace,
          devices: devices,
          outcome: outcome,
          merged: merged,
          survivor: survivor,
          other: other,
        );
      }

      Future<void> expectOnly(
        List<SimDevice> devices,
        String outcome,
        String winner,
      ) async {
        final links = await expectConverged(devices, 'todo_tags');
        expect(
          [
            for (final row in links)
              if (row['todo_id'] == outcome) row['tag_id'],
          ],
          [winner],
        );
        await expectReducedStateAgrees(devices);
      }

      Future<void> expectFiledOnce(
        SimDevice device,
        String outcome,
        String tagId,
      ) async {
        final rows = await device.domain.customSelect(
          'SELECT tag_id FROM todo_tags WHERE todo_id = ?',
          variables: [Variable<String>(outcome)],
        ).get();
        expect([for (final row in rows) row.read<String>('tag_id')], [tagId]);
      }

      test('a later $type choice still wins', () async {
        final (:workspace, :devices, :outcome, :merged, :survivor, :other) =
            await threeDevices();
        final [a, b, c] = devices;
        b.goOffline();
        c.goOffline();
        await b.domain.tagDao.assignTag(outcome, merged, _userId);
        workspace.clock.advance(60000);
        await c.domain.tagDao.assignTag(outcome, other, _userId);
        workspace.clock.advance(60000);
        await a.domain.tagDao.merge(merged, survivor);

        b.goOnline();
        await settle([a, b]);
        await expectOnly([a, b], outcome, survivor);
        c.goOnline();
        await settle(devices);

        await expectOnly(devices, outcome, other);
      });

      test('a later choice of the merged $type itself still moves', () async {
        final (:workspace, :devices, :outcome, :merged, :survivor, :other) =
            await threeDevices();
        final [a, b, c] = devices;
        b.goOffline();
        c.goOffline();
        await b.domain.tagDao.assignTag(outcome, merged, _userId);
        workspace.clock.advance(60000);
        await a.domain.tagDao.assignTag(outcome, other, _userId);
        workspace.clock.advance(60000);
        await c.domain.tagDao.assignTag(outcome, merged, _userId);
        await a.domain.tagDao.merge(merged, survivor);

        b.goOnline();
        await settle([a, b]);
        await expectOnly([a, b], outcome, other);
        c.goOnline();
        await settle(devices);

        await expectOnly(devices, outcome, survivor);
      });

      // Two choices made at one wall millisecond and counter are ordered by the
      // member id that made them. The Device that moves a link authors the op,
      // and must not lend the choice its own place in that order.
      for (final movedTwice in [false, true]) {
        test(
            'a tied $type choice still wins after a third device moved the '
            'other one${movedTwice ? ' twice' : ''}', () async {
          final (:workspace, :devices, :outcome, :merged, :survivor, :other) =
              await threeDevices();
          // By member id: the chooser that loses the tie, the one that wins it,
          // and the repairer above both.
          final [loser, winner, repairer] = [...devices]..sort((x, y) => x
              .client.identity.memberIdHex
              .compareTo(y.client.identity.memberIdHex));
          final third = _id('late-third');
          await tagWithId(repairer, third, name: 'Pond', type: type);
          await settle(devices);

          loser.goOffline();
          winner.goOffline();
          workspace.clock.advance(60000);
          await loser.domain.tagDao.assignTag(outcome, merged, _userId);
          await winner.domain.tagDao.assignTag(outcome, other, _userId);
          workspace.clock.advance(60000);
          await repairer.domain.tagDao.merge(merged, survivor);

          // Sent but nothing pulled, so the loser does not repair its own link.
          loser.goOnline();
          await loser.client.flushOutbox();
          loser.goOffline();
          await repairer.sync();
          await expectFiledOnce(repairer, outcome, survivor);

          if (movedTwice) {
            // The winner has not seen the move, so its merge leaves the link to
            // be moved a second time.
            workspace.clock.advance(60000);
            await winner.domain.tagDao.merge(survivor, third);
          }
          loser.goOnline();
          winner.goOnline();
          await settle([repairer, winner, loser]);

          await expectOnly(devices, outcome, other);
        });
      }

      // One Device repairs both of two tied choices of the merged tag: the
      // second move lands on the link the exclusive pass removed after the
      // first, and has to bring it back.
      test(
          'a higher tied $type choice delivered after the lower one lost '
          'brings the moved link back', () async {
        final (:workspace, :devices, :outcome, :merged, :survivor, :other) =
            await threeDevices(deviceCount: 4);
        final [lower, middle, higher, repairer] = byMemberId(devices);
        lower.goOffline();
        middle.goOffline();
        higher.goOffline();
        workspace.clock.advance(60000);
        await lower.domain.tagDao.assignTag(outcome, merged, _userId);
        await middle.domain.tagDao.assignTag(outcome, other, _userId);
        await higher.domain.tagDao.assignTag(outcome, merged, _userId);
        workspace.clock.advance(60000);
        await repairer.domain.tagDao.merge(merged, survivor);

        // Sent but nothing pulled, so neither chooser repairs its own link.
        for (final device in [lower, middle]) {
          device.goOnline();
          await device.client.flushOutbox();
          device.goOffline();
        }
        await settle([repairer]);
        await expectFiledOnce(repairer, outcome, other);

        higher.goOnline();
        await higher.client.flushOutbox();
        higher.goOffline();
        await settle([repairer]);
        await expectFiledOnce(repairer, outcome, survivor);

        for (final device in [lower, middle, higher]) {
          device.goOnline();
        }
        await settle(devices);

        await expectOnly(devices, outcome, survivor);
      });

      // The survivor itself is chosen directly, after the moved link was
      // removed in favour of another. The direct choice has the higher counter
      // at one wall millisecond, so it is the later one.
      test(
          'a later direct $type choice of the survivor at the same millisecond '
          'brings it back', () async {
        final (:workspace, :devices, :outcome, :merged, :survivor, :other) =
            await threeDevices(deviceCount: 4);
        // By member id: the other choice has to beat the moved one on their tie.
        final [first, second, third, repairer] = byMemberId(devices);
        first.goOffline();
        second.goOffline();
        third.goOffline();
        workspace.clock.advance(60000);
        await first.domain.tagDao.assignTag(outcome, merged, _userId);
        await second.domain.tagDao.assignTag(outcome, other, _userId);
        third.client.clock.send();
        await third.domain.tagDao.assignTag(outcome, survivor, _userId);
        workspace.clock.advance(60000);
        await repairer.domain.tagDao.merge(merged, survivor);

        for (final device in [first, second]) {
          device.goOnline();
          await device.client.flushOutbox();
          device.goOffline();
        }
        await settle([repairer]);
        await expectFiledOnce(repairer, outcome, other);

        third.goOnline();
        await third.client.flushOutbox();
        third.goOffline();
        await settle([repairer]);
        await expectFiledOnce(repairer, outcome, survivor);

        for (final device in [first, second, third]) {
          device.goOnline();
        }
        await settle(devices);

        await expectOnly(devices, outcome, survivor);
      });

      // Two Devices repair two tied choices without seeing each other's move.
      // Whichever authors the move, the higher choice has to stay on record.
      test(
          'a tied $type choice keeps its place when two devices moved the '
          'merged one at once', () async {
        final (:workspace, :devices, :outcome, :merged, :survivor, :other) =
            await threeDevices(deviceCount: 5);
        // The repairer that sorts higher moves the lower choice, so the order
        // of the authors runs against the order of the choices.
        final [lower, middle, higher, second, first] = byMemberId(devices);
        lower.goOffline();
        middle.goOffline();
        higher.goOffline();
        workspace.clock.advance(60000);
        await lower.domain.tagDao.assignTag(outcome, merged, _userId);
        await middle.domain.tagDao.assignTag(outcome, other, _userId);
        await higher.domain.tagDao.assignTag(outcome, merged, _userId);
        workspace.clock.advance(60000);
        await first.domain.tagDao.merge(merged, survivor);
        await settle([first, second]);

        lower.goOnline();
        await lower.client.flushOutbox();
        lower.goOffline();
        // Pulls and repairs, and holds its move in the outbox.
        await first.sync();
        await expectFiledOnce(first, outcome, survivor);
        first.goOffline();

        higher.goOnline();
        await higher.client.flushOutbox();
        higher.goOffline();
        await second.sync();
        await expectFiledOnce(second, outcome, survivor);

        for (final device in [lower, middle, higher, first]) {
          device.goOnline();
        }
        await settle(devices);

        await expectOnly(devices, outcome, survivor);
      });
    }
  });

  // #782: a removal the user makes on one device has to reach the other one.
  // The four task-detail removal paths each dropped the link locally without
  // describing it, so the other device kept the tag until a later pull
  // restored it. The tombstone is what makes the removal travel.
  group('a removal on one device is gone on the other', () {
    late SimWorkspace workspace;
    late SimDevice a;
    late SimDevice b;
    late String outcome;
    late String otherOutcome;
    late String contextTag;
    late String personTag;
    late String projectTag;

    setUp(() async {
      workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      a = workspace.a;
      b = workspace.b;
      outcome = await outcomeOn(a, 'removal-outcome');
      // A second Outcome carrying the same three Tags. A removal has to pick
      // out one pair — one Tag on one Outcome — so the fixture has to hold a
      // link that looks the same but is not the one being removed.
      otherOutcome = await outcomeOn(a, 'removal-other-outcome');
      contextTag = _id('removal-context');
      personTag = _id('removal-person');
      projectTag = _id('removal-project');
      await tagWithId(a, contextTag, name: 'Home', type: 'context');
      await tagWithId(a, personTag, name: 'Alice', type: 'person');
      await tagWithId(a, projectTag, name: 'Move house', type: 'project');
      for (final id in [outcome, otherOutcome]) {
        await a.domain.tagDao.assignTag(id, contextTag, _userId);
        await a.domain.tagDao.assignTag(id, personTag, _userId);
        await a.domain.tagDao.enforceSingleFolder(id, _userId, projectTag);
      }
      await workspace.syncAll();
      await settle([a, b]);
    });

    TaskDetailNotifier notifierOn(SimDevice device) =>
        TaskDetailNotifier(db: device.domain, userId: _userId, todoId: outcome);

    /// Every junction the fixture holds before a removal, as
    /// `(Outcome, Tag)` pairs.
    Set<(String, String)> everyLink() => {
          for (final id in [outcome, otherOutcome]) ...[
            (id, contextTag),
            (id, personTag),
            (id, projectTag),
          ],
        };

    /// The link is gone on **both** devices: the one that removed it, and the
    /// one that has to learn it did — and **only** that link is gone. A removal
    /// that took every junction would satisfy "the tag is gone" just as well,
    /// so the assertion pins the exact set of pairs that survives.
    Future<void> expectLinkGone(
      List<SimDevice> devices,
      String tagId, {
      required Set<(String, String)> expected,
    }) async {
      final links = await expectConverged(devices, 'todo_tags');
      expect(
        links.where(
            (row) => row['todo_id'] == outcome && row['tag_id'] == tagId),
        isEmpty,
        reason: 'the removal reached every device',
      );
      expect(
        {
          for (final row in links) (row['todo_id']! as String, row['tag_id']! as String),
        },
        expected,
        reason: 'the removal took exactly one junction and left every other '
            'link alone, on this Outcome and on the other one',
      );
      await expectReducedStateAgrees(devices);
    }

    test('a removed context is gone on the other device', () async {
      await notifierOn(a).removeContextTag(contextTag);
      await settle([a, b]);

      await expectLinkGone([a, b], contextTag,
          expected: everyLink().difference({(outcome, contextTag)}));
    });

    test('a removed person is gone on the other device', () async {
      await notifierOn(a).removePersonTag(personTag);
      await settle([a, b]);

      await expectLinkGone([a, b], personTag,
          expected: everyLink().difference({(outcome, personTag)}));
    });

    test('cleared people are gone on the other device', () async {
      await notifierOn(a).routeToNextAction();
      await settle([a, b]);

      await expectLinkGone([a, b], personTag,
          expected: everyLink().difference({(outcome, personTag)}));
    });

    test('a cleared Project is gone on the other device', () async {
      await notifierOn(a).clearFolder();
      await settle([a, b]);

      await expectLinkGone([a, b], projectTag,
          expected: everyLink().difference({(outcome, projectTag)}));
    });
  });

  group('a convergence pass that throws', () {
    test('leaves the pull completed, and is retried on the next one', () async {
      // The regression this guards is the one #605 exists to repair, with the
      // reconciler as the new thrower: ops durable and the cursor advanced, the
      // projection committed, and `_stampPullCompleted` skipped — so the server
      // never re-serves that batch and the device's freshness never moves again.
      // Putting a throwing pass in front of the stamp would rebuild it exactly.
      final workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      final a = workspace.a;
      final b = workspace.b;
      await workspace.syncAll();

      // Stage the duplicate, and leave it unpublished on B so the pull under test
      // is the one that first makes the group foldable on B.
      b.goOffline();
      final tagA =
          await a.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      final tagB =
          await b.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      expect(tagA, isNot(tagB));
      await a.sync();
      b.goOnline();

      final faulty = _FaultyReconciler(registry: b.registry, domain: b.domain);
      b.client.reconciler = faulty;

      workspace.clock.advance(60000);
      final failedRepair = await b.sync();

      expect(faulty.forcedOnEachCall, [false],
          reason: 'the batch carried a Tag, so the ordinary gate let it through');
      expect(
        (await personTags(b)).map((row) => row['id']).toSet(),
        {tagA, tagB},
        reason: 'the pass really did fail — otherwise the retry proves nothing',
      );
      expect(failedRepair.lastSyncedAt, isNotNull,
          reason: 'a failed repair must not skip the completion stamp: the ops '
              'and the projection are already committed and correct, and the '
              'cursor has already moved past this batch');

      // The next pull carries **nothing** — A has authored nothing since. The
      // collections gate alone would therefore skip the passes and leave the
      // duplicate on screen until unrelated tag traffic happened along; the
      // re-arm is what runs them anyway.
      faulty.armed = false;
      workspace.clock.advance(60000);
      final repaired = await b.sync();

      expect(faulty.forcedOnEachCall, [false, true],
          reason: 'the retry is forced past the batch-derived gate');
      expect(repaired.lastSyncedAt, isNotNull);
      expect(repaired.lastSyncedAt!.isAfter(failedRepair.lastSyncedAt!), isTrue,
          reason: 'both pulls completed');

      final alice = await personTags(b);
      expect(alice, hasLength(1), reason: 'the retry converged');
      expect(alice.single['id'],
          [tagA, tagB].reduce((x, y) => x.compareTo(y) <= 0 ? x : y));

      // And a third quiet pull disarms the re-arm rather than forcing for ever.
      workspace.clock.advance(60000);
      await b.sync();
      expect(faulty.forcedOnEachCall, [false, true, false]);
    });
  });
  group('removing a Person', () {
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

    test('a removal reaches the other device', () async {
      final tagId =
          await a.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      final openOutcome = await outcomeOn(a, 'open');
      final doneOutcome = await outcomeOn(a, 'done');
      await a.domain.todoDao.markDone(doneOutcome, now: a.clock.asDateTime);
      await a.domain.tagDao.assignTag(openOutcome, tagId, _userId);
      await a.domain.tagDao.assignTag(doneOutcome, tagId, _userId);
      await workspace.syncAll();

      await a.domain.tagDao.removePerson(tagId);
      await workspace.syncAll();

      final onB = await b.domain.tagDao.findPersonTagByName('Alice');
      expect(onB, isNotNull);
      expect(onB!.removedAt, isNotNull,
          reason: 'the removal travels to the peer');

      final links = await domainRows(b.domain, 'todo_tags');
      expect(
        links.where((row) => row['tag_id'] == tagId).map((row) => row['todo_id']),
        {doneOutcome},
        reason: 'the open wait ended on the peer too; the done Outcome stays',
      );
    });

    test('a peer that assigns the Person offline keeps the wait', () async {
      final tagId =
          await a.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      await workspace.syncAll();

      b.goOffline();
      await a.domain.tagDao.removePerson(tagId);
      final assigned = await outcomeOn(b, 'assigned-offline');
      await b.domain.tagDao.assignTag(assigned, tagId, _userId);
      b.goOnline();
      await settle([a, b]);

      final links = await domainRows(b.domain, 'todo_tags');
      expect(
        links.where((row) => row['tag_id'] == tagId).map((row) => row['todo_id']),
        contains(assigned),
        reason: 'a wait that comes back keeps the Person on the Outcome',
      );
    });

    test('picking a removed Person brings them back on the peer', () async {
      final tagId =
          await a.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
      final openOutcome = await outcomeOn(a, 'open');
      await a.domain.tagDao.assignTag(openOutcome, tagId, _userId);
      await workspace.syncAll();

      await a.domain.tagDao.removePerson(tagId);
      await workspace.syncAll();
      expect((await b.domain.tagDao.findPersonTagByName('Alice'))!.removedAt,
          isNotNull,
          reason: 'the removal travels to the peer');

      // The user picks the removed Person for another Outcome: they come back,
      // and the peer hears about it.
      final other = await outcomeOn(a, 'other');
      await a.domain.todoDao.setPersonTagsForTodo(other, {tagId}, _userId);
      await workspace.syncAll();

      final onB = await b.domain.tagDao.findPersonTagByName('Alice');
      expect(onB, isNotNull);
      expect(onB!.removedAt, isNull,
          reason: 'the restore travels to the peer');
      await expectConverged([a, b], 'tags');
    });

    test('a fold of a removed and a live Alice leaves a live survivor', () async {
      final ids = _idsInMinOrder(['alice-removed', 'alice-live']);
      b.goOffline();
      await tagWithId(a, ids.first);
      await a.domain.tagDao.removePerson(ids.first);
      await tagWithId(b, ids.last);
      b.goOnline();
      await settle([a, b]);

      final onA = await personTags(a);
      expect(onA, hasLength(1));
      expect(onA.single['removed_at'], isNull,
          reason: 'two devices\' fork must not come out removed');
      await expectConverged([a, b], 'tags');
    });
  });

}

/// The real reconciler, with a fault the pull tail has to survive.
///
/// Injected at the seam `SyncClient.pull` actually calls, so what is under test
/// is the client's containment rather than a restatement of it. Disarmed it
/// delegates to the real passes, which is what makes the retry a retry that
/// genuinely converges instead of one that merely happened.
class _FaultyReconciler extends DomainReconciler {
  _FaultyReconciler({required super.registry, required super.domain});

  bool armed = true;

  /// The `force` argument of every call, in order — the record of *why* each run
  /// happened: `false` is the ordinary batch-derived gate, `true` a re-arm.
  final List<bool> forcedOnEachCall = [];

  @override
  Future<void> reconcile(Set<String> collections, {bool force = false}) async {
    forcedOnEachCall.add(force);
    if (armed) throw StateError('a convergence pass blew up');
    return super.reconcile(collections, force: force);
  }
}
