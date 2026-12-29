/// Control fork resolution, and the rebuild it forces (F14e).
///
/// Two control ops naming the same predecessor are a fork. Nothing about that is
/// hostile — mutual owner revocation is exactly this shape — so the answer is
/// *resolution* rather than refusal: **earliest certificate HLC, then lowest
/// author member id**, which is total and order-independent, so every device
/// reaches the same answer whichever order it saw the branches in.
///
/// The certificate HLC and not the op-level one, because a forking author could
/// otherwise move the tie by re-signing an envelope around the same certificate.
///
/// Resolution can change which *content* ops were authorized, and the reduced
/// substrate is a join-semilattice with no per-seq lineage — there is no such
/// thing as rewinding it to a seq. So the only correct move is a full rebuild
/// from the retained log, recomputing the authorization verdict and **nothing
/// else**. This file pins all five properties that makes true:
///
/// 1. the tie-break is on the certificate clock, then the member id;
/// 2. the losing branch *and everything chaining through it* are quarantined;
/// 3. content converges across arrival orders, which is the whole point;
/// 4. the rebuild is idempotent, so recovery cannot oscillate;
/// 5. a reducer-guard refusal is honoured from its persisted `refused_reason`
///    and never re-evaluated — replaying an `hlc_in_the_future` verdict hours
///    later would flip it and diverge two devices.
///
/// And one that is easy to miss until a domain row outlives the branch that put
/// it there: an entity whose every op became refused reduces to nothing, so the
/// replay never names it, and the projector has to be told about it anyway.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show BooleanExpressionOperators, OrderingTerm;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/alarm_resolution.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/control_payload.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/sync_client.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:sqlite3/common.dart' show SqliteException;
import 'package:uuid/uuid.dart';

import 'harness/author_fixture.dart';
import 'harness/fake_sync_server.dart';
import 'harness/fault_injecting_store.dart';
import 'harness/reduced_state.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const String _userId = 'fork-user';
const Uuid _uuid = Uuid();

/// A chained Member: its keys, and the session it posts through.
typedef _Member = ({AuthorFixture fixture, FakeSyncServerMemberSession session});

/// One forking branch: the grantee it admits, and the op that admits them.
class _Branch {
  _Branch({
    required this.author,
    required this.grantee,
    required this.grantId,
    required this.envelope,
    required this.seq,
  });

  final _Member author;
  final _Member grantee;
  final String grantId;
  final Uint8List envelope;
  final int seq;

  Uint8List get payloadHash =>
      controlPayloadHash(parseBody(splitEnvelope(envelope).body));
}

/// A `todos` op from [author], so what applies has a *domain row* and not only
/// reduced state — which is what the deleted-entity case needs to observe.
Future<Uint8List> _todoOp(
  SimWorkspace workspace,
  AuthorFixture author,
  String todoId,
  String title, {
  int? wallMs,
}) async {
  workspace.clock.advance(10);
  return author.nextEnvelope(
    workspace.workspaceId,
    payloadJson: jsonEncode({
      'collection': todosCollection,
      'id': todoId,
      'fields': {
        'title': {'v': title},
        'created_at': {'v': encodeInstant(workspace.clock.asDateTime)},
        'user_id': {'v': _userId},
      },
      'hlc': [wallMs ?? workspace.clock.nowMs, 0, memberIdToHex(author.memberId)],
    }),
  );
}

Future<List<Map<String, Object?>>> _todoRows(SimDevice device) =>
    domainRows(device.domain, 'todos');

Future<Map<String, Map<String, Object?>>> _todos(SimDevice device) =>
    device.registry.register(todosCollection).readAll();

/// The `refused_reason` this device has on record for a transport seq.
Future<String?> _refusedReasonAt(SimDevice device, int seq) async {
  final database = device.database;
  final row = await (database.select(database.opLog)
        ..where((r) =>
            r.workspaceId.equals(device.client.workspaceId) & r.seq.equals(seq)))
      .getSingleOrNull();
  return row?.refusedReason;
}

void main() {
  late SimWorkspace workspace;

  setUp(() async {
    workspace = await SimWorkspace.create(userId: _userId);
  });

  tearDown(() => workspace.close());

  /// Register one Member and take its credential — chained, and nothing more.
  ///
  /// Ungranted on purpose: a branch's authority comes from Root's signature over
  /// its certificate, so its author needs a key the directory knows and no Grant
  /// at all, and its grantee's Grant is the very op under test.
  Future<_Member> chained(int seedOffset) async {
    final fixture = await AuthorFixture.create(
      seed: Uint8List.fromList(List<int>.generate(32, (i) => i + seedOffset)),
    );
    return (
      fixture: fixture,
      session: await workspace.enrolFixture(fixture, grant: false),
    );
  }

  /// Mint one Root-signed owner Grant naming [prevControlHash], and post it.
  ///
  /// The *server* holds no control chain and so resolves no forks — it accepts
  /// both branches, which is precisely why resolution is the client's job and
  /// why both branches are genuinely in the log to be resolved.
  Future<_Branch> branch({
    required _Member author,
    required _Member grantee,
    required Uint8List prevControlHash,
    required int certWallMs,
  }) async {
    final grantId = _uuid.v4();
    final root = await workspace.recoverRoot();
    final envelope = await grantEnvelope(
      device: author.fixture,
      workspaceId: workspace.workspaceId,
      root: root,
      prevControlHash: prevControlHash,
      memberId: grantee.fixture.memberId,
      grantId: grantId,
      wallMs: certWallMs,
    );
    root.drop();
    final seq =
        (await author.session.postOps(workspace.workspaceId, [envelope])).single.seq;
    return _Branch(
      author: author,
      grantee: grantee,
      grantId: grantId,
      envelope: envelope,
      seq: seq,
    );
  }

  group('an owed grant re-check survives a restart and a failed rebuild (#1032)',
      () {
    /// The marker of an owed rebuild on [store]'s cursor row for this Workspace.
    Future<DateTime?> markerOn(SyncDatabase store) async {
      final row = await (store.select(store.syncCursors)
            ..where((r) => r.workspaceId.equals(workspace.workspaceId)))
          .getSingleOrNull();
      return row?.rebuildRequiredAt;
    }

    Future<Set<String>> reducedTodoIds(SyncDatabase store) async {
      final rows = await store
          .customSelect(
              "SELECT DISTINCT entity_id FROM reduced_fields WHERE collection = 'todos'")
          .get();
      return {for (final row in rows) row.read<String>('entity_id')};
    }

    Future<OpLogRow> logRow(SyncDatabase store, int seq) =>
        (store.select(store.opLog)
              ..where((r) =>
                  r.workspaceId.equals(workspace.workspaceId) & r.seq.equals(seq)))
            .getSingle();

    /// The fork, staged so that the winning control op resolves it on the
    /// second pull and the rebuild it forces throws.
    ///
    /// The ops are posted in the order their seqs need: the losing branch, its
    /// content, the winning branch, its content. The losing content has to land
    /// before the winning branch is posted, so that the winning branch's seq is
    /// above the cursor the first pull leaves behind — an op below the cursor is
    /// never served again, and the fork would never be resolved.
    ///
    /// The second pull serves the winning **content before the winning grant**,
    /// so the content is refused `no_live_grant` first and only the rebuild can
    /// undo that verdict. The rebuild's replay of it is the write that faults,
    /// so the pull throws with the obligation still owed.
    ///
    /// With [failProjectionOn] (`INSERT` or `DELETE`) the rebuild completes and
    /// the fault moves to the projection that follows it: a trigger on the
    /// domain store refuses that statement on `todos` until it is dropped.
    Future<
        ({
          int loserContent,
          int winnerContent,
          String loserTodo,
          String winnerTodo,
        })> stageFailedRebuild({String? failProjectionOn}) async {
      final faults = FaultInjectingInterceptor();
      await workspace.close();
      workspace = await SimWorkspace.create(
        userId: _userId,
        deviceCount: 1,
        aSyncStoreInterceptor: faults,
        fileBacked: true,
      );
      final losingAuthor = await chained(91);
      final losingGrantee = await chained(101);
      final winningAuthor = await chained(131);
      final winningGrantee = await chained(141);
      await workspace.syncAll();

      final head = workspace.controlChainHead();
      await branch(
        author: losingAuthor,
        grantee: losingGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 8000,
      );
      final loserTodo = preferenceEntityId(workspace.workspaceId, 'from-loser');
      final winnerTodo = preferenceEntityId(workspace.workspaceId, 'from-winner');
      final loserContent =
          (await losingGrantee.session.postOps(workspace.workspaceId, [
        await _todoOp(
            workspace, losingGrantee.fixture, loserTodo, 'authored on the loser'),
      ])).single.seq;
      final winner = await branch(
        author: winningAuthor,
        grantee: winningGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 2000,
      );
      final winnerContent =
          (await winningGrantee.session.postOps(workspace.workspaceId, [
        await _todoOp(
            workspace, winningGrantee.fixture, winnerTodo, 'authored on the winner'),
      ])).single.seq;

      // Pull 1: the losing branch and its content land, and the winning branch
      // is withheld. The content the losing branch authorized applies, so the
      // domain holds it — the row the rebuild later has to take away.
      workspace.server.omitSeqs
        ..add(winner.seq)
        ..add(winnerContent);
      await workspace.a.client.pull();
      expect((await logRow(workspace.a.syncStore, loserContent)).refusedReason,
          isNull);
      expect(await reducedTodoIds(workspace.a.syncStore), {loserTodo});
      expect(
        {for (final row in await _todoRows(workspace.a)) row['id']},
        {loserTodo},
      );
      expect(await markerOn(workspace.a.syncStore), isNull,
          reason: 'nothing is owed before the fork');

      // Pull 2: the winning content is served before the winning grant, so it
      // is refused `no_live_grant`; the winning grant then resolves the fork,
      // which owes the rebuild. The rebuild's replay of the winning content is
      // the first write into the reduced state, and it faults.
      workspace.server
        ..omitSeqs.clear()
        ..serveOrder = [winnerContent, winner.seq];
      if (failProjectionOn == null) {
        faults.failNextInsertInto('reduced_fields');
      } else {
        await workspace.a.domain.customStatement(
            'CREATE TRIGGER todos_projection_fails '
            'BEFORE $failProjectionOn ON todos '
            "BEGIN SELECT RAISE(ABORT, 'projection fault'); END");
      }
      var fault = isA<SqliteException>();
      if (failProjectionOn != null) {
        // Any other SQLite error would leave the same state behind, without the
        // trigger having fired.
        fault = fault.having((e) => e.message, 'message', 'projection fault');
      }
      await expectLater(workspace.a.client.pull(), throwsA(fault));
      if (failProjectionOn == null) {
        expect(faults.firedCount, 1, reason: 'the fault hit the rebuild');
      }
      expect(await markerOn(workspace.a.syncStore), isNotNull,
          reason: 'the throwing rebuild left the obligation on disk');
      return (
        loserContent: loserContent,
        winnerContent: winnerContent,
        loserTodo: loserTodo,
        winnerTodo: winnerTodo,
      );
    }

    Future<void> expectVerdictFixed(
      SyncDatabase store,
      SimDevice device,
      ({
        int loserContent,
        int winnerContent,
        String loserTodo,
        String winnerTodo,
      }) staged,
    ) async {
      expect(await reducedTodoIds(store), {staged.winnerTodo});
      expect((await logRow(store, staged.loserContent)).refusedReason,
          'no_live_grant');
      final winnerRow = await logRow(store, staged.winnerContent);
      expect(winnerRow.refusedReason, isNull);
      expect(winnerRow.appliedAt, isNotNull);
      expect(await markerOn(store), isNull,
          reason: 'cleared once the rebuild and its projection finished');
      final todoIds = {for (final row in await _todoRows(device)) row['id']};
      expect(todoIds, {staged.winnerTodo},
          reason: 'the projection shows the winning branch only');
      expect(todoIds, isNot(contains(staged.loserTodo)),
          reason: 'the row the losing branch put there is gone');
    }

    Future<Set<(String, String, String)>> awaitingProjection(
        SyncDatabase store) async {
      final rows = await store.select(store.entitiesAwaitingProjection).get();
      return {
        for (final row in rows)
          (row.workspaceId, row.collection, row.entityId),
      };
    }

    /// Every verdict on record: the quarantine, and each logged op's
    /// `refused_reason`.
    Future<List<Object?>> refusals(SyncClient client, SyncDatabase store) async {
      final quarantined = await client.quarantined(includeReleased: true);
      final logged = await (store.select(store.opLog)
            ..orderBy([
              (r) => OrderingTerm(expression: r.workspaceId),
              (r) => OrderingTerm(expression: r.seq),
            ]))
          .get();
      return [
        for (final row in quarantined)
          (row.seq, row.reason, row.releasedAt, row.resolution),
        for (final row in logged) (row.workspaceId, row.seq, row.refusedReason),
      ];
    }

    const projectionFaults = {
      'INSERT': 'an admitted change',
      'DELETE': 'a removal',
    };
    for (final MapEntry(key: statement, value: subject)
        in projectionFaults.entries) {
      for (final restart in [false, true]) {
        final when = restart ? 'after a restart' : 'by the next pull';
        test('$subject whose projection failed is retried $when (#1111)',
            () async {
          final staged =
              await stageFailedRebuild(failProjectionOn: statement);
          final workspaceId = workspace.workspaceId;
          final awaiting = {
            (workspaceId, todosCollection, staged.loserTodo),
            (workspaceId, todosCollection, staged.winnerTodo),
          };
          Future<Set<Object?>> shownTodoIds() async =>
              {for (final row in await _todoRows(workspace.a)) row['id']};

          expect(await reducedTodoIds(workspace.a.syncStore),
              {staged.winnerTodo},
              reason: 'the rebuild itself finished');
          expect(await shownTodoIds(), {staged.loserTodo},
              reason: 'and nothing of it has reached the domain');
          expect(await awaitingProjection(workspace.a.syncStore), awaiting);

          var client = workspace.a.client;
          if (restart) {
            client = await workspace.a.reopenSyncStore(attachTransport: true);
            expect(await awaitingProjection(workspace.a.syncStore), awaiting);
          }
          await workspace.a.domain
              .customStatement('DROP TRIGGER todos_projection_fails');

          // Not after a restart: the preferences client still holds the store
          // that was closed.
          if (!restart) {
            final preferences = await workspace.a.preferencesClient;
            await preferences.pull();
            expect(await shownTodoIds(), {staged.loserTodo},
                reason: 'another Workspace does not take over the work');
            expect(await awaitingProjection(workspace.a.syncStore), awaiting);
            expect(await markerOn(workspace.a.syncStore), isNotNull);
          }

          final refusalsBefore =
              await refusals(client, workspace.a.syncStore);
          await client.pull();

          await expectVerdictFixed(
              workspace.a.syncStore, workspace.a, staged);
          expect(await awaitingProjection(workspace.a.syncStore), isEmpty);
          expect(await refusals(client, workspace.a.syncStore), refusalsBefore);
        });
      }
    }

    test('a restart before the rebuild finishes still gets it on the first pull',
        () async {
      final staged = await stageFailedRebuild();
      final reopened = await workspace.a.reopenSyncStore(attachTransport: true);
      expect(await markerOn(workspace.a.syncStore), isNotNull,
          reason: 'the obligation is on the reopened file');

      await reopened.pull();

      await expectVerdictFixed(workspace.a.syncStore, workspace.a, staged);

      // No churn: a further pull with nothing new changes nothing.
      await reopened.pull();
      expect(await reducedTodoIds(workspace.a.syncStore), {staged.winnerTodo});
      expect(await markerOn(workspace.a.syncStore), isNull);
    });

    test('a rebuild that threw once is run again by the next pull', () async {
      final staged = await stageFailedRebuild();

      await workspace.a.client.pull();

      await expectVerdictFixed(workspace.a.syncStore, workspace.a, staged);
      await workspace.a.client.pull();
      expect(await reducedTodoIds(workspace.a.syncStore), {staged.winnerTodo});
      expect(await markerOn(workspace.a.syncStore), isNull);
    });
  });


  group('the tie-break', () {
    test('is the certificate clock, and the loser is quarantined', () async {
      // Two Grants naming one predecessor. The later certificate loses, whichever
      // order the device is served them in — this arm serves the loser first, so
      // resolution has to *unmake* an applied op rather than refuse an arriving
      // one.
      final losingAuthor = await chained(11);
      final losingGrantee = await chained(21);
      final winningAuthor = await chained(31);
      final winningGrantee = await chained(41);
      // Everybody chained and applied *before* the fork is minted: the head the
      // two branches share has to be the head, and a grantee the device has not
      // yet seen registered would be refused as unknown rather than resolved.
      await workspace.syncAll();

      final head = workspace.controlChainHead();
      final loser = await branch(
        author: losingAuthor,
        grantee: losingGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 9000,
      );
      final winner = await branch(
        author: winningAuthor,
        grantee: winningGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 1000,
      );

      workspace.server.serveOrder = [loser.seq, winner.seq];
      await workspace.a.sync();

      final view = await workspace.a.client.grantsView();
      expect(
        view.grants.containsKey(winner.grantId),
        isTrue,
        reason: 'the earlier certificate HLC wins',
      );
      expect(
        view.grants.containsKey(loser.grantId),
        isFalse,
        reason: 'the losing branch is quarantined, not merely outranked',
      );
      expect(view.liveRoles(winner.grantee.fixture.memberId), {roleOwner});
      expect(view.liveRoles(loser.grantee.fixture.memberId), isEmpty);
      expect(
        (await workspace.a.client.integrityAlarms()).map((alarm) => alarm.kind),
        contains(IntegrityAlarmKind.controlChainFork.code),
        reason: 'a fork is resolved, and still worth surfacing',
      );
    });

    test('falls through to the lowest author member id on an equal clock',
        () async {
      // Two certificates minted at the same instant is not a pathology — one
      // Workspace, one wall clock, two devices. The member id is what makes the
      // order total, so *some* deterministic answer always exists.
      final firstAuthor = await chained(51);
      final firstGrantee = await chained(61);
      final secondAuthor = await chained(71);
      final secondGrantee = await chained(81);
      await workspace.syncAll();

      final head = workspace.controlChainHead();
      final first = await branch(
        author: firstAuthor,
        grantee: firstGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 5000,
      );
      final second = await branch(
        author: secondAuthor,
        grantee: secondGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 5000,
      );
      // Whose id sorts lower is a property of the fixtures, so the expectation is
      // derived rather than hard-coded: the assertion is about the *rule*.
      final expected = first.author.fixture.memberId
                  .compareTo(second.author.fixture.memberId) <
              0
          ? first
          : second;
      final displaced = expected == first ? second : first;

      workspace.server.serveOrder = [first.seq, second.seq];
      await workspace.a.sync();
      final aView = await workspace.a.client.grantsView();

      // ...and the other arrival order reaches the same answer.
      workspace.server.serveOrder = [second.seq, first.seq];
      await workspace.b.sync();
      final bView = await workspace.b.client.grantsView();

      for (final view in [aView, bView]) {
        expect(view.grants.containsKey(expected.grantId), isTrue);
        expect(view.grants.containsKey(displaced.grantId), isFalse);
      }
    });
  });

  group('the losing branch', () {
    test('takes its dependents with it, and content converges either way',
        () async {
      // The full shape: a fork whose loser already has a Grant chained *through*
      // it, and content authored under every one of the three Grants. Two devices
      // are served the same six ops in two orders and must agree on all of it.
      //
      // Seqs are assigned in post order, so they are fixed before any of this is
      // served — the authorization verdict is positional against those numbers,
      // and reordering the page does not move them.
      final losingAuthor = await chained(91);
      final losingGrantee = await chained(101);
      final dependentAuthor = await chained(111);
      final dependentGrantee = await chained(121);
      final winningAuthor = await chained(131);
      final winningGrantee = await chained(141);
      await workspace.syncAll();

      final head = workspace.controlChainHead();
      final loser = await branch(
        author: losingAuthor,
        grantee: losingGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 8000,
      );
      // Chained to the loser: if the loser goes, this has no predecessor left.
      final dependent = await branch(
        author: dependentAuthor,
        grantee: dependentGrantee,
        prevControlHash: loser.payloadHash,
        certWallMs: simulationStartWallMs + 8500,
      );
      final winner = await branch(
        author: winningAuthor,
        grantee: winningGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 2000,
      );

      final loserTodo = preferenceEntityId(workspace.workspaceId, 'from-loser');
      final dependentTodo = preferenceEntityId(workspace.workspaceId, 'from-dependent');
      final winnerTodo = preferenceEntityId(workspace.workspaceId, 'from-winner');
      final loserContent =
          (await losingGrantee.session.postOps(workspace.workspaceId, [
        await _todoOp(
            workspace, losingGrantee.fixture, loserTodo, 'authored on the loser'),
      ])).single.seq;
      final dependentContent =
          (await dependentGrantee.session.postOps(workspace.workspaceId, [
        await _todoOp(workspace, dependentGrantee.fixture, dependentTodo,
            'authored on the dependent'),
      ])).single.seq;
      final winnerContent =
          (await winningGrantee.session.postOps(workspace.workspaceId, [
        await _todoOp(
            workspace, winningGrantee.fixture, winnerTodo, 'authored on the winner'),
      ])).single.seq;

      // Device A: the loser and its dependent land, their content applies, and
      // the winner arrives last — so resolution has to unmake three applied
      // things and re-verdict content that was legitimately applied at the time.
      workspace.server.serveOrder = [
        loser.seq,
        dependent.seq,
        loserContent,
        dependentContent,
        winnerContent,
        winner.seq,
      ];
      await workspace.a.sync();

      // Device B: the winner first, so both other branches are refused on
      // arrival and no rebuild is needed at all. Same log, opposite order.
      workspace.server.serveOrder = [
        winner.seq,
        loser.seq,
        dependent.seq,
        loserContent,
        dependentContent,
        winnerContent,
      ];
      await workspace.b.sync();

      for (final device in [workspace.a, workspace.b]) {
        final view = await device.client.grantsView();
        expect(
          view.grants.keys.toSet(),
          isNot(contains(loser.grantId)),
          reason: '${device.label}: the loser is quarantined',
        );
        expect(
          view.grants.keys.toSet(),
          isNot(contains(dependent.grantId)),
          reason: '${device.label}: and so is everything chaining through it',
        );
        expect(view.grants.containsKey(winner.grantId), isTrue, reason: device.label);
        expect(
          (await _todos(device)).keys.toSet(),
          {winnerTodo},
          reason: '${device.label}: only the winning branch authorized anything',
        );
      }

      // Byte-identical, which is the claim that matters: convergence is not
      // "both ended up sensible", it is one canonical state.
      expect(
        await canonicalReducedState(workspace.a.database),
        await canonicalReducedState(workspace.b.database),
      );
      expect(await _todoRows(workspace.a), await _todoRows(workspace.b));

      // The rebuild is idempotent: running it again from the same winning chain
      // changes nothing, so a device that re-resolves cannot oscillate.
      final before = await canonicalReducedState(workspace.a.database);
      final rowsBefore = await _todoRows(workspace.a);
      await workspace.a.client.projector!
          .project(await workspace.a.client.rebuildFromOpLog());
      expect(await canonicalReducedState(workspace.a.database), before);
      expect(await _todoRows(workspace.a), rowsBefore);
    });

    test('has its domain rows removed, not merely its reduced state', () async {
      // The defect this case exists for: an entity whose every op became refused
      // reduces to *nothing*, so the replay never names it — and a projector told
      // only about what re-applied leaves the row standing as the last visible
      // trace of a quarantined branch. The row has to go, and only the rebuild
      // knows it existed.
      final losingAuthor = await chained(151);
      final losingGrantee = await chained(161);
      final winningAuthor = await chained(171);
      final winningGrantee = await chained(181);
      await workspace.syncAll();

      final head = workspace.controlChainHead();
      final loser = await branch(
        author: losingAuthor,
        grantee: losingGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 7000,
      );
      final doomed = preferenceEntityId(workspace.workspaceId, 'doomed-todo');
      final content = (await losingGrantee.session.postOps(workspace.workspaceId, [
        await _todoOp(
            workspace, losingGrantee.fixture, doomed, 'on the losing branch'),
      ])).single.seq;
      // Posted last, so the two syncs below are two genuine pull windows rather
      // than one page a `serveOrder` merely shuffled: the cursor moves past the
      // content before the rival is reachable at all.
      final winner = await branch(
        author: winningAuthor,
        grantee: winningGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 3000,
      );
      expect(winner.seq, greaterThan(content));

      // First the loser and its content, so the row genuinely exists.
      workspace.server.omitSeqs.add(winner.seq);
      await workspace.a.sync();
      expect(
        (await _todoRows(workspace.a)).map((row) => row['id']),
        contains(doomed),
        reason: 'the op was authorized when it arrived, so it projected',
      );
      expect(await _refusedReasonAt(workspace.a, content), isNull);

      // Then the winner, which resolves the fork against the branch that
      // authorized it. Nothing else about the log changed.
      workspace.server.omitSeqs.remove(winner.seq);
      await workspace.a.sync();
      expect((await workspace.a.client.grantsView()).grants.containsKey(loser.grantId),
          isFalse);

      expect(await _refusedReasonAt(workspace.a, content),
          SyncRejectionReason.noLiveGrant.code);
      expect((await _todos(workspace.a)).containsKey(doomed), isFalse);
      expect(
        (await _todoRows(workspace.a)).map((row) => row['id']),
        isNot(contains(doomed)),
        reason: 'the rebuild has to surface an un-reduced entity to the projector',
      );
    });

    test("leaves the other Workspace's merge state and domain rows alone",
        () async {
      // A Device holds the GTD and preferences Workspaces in one sync store, and
      // merge state carries no Workspace. A rebuild of the GTD Workspace must
      // therefore touch only the collections it owns: wiping everything and
      // replaying only its own log would empty the preferences merge state and
      // have the projector delete the preference's row in the same pull.
      final losingAuthor = await chained(151);
      final losingGrantee = await chained(161);
      final winningAuthor = await chained(171);
      final winningGrantee = await chained(181);
      await workspace.a.domain.userPreferencesDao
          .set(_userId, 'theme', '"dark"');
      await workspace.syncAll();

      Future<List<String>> preferencesMergeState() async {
        final found = <String>[];
        for (final table in ['reduced_fields', 'field_clocks', 'row_tombstones']) {
          final rows = await workspace.a.database
              .customSelect(
                  "SELECT * FROM $table WHERE collection = 'user_preferences' "
                  'ORDER BY 1, 2, 3')
              .get();
          found.addAll(rows.map((row) => '$table:${jsonEncode(row.data)}'));
        }
        return found;
      }

      Future<List<Map<String, Object?>>> preferenceRows() =>
          domainRows(workspace.a.domain, 'user_preferences');

      final mergeStateBefore = await preferencesMergeState();
      final rowsBefore = await preferenceRows();
      expect(mergeStateBefore, isNotEmpty);
      expect(rowsBefore, isNotEmpty);

      final head = workspace.controlChainHead();
      await branch(
        author: losingAuthor,
        grantee: losingGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 7000,
      );
      final winner = await branch(
        author: winningAuthor,
        grantee: winningGrantee,
        prevControlHash: head,
        certWallMs: simulationStartWallMs + 3000,
      );
      workspace.server.omitSeqs.add(winner.seq);
      await workspace.a.sync();
      workspace.server.omitSeqs.remove(winner.seq);
      // The pull that resolves the fork rebuilds the GTD Workspace.
      await workspace.a.sync();

      expect(await preferencesMergeState(), mergeStateBefore);
      expect(await preferenceRows(), rowsBefore);
    });
  });

  test('a persisted reducer-guard refusal survives the rebuild verbatim',
      () async {
    // `refused_reason` is a *record*, not a cache of a re-runnable decision. An
    // `hlc_in_the_future` op refused at noon must still be refused at midnight,
    // even though the guard would now pass — otherwise a rebuild is a second
    // chance, and two devices that rebuilt at different times diverge.
    final peer = await AuthorFixture.create(
      seed: Uint8List.fromList(List<int>.generate(32, (i) => i + 191)),
    );
    final session = await workspace.enrolFixture(peer);
    await workspace.a.sync();

    final futureTodo = preferenceEntityId(workspace.workspaceId, 'from-the-future');
    final beyondTheBound = workspace.clock.nowMs + defaultFutureSkewBoundMs * 2;
    final refused = (await session.postOps(workspace.workspaceId, [
      await _todoOp(workspace, peer, futureTodo, 'dated too far ahead',
          wallMs: beyondTheBound),
    ])).single.seq;
    await workspace.a.sync();

    expect(await _refusedReasonAt(workspace.a, refused),
        SyncRejectionReason.hlcInTheFuture.code);
    expect((await _todos(workspace.a)).containsKey(futureTodo), isFalse);

    // Time passes, so the guard that fired would no longer fire.
    workspace.clock.advance(defaultFutureSkewBoundMs * 4);
    await workspace.a.client.projector!
        .project(await workspace.a.client.rebuildFromOpLog());

    expect(
      await _refusedReasonAt(workspace.a, refused),
      SyncRejectionReason.hlcInTheFuture.code,
      reason: 'the record stands; the clock is not re-consulted',
    );
    expect(
      (await _todos(workspace.a)).containsKey(futureTodo),
      isFalse,
      reason: 'a replay must not be a second chance at a guard',
    );
    expect(
      (await _todoRows(workspace.a)).map((row) => row['id']),
      isNot(contains(futureTodo)),
    );
  });

  test('a change the User refused for good is not applied by a later rebuild',
      () async {
    // The Grant arrives after the change it authorizes, so the change is
    // refused for want of a live Grant — and the User says no to it for good.
    // The corrected view authorizes it all the same: the Grant was live at the
    // change's own server seq, and the view now says so. **A rebuild is a
    // replay, not a second chance at the User's decision.**
    final grantAuthor = await chained(241);
    final grantee = await chained(251);
    final rivalAuthor = await chained(261);
    final rivalGrantee = await chained(271);
    await workspace.syncAll();

    final head = workspace.controlChainHead();
    final grant = await branch(
      author: grantAuthor,
      grantee: grantee,
      prevControlHash: head,
      certWallMs: simulationStartWallMs + 4000,
    );
    final rival = await branch(
      author: rivalAuthor,
      grantee: rivalGrantee,
      prevControlHash: head,
      certWallMs: simulationStartWallMs + 6000,
    );

    final todoId = preferenceEntityId(workspace.workspaceId, 'refused-for-good');
    final content = (await grantee.session.postOps(workspace.workspaceId, [
      await _todoOp(workspace, grantee.fixture, todoId, 'never applied'),
    ])).single.seq;

    // The change is served before the Grant that authorizes it, and the rival
    // branch after both: the correction that follows is the fork the rival
    // lost, and the view the change is judged against is the corrected one.
    workspace.server.serveOrder = [content, grant.seq, rival.seq];
    await workspace.a.sync();

    expect(await _refusedReasonAt(workspace.a, content),
        SyncRejectionReason.noLiveGrant.code);
    expect((await _todos(workspace.a)).containsKey(todoId), isFalse);
    expect(
      (await workspace.a.client.grantsView()).grants.containsKey(grant.grantId),
      isTrue,
      reason: 'the Grant is applied, and it was live at the change\'s own seq',
    );

    // The corrected view authorizes the change at its own seq, so a replay that
    // skipped it can only be skipping the User's decision.
    expect(
      (await workspace.a.client.grantsView()).verdictFor(
        authorMemberId: grantee.fixture.memberId,
        opClass: opClassContent,
        seq: content,
      ),
      isNull,
      reason: 'nothing but the decision keeps the change out',
    );

    // The User is asked about the refusal, and refuses it for good.
    final refusal = (await workspace.a.client.integrityAlarms())
        .singleWhere((row) => row.kind == IntegrityAlarmKind.noLiveGrant.code);
    await workspace.a.client.resolveAlarm(
      refusal.id,
      AlarmResolution.rejectedPermanently,
    );
    expect(
      (await workspace.a.client.quarantined())
          .singleWhere((row) => row.seq == content)
          .resolution,
      AlarmResolution.rejectedPermanently.code,
      reason: 'the decision is on the refused change, and it stays there',
    );

    // The rebuild re-asks the authorization question the first time could not
    // answer.
    await workspace.a.client.projector!
        .project(await workspace.a.client.rebuildFromOpLog());

    expect(
      await _refusedReasonAt(workspace.a, content),
      SyncRejectionReason.noLiveGrant.code,
      reason: 'the User refused it for good, and a replay is not a second chance',
    );
    expect(
      (await _todos(workspace.a)).containsKey(todoId),
      isFalse,
      reason: 'the refused change is not applied by the rebuild',
    );
    expect(
      (await _todoRows(workspace.a)).map((row) => row['id']),
      isNot(contains(todoId)),
    );
  });

  test('an op the corrected view newly authorizes is applied and un-refused',
      () async {
    // The other direction, and the reason the refusal is *cleared* rather than
    // left behind: a content op refused for `no_live_grant` because its Grant had
    // not arrived yet is authorized once it has, and a row still claiming the old
    // verdict would be a lie about what this device applied.
    final grantAuthor = await chained(201);
    final grantee = await chained(211);
    final rivalAuthor = await chained(221);
    final rivalGrantee = await chained(231);
    await workspace.syncAll();

    final head = workspace.controlChainHead();
    final grant = await branch(
      author: grantAuthor,
      grantee: grantee,
      prevControlHash: head,
      certWallMs: simulationStartWallMs + 4000,
    );
    final rival = await branch(
      author: rivalAuthor,
      grantee: rivalGrantee,
      prevControlHash: head,
      certWallMs: simulationStartWallMs + 6000,
    );

    final todoId = preferenceEntityId(workspace.workspaceId, 'late-authorized');
    final content = (await grantee.session.postOps(workspace.workspaceId, [
      await _todoOp(workspace, grantee.fixture, todoId, 'authorized in arrears'),
    ])).single.seq;

    // The rival lands first and the content arrives with no Grant behind it, so
    // it is refused. Then the winning Grant arrives, forks the rival out, and the
    // rebuild re-asks the question it could not answer the first time.
    workspace.server.serveOrder = [rival.seq, content, grant.seq];
    await workspace.a.sync();

    expect(await _refusedReasonAt(workspace.a, content), isNull);
    expect(await _todos(workspace.a), containsPair(todoId, isNotNull));
    expect(
      (await _todoRows(workspace.a)).map((row) => row['id']),
      contains(todoId),
    );
  });
}
