/// End-to-end: a misbehaving server is a surfaced integrity event.
///
/// This file is the acceptance criteria of #551. Every fault is injected on the
/// **serving** side of `FakeSyncServer` — drop, reorder, rewind, replay — because
/// those are the faults per-author chains exist to catch, and because the client
/// path has to stay production-real for an alarm it raises to be evidence of
/// anything. Nothing here reaches into `SyncClient` to provoke a verdict.
///
/// The point of each case is not that *an* alarm fired but that the *right* one
/// did, and that the other end states did not: drop, reorder and fork have to end
/// somewhere distinguishable, or "surfaced" means nothing more than "logged".
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show OrderingTerm, QueryExecutor, QueryInterceptor, Value,
        BooleanExpressionOperators;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/sync_status_provider.dart';
import 'package:jeeves/sync/alarm_resolution.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/control_payload.dart';
import 'package:jeeves/sync/domain_projector.dart';
import 'package:jeeves/sync/enrolment_state.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/member_identity.dart';
import 'package:jeeves/sync/op_payload.dart';
import 'package:jeeves/sync/prune_payload.dart';
import 'package:jeeves/sync/reducer.dart';
import 'package:jeeves/sync/sync_client.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_transport.dart';
import 'package:sqlite3/common.dart' show SqliteException;
import 'package:uuid/uuid.dart';

import 'harness/author_fixture.dart';
import 'harness/reduced_state.dart';
import 'harness/resolution_columns.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const String _harnessCollection = 'harness_docs';
const Uuid _uuid = Uuid();

/// The `todos` entity ids the projection case uses.
///
/// `harness_docs` has no domain row — projection is collection-generic, and an
/// op for a collection this build does not know reduces without becoming a
/// row — so "the change never reached the domain store" is only visible over a
/// collection that *does* have one.
///
/// An entity id travels as a canonical lowercase UUID, so these are minted
/// rather than spelled.
String _todoId(String name) =>
    _uuid.v5(Namespace.url.value, 'jeeves://chain-integrity-todo/$name');

/// The `user_id` the `todos` rows carry. The domain store has no `users` table
/// and no foreign key on it, so this is a plain column.
const String _todoUserId = 'sim-user';

extension _Alarms on SimDevice {
  /// The device's alarms by kind. Every case here involves one author, so kind
  /// alone identifies an accusation.
  Future<Map<String, IntegrityAlarmRow>> alarmsByKind() async => {
        for (final alarm in await client.integrityAlarms()) alarm.kind: alarm,
      };

  /// The default Workspace's log rows. Scoped, because a device holds two
  /// Workspaces now — the GTD one and the User-global preferences one — over the
  /// same store, and every sync table is keyed by workspace id.
  Future<List<OpLogRow>> loggedOps() => (database.select(database.opLog)
        ..where((row) => row.workspaceId.equals(client.workspaceId))
        ..orderBy([(row) => OrderingTerm(expression: row.seq)]))
      .get();

  /// Author one content op into the device's **default** Workspace.
  ///
  /// These cases are about one Workspace's chain, and preferences now live in the
  /// User-global preferences Workspace — so authoring through `preferences` would
  /// put the op in a different log from the one under test.
  Future<void> authorLocal(SimWorkspace workspace, Object? value) async {
    workspace.clock.advance(10);
    await client.capture(
      collection: _harnessCollection,
      entityId: _docId(workspace),
      fields: {'step': value},
    );
  }

  Future<int> cursor() async {
    final row = await (database.select(database.syncCursors)
          ..where((row) => row.workspaceId.equals(client.workspaceId)))
        .getSingleOrNull();
    return row?.lastSeq ?? 0;
  }

  /// A second client over this device's own store, under a fresh key.
  ///
  /// **The shape a device that was set up again has**: the same store, the
  /// same Workspace, a different Member. No network — what is under test is
  /// what this client does with the rows the other key left behind.
  Future<SyncClient> clientUnderNewKey() async {
    final identity = await MemberIdentity.generate();
    return SyncClient(
      workspaceId: client.workspaceId,
      userId: client.userId,
      identity: identity,
      database: database,
      clock: HlcClock(
        memberIdHex: identity.memberIdHex,
        nowMs: () => clock.nowMs,
      ),
      reducer: Reducer(
        database,
        nowMs: () => clock.nowMs,
        workspaceId: client.workspaceId,
        userId: client.userId,
      ),
      workspaceKeys: client.workspaceKeys,
    );
  }

  /// The outbox rows this device's client owns, newest last.
  ///
  /// Scoped to the client's own Workspace: the store holds two Workspaces'
  /// rows, and every one of these cases is about one Workspace's chain.
  Future<List<OutboxRow>> outboxRowsOf(String memberId) =>
      (database.select(database.outbox)
            ..where((row) =>
                row.workspaceId.equals(client.workspaceId) &
                row.authorMemberId.equals(memberId))
            ..orderBy([(row) => OrderingTerm(expression: row.id)]))
          .get();

  /// The outbox rows this device's client owns that are still waiting to be
  /// sent.
  Future<List<OutboxRow>> unsentOutboxRowsOf(String memberId) =>
      (database.select(database.outbox)
            ..where((row) =>
                row.workspaceId.equals(client.workspaceId) &
                row.authorMemberId.equals(memberId) &
                row.sentAt.isNull())
            ..orderBy([(row) => OrderingTerm(expression: row.id)]))
          .get();
}

/// Runs a refusal's arrival in the middle of the next write to the accusation
/// table.
///
/// A receive that lands while an answer is being recorded cannot be scheduled
/// from outside the client: the statements it makes are the ones the client
/// itself would make, in the same transaction, and the client's receive path
/// cannot be interleaved with its own transaction from a test. So the arrival
/// is injected at the statement level — at the settlement, which is the first
/// write to the accusation table — and it runs inside that transaction, which
/// is what "arriving during the resolution" means for the client.
class _ArrivalDuringResolution extends QueryInterceptor {
  /// The arrival to run, or null when there is none armed.
  Future<void> Function(QueryExecutor executor)? arrival;

  bool _fired = false;

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final run = arrival;
    if (run != null && !_fired && _writesToAccusations(statement)) {
      _fired = true;
      arrival = null;
      await run(executor);
    }
    return super.runUpdate(executor, statement, args);
  }

  /// Whether this statement writes to the accusation table.
  bool _writesToAccusations(String statement) {
    final text = statement.toLowerCase();
    return text.startsWith('update') && text.contains('integrity_alarms');
  }
}

/// Holds the release scan's first question — which quarantined rows claim the
/// position just past the head — so a decision can be run while a scan for the
/// same author is in flight.
///
/// The hold is **above the store**: the statement has not been sent, so the
/// scan is paused with its author marked as being scanned and no lock held.
/// That is the shape of the race a pull and a decision make for one author's
/// chain: the scan is running, so a second scan for that author is refused —
/// and a refusal is not a verdict.
class _ChainScanGate extends QueryInterceptor {
  /// The hold to wait on, or null when there is none armed.
  Completer<void>? hold;

  /// Completes when the release scan has reached the hold.
  final Completer<void> reached = Completer<void>();

  /// Which matching read is held, counted from when the gate is armed.
  int occurrence = 1;

  int _matches = 0;

  bool _fired = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final gate = hold;
    if (gate != null &&
        !_fired &&
        _asksWhichRowsClaimAPosition(statement) &&
        ++_matches == occurrence) {
      _fired = true;
      if (!reached.isCompleted) reached.complete();
      await gate.future;
    }
    return super.runSelect(executor, statement, args);
  }

  /// Whether this statement asks which quarantined rows claim one position.
  ///
  /// Matched on the filter, not on the table alone: the quarantine table is
  /// read in several places, and only this one asks about a position. The
  /// spacing and the quoting are normalised away, because how drift spells the
  /// statement is not what this case is about.
  bool _asksWhichRowsClaimAPosition(String statement) {
    final text = statement
        .toLowerCase()
        .replaceAll(RegExp(r'["\s]'), '');
    return text.contains('quarantined_ops') && text.contains('author_seq=?');
  }
}

/// Holds a receive inside its chain verdict: the first read of the log by op
/// id.
///
/// By then the verdict has read the head and the accepted holes, so whatever a
/// decision records while the receive waits here is not in that verdict. The
/// statement has not been sent, so no lock is held.
class _VerdictGate {
  /// The hold to wait on, or null when there is none armed.
  Completer<void>? hold;

  /// Completes when a verdict has reached the hold.
  final Completer<void> reached = Completer<void>();

  bool _fired = false;

  /// Waits at the read of the log by op id, when one is armed.
  Future<void> waitIfArmed(String statement) async {
    final gate = hold;
    if (gate == null || _fired) return;
    final text = statement.toLowerCase().replaceAll(RegExp(r'["\s]'), '');
    if (!text.contains('fromop_log') || !text.contains('op_id=?')) return;
    _fired = true;
    if (!reached.isCompleted) reached.complete();
    await gate.future;
  }
}

/// Holds the first read of one held row by its id: the step where the contest
/// check looks for the change an accepted hole was recorded for.
///
/// The check has read the log by then, and the statement has not been sent, so
/// whatever releases that row while it waits here falls between the two reads.
class _DefiningRowGate {
  /// The hold to wait on, or null when there is none armed.
  Completer<void>? hold;

  /// Completes when a read has reached the hold.
  final Completer<void> reached = Completer<void>();

  bool _fired = false;

  /// Waits at the read of a held row by id, when one is armed.
  Future<void> waitIfArmed(String statement) async {
    final gate = hold;
    if (gate == null || _fired) return;
    final text = statement.toLowerCase().replaceAll(RegExp(r'["\s;]'), '');
    if (text != 'select*fromquarantined_opswhereid=?') return;
    _fired = true;
    if (!reached.isCompleted) reached.complete();
    await gate.future;
  }
}

/// The statement-level seams this file uses, in one interceptor.
///
/// The arrival seam runs a callback in the middle of the next write to the
/// accusation table; the quarantine gate holds the next quarantine insert; the
/// chain-scan gate holds one of the release scan's questions; the verdict gate
/// holds a receive inside its chain verdict; the defining-row gate holds the
/// contest check between its two reads; the scope gate holds the read of
/// the rows an answer is about; and [beforeReleasedRowsStamp] runs ahead of the
/// stamp on the rows an answer released. Drift calls one interceptor, so they
/// live together here.
class _StoreInterceptors extends QueryInterceptor {
  final _ArrivalDuringResolution arrival = _ArrivalDuringResolution();
  final _ChainScanGate chainScan = _ChainScanGate();
  final _ScopeGate scope = _ScopeGate();
  final _VerdictGate verdict = _VerdictGate();
  final _DefiningRowGate definingRow = _DefiningRowGate();

  /// Runs once, ahead of the write that stamps the released rows an answer
  /// covered. That write is outside any transaction, and it is the last one
  /// before the answer's final transaction.
  Future<void> Function()? beforeReleasedRowsStamp;

  /// The fault to inject: the next update of [table] that sets [column].
  ({String table, String column})? _updateFault;

  /// How many matching updates still have to pass before the fault fires.
  int _updateFaultCountdown = 0;

  /// Arm a storage fault: the next update of [table] that sets [column] throws
  /// once, then disarms.
  ///
  /// The atomicity of a decision can only be asserted by killing a write
  /// *inside* it and proving nothing was half-applied, so the fault names the
  /// durable effect it interrupts rather than how drift spells the statement.
  void failNextUpdateOf(String table, String column) =>
      failUpdateOf(table, column);

  /// Arm a storage fault on the [occurrence]-th update of [table] that sets
  /// [column] to a value.
  ///
  /// The count is over the statements that **set** the column, so the updates
  /// that clear it — a release scan's cleanup — are not counted. That is what
  /// lets a case reach the write it means: the release marker is set by the
  /// decision and by the scan, and cleared by the scan's cleanup, and only the
  /// first two are the ones a case is about.
  void failUpdateOf(String table, String column, {int occurrence = 1}) {
    _updateFault = (table: table, column: column);
    _updateFaultCountdown = occurrence;
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final before = beforeReleasedRowsStamp;
    if (before != null && _stampsReleasedRows(statement)) {
      beforeReleasedRowsStamp = null;
      await before();
    }
    final fault = _updateFault;
    if (fault != null && _setsColumn(statement, args, fault)) {
      _updateFaultCountdown -= 1;
      if (_updateFaultCountdown <= 0) {
        _updateFault = null;
        throw SqliteException(
          extendedResultCode: 10,
          message:
              'fault injected before updating ${fault.table}.${fault.column}',
          operation: 'executing a statement',
          causingStatement: statement,
        );
      }
    }
    return arrival.runUpdate(executor, statement, args);
  }

  /// Whether this statement stamps a decision on released rows.
  bool _stampsReleasedRows(String statement) {
    final text = statement.toLowerCase().replaceAll(RegExp(r'["\s]'), '');
    return text.startsWith('updatequarantined_opssetresolution=?') &&
        text.contains('released_atisnotnull');
  }

  /// Whether this statement updates [fault]'s table and sets its column.
  ///
  /// Matched on the value, not on the assignment: drift orders the columns of
  /// an update by the table's own order, so "resolution" is not always the
  /// first name after `set`. The other resolution columns carry their own
  /// names, so they never match.
  ///
  /// **A statement that clears the column does not count.** Drift puts the
  /// values it sets first and the filter's values after them, so the first
  /// argument is the value being written.
  bool _setsColumn(
    String statement,
    List<Object?> args,
    ({String table, String column}) fault,
  ) {
    final text = statement.toLowerCase().replaceAll(RegExp(r'["\s]'), '');
    if (!text.contains('update${fault.table.toLowerCase()}')) return false;
    if (!text.contains('${fault.column.toLowerCase()}=?')) return false;
    return args.isEmpty || args.first != null;
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    await scope.waitIfArmed(statement);
    await verdict.waitIfArmed(statement);
    await definingRow.waitIfArmed(statement);
    return chainScan.runSelect(executor, statement, args);
  }
}

/// Holds the read of the rows an answer is about.
///
/// The read is the moment an answer's scope is fixed, so a case that needs a
/// gap to land inside it holds the read, lets the gap arrive, and lets the
/// read go on.
class _ScopeGate {
  /// The hold to wait on, or null when there is none armed.
  Completer<void>? hold;

  /// Completes when the read of the rows an answer is about has reached the
  /// hold.
  final Completer<void> reached = Completer<void>();

  bool _fired = false;

  /// Waits at the read of one author's held gap rows, when one is armed.
  Future<void> waitIfArmed(String statement) async {
    final gate = hold;
    if (gate == null || _fired || !_asksForHeldGapRows(statement)) return;
    _fired = true;
    if (!reached.isCompleted) reached.complete();
    await gate.future;
  }

  /// Whether this statement reads one author's held gap rows.
  ///
  /// Matched on the filter, not on the table alone: the quarantine table is
  /// read in several places, and this is the one that asks which gaps an
  /// answer is about. The `limit 1` variant — the standing-gap question — is
  /// a different read and is left alone.
  bool _asksForHeldGapRows(String statement) {
    final text = statement.toLowerCase().replaceAll(RegExp(r'["\s]'), '');
    return text.contains('fromquarantined_ops') &&
        text.contains('author_member_id=?') &&
        text.contains('reason=?') &&
        !text.contains('limit1');
  }
}

/// A projector that fails the first time it is asked to project, and works
/// afterwards.
///
/// The failure a real projection can have — a storage fault, a codec that
/// cannot read — and the one an answer has to survive: the change is applied
/// to the reduced state but never reaches the domain store, so the User never
/// sees it.
class _FailingOnceProjector extends DomainProjector {
  _FailingOnceProjector(DomainProjector inner)
      : _inner = inner,
        super(
          registry: inner.registry,
          domain: inner.domain,
          chunkEntityCount: inner.chunkEntityCount,
        );

  final DomainProjector _inner;

  bool _failed = false;

  @override
  Future<Set<String>> project(
    Iterable<AffectedEntity> affected, {
    bool leaveEntitiesAwaitingMerge = false,
  }) async {
    if (!_failed) {
      _failed = true;
      throw StateError('the projection failed');
    }
    return _inner.project(
      affected,
      leaveEntitiesAwaitingMerge: leaveEntitiesAwaitingMerge,
    );
  }
}

/// One content op from [author], carrying `{field: value}` on a shared entity.
Future<Uint8List> _op(
  SimWorkspace workspace,
  AuthorFixture author,
  Object? value, {
  String field = 'step',
  String? opId,
  bool advance = true,
}) async {
  workspace.clock.advance(10);
  return author.nextEnvelope(
    workspace.workspaceId,
    opId: opId,
    advance: advance,
    payloadJson: jsonEncode({
      'collection': _harnessCollection,
      'id': _docId(workspace),
      'fields': {
        field: {'v': value},
      },
      'hlc': [workspace.clock.nowMs, 0, memberIdToHex(author.memberId)],
    }),
  );
}

String _docId(SimWorkspace workspace) =>
    preferenceEntityId(workspace.workspaceId, 'chain-integrity-doc');

/// A `todos` op from [author], so what applies has a *domain row* and not only
/// reduced state — which is what the projection case has to observe.
Future<Uint8List> _todoOp(
  SimWorkspace workspace,
  AuthorFixture author,
  String todoId,
  String title,
) async {
  workspace.clock.advance(10);
  return author.nextEnvelope(
    workspace.workspaceId,
    payloadJson: jsonEncode({
      'collection': todosCollection,
      'id': todoId,
      'fields': {
        'title': {'v': title},
        'created_at': {'v': encodeInstant(workspace.clock.asDateTime)},
        'user_id': {'v': _todoUserId},
      },
      'hlc': [workspace.clock.nowMs, 0, memberIdToHex(author.memberId)],
    }),
  );
}

/// The titles on this device's `todos` rows, in name order.
Future<List<Object?>> _todoTitles(SimDevice device) async =>
    (await domainRows(device.domain, 'todos'))
        .map((row) => row['title'])
        .toList()
      ..sort();

Future<Map<String, Object?>?> _doc(SimDevice device, SimWorkspace workspace) =>
    device.registry.register(_harnessCollection).readEntity(_docId(workspace));

/// This device's own envelope at [authorSeq] — the bytes it signed.
Future<Uint8List> _outboxEnvelope(SimDevice device, int authorSeq) async {
  final row = await (device.database.select(device.database.outbox)
        ..where((r) => r.authorSeq.equals(authorSeq)))
      .getSingle();
  return row.envelope;
}

void main() {
  /// The peer's first *content* op sits at this position in its own chain.
  ///
  /// `enrolFixture` spends author_seq 1 on the `member_register` and 2 on the
  /// explicit owner Grant: roles are one materialisation path, so there are no
  /// implied grants and a Member's authority costs a chain slot like anything else.
  const int firstPeerContentAuthorSeq = 3;

  late SimWorkspace workspace;
  late SimDevice a;
  late AuthorFixture peer;
  late SyncTransport peerSession;
  late _StoreInterceptors seams;

  setUp(() async {
    // Installed disarmed: only the case that needs an arrival mid-resolution
    // arms it, and it arms it for one statement.
    seams = _StoreInterceptors();
    workspace = await SimWorkspace.create(aSyncStoreInterceptor: seams);
    a = workspace.a;
    peer = await AuthorFixture.create(
      seed: Uint8List.fromList(List<int>.generate(32, (index) => index + 91)),
    );
    peerSession = await workspace.enrolFixture(peer);
    // The register has to land before any of the peer's content, or every case
    // below would stop at the key lookup instead of reaching the chain rules.
    await a.sync();
  });

  tearDown(() => workspace.close());

  // --- AC 1: each fault produces a distinct surfaced alarm --------------------

  test('a dropped op leaves a standing gap that further syncs do not heal',
      () async {
    final first = await _op(workspace, peer, 'one');
    final withheld = await _op(workspace, peer, 'two');
    final third = await _op(workspace, peer, 'three');
    final appended = await peerSession.postOps(
      workspace.workspaceId,
      [first, withheld, third],
    );
    workspace.server.omitSeqs.add(appended[1].seq);

    await a.sync();

    final alarms = await a.alarmsByKind();
    expect(alarms.keys, {IntegrityAlarmKind.authorChainGap.code});
    expect(alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt, isNull);
    // The successor is held, not dropped: refused ops are evidence.
    final refused = await a.client.quarantined();
    expect(refused.single.reason, SyncRejectionReason.authorChainGap.code);
    expect(refused.single.authorSeq, firstPeerContentAuthorSeq + 2);
    expect(refused.single.releasedAt, isNull);
    // Only the op before the gap applied.
    expect(await _doc(a, workspace), {'step': 'one'});

    // Withholding is detectable, not preventable: syncing again cannot conjure
    // the missing op, so the accusation stands.
    await a.sync();
    await a.sync();
    final after = await a.alarmsByKind();
    expect(after[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt, isNull);
    expect(after.containsKey(IntegrityAlarmKind.authorStreamReordered.code), isFalse);
    expect(
      (await a.client.health()).clean,
      isFalse,
      reason: 'a standing accusation is never clean',
    );
  });

  test('a reordered pair heals and reclassifies as a reorder', () async {
    final first = await _op(workspace, peer, 'one');
    final second = await _op(workspace, peer, 'two');
    final appended =
        await peerSession.postOps(workspace.workspaceId, [first, second]);
    workspace.server.serveOrder = [appended[1].seq, appended[0].seq];

    await a.sync();

    // Converged on what an honest order would have produced: a hostile reorder
    // must not cost data that actually arrived.
    expect(await _doc(a, workspace), {'step': 'two'});
    final alarms = await a.alarmsByKind();
    expect(
      alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
      isNotNull,
      reason: 'nothing is missing any more',
    );
    expect(
      alarms[IntegrityAlarmKind.authorStreamReordered.code]!.resolvedAt,
      isNull,
      reason: 'the server still reordered, and that stands',
    );
    final released = await a.client.quarantined();
    expect(released.single.authorSeq, firstPeerContentAuthorSeq + 1);
    expect(released.single.releasedAt, isNotNull);
    // Nothing still stands refused, so the refusal count is back to zero even
    // though the row is kept for inspection.
    expect(await a.client.quarantined(includeReleased: false), isEmpty);
    expect((await a.client.health()).quarantineCount, 0);
  });

  test('a partial heal leaves the gap standing beside the reorder', () async {
    // Served 5, 3, 2 with 4 withheld: op 3 releases when 2 lands, and 5 cannot.
    // The reorder is real and so is the drop, so both are recorded and only the
    // reorder is a heal.
    final ops = <Uint8List>[
      for (final value in ['one', 'two', 'three', 'four'])
        await _op(workspace, peer, value),
    ];
    final appended = await peerSession.postOps(workspace.workspaceId, ops);
    workspace.server.omitSeqs.add(appended[2].seq);
    workspace.server.serveOrder = [
      appended[3].seq,
      appended[1].seq,
      appended[0].seq,
    ];

    await a.sync();

    final alarms = await a.alarmsByKind();
    expect(
      alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
      isNull,
      reason: 'an unreleased gap row still stands',
    );
    expect(alarms[IntegrityAlarmKind.authorStreamReordered.code], isNotNull);
    expect(await _doc(a, workspace), {'step': 'two'});
    final standing = await a.client.quarantined(includeReleased: false);
    expect(standing.single.authorSeq, firstPeerContentAuthorSeq + 3);
  });

  test('an incompatible predecessor is a fork, not a heal', () async {
    // The head is at 2, and two different ops claim position 3: the one the
    // withheld successor was chained to, and the one that actually arrives.
    final second = await _op(workspace, peer, 'two');
    await peerSession.postOps(workspace.workspaceId, [second]);
    await a.sync();
    expect(await _doc(a, workspace), {'step': 'two'});

    final headHash = envelopeHash(second);
    await _op(workspace, peer, 'the predecessor that never arrives');
    final successor = await _op(workspace, peer, 'successor');
    workspace.server.injectUnchecked(workspace.workspaceId, successor);
    await a.sync();
    expect(
      (await a.alarmsByKind()).keys,
      {IntegrityAlarmKind.authorChainGap.code},
    );

    // A validly signed alternate at position 3, chained to the real head — so
    // the successor's `prev_author_hash` names something that is provably not
    // what occupies its predecessor's slot.
    peer.nextAuthorSeq = firstPeerContentAuthorSeq + 1;
    peer.lastEnvelopeHash = headHash;
    final alternate = await _op(workspace, peer, 'alternate');
    workspace.server.injectUnchecked(workspace.workspaceId, alternate);

    await a.sync();

    final alarms = await a.alarmsByKind();
    expect(alarms[IntegrityAlarmKind.authorChainFork.code], isNotNull);
    expect(
      alarms.containsKey(IntegrityAlarmKind.authorStreamReordered.code),
      isFalse,
      reason: 'a fork is not a heal',
    );
    expect(
      alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
      isNull,
      reason: 'the successor is still refused',
    );
    // The predecessor that arrived applied; the successor chained to the other
    // one stays out.
    expect(await _doc(a, workspace), {'step': 'alternate'});
    final standing = await a.client.quarantined(includeReleased: false);
    expect(standing.single.authorSeq, firstPeerContentAuthorSeq + 2);
  });

  test('a forged alternate quarantined first does not block the genuine successor',
      () async {
    // Two envelopes claim author_seq 5, and the forgery is quarantined *first*,
    // so it holds the lower row id at that position. Arrival order is the one
    // thing the server controls completely, so it must not decide which claimant
    // the release scan re-admits — only the head's envelope hash can.
    final first = await _op(workspace, peer, 'one');
    await peerSession.postOps(workspace.workspaceId, [first]);
    await a.sync();
    expect(await _doc(a, workspace), {'step': 'one'});

    // The genuine continuation of the chain, both halves held back.
    final genuineSecond = await _op(workspace, peer, 'two');
    final genuineThird = await _op(workspace, peer, 'three');

    // A validly signed alternate at the same position as `genuineThird`, chained
    // to a predecessor that will never exist.
    peer.nextAuthorSeq = firstPeerContentAuthorSeq + 2;
    peer.lastEnvelopeHash =
        Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x7f));
    final forgedThird = await _op(workspace, peer, 'forged');

    workspace.server.injectUnchecked(workspace.workspaceId, forgedThird);
    await a.sync();
    workspace.server.injectUnchecked(workspace.workspaceId, genuineThird);
    await a.sync();
    // Both claimants are gap rows at author_seq 5, the forgery with the lower id.
    final claimants = await a.client.quarantined(includeReleased: false);
    expect(claimants.length, 2);
    expect(
      claimants.map((row) => row.authorSeq),
      everyElement(firstPeerContentAuthorSeq + 2),
    );
    expect(sameBytes(claimants.first.envelope, forgedThird), isTrue);

    // The predecessor lands, the head moves to 4, and the scan has a choice.
    workspace.server.injectUnchecked(workspace.workspaceId, genuineSecond);
    await a.sync();

    // Released to fixpoint: the genuine successor applied over its predecessor.
    expect(await _doc(a, workspace), {'step': 'three'});

    // The forgery is identified by its bytes, never by an alarm's row id: the
    // fork alarm upserts by `(workspace, kind, author)` and keeps the first
    // `quarantine_op_row_id` it was raised with, so it counts occurrences rather
    // than enumerating claimants.
    final rows = await a.client.quarantined();
    final forgedRow = rows.singleWhere(
      (row) => sameBytes(row.envelope, forgedThird),
    );
    final genuineRow = rows.singleWhere(
      (row) => sameBytes(row.envelope, genuineThird),
    );
    expect(genuineRow.releasedAt, isNotNull);
    expect(forgedRow.releasedAt, isNull);
    expect(forgedRow.reason, SyncRejectionReason.authorChainGap.code);

    final alarms = await a.alarmsByKind();
    expect(
      alarms[IntegrityAlarmKind.authorChainFork.code]!.resolvedAt,
      isNull,
      reason: 'the claimant that does not chain stands accused',
    );
    expect(
      alarms[IntegrityAlarmKind.authorStreamReordered.code],
      isNotNull,
      reason: 'a successor did become chain-valid when its predecessor arrived',
    );
    expect(
      alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
      isNull,
      reason: 'the forged claimant still stands refused as an unreleased gap row',
    );
    expect(
      await a.client.quarantined(includeReleased: false),
      [forgedRow],
      reason: 'only the forgery is still refused',
    );
    final health = await a.client.health();
    expect(health.clean, isFalse);
    expect(health.quarantineCount, 1);
  });

  test('a second claimant that also chains to the head is a fork, not a silent drop',
      () async {
    // The symmetric case of the test above: both claimants at author_seq 5 chain
    // to the same predecessor, so both verify. A gap row exists only after
    // `verifyEnvelope` passed, so both carry the peer's own signature — the peer
    // forked its own chain (a device restored from an older backup re-authoring a
    // position it already spent does exactly this). Only one can be released, and
    // the other must not leave quarantine silently: the release scan never looks
    // at this position again once the head moves past it.
    final first = await _op(workspace, peer, 'one');
    await peerSession.postOps(workspace.workspaceId, [first]);
    await a.sync();

    // Held back, so both claimants at seq 5 quarantine as gap rows first.
    final genuineSecond = await _op(workspace, peer, 'two');
    // `advance: false` leaves the fixture at seq 5 with `hash('two')` as its
    // prev-hash, so both of these chain to the same predecessor at the same
    // position and differ only in their bytes.
    final thirdClaimant = await _op(workspace, peer, 'three', advance: false);
    final rivalThirdClaimant =
        await _op(workspace, peer, 'three as well', advance: false);

    workspace.server.injectUnchecked(workspace.workspaceId, thirdClaimant);
    await a.sync();
    workspace.server.injectUnchecked(workspace.workspaceId, rivalThirdClaimant);
    await a.sync();
    final claimants = await a.client.quarantined(includeReleased: false);
    expect(claimants.length, 2);
    expect(
      claimants.map((row) => row.authorSeq),
      everyElement(firstPeerContentAuthorSeq + 2),
    );

    // The predecessor lands, the head moves to 4, and both claimants verify.
    workspace.server.injectUnchecked(workspace.workspaceId, genuineSecond);
    await a.sync();

    // The lowest row id wins deterministically; its rival stays refused.
    expect(await _doc(a, workspace), {'step': 'three'});
    final rows = await a.client.quarantined();
    final releasedRow =
        rows.singleWhere((row) => sameBytes(row.envelope, thirdClaimant));
    final refusedRow =
        rows.singleWhere((row) => sameBytes(row.envelope, rivalThirdClaimant));
    expect(releasedRow.releasedAt, isNotNull);
    expect(refusedRow.releasedAt, isNull);
    expect(refusedRow.reason, SyncRejectionReason.authorChainGap.code);

    final alarms = await a.alarmsByKind();
    final fork = alarms[IntegrityAlarmKind.authorChainFork.code];
    expect(
      fork,
      isNotNull,
      reason: 'the claimant that was not released stands accused',
    );
    expect(fork!.resolvedAt, isNull, reason: 'the accusation still stands');
    expect(
      fork.quarantineOpRowId,
      refusedRow.id,
      reason: 'the accusation names the claimant it could not release',
    );
    expect(
      alarms[IntegrityAlarmKind.authorStreamReordered.code],
      isNotNull,
      reason: 'a successor did become chain-valid when its predecessor arrived',
    );
    expect(
      alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
      isNull,
      reason: 'the rival claimant still stands refused as an unreleased gap row',
    );
    final health = await a.client.health();
    expect(health.clean, isFalse);
    expect(health.quarantineCount, 1);
  });

  test('a prev-hash mismatch at head + 1 is its own accusation', () async {
    // Right position, forged linkage, and a signature that verifies: the only
    // thing wrong is the chain field itself.
    peer.lastEnvelopeHash =
        Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x7f));
    final forged = await _op(workspace, peer, 'forged linkage');
    workspace.server.injectUnchecked(workspace.workspaceId, forged);

    await a.sync();

    expect(
      (await a.alarmsByKind()).keys,
      {IntegrityAlarmKind.prevAuthorHashMismatch.code},
    );
    expect(
      (await a.client.quarantined()).single.reason,
      SyncRejectionReason.prevAuthorHashMismatch.code,
    );
    expect(await _doc(a, workspace), isNull);
  });

  // --- AC 2: a divergent duplicate op id is an integrity event ---------------

  test('the same op id with different bytes is a divergent duplicate', () async {
    final opId = _uuid.v4();
    final original = await _op(workspace, peer, 'original', opId: opId);
    await peerSession.postOps(workspace.workspaceId, [original]);
    await a.sync();

    // Same op id, next position, different bytes — the shape that makes dedupe
    // by op id dangerous if it happens before the comparison (review F13).
    final impostor = await _op(workspace, peer, 'substituted', opId: opId);
    workspace.server.injectUnchecked(workspace.workspaceId, impostor);

    await a.sync();

    expect(
      (await a.alarmsByKind()).keys,
      {IntegrityAlarmKind.duplicateOpIdDivergence.code},
    );
    expect(
      (await a.client.quarantined()).single.reason,
      SyncRejectionReason.duplicateOpIdDivergence.code,
    );
    expect(await _doc(a, workspace), {'step': 'original'});
  });

  // --- Stale prefixes and cursor monotonicity --------------------------------

  group('a stale prefix', () {
    test('is an alarm even when the bytes are ones we already hold', () async {
      await peerSession.postOps(
        workspace.workspaceId,
        [await _op(workspace, peer, 'one')],
      );
      await a.sync();
      final cursorBefore = await a.cursor();
      final logBefore = [for (final row in await a.loggedOps()) row.envelope];

      // `since` is a pure client parameter, so ignoring it is something no
      // honest server can do — whatever the bytes turn out to be.
      workspace.server.ignoreSinceParameter = true;
      await a.sync();

      expect(
        (await a.alarmsByKind()).keys,
        {IntegrityAlarmKind.stalePrefixServed.code},
      );
      // Identical bytes, so there is nothing further to accuse and nothing to
      // refuse; the log and the cursor are untouched.
      expect(await a.client.quarantined(), isEmpty);
      expect(await a.cursor(), cursorBefore);
      expect([for (final row in await a.loggedOps()) row.envelope], logBefore);
    });

    test('terminates the pull when a page makes no forward progress', () async {
      // The regression guard for the infinite loop: a server ignoring `since`
      // over a log longer than one page reports `has_more` forever, so the pull
      // has to end on the absence of progress rather than on the flag.
      final small = await SimWorkspace.create(pullPageLimit: 2);
      addTearDown(small.close);
      final author = await AuthorFixture.create(
        seed: Uint8List.fromList(List<int>.generate(32, (index) => index + 7)),
      );
      final session = await small.enrolFixture(author);
      await small.a.sync();
      await session.postOps(small.workspaceId, [
        for (final value in ['one', 'two', 'three'])
          await _op(small, author, value),
      ]);
      await small.a.sync();
      final cursorBefore = await small.a.cursor();

      small.server.ignoreSinceParameter = true;
      await small.a.sync().timeout(const Duration(seconds: 10));

      expect(await small.a.cursor(), cursorBefore);
      expect(
        (await small.a.alarmsByKind()).keys,
        contains(IntegrityAlarmKind.stalePrefixServed.code),
      );
    });

    test('carries the rewrite accusation when the bytes differ', () async {
      final first = await _op(workspace, peer, 'one');
      final second = await _op(workspace, peer, 'two');
      final appended =
          await peerSession.postOps(workspace.workspaceId, [first, second]);
      await a.sync();
      final cursorBefore = await a.cursor();

      // History the device has already verified stops existing, and the freed
      // transport position is handed out again to different bytes.
      workspace.server.rollbackToSeq(appended.first.seq - 1);
      peer.nextAuthorSeq = firstPeerContentAuthorSeq;
      peer.lastEnvelopeHash = envelopeHash(
        (await a.loggedOps())
            .firstWhere((row) =>
                row.authorMemberId == peer.memberId && row.authorSeq == 1)
            .envelope,
      );
      await peerSession.postOps(
        workspace.workspaceId,
        [await _op(workspace, peer, 'substituted')],
      );
      // A rolled-back server has nothing above the client's cursor to offer, so
      // the reused position only reaches the device when it also stops honouring
      // `since` — which is the same server misbehaving in the same direction.
      workspace.server.ignoreSinceParameter = true;

      await a.sync();

      final alarms = await a.alarmsByKind();
      expect(alarms[IntegrityAlarmKind.stalePrefixServed.code], isNotNull);
      expect(alarms[IntegrityAlarmKind.authorChainRewrite.code], isNotNull);
      expect(
        (await a.client.quarantined()).single.reason,
        SyncRejectionReason.authorChainRewrite.code,
      );
      expect(await a.cursor(), cursorBefore, reason: 'the cursor never regresses');
      expect(await _doc(a, workspace), {'step': 'two'});
    });

    test('bumps its accusation once per served op', () async {
      // One page, one op, so the count is unambiguous: the page limit stops the
      // pull after the crafted position, which `serveOrder` puts first.
      final small = await SimWorkspace.create(pullPageLimit: 1);
      addTearDown(small.close);
      final author = await AuthorFixture.create(
        seed: Uint8List.fromList(List<int>.generate(32, (index) => index + 23)),
      );
      final session = await small.enrolFixture(author);
      await small.a.sync();
      final first = await _op(small, author, 'one');
      final second = await _op(small, author, 'two');
      final appended =
          await session.postOps(small.workspaceId, [first, second]);
      await small.a.sync();
      final cursorBefore = await small.a.cursor();

      // The two ops swap transport positions, so the bytes served below the
      // cursor are bytes the device holds — at a different seq. Nothing further
      // is accusable about them, and the serving is one accusation about one op.
      small.server.rollbackToSeq(appended.first.seq - 1);
      small.server.injectUnchecked(small.workspaceId, second);
      small.server.injectUnchecked(small.workspaceId, first);
      small.server.ignoreSinceParameter = true;
      small.server.serveOrder = [appended.first.seq];

      await small.a.sync();

      final alarms = await small.a.alarmsByKind();
      expect(alarms.keys, {IntegrityAlarmKind.stalePrefixServed.code});
      expect(alarms[IntegrityAlarmKind.stalePrefixServed.code]!.occurrenceCount, 1);
      expect(await small.a.cursor(), cursorBefore);
    });

    /// Syncs one authored op, then serves [crafted] in its place below the
    /// cursor, as the only op of the pull.
    Future<({SimWorkspace small, AuthorFixture author, int cursorBefore})>
        serveBelowCursor(
      Future<Uint8List> Function(SimWorkspace small, AuthorFixture author)
          crafted,
    ) async {
      final small = await SimWorkspace.create(pullPageLimit: 1);
      addTearDown(small.close);
      final author = await AuthorFixture.create(
        seed: Uint8List.fromList(List<int>.generate(32, (index) => index + 29)),
      );
      final session = await small.enrolFixture(author);
      await small.a.sync();
      final appended = await session.postOps(
        small.workspaceId,
        [await _op(small, author, 'one')],
      );
      await small.a.sync();
      final cursorBefore = await small.a.cursor();
      final seq = appended.single.seq;

      small.server.rollbackToSeq(seq - 1);
      small.server.injectUnchecked(
        small.workspaceId,
        await crafted(small, author),
      );
      small.server.ignoreSinceParameter = true;
      small.server.serveOrder = [seq];

      await small.a.sync();

      return (small: small, author: author, cursorBefore: cursorBefore);
    }

    /// The refusal is filed under [reason], and neither the row nor any alarm
    /// names an author.
    Future<void> expectRefusedWithoutAuthor(
      SimWorkspace small,
      int cursorBefore, {
      required SyncRejectionReason reason,
      required Set<IntegrityAlarmKind> alarmKinds,
    }) async {
      final row = (await small.a.client.quarantined()).single;
      expect(row.reason, reason.code);
      expect(row.authorMemberId, isNull);
      expect(row.authorSeq, isNull);
      final alarms = await small.a.client.integrityAlarms();
      expect(
        {for (final alarm in alarms) alarm.kind},
        {for (final kind in alarmKinds) kind.code},
      );
      expect([for (final alarm in alarms) alarm.authorMemberId],
          everyElement(isNull));
      expect(await small.a.cursor(), cursorBefore);
    }

    test('names no author for bytes from a member it does not know', () async {
      final served = await serveBelowCursor((small, _) async {
        final stranger = await AuthorFixture.create(
          seed: Uint8List.fromList(
              List<int>.generate(32, (index) => index + 31)),
        );
        stranger.nextAuthorSeq = 9;
        return _op(small, stranger, 'unknown');
      });

      await expectRefusedWithoutAuthor(
        served.small,
        served.cursorBefore,
        reason: SyncRejectionReason.staleReplayedOp,
        alarmKinds: {IntegrityAlarmKind.stalePrefixServed},
      );
    });

    test('names no author when the signature does not verify', () async {
      final served = await serveBelowCursor((small, author) async {
        author.nextAuthorSeq = 9;
        final altered = Uint8List.fromList(await _op(small, author, 'altered'));
        altered[headerLengthBytes + 8] ^= 0x01;
        return altered;
      });

      await expectRefusedWithoutAuthor(
        served.small,
        served.cursorBefore,
        reason: SyncRejectionReason.badSignature,
        alarmKinds: {
          IntegrityAlarmKind.stalePrefixServed,
          IntegrityAlarmKind.signatureInvalid,
        },
      );
    });

    test('names no author for bytes of another Workspace', () async {
      final served = await serveBelowCursor((small, author) {
        author.nextAuthorSeq = 9;
        return author.nextEnvelope(
          derivableWorkspaceIds(small.userId)
              .singleWhere((id) => id != small.workspaceId),
        );
      });

      await expectRefusedWithoutAuthor(
        served.small,
        served.cursorBefore,
        reason: SyncRejectionReason.workspaceMismatch,
        alarmKinds: {IntegrityAlarmKind.stalePrefixServed},
      );
    });

    test('names the author once the signature verifies', () async {
      final served = await serveBelowCursor((small, author) {
        author.nextAuthorSeq = 9;
        return _op(small, author, 'ahead');
      });

      final row = (await served.small.a.client.quarantined()).single;
      expect(row.reason, SyncRejectionReason.authorChainGap.code);
      expect(row.authorMemberId, served.author.memberId);
      final alarms = await served.small.a.client.integrityAlarms();
      expect({for (final alarm in alarms) alarm.kind}, {
        IntegrityAlarmKind.stalePrefixServed.code,
        IntegrityAlarmKind.authorChainGap.code,
      });
      expect([for (final alarm in alarms) alarm.authorMemberId],
          everyElement(served.author.memberId));
      expect(await served.small.a.cursor(), served.cursorBefore);
    });
  });

  // --- The log is evidence: appends never overwrite ---------------------------

  group('the received log', () {
    test('refuses a second op served under a seq it has already spent',
        () async {
      final first = await _op(workspace, peer, 'one');
      final second = await _op(workspace, peer, 'two');
      final appended = await peerSession.postOps(workspace.workspaceId, [first]);
      final spentSeq = appended.single.seq;

      // Both envelopes are chain-valid, so nothing before the append has any
      // reason to refuse the second — the transport position is the only thing
      // they contend for, and the log must keep the op it already holds there.
      workspace.server.injectUnchecked(
        workspace.workspaceId,
        second,
        atSeq: spentSeq,
      );

      await a.sync();

      expect(
        (await a.alarmsByKind()).keys,
        {IntegrityAlarmKind.authorChainSlotCollision.code},
      );
      final logged = await a.loggedOps();
      expect(
        [for (final row in logged) if (row.seq == spentSeq) row.envelope],
        [first],
        reason: 'the op already at that seq survives byte for byte',
      );
      expect(
        [
          for (final row in logged)
            if (row.authorMemberId == peer.memberId) row.authorSeq,
        ],
        isNot(contains(OpHeader.parse(splitEnvelope(second).header).authorSeq)),
        reason: 'the second claim on the slot is skipped, not logged',
      );
      expect(await _doc(a, workspace), {'step': 'one'});
    });

    test('aborts the pull on a database failure that is not a taken slot',
        () async {
      await peerSession.postOps(
        workspace.workspaceId,
        [await _op(workspace, peer, 'one')],
      );
      final cursorBefore = await a.cursor();
      // A failure the append cannot read as "this slot is taken" is not the
      // receive pipeline's to swallow: the op is still owed to the log, so the
      // pull stops with the cursor short of it and the next sync retries.
      await a.database.customStatement(
        'CREATE TRIGGER op_log_append_fails BEFORE INSERT ON op_log '
        "BEGIN SELECT RAISE(ABORT, 'op_log is unwritable'); END",
      );

      await expectLater(a.sync(), throwsA(isA<SqliteException>()));

      expect(await a.cursor(), cursorBefore,
          reason: 'the cursor never moves past an op that was not logged');
      expect(await a.alarmsByKind(), isEmpty,
          reason: 'a database failure is not an accusation against the server');

      await a.database.customStatement('DROP TRIGGER op_log_append_fails');
      await a.sync();

      expect(await _doc(a, workspace), {'step': 'one'});
      expect(await a.alarmsByKind(), isEmpty);
      expect(await a.cursor(), greaterThan(cursorBefore));
    });
  });

  // --- Own writes ------------------------------------------------------------

  group('own writes', () {
    test('a rollback below our acknowledged head wedges the outbox, visibly',
        () async {
      await a.authorLocal(workspace, 'one');
      await a.authorLocal(workspace, 'two');
      await a.sync();
      final acknowledged = await a.client.authoredEnvelopes();

      // The server forgets our last op. Whether it rolled back or this device
      // came off an older backup is not decidable here, and the response is the
      // same either way.
      final ownSeqs = [
        for (final row in await a.loggedOps())
          if (row.authorMemberId == a.identity.memberId) row.seq,
      ]..sort();
      workspace.server.rollbackToSeq(ownSeqs.last - 1);
      await a.authorLocal(workspace, 'three');

      final health = await a.sync();

      final alarms = await a.alarmsByKind();
      final rollback = alarms[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(rollback.resolvedAt, isNull);
      expect(rollback.detail, contains('restored from an older'));
      expect(rollback.authorMemberId, a.identity.memberId);
      // Nothing re-numbered, nothing dropped: re-authoring under a lower
      // position would forge this device's own chain.
      expect(await a.client.authoredEnvelopes(), containsAll(acknowledged));
      final unsent = await (a.database.select(a.database.outbox)
            ..where((row) => row.sentAt.isNull()))
          .get();
      expect(unsent.single.authorSeq, acknowledged.length + 1);
      // The wedge is surfaced, never silent — and the pull ran regardless.
      expect(health.pendingOpCount, 1);
      expect(health.clean, isFalse);
      expect(health.lastSyncedAt, isNotNull);
    });

    test('a server ahead of everything we authored still pulls', () async {
      // The other side of the verdict: the server holds a position under our key
      // that we never wrote. Same fail-closed answer, different detail — and the
      // transport log is intact, so a peer's ops in the same cycle still apply.
      final ahead = await a.identity.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: _uuid.v4(),
          authorMemberId: a.identity.memberId,
          authorKeyId: a.identity.keyId,
          authorSeq: 9,
        ),
        frameBody(Uint8List.fromList(utf8.encode('{"collection":"test"}'))),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, ahead);
      await a.sync();

      await a.authorLocal(workspace, 'mine');
      await peerSession.postOps(
        workspace.workspaceId,
        [await _op(workspace, peer, 'from the peer')],
      );

      final health = await a.sync();

      final rollback =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(rollback.detail, contains('authoring under'));
      expect(health.pendingOpCount, 1);
      expect(health.clean, isFalse);
      // A wedged outbox must never wedge the pull.
      expect(await _doc(a, workspace), {'step': 'from the peer'});
    });

    test('a substituted copy of our own op is a divergence, and ours stands',
        () async {
      await a.authorLocal(workspace, 'mine');
      await a.sync();
      final authored = await a.client.authoredEnvelopes();
      final nextAuthorSeq = authored.length + 1;

      // A different envelope at a position this device has authored but not yet
      // pulled back. The chain rules alone cannot catch it — only the retained
      // outbox can, which is what it is retained for.
      await a.authorLocal(workspace, 'local');
      final substitute = await a.identity.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: _uuid.v4(),
          authorMemberId: a.identity.memberId,
          authorKeyId: a.identity.keyId,
          authorSeq: nextAuthorSeq,
          prevAuthorHash: envelopeHash(authored.last),
        ),
        frameBody(Uint8List.fromList(utf8.encode(jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'not what we wrote'},
          },
          'hlc': [workspace.clock.nowMs, 0, a.identity.memberIdHex],
        })))),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, substitute);

      // Pull without flushing: the substitute has to be judged against the
      // outbox, which is exactly the state a flush would resolve away.
      await a.client.pull();

      expect(
        (await a.alarmsByKind()).keys,
        {IntegrityAlarmKind.ownWritesDivergence.code},
      );
      expect(
        (await a.client.quarantined()).single.reason,
        SyncRejectionReason.ownWritesDivergence.code,
      );
      // The local copy stands: what this device authored is what it reads, and
      // the substitute's payload never applied.
      expect(await _doc(a, workspace), {'step': 'local'});
    });

    test('rows signed under another device key are neither sent nor compared',
        () async {
      // A device that enrolled again under a new key holds two authors' rows in
      // one outbox: the rows the former key signed and the rows the new one
      // did. Two rules follow, and both are about the same column: a row is
      // posted only under the key that signed it, and the own-writes
      // comparison finds *this* device's row even when another key's row sits
      // at the same position.
      await a.authorLocal(workspace, 'mine');
      final mine = await a.outboxRowsOf(a.identity.memberId);
      final myAuthorSeq = mine.map((row) => row.authorSeq).reduce((a, b) => a > b ? a : b);

      // A row another device key signed, at the very position this device has
      // just used. A well-formed envelope, so a flush that picked it up would
      // post real bytes rather than fail on a codec.
      final former = await MemberIdentity.generate();
      final formerEnvelope = await former.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: _uuid.v4(),
          authorMemberId: former.memberId,
          authorKeyId: former.keyId,
          authorSeq: myAuthorSeq,
        ),
        frameBody(Uint8List.fromList(utf8.encode(jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'signed by another key'},
          },
          'hlc': [workspace.clock.nowMs, 0, former.memberIdHex],
        })))),
      );
      await a.database.into(a.database.outbox).insert(
            OutboxCompanion.insert(
              workspaceId: a.client.workspaceId,
              opId: 'another-keys-row',
              authorSeq: myAuthorSeq,
              envelope: formerEnvelope,
              capturedAt: DateTime.utc(2026, 8, 1),
              authorMemberId: Value(former.memberId),
            ),
          );

      await a.sync();

      // The other key's row was not posted...
      final formerRow = await (a.database.select(a.database.outbox)
            ..where((row) => row.opId.equals('another-keys-row')))
          .getSingle();
      expect(formerRow.sentAt, isNull);
      // ...and this device's own row was.
      final sent = await (a.database.select(a.database.outbox)
            ..where((row) =>
                row.workspaceId.equals(a.client.workspaceId) &
                row.authorMemberId.equals(a.identity.memberId) &
                row.sentAt.isNotNull()))
          .get();
      expect(sent, hasLength(mine.length));

      // The echo of this device's own op was compared against this device's own
      // row and found equal. A second row at the same position must not turn
      // that comparison into a divergence.
      expect(await a.alarmsByKind(), isEmpty);
      expect(await a.client.quarantined(), isEmpty);

      // And this device's own history is this device's own: the other key's
      // envelope is not part of it.
      final authored = await a.client.authoredEnvelopes();
      expect(authored, hasLength(mine.length));
    });

    test('a former key\'s unsent row does not hold a keep-ours settlement '
        'open', () async {
      // A device that enrolled again under a new key holds the former key's
      // rows in the same outbox, and they stay unsent for good: they are
      // another Member's positions and this key cannot post them.
      //
      // The keep-ours settlement asks whether every row from the agreed
      // position onwards has been acknowledged, and it must ask about *this*
      // Member's rows only. A row that can never be sent is a row that is
      // never acknowledged, and counting it would leave the accusation decided
      // and unresolved for ever.
      await a.authorLocal(workspace, 'one');
      await a.authorLocal(workspace, 'two');
      await a.sync();
      final ownSeqs = [
        for (final row in await a.loggedOps())
          if (row.authorMemberId == a.identity.memberId) row.seq,
      ]..sort();
      // The server forgets this device's last write: the rollback the User
      // answers by keeping its own work.
      workspace.server.rollbackToSeq(ownSeqs.last - 1);
      await a.authorLocal(workspace, 'three');
      await a.sync();
      final rollback =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(rollback.repostFromAuthorSeq, isNotNull);
      final from = rollback.repostFromAuthorSeq!;

      // The former key's row, above the agreed position.
      final former = await MemberIdentity.generate();
      final formerEnvelope = await former.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: _uuid.v4(),
          authorMemberId: former.memberId,
          authorKeyId: former.keyId,
          authorSeq: from + 50,
        ),
        frameBody(Uint8List.fromList(utf8.encode(jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'signed by another key'},
          },
          'hlc': [workspace.clock.nowMs, 0, former.memberIdHex],
        })))),
      );
      await a.database.into(a.database.outbox).insert(
            OutboxCompanion.insert(
              workspaceId: a.client.workspaceId,
              opId: 'former-keys-row',
              authorSeq: from + 50,
              envelope: formerEnvelope,
              capturedAt: DateTime.utc(2026, 8, 1),
              authorMemberId: Value(former.memberId),
            ),
          );

      await a.client.resolveAlarm(rollback.id, AlarmResolution.keptOurs);
      await a.sync();

      // This Member's own writes from the agreed position onwards have been
      // acknowledged, so the accusation is settled.
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(settled.resolution, AlarmResolution.keptOurs.code);
      expect(settled.resolvedAt, isNotNull);

      // And the former key's row is still unsent, as it must be: it is that
      // Member's history, and this key cannot post it.
      final formerRow = await (a.database.select(a.database.outbox)
            ..where((row) => row.opId.equals('former-keys-row')))
          .getSingle();
      expect(formerRow.sentAt, isNull);
    });

    test('an unsent write is authored again under the new key at its original '
        'clocks', () async {
      await a.authorLocal(workspace, 'mine');
      final authored = await a.client.authoredEnvelopes();
      final original =
          OpPayload.decode(parseBody(splitEnvelope(authored.last).body));

      final second = await a.clientUnderNewKey();
      expect(await second.carryOverWritesOfFormerKeys(), 1);

      final rows = await a.outboxRowsOf(second.identity.memberId);
      expect(rows, hasLength(1));
      final parts = splitEnvelope(rows.single.envelope);
      expect(
        OpHeader.parse(parts.header).opClass,
        opClassCompaction,
        reason: 'only a class-4 op carries a clock per field, and the write is '
            're-asserted at the clocks it was made at',
      );
      final carried = OpPayload.decode(parseBody(parts.body));
      expect(carried.collection, original.collection);
      expect(carried.entityId, original.entityId);
      expect(carried.fields['step']!.value, original.fields['step']!.value);
      expect(
        carried.fields['step']!.hlc,
        original.clockFor('step'),
        reason: 'the write is re-asserted at its own clock, so it is the same '
            'write rather than a new one',
      );
      expect(
        carried.hlc.memberIdHex,
        second.identity.memberIdHex,
        reason: 'the op-level clock is this key\'s own: the reducer checks it '
            'against the header\'s author',
      );
    });

    test('a tombstone is carried over at its original clock', () async {
      await a.client.capture(
        collection: _harnessCollection,
        entityId: _docId(workspace),
        tombstone: true,
      );
      final authored = await a.client.authoredEnvelopes();
      final original =
          OpPayload.decode(parseBody(splitEnvelope(authored.last).body));

      final second = await a.clientUnderNewKey();
      expect(await second.carryOverWritesOfFormerKeys(), 1);

      final rows = await a.outboxRowsOf(second.identity.memberId);
      final carried = OpPayload.decode(parseBody(splitEnvelope(rows.single.envelope).body));
      expect(carried.tombstone, isTrue);
      expect(
        carried.tombstoneHlc,
        original.effectiveTombstoneHlc,
        reason: 'a deletion is re-asserted at the clock it was made at, or it '
            'is a second deletion',
      );
    });

    test('carrying over twice authors nothing the second time', () async {
      await a.authorLocal(workspace, 'mine');
      final second = await a.clientUnderNewKey();
      expect(await second.carryOverWritesOfFormerKeys(), 1);
      expect(await second.carryOverWritesOfFormerKeys(), 0);
      expect(await a.outboxRowsOf(second.identity.memberId), hasLength(1));
    });

    test('an unsent control op is kept and not sent again', () async {
      // A control op signed under the former key is that key's authority
      // record. Re-signing it under a new key would be a second authority for
      // the same act, so it is kept as history and not sent again.
      final former = await MemberIdentity.generate();
      final control = await former.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassControl,
          opId: _uuid.v4(),
          authorMemberId: former.memberId,
          authorKeyId: former.keyId,
          authorSeq: 1,
        ),
        frameBody(Uint8List.fromList(utf8.encode('{"control_type":"x"}'))),
      );
      await a.database.into(a.database.outbox).insert(
            OutboxCompanion.insert(
              workspaceId: a.client.workspaceId,
              opId: 'former-control-op',
              authorSeq: 1,
              envelope: control,
              capturedAt: DateTime.utc(2026, 8, 1),
              authorMemberId: Value(former.memberId),
            ),
          );

      final second = await a.clientUnderNewKey();
      // The count is every former key's row this call dealt with, not only the
      // writes it authored again: a control op is dealt with by being stamped,
      // and a device whose former key left only control ops still has an alarm
      // to settle — which the flush this count asks for is what settles.
      expect(await second.carryOverWritesOfFormerKeys(), 1);

      final kept = await (a.database.select(a.database.outbox)
            ..where((row) => row.opId.equals('former-control-op')))
          .getSingle();
      expect(kept.sentAt, isNull, reason: 'it is kept, not sent');
      expect(kept.carriedOverAt, isNotNull, reason: 'and it is not owed');
      expect(
        await a.outboxRowsOf(second.identity.memberId),
        isEmpty,
        reason: 'nothing was authored again',
      );
    });

    test('pending counts a former key\'s unsent write until it is carried over',
        () async {
      await a.authorLocal(workspace, 'mine');
      final second = await a.clientUnderNewKey();

      expect(
        (await second.health()).pendingOpCount,
        1,
        reason: 'the former key\'s write is owed, and it cannot be sent under '
            'the new key',
      );

      expect(await second.carryOverWritesOfFormerKeys(), 1);

      // The former key's row is stamped and no longer owed: the write has been
      // authored again under the new key, and that new write is the pending
      // one now.
      final former = await a.unsentOutboxRowsOf(a.identity.memberId);
      expect(former.single.carriedOverAt, isNotNull);
      expect((await second.health()).pendingOpCount, 1);

      // With the new key's own write sent, nothing is pending.
      await (a.database.update(a.database.outbox)
            ..where((row) =>
                row.authorMemberId.equals(second.identity.memberId)))
          .write(OutboxCompanion(sentAt: Value(DateTime.utc(2026, 8, 2))));
      expect((await second.health()).pendingOpCount, 0);
    });

    test('a tampered copy of our own op fails on the signature first', () async {
      // Pins the receive order: the signature is checked before anything is
      // compared, so tampering never even reaches the own-writes check.
      await a.authorLocal(workspace, 'mine');
      await a.sync();
      final authored = await a.client.authoredEnvelopes();
      final tampered = Uint8List.fromList(authored.last);
      tampered[headerLengthBytes + 8] ^= 0x01;
      workspace.server.injectUnchecked(workspace.workspaceId, tampered);

      await a.sync();

      expect(
        (await a.alarmsByKind()).keys,
        {IntegrityAlarmKind.signatureInvalid.code},
        reason: 'signature failure is an alarm, never a skipped row',
      );
      expect(
        (await a.client.quarantined()).single.reason,
        SyncRejectionReason.badSignature.code,
      );
    });
  });

  // --- Resolutions: the user answers an alarm -------------------------------

  group('resolutions', () {
    /// The device's own op, tampered with, refused by the fail-closed rule.
    ///
    /// The signature covers `header || body`, so the receive path refuses it
    /// outright — an accusation raised against a forgery, and the refusal it is
    /// filed under. The bytes are returned so a test can say they are still the
    /// bytes.
    Future<
        ({
          IntegrityAlarmRow alarm,
          QuarantineRow row,
          Uint8List tampered,
          List<Uint8List> authored,
        })> plantTamperedEnvelope() async {
      await a.authorLocal(workspace, 'mine');
      await a.sync();
      final authored = await a.client.authoredEnvelopes();
      final tampered = Uint8List.fromList(authored.last);
      tampered[headerLengthBytes + 8] ^= 0x01;
      workspace.server.injectUnchecked(workspace.workspaceId, tampered);
      await a.sync();
      final alarm =
          (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!;
      final row = (await a.client.quarantined()).single;
      return (alarm: alarm, row: row, tampered: tampered, authored: authored);
    }

    test('rejecting a refused change for good settles the alarm and keeps the bytes',
        () async {
      final planted = await plantTamperedEnvelope();
      expect(planted.alarm.resolution, isNull);
      expect(planted.alarm.resolvedAt, isNull);

      await a.client.resolveAlarm(
        planted.alarm.id,
        AlarmResolution.rejectedPermanently,
      );

      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!;
      expect(settled.resolution, AlarmResolution.rejectedPermanently.code);
      expect(settled.resolutionDecidedAt, isNotNull);
      expect(settled.resolvedAt, isNotNull);

      // Nothing is deleted, and the bytes are the evidence they always were.
      final rows = await a.client.quarantined();
      expect(rows.length, 1);
      expect(rows.single.id, planted.row.id);
      expect(sameBytes(rows.single.envelope, planted.tampered), isTrue);
      expect(rows.single.releasedAt, isNull);
      // The decision is recorded on the refused change too: that row is the
      // durable history, and the alarm only says what the answer is now.
      expect(rows.single.resolution, AlarmResolution.rejectedPermanently.code);
      expect(rows.single.resolutionDecidedAt, isNotNull);

      final health = await a.client.health();
      expect(health.clean, isTrue);
      expect(health.hasSomethingToReport, isFalse);
      expect(health.actionableAlarmCount, 0);
      expect(health.unresolvedAlarmCount, 0);
      expect(health.reportableQuarantineCount, 0);
    });

    test('a re-serve of the same bytes raises nothing again', () async {
      final planted = await plantTamperedEnvelope();
      await a.client.resolveAlarm(
        planted.alarm.id,
        AlarmResolution.rejectedPermanently,
      );

      await a.client.resetCursorForReplay();
      await a.sync();

      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!;
      expect(after.resolvedAt, isNotNull);
      expect(after.resolution, AlarmResolution.rejectedPermanently.code);
      expect(
        (await a.client.quarantined()).length,
        1,
        reason: 'the same bytes are still one refusal, not two',
      );
    });

    test('a second, different forgery stands the accusation again', () async {
      final planted = await plantTamperedEnvelope();
      await a.client.resolveAlarm(
        planted.alarm.id,
        AlarmResolution.rejectedPermanently,
      );

      // A different forgery of the same op: a new accusation, not the old one.
      final second = Uint8List.fromList(planted.authored.last);
      second[headerLengthBytes + 8] ^= 0x02;
      workspace.server.injectUnchecked(workspace.workspaceId, second);
      await a.sync();

      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!;
      expect(after.resolvedAt, isNull);
      expect(after.resolution, isNull);
      expect(after.resolutionDecidedAt, isNull);

      // The settled refusal stays settled; the new one is a new question.
      final rows = await a.client.quarantined();
      expect(rows.length, 2);
      expect(
        rows
            .where((row) =>
                row.resolution == AlarmResolution.rejectedPermanently.code)
            .length,
        1,
      );
      expect(rows.where((row) => row.resolution == null).length, 1);
    });

    test('a refusal that arrives while the answer is recorded does not close '
        'the accusation', () async {
      final planted = await plantTamperedEnvelope();
      final alarm = planted.alarm;

      // Another forgery arrives while the answer is being recorded: a new
      // refusal, and the accusation stands again.
      final second = Uint8List.fromList(planted.authored.last);
      second[headerLengthBytes + 8] ^= 0x02;
      seams.arrival.arrival = (executor) async {
        final store = SyncDatabase(executor);
        await store.into(store.quarantinedOps).insert(
              QuarantinedOpsCompanion.insert(
                workspaceId: workspace.workspaceId,
                reason: SyncRejectionReason.badSignature.code,
                detail: 'another forgery, arriving while the answer is recorded',
                envelope: second,
                detectedAt: DateTime.utc(2026, 1, 1),
                authorMemberId: Value(alarm.authorMemberId),
              ),
            );
        // The re-raise a receive would have made: the accusation grows, and
        // the answer the User gave was about the smaller one.
        await (store.update(store.integrityAlarms)
              ..where((row) => row.id.equals(alarm.id)))
            .write(IntegrityAlarmsCompanion(
          occurrenceCount: Value(alarm.occurrenceCount + 1),
          resolvedAt: const Value(null),
          resolution: const Value(null),
          resolutionDecidedAt: const Value(null),
        ));
      };

      await a.client.resolveAlarm(
        alarm.id,
        AlarmResolution.rejectedPermanently,
      );

      // The accusation stands: the refusal that arrived was never shown to
      // the User, so their answer cannot close it.
      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!;
      expect(after.resolvedAt, isNull);
      expect(after.resolution, isNull);
      expect(after.resolutionDecidedAt, isNull);
      expect(after.occurrenceCount, alarm.occurrenceCount + 1);
      final health = await a.client.health();
      expect(
        health.unresolvedAlarmCount,
        1,
        reason: 'the accusation still stands',
      );
      expect(
        health.reportableQuarantineCount,
        1,
        reason: 'the refusal that arrived is still to be answered',
      );

      // The refusal that arrived is the open question; the one the User
      // answered keeps the answer.
      final rows = await a.client.quarantined();
      expect(rows.length, 2);
      expect(
        rows.where((row) => row.resolution == null).length,
        1,
        reason: 'the refusal that arrived is undecided',
      );
    });

    test('rejecting a fork for good settles it and the gap it held open',
        () async {
      // The forged-claimant scenario: two envelopes claim the peer's position
      // 5, the forgery is quarantined first, and the genuine continuation is
      // released when its predecessor lands. The forgery is what is left.
      final first = await _op(workspace, peer, 'one');
      await peerSession.postOps(workspace.workspaceId, [first]);
      await a.sync();

      final genuineSecond = await _op(workspace, peer, 'two');
      final genuineThird = await _op(workspace, peer, 'three');

      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 2;
      peer.lastEnvelopeHash =
          Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x7f));
      final forgedThird = await _op(workspace, peer, 'forged');

      workspace.server.injectUnchecked(workspace.workspaceId, forgedThird);
      await a.sync();
      workspace.server.injectUnchecked(workspace.workspaceId, genuineThird);
      await a.sync();
      workspace.server.injectUnchecked(workspace.workspaceId, genuineSecond);
      await a.sync();

      final forgedRow = (await a.client.quarantined())
          .singleWhere((row) => sameBytes(row.envelope, forgedThird));
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);
      expect(
        (await a.client.health()).degraded,
        isTrue,
        reason: 'the gap the forgery holds open is actionable',
      );

      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);

      final alarms = await a.alarmsByKind();
      final settledFork = alarms[IntegrityAlarmKind.authorChainFork.code]!;
      expect(settledFork.resolution, AlarmResolution.rejectedPermanently.code);
      expect(settledFork.resolvedAt, isNotNull);
      // The gap alarm stood because the forged row was still waiting; with the
      // row answered there is nothing left to wait for.
      final settledGap = alarms[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settledGap.resolution, AlarmResolution.rejectedPermanently.code);
      expect(settledGap.resolvedAt, isNotNull);

      // The forgery is still there, still refused, and now answered.
      final rows = await a.client.quarantined();
      final settled = rows.singleWhere((row) => sameBytes(row.envelope, forgedThird));
      expect(settled.id, forgedRow.id);
      expect(settled.releasedAt, isNull);
      expect(settled.resolution, AlarmResolution.rejectedPermanently.code);
      expect(
        (await a.client.health()).degraded,
        isFalse,
        reason: 'nothing actionable is left standing',
      );
    });

    /// The fork-at-the-head recipe: the release scan proves a mismatch at
    /// head + 1, and the head does not move.
    ///
    /// The peer's head is at 3. A claimant at 5 arrives before its predecessor
    /// at 4, so it is held as a gap; the predecessor lands, the head moves to
    /// 4, and the scan finds that the claimant does not chain to it — a fork
    /// raised at head + 1, with the head left where it was.
    ///
    /// With [alsoHeld], a further claimant is held above the named one: a gap
    /// of its own, which the fork's answer is not about.
    Future<Uint8List> forkAtTheHead({
      bool alsoHeld = false,
      bool samePosition = false,
    }) async {
      final first = await _op(workspace, peer, 'one');
      await peerSession.postOps(workspace.workspaceId, [first]);
      await a.sync();

      // A claimant two positions above the head, chained to a hash that will
      // never be the head's.
      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 2;
      peer.lastEnvelopeHash =
          Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x7f));
      final claimant = await _op(workspace, peer, 'forged');
      workspace.server.injectUnchecked(workspace.workspaceId, claimant);
      await a.sync();

      if (alsoHeld) {
        peer.nextAuthorSeq = firstPeerContentAuthorSeq + (samePosition ? 2 : 3);
        peer.lastEnvelopeHash =
            Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x7e));
        final further = await _op(workspace, peer, 'also forged');
        workspace.server.injectUnchecked(workspace.workspaceId, further);
        await a.sync();
      }

      // The predecessor lands, chained to the head as it stands.
      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 1;
      peer.lastEnvelopeHash = envelopeHash(first);
      final predecessor = await _op(workspace, peer, 'two');
      workspace.server.injectUnchecked(workspace.workspaceId, predecessor);
      await a.sync();

      return claimant;
    }

    test('a fork at the head names the claimant it could not release',
        () async {
      final claimant = await forkAtTheHead();

      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);
      final row = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, claimant));
      expect(
        fork.quarantineOpRowId,
        row.id,
        reason: 'the accusation names the claimant it could not release',
      );
      expect(
        row.authorSeq,
        firstPeerContentAuthorSeq + 2,
        reason: 'and the claimant is one position above the head',
      );

      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);

      // The claimant is answered, so the gap it held open is answered too.
      final answered = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, claimant));
      expect(answered.resolution, AlarmResolution.rejectedPermanently.code);
      expect(answered.resolutionDecidedAt, isNotNull);

      final alarms = await a.alarmsByKind();
      final settledFork = alarms[IntegrityAlarmKind.authorChainFork.code]!;
      expect(settledFork.resolution, AlarmResolution.rejectedPermanently.code);
      expect(settledFork.resolvedAt, isNotNull);
      final settledGap = alarms[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settledGap.resolution, AlarmResolution.rejectedPermanently.code);
      expect(settledGap.resolvedAt, isNotNull);
      expect((await a.client.health()).clean, isTrue);
    });

    test('rejecting a fork answers both mismatching claimants at the head',
        () async {
      await forkAtTheHead(alsoHeld: true, samePosition: true);
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      final claimants = (await a.client.quarantined())
          .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 2)
          .toList();
      expect(claimants, hasLength(2));
      expect(fork.occurrenceCount, greaterThanOrEqualTo(2));

      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);

      final answered = (await a.client.quarantined())
          .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 2)
          .toList();
      // Both original claimants are still there, and both are answered.
      expect(
        answered.map((row) => row.id).toSet(),
        claimants.map((row) => row.id).toSet(),
        reason: 'neither claimant was deleted',
      );
      expect(answered.every((row) =>
          row.resolution == AlarmResolution.rejectedPermanently.code), isTrue,
          reason: 'both claimants were proven incompatible with the head');
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNotNull);
      expect((await a.client.health()).actionableAlarmCount, 0);
    });

    test('a second fork from the same device can be answered', () async {
      await forkAtTheHead();
      final firstFork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      await a.client
          .resolveAlarm(firstFork.id, AlarmResolution.rejectedPermanently);

      // The device's real change at the next position lands.
      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 2;
      peer.lastEnvelopeHash = envelopeHash(
        (await a.loggedOps())
            .singleWhere(
                (row) => row.authorSeq == firstPeerContentAuthorSeq + 1)
            .envelope,
      );
      final three = await _op(workspace, peer, 'three');
      workspace.server.injectUnchecked(workspace.workspaceId, three);
      await a.sync();

      // A second conflicting change, met the same way as the first.
      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 4;
      peer.lastEnvelopeHash =
          Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x7d));
      final second = await _op(workspace, peer, 'forged again');
      workspace.server.injectUnchecked(workspace.workspaceId, second);
      await a.sync();
      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 3;
      peer.lastEnvelopeHash = envelopeHash(three);
      final four = await _op(workspace, peer, 'four');
      workspace.server.injectUnchecked(workspace.workspaceId, four);
      await a.sync();

      final row = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, second));
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);
      expect(fork.quarantineOpRowId, row.id);

      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);

      final answered = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, second));
      expect(answered.resolution, AlarmResolution.rejectedPermanently.code);
      final alarms = await a.alarmsByKind();
      expect(
        alarms[IntegrityAlarmKind.authorChainFork.code]!.resolvedAt,
        isNotNull,
      );
      expect(
        alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
        isNotNull,
      );
    });

    test('a gap answer leaves a change that does not follow the log undecided',
        () async {
      final first = await _op(workspace, peer, 'one');
      await peerSession.postOps(workspace.workspaceId, [first]);
      await a.sync();

      final two = await _op(workspace, peer, 'two'); // delivered below
      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 2;
      peer.lastEnvelopeHash =
          Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x7f));
      final three = await _op(workspace, peer, 'three');
      final four = await _op(workspace, peer, 'four');
      for (final envelope in [three, four, two]) {
        workspace.server.injectUnchecked(workspace.workspaceId, envelope);
        await a.sync();
      }

      final logged = (await a.loggedOps()).length;
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;

      for (var answer = 0; answer < 2; answer++) {
        await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

        expect(
          await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
          isEmpty,
        );
        expect(await a.loggedOps(), hasLength(logged));
        expect(await _doc(a, workspace), {'step': 'two'});
        final rows = await a.client.quarantined();
        for (final envelope in [three, four]) {
          final row =
              rows.singleWhere((r) => sameBytes(r.envelope, envelope));
          expect(row.releasedAt, isNull);
          expect(row.resolution, isNull);
        }
        final alarms = await a.alarmsByKind();
        expect(
          alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
          isNull,
        );
        expect(
          alarms[IntegrityAlarmKind.authorChainFork.code]!.resolvedAt,
          isNull,
        );
      }

      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);
      final standing =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(standing.id, AlarmResolution.tookUpstream);

      final hole = (await a.client
              .acceptedChainHoles(authorMemberId: peer.memberId))
          .single;
      expect(hole.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 2);
      expect(hole.lastMissingAuthorSeq, firstPeerContentAuthorSeq + 2);
      expect(
        (await a.loggedOps())
            .singleWhere(
                (row) => row.authorSeq == firstPeerContentAuthorSeq + 3)
            .appliedAt,
        isNotNull,
      );
      expect(await _doc(a, workspace), {'step': 'four'});
      expect((await a.client.health()).clean, isTrue);
    });

    test('a gap answer does not merge a lone change that does not follow the log',
        () async {
      final claimant = await forkAtTheHead();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;

      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        isEmpty,
      );
      expect(await _doc(a, workspace), {'step': 'two'});
      final row = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, claimant));
      expect(row.releasedAt, isNull);
      expect(row.resolution, isNull);
      final alarms = await a.alarmsByKind();
      expect(
        alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
        isNull,
      );
      expect(
        alarms[IntegrityAlarmKind.authorChainFork.code]!.resolvedAt,
        isNull,
      );
    });

    test('rejecting a fork leaves an unrelated future gap undecided', () async {
      final claimant = await forkAtTheHead(alsoHeld: true);

      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);

      // The claimant the accusation named is answered ...
      final answered = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, claimant));
      expect(answered.resolution, AlarmResolution.rejectedPermanently.code);

      // ... and the gap above it is not: the answer was about the claimant,
      // and the gap it holds open is a question of its own.
      final further = (await a.client.quarantined())
          .singleWhere((r) => r.authorSeq == firstPeerContentAuthorSeq + 3);
      expect(further.resolution, isNull);
      expect(further.releasedAt, isNull);

      final alarms = await a.alarmsByKind();
      expect(alarms[IntegrityAlarmKind.authorChainFork.code]!.resolvedAt,
          isNotNull);
      final gap = alarms[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNull);
      expect(gap.resolution, isNull);
      expect((await a.client.health()).actionableAlarmCount, 1);
    });

    /// Two signed changes of the peer at one position, both chaining to the
    /// predecessor that then lands: one is released into the log and the other
    /// is held and accused. The held one carries the later clock, so merging it
    /// would show in the document. Returns it.
    Future<Uint8List> contestedAfterRelease() async {
      final first = await _op(workspace, peer, 'one');
      await peerSession.postOps(workspace.workspaceId, [first]);
      await a.sync();

      final withheld = await _op(workspace, peer, 'two');
      final accepted = await _op(workspace, peer, 'three', advance: false);
      final contesting =
          await _op(workspace, peer, 'three as well', advance: false);
      for (final op in [accepted, contesting, withheld]) {
        workspace.server.injectUnchecked(workspace.workspaceId, op);
        await a.sync();
      }
      return contesting;
    }

    Future<void> answerTheGap() async {
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
    }

    test('taking upstream does not merge a change that contests a logged one',
        () async {
      final contesting = await contestedAfterRelease();

      await answerTheGap();

      expect(await _doc(a, workspace), {'step': 'three'});
      expect(
        (await a.loggedOps())
            .where((row) => sameBytes(row.envelope, contesting)),
        isEmpty,
      );
      final row = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, contesting));
      expect(row.releasedAt, isNull);
      expect(row.resolution, isNull);
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);
      expect(fork.quarantineOpRowId, row.id);
    });

    test('taking upstream merges neither of two changes the scan refused',
        () async {
      await forkAtTheHead(alsoHeld: true, samePosition: true);

      await answerTheGap();

      final rows = (await a.client.quarantined())
          .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 2)
          .toList();
      expect(rows, hasLength(2));
      for (final row in rows) {
        expect(row.releasedAt, isNull);
        expect(row.resolution, isNull);
      }
      expect(
        (await a.loggedOps())
            .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 2),
        isEmpty,
      );
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!
            .resolvedAt,
        isNull,
      );
    });

    test('a held copy that does not verify contests nothing', () async {
      final contesting = await contestedAfterRelease();
      final held = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, contesting));
      final tampered = Uint8List.fromList(contesting);
      tampered[headerLengthBytes + 8] ^= 0x01;
      await a.syncStore.into(a.syncStore.quarantinedOps).insert(
            held
                .toCompanion(false)
                .copyWith(id: const Value.absent(), envelope: Value(tampered)),
          );

      // The copy cannot be applied, and that is a failure to report, not a
      // change held because it contests another.
      await expectLater(answerTheGap(), throwsStateError);

      final rows = await a.client.quarantined();
      final copy = rows.singleWhere((r) => sameBytes(r.envelope, tampered));
      expect(copy.releasedAt, isNull);
      expect(copy.resolution, isNull);
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.quarantineOpRowId, held.id);
    });

    test('rejecting the fork after taking upstream closes both alarms',
        () async {
      await contestedAfterRelease();
      await answerTheGap();

      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);

      final alarms = await a.alarmsByKind();
      expect(alarms[IntegrityAlarmKind.authorChainFork.code]!.resolvedAt,
          isNotNull);
      expect(alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
          isNotNull);
      expect(await _doc(a, workspace), {'step': 'three'});
    });

    test('keeping ours on a divergence settles the other copy', () async {
      await a.authorLocal(workspace, 'mine');
      await a.sync();
      final authored = await a.client.authoredEnvelopes();
      final nextAuthorSeq = authored.length + 1;

      // A different envelope at a position this device has authored but not yet
      // pulled back — the copy that lost, and the one our answer is about.
      await a.authorLocal(workspace, 'local');
      final substitute = await a.identity.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: _uuid.v4(),
          authorMemberId: a.identity.memberId,
          authorKeyId: a.identity.keyId,
          authorSeq: nextAuthorSeq,
          prevAuthorHash: envelopeHash(authored.last),
        ),
        frameBody(Uint8List.fromList(utf8.encode(jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'not what we wrote'},
          },
          'hlc': [workspace.clock.nowMs, 0, a.identity.memberIdHex],
        })))),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, substitute);
      await a.client.pull();

      final divergence =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesDivergence.code]!;
      final row = (await a.client.quarantined()).single;
      expect(row.reason, SyncRejectionReason.ownWritesDivergence.code);

      await a.client.resolveAlarm(divergence.id, AlarmResolution.keptOurs);

      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesDivergence.code]!;
      expect(settled.resolution, AlarmResolution.keptOurs.code);
      expect(settled.resolutionDecidedAt, isNotNull);
      expect(settled.resolvedAt, isNotNull);
      expect(
        (await a.client.quarantined()).single.resolution,
        AlarmResolution.keptOurs.code,
      );
      // Ours is what stands, and it stood all along.
      expect(await _doc(a, workspace), {'step': 'local'});
    });

    test('a refusal with no alarm of its own is answered on the row',
        () async {
      final future = workspace.clock.nowMs + 3600000;
      final refused = await peer.nextEnvelope(
        workspace.workspaceId,
        payloadJson: jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'from the future'},
          },
          'hlc': [future, 0, memberIdToHex(peer.memberId)],
        }),
      );
      final honest = await _op(workspace, peer, 'honest');
      await peerSession.postOps(workspace.workspaceId, [refused, honest]);

      await a.sync();

      final row = (await a.client.quarantined()).single;
      expect(row.reason, SyncRejectionReason.hlcInTheFuture.code);
      expect(row.resolution, isNull);
      expect((await a.client.health()).reportableQuarantineCount, 1);

      await a.client.resolveRefusedItem(
        row.id,
        AlarmResolution.rejectedPermanently,
      );

      final settled = (await a.client.quarantined()).single;
      expect(settled.resolution, AlarmResolution.rejectedPermanently.code);
      expect(settled.resolutionDecidedAt, isNotNull);
      expect(sameBytes(settled.envelope, refused), isTrue);
      expect(settled.releasedAt, isNull);
      expect((await a.client.health()).reportableQuarantineCount, 0);
      // A decision the refusal does not offer is refused.
      await expectLater(
        a.client.resolveRefusedItem(row.id, AlarmResolution.keptOurs),
        throwsA(isA<StateError>()),
      );
    });

    test('a refusal that escalates to an alarm is answered on the alarm, not '
        'on the row', () async {
      await plantTamperedEnvelope();
      final row = (await a.client.quarantined()).single;

      // The decision is one the row could otherwise take: only the alarm guard
      // stands in the way.
      await expectLater(
        a.client.resolveRefusedItem(row.id, AlarmResolution.rejectedPermanently),
        throwsA(isA<StateError>()),
      );

      expect((await a.client.quarantined()).single.resolution, isNull);
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!
            .resolvedAt,
        isNull,
      );
    });

    test('an answer about an accusation raised again since is refused',
        () async {
      final planted = await plantTamperedEnvelope();

      await expectLater(
        a.client.resolveAlarm(
          planted.alarm.id,
          AlarmResolution.rejectedPermanently,
          expectedOccurrenceCount: planted.alarm.occurrenceCount + 1,
        ),
        throwsA(isA<StateError>()),
      );

      final alarm =
          (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!;
      expect(alarm.resolution, isNull);
      expect((await a.client.quarantined()).single.resolution, isNull);
    });

    test('a resolution the kind does not offer is refused outright', () async {
      final planted = await plantTamperedEnvelope();

      await expectLater(
        a.client.resolveAlarm(planted.alarm.id, AlarmResolution.keptOurs),
        throwsA(isA<StateError>()),
      );

      // Nothing was written.
      final alarm =
          (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!;
      expect(alarm.resolution, isNull);
      expect(alarm.resolutionDecidedAt, isNull);
      expect(alarm.resolvedAt, isNull);
      expect((await a.client.quarantined()).single.resolution, isNull);
    });

    test("another Workspace's alarm is not this client's to answer", () async {
      final planted = await plantTamperedEnvelope();
      final preferences = await a.preferencesClient;

      await expectLater(
        preferences.resolveAlarm(
          planted.alarm.id,
          AlarmResolution.rejectedPermanently,
        ),
        throwsA(isA<StateError>()),
      );
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.signatureInvalid.code]!
            .resolution,
        isNull,
      );
    });

    // --- Taking upstream: the User breaks the fail-closed rule on purpose ---

    /// The withheld-change recipe: the peer's second content op never arrives,
    /// so its third lands beyond the verified head and is held.
    ///
    /// Returns the transport seq of each of the three ops, in order.
    Future<List<int>> withholdTheMiddleChange() async {
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final third = await _op(workspace, peer, 'three');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();
      return [for (final op in appended) op.seq];
    }

    /// A second, different signed change for the position of the change held
    /// behind [withholdTheMiddleChange], naming the same predecessor. It
    /// carries the later clock, so merging it would show in the document.
    Future<Uint8List> contestingTheHeldChange() async {
      final held = (await a.client.quarantined()).single;
      peer.lastEnvelopeHash =
          OpHeader.parse(splitEnvelope(held.envelope).header).prevAuthorHash;
      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 2;
      return _op(workspace, peer, 'three as well', advance: false);
    }

    Future<void> expectHeldAndAccused(Uint8List contesting) async {
      expect(await _doc(a, workspace), {'step': 'three'});
      final logged = (await a.loggedOps())
          .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 2);
      expect(logged, hasLength(1));
      expect(sameBytes(logged.single.envelope, contesting), isFalse);
      final row = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, contesting));
      expect(row.releasedAt, isNull);
      expect(row.resolution, isNull);
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code];
      expect(fork, isNotNull);
      expect(fork!.resolvedAt, isNull);
      expect(fork.quarantineOpRowId, row.id);
    }

    Future<void> within30Seconds(Future<void> future) =>
        future.timeout(const Duration(seconds: 30));

    test('a contesting change judged before the hole and filed after the answer '
        'is accused', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final contesting = await contestingTheHeldChange();

      final gate = Completer<void>();
      seams.verdict.hold = gate;
      workspace.server.injectUnchecked(workspace.workspaceId, contesting);
      final pull = a.sync();
      await within30Seconds(seams.verdict.reached.future);

      await within30Seconds(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
      );
      gate.complete();
      await within30Seconds(pull);

      await expectHeldAndAccused(contesting);
    });

    test('a contesting change that arrives between the hole and the release is '
        'held and accused', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final contesting = await contestingTheHeldChange();

      // The second question of the decision's scans is the one asked after the
      // hole is written and before the change behind it is released.
      final gate = Completer<void>();
      seams.chainScan.occurrence = 2;
      seams.chainScan.hold = gate;
      final decision =
          a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await within30Seconds(seams.chainScan.reached.future);
      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        hasLength(1),
      );

      workspace.server.injectUnchecked(workspace.workspaceId, contesting);
      await within30Seconds(a.sync());
      gate.complete();
      await within30Seconds(decision);

      await expectHeldAndAccused(contesting);
    });

    test('a contesting change checked while the accepted one is released is '
        'held and accused', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final contesting = await contestingTheHeldChange();

      final scanGate = Completer<void>();
      seams.chainScan.occurrence = 2;
      seams.chainScan.hold = scanGate;
      final decision =
          a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await within30Seconds(seams.chainScan.reached.future);

      final rowGate = Completer<void>();
      seams.definingRow.hold = rowGate;
      workspace.server.injectUnchecked(workspace.workspaceId, contesting);
      final pull = a.sync();
      await within30Seconds(seams.definingRow.reached.future);

      scanGate.complete();
      await within30Seconds(decision);
      rowGate.complete();
      await within30Seconds(pull);

      await expectHeldAndAccused(contesting);
    });

    test('a contesting change filed just before the held changes are applied is '
        'held and accused', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final contesting = await contestingTheHeldChange();

      final gate = Completer<void>();
      seams.verdict.hold = gate;
      workspace.server.injectUnchecked(workspace.workspaceId, contesting);
      final pull = a.sync();
      await within30Seconds(seams.verdict.reached.future);

      seams.beforeReleasedRowsStamp = () async {
        gate.complete();
        Future<bool> filed() async => (await a.client.quarantined())
            .any((row) => sameBytes(row.envelope, contesting));
        final waited = Stopwatch()..start();
        while (!await filed()) {
          if (waited.elapsed > const Duration(seconds: 30)) {
            throw StateError('the contesting change was never filed');
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      };
      await within30Seconds(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
      );
      await within30Seconds(pull);

      await expectHeldAndAccused(contesting);
    });

    test('taking upstream applies the held change and settles the alarm',
        () async {
      await withholdTheMiddleChange();

      // The later change is held, not applied, and it is the accusation.
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNull);
      expect((await a.client.health()).actionableAlarmCount, 1);
      expect(await _doc(a, workspace), {'step': 'one'});
      final heldBefore = await a.client.quarantined();
      expect(heldBefore.single.releasedAt, isNull);
      final logBefore = await a.loggedOps();

      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      expect(await _doc(a, workspace), {'step': 'three'});
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settled.resolution, AlarmResolution.tookUpstream.code);
      expect(settled.resolutionDecidedAt, isNotNull);
      expect(settled.resolvedAt, isNotNull);
      expect((await a.client.health()).clean, isTrue);

      // The row was released through the ordinary pipeline, bytes untouched.
      final heldAfter = await a.client.quarantined();
      expect(heldAfter.single.id, heldBefore.single.id);
      expect(heldAfter.single.releasedAt, isNotNull);
      expect(heldAfter.single.resolution, AlarmResolution.tookUpstream.code);
      expect(heldAfter.single.envelope, heldBefore.single.envelope);

      // The released change is in the log, applied.
      final logAfter = await a.loggedOps();
      expect(logAfter.length, logBefore.length + 1);
      final third = logAfter.singleWhere(
        (row) => row.authorSeq == firstPeerContentAuthorSeq + 2,
      );
      expect(third.appliedAt, isNotNull);

      // One hole, covering exactly the withheld position.
      final holes =
          await a.client.acceptedChainHoles(authorMemberId: peer.memberId);
      expect(holes.single.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(holes.single.lastMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      final header =
          OpHeader.parse(splitEnvelope(heldBefore.single.envelope).header);
      expect(holes.single.lastMissingEnvelopeHash, header.prevAuthorHash);
    });

    test('a successor the log refused is not applied again when the clock '
        'moves on', () async {
      // Accepting the hole releases the held successor through the ordinary
      // pipeline, so the log records it. A change whose wall time is beyond
      // the skew bound is refused there, under its own name — and that refusal
      // is a *record*, not a cache of a re-runnable decision. Once the clock
      // has moved on the guard would pass, and the held path must not be a
      // second chance at it: the rebuild skips the row for exactly this
      // reason, and a device that recovered and a device that rebuilt have to
      // agree.
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final beyondTheBound =
          workspace.clock.nowMs + defaultFutureSkewBoundMs * 2;
      final third = await peer.nextEnvelope(
        workspace.workspaceId,
        payloadJson: jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'three'},
          },
          'hlc': [beyondTheBound, 0, memberIdToHex(peer.memberId)],
        }),
      );
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // The release logged the successor, and the log refused it.
      final refused = (await a.loggedOps()).singleWhere(
            (row) => row.authorSeq == firstPeerContentAuthorSeq + 2,
          );
      expect(refused.refusedReason, SyncRejectionReason.hlcInTheFuture.code);
      expect(refused.appliedAt, isNull, reason: 'logged as evidence, never applied');
      expect(await _doc(a, workspace), {'step': 'one'});

      // The decision is recorded, but the change has not reached the domain
      // store: the row is still owed a projection, and that is what the
      // recovery picks it up for. Without this the case below would pass for
      // the wrong reason — a row nobody looks at is not applied either.
      final heldRow = (await a.client.quarantined()).singleWhere(
            (row) => row.resolution == AlarmResolution.tookUpstream.code,
          );
      expect(heldRow.resolutionProjectedAt, isNull);

      // Time passes, so the guard that fired would no longer fire.
      workspace.clock.advance(defaultFutureSkewBoundMs * 4);
      await a.sync();

      expect(
        await _doc(a, workspace),
        {'step': 'one'},
        reason: 'the refusal is a record; the clock is not re-consulted',
      );
      expect(
        (await a.loggedOps())
            .singleWhere((row) => row.authorSeq == firstPeerContentAuthorSeq + 2)
            .refusedReason,
        SyncRejectionReason.hlcInTheFuture.code,
      );
    });

    test('a tampered later change is refused under its own name', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // The next change from that device, with one byte of its body flipped:
      // the signature no longer covers what it says it does.
      final fourth = await _op(workspace, peer, 'four');
      final tampered = Uint8List.fromList(fourth);
      tampered[headerLengthBytes + 8] ^= 0x01;
      workspace.server.injectUnchecked(workspace.workspaceId, tampered);
      await a.sync();

      // The refusal is filed under its own name. The bytes are not the
      // author's, and that is the whole of the accusation.
      final alarms = await a.alarmsByKind();
      final signature = alarms[IntegrityAlarmKind.signatureInvalid.code]!;
      expect(signature.resolvedAt, isNull);
      expect(signature.resolution, isNull);
      expect(
        (await a.client.quarantined(includeReleased: false)).single.reason,
        SyncRejectionReason.badSignature.code,
      );

      // The decision the User already made is not reopened by this: the gap it
      // settled is still settled, and the hole it recorded is still recorded.
      final settled = alarms[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settled.resolvedAt, isNotNull);
      expect(settled.resolution, AlarmResolution.tookUpstream.code);
      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        hasLength(1),
      );

      // And the tampered change did not become the state.
      expect(await _doc(a, workspace), {'step': 'three'});
    });

    test('different bytes at a position past the hole are a rewrite', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // A second change, at the position the log now holds one at. It is
      // signed by the same author and it is newer than the change it would
      // replace, so nothing but the chain rules stand between it and the log.
      final rival = await peer.nextEnvelope(
        workspace.workspaceId,
        authorSeq: firstPeerContentAuthorSeq + 2,
        advance: false,
        payloadJson: jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'three as well'},
          },
          'hlc': [workspace.clock.nowMs + 1, 0, memberIdToHex(peer.memberId)],
        }),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, rival);
      await a.sync();

      // The hole is a range the User accepted as missing, not a licence to
      // change what the log already holds past it.
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainRewrite.code],
        isNotNull,
      );
      expect(
        (await a.client.quarantined(includeReleased: false)).single.reason,
        SyncRejectionReason.authorChainRewrite.code,
      );
      expect(await _doc(a, workspace), {'step': 'three'});
    });

    test('a projection that fails leaves the accusation open for another answer',
        () async {
      // The same withheld change, over a collection with a domain row: the
      // failure has to be visible where the User would see it.
      final first = await _todoOp(workspace, peer, _todoId('one'), 'one');
      final withheld = await _todoOp(workspace, peer, _todoId('two'), 'two');
      final third = await _todoOp(workspace, peer, _todoId('three'), 'three');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(
        await _todoTitles(a),
        ['one'],
        reason: 'the held change is not on screen yet',
      );

      // The projection fails: the change is reduced, but it never reaches the
      // domain store, so the User never sees it.
      final original = a.client.projector!;
      a.client.projector = _FailingOnceProjector(original);
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<StateError>()),
      );

      // The change is not on screen.
      expect(
        await _todoTitles(a),
        ['one'],
        reason: 'the change never reached the domain store',
      );

      // The accusation stands: the answer is still on offer, and the work is
      // still to be done.
      final standing =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(standing.resolvedAt, isNull);
      expect(standing.resolution, isNull);
      expect(standing.resolutionDecidedAt, isNull);
      expect((await a.client.health()).actionableAlarmCount, 1);

      // The User answers again, and this time the projection works.
      a.client.projector = original;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      expect(
        await _todoTitles(a),
        ['one', 'three'],
        reason: 'the retry puts the change on screen',
      );
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settled.resolution, AlarmResolution.tookUpstream.code);
      expect(settled.resolutionDecidedAt, isNotNull);
      expect(settled.resolvedAt, isNotNull);
      expect((await a.client.health()).clean, isTrue);
    });

    test('chain release preserves recovery after take upstream projection fails',
        () async {
      final first = await _todoOp(workspace, peer, _todoId('one'), 'one');
      final withheld = await _todoOp(workspace, peer, _todoId('two'), 'two');
      final third = await _todoOp(workspace, peer, _todoId('three'), 'three');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final original = a.client.projector!;
      a.client.projector = _FailingOnceProjector(original);
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<StateError>()),
      );
      expect(await _todoTitles(a), ['one']);

      // The predecessor now heals the chain, but projecting the released
      // changes fails too. The next pull must retain work to put on screen.
      workspace.server.omitSeqs.remove(appended[1].seq);
      await a.client.resetCursorForReplay();
      a.client.projector = _FailingOnceProjector(original);
      await expectLater(a.sync(), throwsA(isA<StateError>()));
      expect((await a.client.quarantined()).single.releasedAt, isNotNull);
      expect(await _todoTitles(a), ['one']);

      a.client.projector = original;
      await a.sync();
      expect(await _todoTitles(a), ['one', 'three', 'two'],
          reason: 'chain release must not discard unprojected resolution work');
    });

    test('a prune that settles the gap leaves the accusation standing while '
        'the take upstream is unprojected', () async {
      final first = await _todoOp(workspace, peer, _todoId('one'), 'one');
      final withheld = await _todoOp(workspace, peer, _todoId('two'), 'two');
      final third = await _todoOp(workspace, peer, _todoId('three'), 'three');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;

      // The User answers with *take upstream*, and the projection fails: the
      // change is reduced, but it never reaches the screen.
      final original = a.client.projector!;
      a.client.projector = _FailingOnceProjector(original);
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<StateError>()),
      );
      expect(await _todoTitles(a), ['one']);

      // A prune from the compactor attests the held change's own bytes, which
      // settles the claimant: the gap row is released by the attestation. The
      // prune is put into the server's log without the server's own admission
      // checks — the pairing compaction op is not what this case is about.
      final held = (await a.client.quarantined()).single;
      expect(held.authorSeq, firstPeerContentAuthorSeq + 2,
          reason: 'the held change is the peer\'s third one');
      await workspace.b.client.capturePrune(PrunePayload(
        compactionOpId: const Uuid().v4(),
        targets: [
          PruneTarget(
            seq: appended[2].seq,
            authorMemberId: peer.memberId,
            authorSeq: firstPeerContentAuthorSeq + 2,
            envelopeHash: envelopeHash(held.envelope),
          ),
        ],
      ));
      final authored = await workspace.b.client.authoredEnvelopes();
      workspace.server.injectUnchecked(workspace.workspaceId, authored.last);

      // The prune arrives, and the batch projection fails again, so the
      // outstanding work is still outstanding when the prune is processed.
      a.client.projector = _FailingOnceProjector(original);
      await expectLater(a.sync(), throwsA(isA<StateError>()));
      // The prune released the held row; the projection of it is still owed.
      final releasedHeld = (await a.client.quarantined())
          .singleWhere((row) => row.id == held.id);
      expect(releasedHeld.releasedAt, isNotNull,
          reason: 'the prune is what released the claimant');
      expect(releasedHeld.resolutionProjectedAt, isNull);

      // The accusation stands: the settlement released the claimant, but the
      // change is still not on the screen, so there is still work to be done
      // and still something to ask about.
      final standing =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(standing.resolvedAt, isNull,
          reason: 'the take upstream has not reached the screen yet');
      expect((await a.client.health()).actionableAlarmCount, 1);

      // The next pull recovers the work the settlement did not finish.
      a.client.projector = original;
      await a.sync();
      expect(await _todoTitles(a), ['one', 'three'],
          reason: 'the recovery projects what the prune settled');
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settled.resolvedAt, isNotNull);
      expect((await a.client.health()).clean, isTrue);
    });

    test('a change that arrives after the decision is released, and heals the log',
        () async {
      final seqs = await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // The missing change turns up, and the chain heals without asking again.
      workspace.server.omitSeqs.remove(seqs[1]);
      await a.client.resetCursorForReplay();
      await a.sync();

      final released = (await a.client.quarantined()).single;
      expect(released.releasedAt, isNotNull);
      // Nothing changed twice: the change that was taken upstream is the state.
      expect(await _doc(a, workspace), {'step': 'three'});

      // The log holds the change that was missing: it fills the hole the User
      // accepted, and it is logged like any other change.
      final filled = (await a.loggedOps()).singleWhere(
        (row) => row.authorSeq == firstPeerContentAuthorSeq + 1,
      );
      expect(filled.appliedAt, isNotNull);

      // No alarm of any kind stands. The gap the decision settled is the only
      // accusation there was, and it is settled.
      final alarms = await a.alarmsByKind();
      expect(alarms, isNotEmpty);
      expect(
        alarms.values.every((alarm) => alarm.resolvedAt != null),
        isTrue,
        reason: 'the only accusation left is the settled one',
      );
      expect((await a.client.health()).actionableAlarmCount, 0);
      expect((await a.client.health()).clean, isTrue);
    });

    test('a rebuild from the log keeps a change that was taken upstream',
        () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // A rebuild wipes the merge state and replays the log — and the log
      // holds this change now, because the decision released it into the log.
      await a.client.rebuildFromOpLog();

      expect(await _doc(a, workspace), {'step': 'three'});

      // The decision is still recorded. A rebuild replays the log; it does not
      // forget what the User accepted.
      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        hasLength(1),
      );

      // And the standing decision still stands over what comes next.
      await peerSession.postOps(
        workspace.workspaceId,
        [await _op(workspace, peer, 'four')],
      );
      await a.sync();

      expect(await _doc(a, workspace), {'step': 'four'});
      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(after.resolvedAt, isNotNull);
      expect(after.resolution, AlarmResolution.tookUpstream.code);
      expect((await a.client.health()).actionableAlarmCount, 0);
    });

    test('a later change from that device applies and raises nothing',
        () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      final fourth = await _op(workspace, peer, 'four');
      workspace.server.injectUnchecked(workspace.workspaceId, fourth);
      await a.sync();

      expect(await _doc(a, workspace), {'step': 'four'});
      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(after.resolvedAt, isNotNull);
      expect(after.resolution, AlarmResolution.tookUpstream.code);
      expect((await a.client.health()).actionableAlarmCount, 0);
      expect(await a.client.quarantined(includeReleased: false), isEmpty);
      final logged = await a.loggedOps();
      final row = logged.singleWhere(
        (r) => r.authorSeq == firstPeerContentAuthorSeq + 3,
      );
      expect(row.appliedAt, isNotNull);
    });

    test('a second missing change asks again', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      await _op(workspace, peer, 'four'); // minted, never delivered
      final fifth = await _op(workspace, peer, 'five');
      workspace.server.injectUnchecked(workspace.workspaceId, fifth);
      await a.sync();

      final standing =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(standing.resolvedAt, isNull);
      expect(standing.resolution, isNull);
      expect((await a.client.health()).actionableAlarmCount, 1);

      await a.client.resolveAlarm(standing.id, AlarmResolution.tookUpstream);

      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        hasLength(2),
      );
      expect(await _doc(a, workspace), {'step': 'five'});
      expect((await a.client.health()).clean, isTrue);
    });

    test('the decision survives a restart', () async {
      // A device with a real file behind its store, so a restart is a reopen of
      // the same store and not a fresh memory.
      final device = await SimDevice.create(
        label: 'R',
        userId: workspace.userId,
        server: workspace.server,
        clock: workspace.clock,
        passphrase: workspace.passphrase,
        fileBacked: true,
      );
      addTearDown(device.close);

      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final third = await _op(workspace, peer, 'three');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await device.sync();

      final gap =
          (await device.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNull);

      await device.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // The app is killed and comes back. The decision is in the store, so it
      // is still there.
      final reopened = await device.reopenSyncStore();

      final holes = await reopened.acceptedChainHoles(
        authorMemberId: peer.memberId,
      );
      expect(holes, hasLength(1));
      expect(holes.single.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(holes.single.lastMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
    });

    test('two holes at once are both accepted', () async {
      final first = await _op(workspace, peer, 'one');
      final second = await _op(workspace, peer, 'two');
      final third = await _op(workspace, peer, 'three');
      final fourth = await _op(workspace, peer, 'four');
      final fifth = await _op(workspace, peer, 'five');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, second, third, fourth, fifth],
      );
      // The server withholds the second and the fourth change: two ranges of
      // the chain never arrive.
      workspace.server.omitSeqs.add(appended[1].seq);
      workspace.server.omitSeqs.add(appended[3].seq);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNull);

      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // One decision, two holes: the User accepted both ranges, and each is
      // recorded as its own hole.
      final holes =
          await a.client.acceptedChainHoles(authorMemberId: peer.memberId);
      expect(holes, hasLength(2));
      expect(holes.first.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(holes.first.lastMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(holes.last.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 3);
      expect(holes.last.lastMissingAuthorSeq, firstPeerContentAuthorSeq + 3);

      // Every change that did arrive applies, and nothing is left to ask about.
      expect(await _doc(a, workspace), {'step': 'five'});
      expect((await a.client.health()).clean, isTrue);
    });

    test(
        'two different changes held behind the gap are a fork, and nothing is accepted',
        () async {
      final first = await _op(workspace, peer, 'one');
      await peerSession.postOps(workspace.workspaceId, [first]);
      await a.sync();

      await _op(workspace, peer, 'two'); // minted, never posted or injected
      final third = await _op(workspace, peer, 'three', advance: false);
      final rival = await _op(workspace, peer, 'three as well', advance: false);
      workspace.server.injectUnchecked(workspace.workspaceId, third);
      await a.sync();
      workspace.server.injectUnchecked(workspace.workspaceId, rival);
      await a.sync();

      final staged = await a.client.quarantined(includeReleased: false);
      expect(staged.length, 2);
      expect(
        staged.map((row) => row.authorSeq).toSet(),
        {firstPeerContentAuthorSeq + 2},
      );
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNull);
      final logLength = (await a.loggedOps()).length;

      Future<void> expectNothingAccepted() async {
        expect(
          await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
          isEmpty,
        );
        expect(await _doc(a, workspace), {'step': 'one'});
        final rows = await a.client.quarantined();
        final rivalRow =
            rows.singleWhere((row) => sameBytes(row.envelope, rival));
        final fork =
            (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
        expect(fork.resolvedAt, isNull);
        expect(fork.quarantineOpRowId, rivalRow.id);
        final standing =
            (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
        expect(standing.resolvedAt, isNull);
        expect(standing.resolution, isNull);
        for (final row in rows) {
          expect(row.releasedAt, isNull);
          expect(row.resolution, isNull);
        }
        expect((await a.loggedOps()).length, logLength);
        expect((await a.client.health()).clean, isFalse);
      }

      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await expectNothingAccepted();
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await expectNothingAccepted();
    });

    test(
        'a rival quarantined while the decision runs is seen by the decision',
        () async {
      final first = await _op(workspace, peer, 'one');
      await peerSession.postOps(workspace.workspaceId, [first]);
      await a.sync();

      // The change at the next position never arrives, so the change behind
      // it is held — and the rival is a second, different signed change at
      // that same position: the fork the decision must not settle.
      await _op(workspace, peer, 'two'); // minted, never posted or injected
      final held = await _op(workspace, peer, 'three', advance: false);
      final rival = await _op(workspace, peer, 'three as well', advance: false);
      workspace.server.injectUnchecked(workspace.workspaceId, held);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;

      // The decision is held at its release scan: it has read what it is
      // about, and has not written its answer.
      final gate = Completer<void>();
      seams.chainScan.hold = gate;
      final decision =
          a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await seams.chainScan.reached.future.timeout(
        const Duration(seconds: 30),
      );

      // The rival arrives while the decision waits.
      workspace.server.injectUnchecked(workspace.workspaceId, rival);
      await a.sync();
      gate.complete();
      await decision;

      // The rival was in the table before the hole was written, so no hole was
      // recorded: the hash a hole stores is what every later change of that
      // author is verified against, and it is never taken from a position
      // something else contests.
      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        isEmpty,
      );
      // The fork is accused against the rival, and nothing was taken.
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);
      final rivalRow = (await a.client.quarantined(includeReleased: false))
          .singleWhere((row) => sameBytes(row.envelope, rival));
      expect(fork.quarantineOpRowId, rivalRow.id);
      expect(rivalRow.releasedAt, isNull);
      expect(await _doc(a, workspace), {'step': 'one'});
    });

    test('a release scan that overlaps the decision does not leave the change '
        'out of the log', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final held = (await a.client.quarantined()).single;

      // A release for this author was interrupted: the row carries the marker
      // that says a release began and never finished. The next pull re-arms
      // the scan for that author, and the scan is held at its first question
      // — the rows that claim the position just past the head.
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.id.equals(held.id)))
          .write(QuarantinedOpsCompanion(
        releaseStartedAt: Value(workspace.clock.asDateTime),
      ));
      final gate = Completer<void>();
      seams.chainScan.hold = gate;
      final pull = a.sync();
      await seams.chainScan.reached.future.timeout(
        const Duration(seconds: 30),
      );

      // The decision runs while that scan is in flight. A scan refuses to run
      // twice for one author, so the decision's own scan comes back empty —
      // and empty is not a verdict: it says the question was not asked. The
      // rows it never examined are not rows that could not be released, and
      // they must not fall to the held-change path, which merges them without
      // writing the log.
      final decision =
          a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      gate.complete();
      await pull;
      await decision;

      // The change the decision took upstream went through the ordinary
      // receive path: it is in the log, applied.
      final logged = (await a.loggedOps()).singleWhere(
            (row) => row.authorSeq == firstPeerContentAuthorSeq + 2,
          );
      expect(logged.appliedAt, isNotNull);
    });

    test('a gap that arrives after the answer was read is not decided by it',
        () async {
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final third = await _op(workspace, peer, 'three');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;

      await _op(workspace, peer, 'four'); // minted, never delivered
      final fifth = await _op(workspace, peer, 'five');

      // The decision runs: the accusation it is about is the one the User was
      // shown, and the gaps it covers are the ones that were held when it was
      // read. It is held at its release scan, after those reads and before the
      // hole is written.
      final gate = Completer<void>();
      seams.chainScan.hold = gate;
      final decision =
          a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await seams.chainScan.reached.future.timeout(
        const Duration(seconds: 30),
      );

      // One more change of that author's chain arrives while the User's answer
      // is being recorded, and it is refused as a gap like the third one.
      workspace.server.injectUnchecked(workspace.workspaceId, fifth);
      await a.sync();
      gate.complete();
      try {
        await decision;
      } on StateError {
        // The accusation was raised again while the User was answering, so the
        // answer is refused. What it did before it was refused is what this
        // case is about.
      }

      // The gap that arrived later is not bridged: no hole covers the range
      // in front of it, and the change behind it is still held. The answer
      // covers the gaps that belonged to it.
      final holes =
          await a.client.acceptedChainHoles(authorMemberId: peer.memberId);
      expect(
        holes.where((hole) =>
            hole.firstMissingAuthorSeq == firstPeerContentAuthorSeq + 3),
        isEmpty,
        reason: 'a gap that arrived after the answer was read is not decided '
            'by that answer',
      );
      final fifthRow = (await a.client.quarantined(includeReleased: false))
          .singleWhere((row) => sameBytes(row.envelope, fifth));
      expect(fifthRow.releasedAt, isNull);
      expect(
        (await a.loggedOps())
            .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 4),
        isEmpty,
      );

      // **The answer was a scoped one, not a discarded one.** The gap it was
      // about was accepted, and the change behind it went through the
      // ordinary receive path. A test that only checked what did *not* happen
      // would pass just as well if the answer had been thrown away before it
      // did anything at all.
      expect(holes.length, 1);
      expect(holes.single.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(holes.single.lastMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(
        (await a.loggedOps())
            .singleWhere(
                (row) => row.authorSeq == firstPeerContentAuthorSeq + 2)
            .appliedAt,
        isNotNull,
        reason: 'the change behind the accepted gap is in the log, applied',
      );
      expect(fifthRow.resolution, isNull);
    });

    test('a released change the log does not hold is not applied', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final held = (await a.client.quarantined()).single;

      // The transport slot the held change would take is spent by another
      // operation, so the release cannot write this one: the log holds a
      // different change at that seq.
      final occupying = (await a.loggedOps())
          .singleWhere((row) => row.authorSeq == firstPeerContentAuthorSeq);
      await (a.database.update(a.database.opLog)
            ..where((row) => row.seq.equals(occupying.seq)))
          .write(OpLogCompanion(seq: Value(held.seq!)));

      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // The change was never written to the log, so the held-change path must
      // not merge it either: a rebuild from the log would not reproduce it.
      expect(await _doc(a, workspace), {'step': 'one'});
      expect(
        (await a.loggedOps())
            .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 2),
        isEmpty,
        reason: 'the change the release could not write is not in the log',
      );
      // And the accusation about the missing change is settled: the hole was
      // accepted, and the change the release could not write is refused at the
      // slot it would have taken. The receive path said so under its own name,
      // and nothing is owed for a change that can never reach the domain
      // store — so the accusation must not stand for ever over a projection
      // that cannot happen.
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settled.resolution, AlarmResolution.tookUpstream.code);
      expect(settled.resolvedAt, isNotNull);
      // The collision is its own accusation, and it stands.
      final collision = (await a.alarmsByKind())[
          IntegrityAlarmKind.authorChainSlotCollision.code]!;
      expect(collision.resolvedAt, isNull);
      expect((await a.client.health()).clean, isFalse);
    });

    test(
        'a contesting change is refused when the accepted one could not be logged',
        () async {
      await withholdTheMiddleChange();
      final contesting = await contestingTheHeldChange();
      final held = (await a.client.quarantined()).single;

      // The accepted change's transport slot is already spent, so its release
      // cannot write it to the log.
      final occupying = (await a.loggedOps())
          .singleWhere((row) => row.authorSeq == firstPeerContentAuthorSeq);
      await (a.database.update(a.database.opLog)
            ..where((row) => row.seq.equals(occupying.seq)))
          .write(OpLogCompanion(seq: Value(held.seq!)));
      await answerTheGap();

      workspace.server.injectUnchecked(workspace.workspaceId, contesting);
      await a.sync();

      expect(
        (await a.loggedOps())
            .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 2),
        isEmpty,
      );
      expect(await _doc(a, workspace), {'step': 'one'});
      final row = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, contesting));
      expect(row.releasedAt, isNull);
      expect(row.resolution, isNull);
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);
      expect(fork.quarantineOpRowId, row.id);
    });

    test('a fork the User refused for good does not choose the next gap',
        () async {
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final third = await _op(workspace, peer, 'three', advance: false);
      final rival = await _op(workspace, peer, 'three as well', advance: false);
      // The two claimants sit at the position the chain has reached. Put the
      // fixture back, so the next change is the one after them and chains from
      // one of the two — which is what an author that forked its own chain
      // would have written.
      peer.nextAuthorSeq = 6;
      peer.lastEnvelopeHash = envelopeHash(third);
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();

      // A second, different signed change at the same position: the fork.
      workspace.server.injectUnchecked(workspace.workspaceId, rival);
      await a.sync();

      // The answer is asked about the gap, and it finds the fork instead:
      // nothing is accepted, and the fork is accused.
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      final fork =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);

      // The User refuses that fork for good.
      await a.client.resolveAlarm(
        fork.id,
        AlarmResolution.rejectedPermanently,
      );
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!
            .resolvedAt,
        isNotNull,
      );

      // A later change of the same author goes missing, and raises a new
      // accusation.
      final fourth = await _op(workspace, peer, 'four');
      final fifth = await _op(workspace, peer, 'five');
      final later = await peerSession.postOps(
        workspace.workspaceId,
        [fourth, fifth],
      );
      workspace.server.omitSeqs.add(later[0].seq);
      await a.sync();

      final again =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(again.resolvedAt, isNull);

      await a.client.resolveAlarm(again.id, AlarmResolution.tookUpstream);

      // **The refused fork does not answer the new gap.** The two changes the
      // User refused for good are never applied, so their position is not a
      // gap this answer can close — and letting them choose the successor
      // would put the answer back in front of the fork.
      final holes =
          await a.client.acceptedChainHoles(authorMemberId: peer.memberId);
      expect(holes.length, 1);
      expect(holes.single.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(holes.single.lastMissingAuthorSeq, firstPeerContentAuthorSeq + 3);
      expect(await _doc(a, workspace), {'step': 'five'});
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!
            .resolvedAt,
        isNotNull,
        reason: 'the fork the User refused is not raised again',
      );
    });

    test('a change that arrives while the answer is being read is not accepted '
        'as missing', () async {
      final first = await _op(workspace, peer, 'one');
      await peerSession.postOps(workspace.workspaceId, [first]);
      await a.sync();

      // Two changes of that author's chain never arrive, and a third one is
      // held behind them.
      final withheld = await _op(workspace, peer, 'two');
      final three = await _op(workspace, peer, 'three'); // delivered late
      final fourth = await _op(workspace, peer, 'four');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, three, fourth],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      workspace.server.omitSeqs.add(appended[2].seq);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;

      // The change at the position in front of the held one arrives while the
      // User is answering. The decision is held at its release scan, so the
      // row is not in the table while the answer is read — and it is in the
      // table when the decision writes the hole.
      final gate = Completer<void>();
      seams.chainScan.hold = gate;
      final decision =
          a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await seams.chainScan.reached.future.timeout(
        const Duration(seconds: 30),
      );

      workspace.server.injectUnchecked(workspace.workspaceId, three);
      await a.sync();
      gate.complete();
      try {
        await decision;
      } on StateError {
        // The accusation was raised again while the User was answering, so
        // the answer is refused. What it did before it was refused is what
        // this case is about.
      }

      // **The range stops before the position the client holds a change for.**
      // Accepting that position as missing would strand the change below the
      // chain floor for ever: the device would have the bytes and never apply
      // them, and a rebuild would not produce them either.
      final holes =
          await a.client.acceptedChainHoles(authorMemberId: peer.memberId);
      expect(holes.length, 1);
      expect(holes.single.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(
        holes.single.lastMissingAuthorSeq,
        firstPeerContentAuthorSeq + 1,
        reason: 'the position the client holds a change for is not missing',
      );
      // And the change that arrived late is applied, through the ordinary
      // receive path.
      final lateRow = (await a.client.quarantined())
          .singleWhere((row) => sameBytes(row.envelope, three));
      expect(lateRow.releasedAt, isNotNull);
      expect(
        lateRow.resolution,
        isNull,
        reason: 'the answer does not decide a gap the User was not shown: '
            'the release is the ordinary receive path\'s work, not the '
            'answer\'s',
      );
      expect(
        (await a.loggedOps())
            .singleWhere(
                (row) => row.authorSeq == firstPeerContentAuthorSeq + 2)
            .appliedAt,
        isNotNull,
      );
      expect(await _doc(a, workspace), {'step': 'four'});
    });

    test('a gap that arrives between the accusation and the answer\'s rows is '
        'not decided by it', () async {
      // The server withholds the second and the third change of that author's
      // chain, so the fourth is held as a gap and the accusation stands.
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final alsoWithheld = await _op(workspace, peer, 'three');
      final fourth = await _op(workspace, peer, 'four');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, alsoWithheld, fourth],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      workspace.server.omitSeqs.add(appended[2].seq);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final held = (await a.client.quarantined()).single;
      expect(held.authorSeq, firstPeerContentAuthorSeq + 3);

      // The answer reads the accusation and then the rows it is about. The
      // read of the rows is held, so a gap that arrives in between lands
      // after the accusation was read and before the rows were.
      final scopeGate = Completer<void>();
      seams.scope.hold = scopeGate;
      final decision =
          a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      await seams.scope.reached.future.timeout(const Duration(seconds: 30));

      // The third change arrives now, and it is refused as a gap like the
      // fourth one. Its row and the count of the accusation it raises commit
      // together, so the count says the accusation stands again.
      workspace.server.injectUnchecked(workspace.workspaceId, alsoWithheld);
      await a.sync();
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!
            .occurrenceCount,
        gap.occurrenceCount + 1,
      );

      // The answer's rows are read now, and they hold the gap that arrived
      // after the accusation was read.
      scopeGate.complete();
      await expectLater(
        decision,
        throwsA(isA<StateError>()),
        reason: 'the accusation the User was shown is not the one that stands',
      );

      // Nothing is decided by an answer that was refused: no hole is
      // recorded, and neither the gap that arrived nor the one the User was
      // shown carries a decision.
      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        isEmpty,
      );
      final rows = await a.client.quarantined();
      expect(
        rows.every((row) => row.resolution == null),
        isTrue,
        reason: 'an answer that was refused decides nothing',
      );
      expect(
        (await a.loggedOps())
            .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 3),
        isEmpty,
        reason: 'the change the answer was about never reached the log',
      );
    });

    test('a rebuild does not merge a change the release still owes', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final held = (await a.client.quarantined()).single;

      // The release that follows the hole fails, so the marker the decision
      // wrote is the only record of the obligation: the hole is committed and
      // the change after it still has to go through the ordinary receive
      // path.
      seams.failUpdateOf('quarantined_ops', 'release_started_at', occurrence: 2);
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<SqliteException>()),
      );
      final row =
          (await a.client.quarantined()).singleWhere((r) => r.id == held.id);
      expect(row.releaseStartedAt, isNotNull);
      expect(row.releasedAt, isNull);
      expect(
        (await a.client.acceptedChainHoles(authorMemberId: peer.memberId))
            .length,
        1,
      );

      // A rebuild wipes the merge state and replays the log — and the log
      // does not hold this change, because the release that would have put it
      // there failed. So the rebuild must not merge it either: the
      // held-change path merges without writing the log, and a device that
      // merged it that way cannot rebuild itself from its own log.
      await a.client.rebuildFromOpLog();
      expect(
        await _doc(a, workspace),
        {'step': 'one'},
        reason: 'the change is not in the log, so a rebuild does not produce '
            'it',
      );
      expect(
        (await a.loggedOps())
            .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 2),
        isEmpty,
      );

      // And the obligation is still owed: the next pull releases the change
      // through the ordinary receive path, and the log holds it.
      await a.sync();
      expect(
        (await a.loggedOps())
            .singleWhere(
                (row) => row.authorSeq == firstPeerContentAuthorSeq + 2)
            .appliedAt,
        isNotNull,
      );
      expect(await _doc(a, workspace), {'step': 'three'});
    });

    test('a change the log refused for good does not keep the accusation open',
        () async {
      // The change after the hole is beyond the skew bound, so the ordinary
      // receive path refuses it and records the verdict. It will never be
      // applied — the rebuild honours the verdict without re-evaluating it —
      // so no projection is owed for it, and the accusation must not wait for
      // one that cannot happen.
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final beyondTheBound =
          workspace.clock.nowMs + defaultFutureSkewBoundMs * 2;
      final third = await peer.nextEnvelope(
        workspace.workspaceId,
        payloadJson: jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'three'},
          },
          'hlc': [beyondTheBound, 0, memberIdToHex(peer.memberId)],
        }),
      );
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      // The refusal is recorded, and stays recorded: it is a verdict, not a
      // cache of a re-runnable decision.
      final refused = (await a.loggedOps()).singleWhere(
            (row) => row.authorSeq == firstPeerContentAuthorSeq + 2,
          );
      expect(refused.refusedReason, SyncRejectionReason.hlcInTheFuture.code);

      // And the accusation is settled. Nothing is owed for a change that will
      // never be applied, so the gap does not stand for ever over a projection
      // that cannot happen.
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settled.resolvedAt, isNotNull);
    });

    test('a defining row that already carries a decision still carries the '
        'release obligation', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final held = (await a.client.quarantined()).single;

      // An upgraded store can hold a row the old merge path already marked as
      // taken upstream. The answer uses that row to define the hole, so the
      // obligation to release it still has to be written — and the decision it
      // already carries is left exactly as it is.
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.id.equals(held.id)))
          .write(QuarantinedOpsCompanion(
        resolution: Value(AlarmResolution.tookUpstream.code),
        resolutionDecidedAt: Value(workspace.clock.asDateTime),
      ));
      final decidedBefore = (await a.client.quarantined())
          .singleWhere((row) => row.id == held.id)
          .resolutionDecidedAt;
      workspace.clock.advance(60000);

      // The release that follows the hole fails, so the marker the decision
      // wrote is the only record of the obligation. The first write of the
      // marker is the decision's; the second is the scan's.
      seams.failUpdateOf('quarantined_ops', 'release_started_at', occurrence: 2);
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<SqliteException>()),
      );

      // The hole was committed, and the change after it still carries the
      // obligation to be released.
      final holes =
          await a.client.acceptedChainHoles(authorMemberId: peer.memberId);
      expect(holes.length, 1);
      final row =
          (await a.client.quarantined()).singleWhere((r) => r.id == held.id);
      expect(
        row.releaseStartedAt,
        isNotNull,
        reason: 'the obligation to release the change is written, even though '
            'the row already carried a decision',
      );
      expect(
        row.resolutionDecidedAt,
        decidedBefore,
        reason: 'the decision the row already carried is left alone',
      );

      // And the obligation is found: the next pull re-arms the release, and
      // the change goes through the ordinary receive path, into the log.
      await a.sync();
      expect(
        (await a.loggedOps())
            .singleWhere(
                (row) => row.authorSeq == firstPeerContentAuthorSeq + 2)
            .appliedAt,
        isNotNull,
      );
    });

    test('a release marker on a row the scan did not examine survives the scan',
        () async {
      await withholdTheMiddleChange();
      final held = (await a.client.quarantined()).single;

      // The marker says a release was begun and has not finished. The scan
      // looks at the position just past the head, and this row is above it, so
      // the scan never examines it: the obligation the marker carries is
      // still owed, and clearing it would lose it.
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.id.equals(held.id)))
          .write(QuarantinedOpsCompanion(
        releaseStartedAt: Value(workspace.clock.asDateTime),
      ));

      await a.sync();

      final row =
          (await a.client.quarantined()).singleWhere((r) => r.id == held.id);
      expect(
        row.releaseStartedAt,
        isNotNull,
        reason: 'a scan that did not examine the row does not clear its '
            'marker',
      );
    });

    // --- A held change whose place in the chain is already taken (#1134) ---

    /// Leaves the change after the hole answered for and marked for release,
    /// with the release itself killed by a storage fault.
    Future<void> takeUpstreamWithoutReleasing() async {
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      // The first write of the marker is the decision's; the second is the
      // scan's.
      seams.failUpdateOf('quarantined_ops', 'release_started_at', occurrence: 2);
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<SqliteException>()),
      );
      final row = (await a.client.quarantined()).single;
      expect(row.releaseStartedAt, isNotNull);
      expect(row.resolution, AlarmResolution.tookUpstream.code);
      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        hasLength(1),
      );
    }

    /// A held change and a second change the same author signed for the same
    /// position. They write different fields: on a shared one the later write
    /// would hide a change merged that should not have been.
    ///
    /// The change before them never arrives, so the first of the two is held.
    Future<({Uint8List withheld, Uint8List held, Uint8List rival})>
        holdOneOfTwoClaimants() async {
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final held = await _op(workspace, peer, 'held',
          field: 'held_only', advance: false);
      final rival = await _op(workspace, peer, 'rival', advance: false);
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, held],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();
      return (withheld: withheld, held: held, rival: rival);
    }

    /// Pulls [rival] into the log beside the change the accepted hole was
    /// recorded from, as a client did before it refused a contesting change
    /// (#1116). Devices already in that state still have to be finished with.
    ///
    /// The refusal reads the change the hole names, so the hole names none for
    /// the length of the pull.
    Future<void> syncWithRivalLogged(Uint8List rival) async {
      final holes = a.database.acceptedChainHoles;
      // The hole in front of the held change is the latest one.
      final hole = (await a.database.select(holes).get()).reduce((x, y) =>
          x.firstMissingAuthorSeq > y.firstMissingAuthorSeq ? x : y);
      Future<void> nameRow(int rowId) => (a.database.update(holes)
            ..where((row) => row.firstMissingAuthorSeq
                .equals(hole.firstMissingAuthorSeq)))
          .write(AcceptedChainHolesCompanion(
            definingQuarantineOpRowId: Value(rowId),
          ));
      await nameRow(-1);
      workspace.server.injectUnchecked(workspace.workspaceId, rival);
      await a.sync();
      await nameRow(hole.definingQuarantineOpRowId);
    }

    test('a change taken upstream whose position another change took is '
        'finished with, and the accusation settles', () async {
      final ops = await holdOneOfTwoClaimants();
      await takeUpstreamWithoutReleasing();

      await syncWithRivalLogged(ops.rival);

      final row = (await a.client.quarantined()).single;
      expect(row.releaseStartedAt, isNull);
      expect(row.releasedAt, isNotNull);
      expect(row.resolution, AlarmResolution.tookUpstream.code);
      expect(row.envelope, ops.held);
      final logged = await a.loggedOps();
      final atPosition = logged.singleWhere(
          (op) => op.authorSeq == firstPeerContentAuthorSeq + 2);
      expect(atPosition.envelope, ops.rival);
      expect(atPosition.appliedAt, isNotNull);
      expect(logged.where((op) => sameBytes(op.envelope, ops.held)), isEmpty);
      expect(await _doc(a, workspace), {'step': 'rival'});

      final alarms = await a.alarmsByKind();
      final gap = alarms[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNotNull);
      expect(gap.resolution, AlarmResolution.tookUpstream.code);
      final fork = alarms[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);
      expect(fork.occurrenceCount, 1);
      expect(fork.quarantineOpRowId, row.id);

      // Nothing is left to release, so a further pull runs no release scan.
      seams.chainScan.hold = Completer<void>()..complete();
      await a.sync();
      expect(seams.chainScan.reached.isCompleted, isFalse);
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!
            .occurrenceCount,
        1,
      );

      await a.client.rebuildFromOpLog();
      expect(await _doc(a, workspace), {'step': 'rival'});
    });

    test('the accusation over a dropped change stands when another take '
        'upstream finishes in the same pull', () async {
      final first = await _todoOp(workspace, peer, _todoId('one'), 'one');
      final withheld = await _todoOp(workspace, peer, _todoId('two'), 'two');
      final third = await _todoOp(workspace, peer, _todoId('three'), 'three');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();

      // An earlier take upstream whose projection failed: still owed.
      final original = a.client.projector!;
      a.client.projector = _FailingOnceProjector(original);
      await expectLater(
        a.client.resolveAlarm(
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!.id,
          AlarmResolution.tookUpstream,
        ),
        throwsA(isA<StateError>()),
      );

      final alsoWithheld = await _op(workspace, peer, 'two more');
      final held = await _op(workspace, peer, 'held',
          field: 'held_only', advance: false);
      final rival = await _op(workspace, peer, 'rival', advance: false);
      final later = await peerSession.postOps(
        workspace.workspaceId,
        [alsoWithheld, held],
      );
      workspace.server.omitSeqs.add(later[0].seq);
      a.client.projector = _FailingOnceProjector(original);
      await expectLater(a.sync(), throwsA(isA<StateError>()));
      a.client.projector = original;

      seams.failUpdateOf('quarantined_ops', 'release_started_at', occurrence: 2);
      await expectLater(
        a.client.resolveAlarm(
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!.id,
          AlarmResolution.tookUpstream,
        ),
        throwsA(isA<SqliteException>()),
      );
      Future<QuarantineRow> rowHolding(Uint8List envelope) async =>
          (await a.client.quarantined())
              .singleWhere((r) => sameBytes(r.envelope, envelope));
      expect((await rowHolding(third)).resolutionProjectedAt, isNull);
      expect((await rowHolding(held)).releaseStartedAt, isNotNull);

      await syncWithRivalLogged(rival);

      final dropped = await rowHolding(held);
      expect(dropped.releasedAt, isNotNull);
      expect((await rowHolding(third)).resolutionProjectedAt, isNotNull);
      expect(await _todoTitles(a), ['one', 'three']);
      final alarms = await a.alarmsByKind();
      expect(
        alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
        isNotNull,
      );
      final fork = alarms[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);
      expect(fork.quarantineOpRowId, dropped.id);

      await a.sync();
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!
            .resolvedAt,
        isNull,
      );

      // Only the User closes it, and then it holds no later accusation open.
      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!
            .resolvedAt,
        isNotNull,
      );
      expect(
        (await rowHolding(held)).resolution,
        AlarmResolution.rejectedPermanently.code,
      );
    });

    test('a change taken upstream that was served again is finished with',
        () async {
      await withholdTheMiddleChange();
      final held = (await a.client.quarantined()).single;
      await takeUpstreamWithoutReleasing();

      await a.client.resetCursorForReplay();
      await a.sync();

      final row = (await a.client.quarantined())
          .singleWhere((r) => r.id == held.id);
      expect(row.releaseStartedAt, isNull);
      expect(row.releasedAt, isNotNull);
      final logged = (await a.loggedOps()).singleWhere(
          (op) => op.authorSeq == firstPeerContentAuthorSeq + 2);
      expect(logged.envelope, held.envelope);
      expect(logged.appliedAt, isNotNull);
      final alarms = await a.alarmsByKind();
      expect(
        alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
        isNotNull,
      );
      expect(alarms[IntegrityAlarmKind.authorChainFork.code], isNull);
      expect(await _doc(a, workspace), {'step': 'three'});
    });

    test('a change the User has not answered for stays held when another '
        'change took its position', () async {
      final ops = await holdOneOfTwoClaimants();
      final held = (await a.client.quarantined()).single;
      // The hole was accepted and the release marked, with no answer on the
      // row itself.
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.id.equals(held.id)))
          .write(QuarantinedOpsCompanion(
        releaseStartedAt: Value(workspace.clock.asDateTime),
      ));
      await a.database.into(a.database.acceptedChainHoles).insert(
            AcceptedChainHolesCompanion.insert(
              workspaceId: workspace.workspaceId,
              authorMemberId: peer.memberId,
              firstMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
              lastMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
              lastMissingEnvelopeHash: envelopeHash(ops.withheld),
              definingQuarantineOpRowId: held.id,
              decidedAt: workspace.clock.asDateTime,
            ),
          );

      await syncWithRivalLogged(ops.rival);

      final row = (await a.client.quarantined()).single;
      expect(row.releaseStartedAt, isNull);
      expect(row.releasedAt, isNull);
      expect(row.resolution, isNull);
      expect(await _doc(a, workspace), {'step': 'rival'});
      final alarms = await a.alarmsByKind();
      final gap = alarms[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNull);
      expect(
        alarms[IntegrityAlarmKind.authorChainFork.code]!.resolvedAt,
        isNull,
      );

      // The held change conflicts with the log, so answering the gap neither
      // merges nor decides it.
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      final answered = (await a.client.quarantined()).single;
      expect(answered.releasedAt, isNull);
      expect(answered.resolution, isNull);
      expect(await _doc(a, workspace), {'step': 'rival'});
      expect(
        (await a.loggedOps()).where((op) => sameBytes(op.envelope, ops.held)),
        isEmpty,
      );
      final after = await a.alarmsByKind();
      expect(after[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt, isNull);
      final fork = after[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);

      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);
      final closed = await a.alarmsByKind();
      expect(
        closed[IntegrityAlarmKind.authorChainFork.code]!.resolvedAt,
        isNotNull,
      );
      expect(
        closed[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
        isNotNull,
      );
      expect(await _doc(a, workspace), {'step': 'rival'});
    });

    /// Holds a change for a position a prune attested other bytes for, with
    /// the change before it still missing.
    Future<({Uint8List withheld, Uint8List held})> holdAChangeAPruneDisputes()
        async {
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final held =
          await _op(workspace, peer, 'held', field: 'held_only');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      // A prune attests the position of the change to be held, with other bytes.
      await workspace.b.client.capturePrune(PrunePayload(
        compactionOpId: const Uuid().v4(),
        targets: [
          PruneTarget(
            seq: appended[1].seq + 1,
            authorMemberId: peer.memberId,
            authorSeq: firstPeerContentAuthorSeq + 2,
            envelopeHash: Uint8List(32),
          ),
        ],
      ));
      final authored = await workspace.b.client.authoredEnvelopes();
      workspace.server
          .injectUnchecked(workspace.workspaceId, authored.last);
      await a.sync();
      workspace.server.injectUnchecked(workspace.workspaceId, held);
      await a.sync();
      return (withheld: withheld, held: held);
    }

    test('a held change a prune attested other bytes for is finished with, and '
        'the divergence is accused', () async {
      final held = (await holdAChangeAPruneDisputes()).held;

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      // The answer cannot apply the change, so the accusation stands until the
      // next pull.
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(anything),
      );
      await a.sync();

      final row = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, held));
      expect(row.releaseStartedAt, isNull);
      expect(row.releasedAt, isNotNull);
      expect(
        (await a.loggedOps()).where((op) => sameBytes(op.envelope, held)),
        isEmpty,
      );
      expect(await _doc(a, workspace), isNot(containsPair('held_only', 'held')));
      final alarms = await a.alarmsByKind();
      final settled = alarms[IntegrityAlarmKind.authorChainGap.code]!;
      expect(settled.resolvedAt, isNotNull);
      expect(settled.resolution, AlarmResolution.tookUpstream.code);
      final divergence =
          alarms[IntegrityAlarmKind.pruneAttestationDivergence.code]!;
      expect(divergence.resolvedAt, isNull);
      expect(divergence.occurrenceCount, 1);
      expect(divergence.quarantineOpRowId, row.id);
      expect(alarms[IntegrityAlarmKind.authorChainFork.code], isNull);
      expect((await a.client.health()).clean, isFalse);
    });

    test('a gap answer does not merge an unanswered change a prune attested '
        'other bytes for', () async {
      final ops = await holdAChangeAPruneDisputes();
      final held = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, ops.held));
      // The hole was accepted and the release marked, with no answer on the
      // row itself.
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.id.equals(held.id)))
          .write(QuarantinedOpsCompanion(
        releaseStartedAt: Value(workspace.clock.asDateTime),
      ));
      await a.database.into(a.database.acceptedChainHoles).insert(
            AcceptedChainHolesCompanion.insert(
              workspaceId: workspace.workspaceId,
              authorMemberId: peer.memberId,
              firstMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
              lastMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
              lastMissingEnvelopeHash: envelopeHash(ops.withheld),
              definingQuarantineOpRowId: held.id,
              decidedAt: workspace.clock.asDateTime,
            ),
          );
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNull);
      await a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream);

      final row = (await a.client.quarantined())
          .singleWhere((r) => r.id == held.id);
      expect(row.releasedAt, isNotNull);
      expect(row.resolution, AlarmResolution.tookUpstream.code);
      expect(
        (await a.loggedOps()).where((op) => sameBytes(op.envelope, ops.held)),
        isEmpty,
      );
      expect(await _doc(a, workspace), isNot(containsPair('held_only', 'held')));
      final alarms = await a.alarmsByKind();
      expect(
        alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
        isNotNull,
      );
      expect(
        alarms[IntegrityAlarmKind.pruneAttestationDivergence.code]!.resolvedAt,
        isNull,
      );
    });

    test('a change taken upstream that a refused prune carried the chain past '
        'stays owed', () async {
      // A participant writes content and may not prune.
      final member = await AuthorFixture.create(
        seed: Uint8List.fromList(List<int>.generate(32, (index) => index + 17)),
      );
      final session =
          await workspace.enrolFixture(member, role: roleParticipant);
      await a.sync();
      final first = await _op(workspace, member, 'one');
      final withheld = await _op(workspace, member, 'two');
      final held =
          await _op(workspace, member, 'held', field: 'held_only');
      final next =
          await _op(workspace, member, 'next', field: 'next_only');
      final appended = await session.postOps(
        workspace.workspaceId,
        [first, withheld, held, next],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      await a.sync();

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      seams.failUpdateOf('quarantined_ops', 'release_started_at', occurrence: 2);
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<SqliteException>()),
      );

      // The prune attests the held change, so the change after it is released
      // while the prune is judged. The prune is then refused, and what it
      // attested is not stored.
      final prune = await member.nextEnvelope(
        workspace.workspaceId,
        opClass: opClassPrune,
        payload: PrunePayload(
          compactionOpId: const Uuid().v4(),
          targets: [
            PruneTarget(
              seq: appended[2].seq,
              authorMemberId: member.memberId,
              authorSeq: firstPeerContentAuthorSeq + 2,
              envelopeHash: envelopeHash(held),
            ),
          ],
        ).encode(),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, prune);
      await a.sync();

      expect(
        (await a.loggedOps()).where((op) => sameBytes(op.envelope, next)),
        hasLength(1),
      );
      expect(await a.client.prunedAttestations(), isEmpty);

      // Nothing accounts for the held change, so it is not finished with.
      await a.sync();
      final row = (await a.client.quarantined())
          .singleWhere((r) => sameBytes(r.envelope, held));
      expect(row.releasedAt, isNull);
      expect(row.releaseStartedAt, isNotNull);
      expect(row.resolution, AlarmResolution.tookUpstream.code);
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!
            .resolvedAt,
        isNull,
      );
    });

    test('the accusation over a dropped change that had been merged before '
        'also waits for the User', () async {
      final ops = await holdOneOfTwoClaimants();
      await takeUpstreamWithoutReleasing();
      // An earlier build merged a held change without logging it and recorded
      // that on the row.
      final held = (await a.client.quarantined()).single;
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.id.equals(held.id)))
          .write(QuarantinedOpsCompanion(
        resolutionProjectedAt: Value(workspace.clock.asDateTime),
      ));
      await syncWithRivalLogged(ops.rival);

      // A later take upstream for the same author settles.
      peer.nextAuthorSeq = firstPeerContentAuthorSeq + 3;
      peer.lastEnvelopeHash = envelopeHash(ops.rival);
      final lost = await _op(workspace, peer, 'lost');
      final after = await _op(workspace, peer, 'after');
      final later = await peerSession.postOps(
        workspace.workspaceId,
        [lost, after],
      );
      workspace.server.omitSeqs.add(later[0].seq);
      await a.sync();
      await a.client.resolveAlarm(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!.id,
        AlarmResolution.tookUpstream,
      );

      final alarms = await a.alarmsByKind();
      expect(
        alarms[IntegrityAlarmKind.authorChainGap.code]!.resolvedAt,
        isNotNull,
      );
      final fork = alarms[IntegrityAlarmKind.authorChainFork.code]!;
      expect(fork.resolvedAt, isNull);

      await a.client.resolveAlarm(fork.id, AlarmResolution.rejectedPermanently);
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainFork.code]!
            .resolvedAt,
        isNotNull,
      );
      expect(
        (await a.client.quarantined())
            .singleWhere((r) => r.id == held.id)
            .resolution,
        AlarmResolution.rejectedPermanently.code,
      );
    });

    test('a refused change and its accusation commit together', () async {
      await withholdTheMiddleChange();
      final before =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final rowsBefore = (await a.client.quarantined()).length;

      final fourth = await _op(workspace, peer, 'four');
      workspace.server.injectUnchecked(workspace.workspaceId, fourth);
      seams.failNextUpdateOf('integrity_alarms', 'occurrence_count');

      await expectLater(a.sync(), throwsA(isA<SqliteException>()));

      // Neither half is written without the other.
      expect(await a.client.quarantined(), hasLength(rowsBefore));
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!
            .occurrenceCount,
        before.occurrenceCount,
      );

      await a.sync();

      expect(await a.client.quarantined(), hasLength(rowsBefore + 1));
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!
            .occurrenceCount,
        before.occurrenceCount + 1,
      );
    });

    test('the hole and the decision on the row commit together', () async {
      await withholdTheMiddleChange();
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      final held = (await a.client.quarantined()).single;

      // The write that records the decision on the row fails: a storage fault
      // in the middle of the decision.
      seams.failNextUpdateOf('quarantined_ops', 'resolution');

      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<SqliteException>()),
      );

      // Nothing is half-applied. A hole without the decision beside it would
      // say the User accepted a range they never answered for, and a decision
      // without the hole would release a change the chain cannot account for.
      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        isEmpty,
      );
      final row =
          (await a.client.quarantined()).singleWhere((r) => r.id == held.id);
      expect(row.resolution, isNull);
    });

    test('a held change whose bytes were corrupted stays held, and the alarm stands',
        () async {
      await withholdTheMiddleChange();
      final held = (await a.client.quarantined()).single;
      // The stored bytes are corrupted after they were stored.
      final corrupted = Uint8List.fromList(held.envelope);
      corrupted[headerLengthBytes + 8] ^= 0x01;
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.id.equals(held.id)))
          .write(QuarantinedOpsCompanion(envelope: Value(corrupted)));

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      // The answer says out loud that it could not be carried out.
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<StateError>()),
      );

      // The change could not be read, so it was not taken: the row stays
      // undecided, and an undecided row keeps the accusation standing.
      expect(await _doc(a, workspace), {'step': 'one'});
      final after = (await a.client.quarantined()).single;
      expect(after.id, held.id);
      expect(after.resolution, isNull);
      expect(after.releasedAt, isNull);
      final stillStanding =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(stillStanding.resolvedAt, isNull);
      expect(stillStanding.resolution, isNull);
      expect((await a.client.health()).actionableAlarmCount, 1);
      expect(
        await a.client.acceptedChainHoles(authorMemberId: peer.memberId),
        isEmpty,
      );
    });

    test('a held change whose header disagrees with its row is not applied',
        () async {
      await withholdTheMiddleChange();
      final held = (await a.client.quarantined()).single;
      // The row claims a position its own header does not hold.
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.id.equals(held.id)))
          .write(QuarantinedOpsCompanion(authorSeq: Value(held.authorSeq! + 1)));

      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<StateError>()),
      );

      expect(await _doc(a, workspace), {'step': 'one'});
      final after = (await a.client.quarantined()).single;
      expect(after.resolution, isNull);
      final stillStanding =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(stillStanding.resolvedAt, isNull);
      expect((await a.client.health()).actionableAlarmCount, 1);
    });

    test('a held change written for another Workspace is left undecided',
        () async {
      await peerSession.postOps(
        workspace.workspaceId,
        [await _op(workspace, peer, 'one')],
      );
      await a.sync();

      // The same peer signs one change for this Workspace and one for another,
      // both far enough ahead of its chain here to be a gap.
      final gapAuthorSeq = peer.nextAuthorSeq + 2;
      workspace.clock.advance(10);
      Future<Uint8List> signedFor(String workspaceId, String value) =>
          peer.nextEnvelope(
            workspaceId,
            authorSeq: gapAuthorSeq,
            advance: false,
            payloadJson: jsonEncode({
              'collection': _harnessCollection,
              'id': _docId(workspace),
              'fields': {
                'step': {'v': value},
              },
              'hlc': [workspace.clock.nowMs, 0, memberIdToHex(peer.memberId)],
            }),
          );
      workspace.server.injectUnchecked(
        workspace.workspaceId,
        await signedFor(workspace.workspaceId, 'ahead'),
      );
      await a.sync();

      // An earlier version could hold the other Workspace's bytes as this gap,
      // so the held row is given them directly.
      final foreign = await signedFor(_uuid.v4(), 'foreign');
      await (a.database.update(a.database.quarantinedOps)
            ..where((row) => row.reason
                .equals(SyncRejectionReason.authorChainGap.code)))
          .write(QuarantinedOpsCompanion(envelope: Value(foreign)));

      final held = (await a.client.quarantined())
          .where((row) => row.reason == SyncRejectionReason.authorChainGap.code)
          .single;
      final gap =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(gap.resolvedAt, isNull);

      await expectLater(
        a.client.resolveAlarm(gap.id, AlarmResolution.tookUpstream),
        throwsA(isA<StateError>()),
      );

      expect(await _doc(a, workspace), {'step': 'one'});
      final after = (await a.client.quarantined())
          .singleWhere((row) => row.id == held.id);
      expect(after.resolution, isNull);
      final stillStanding =
          (await a.alarmsByKind())[IntegrityAlarmKind.authorChainGap.code]!;
      expect(stillStanding.resolvedAt, isNull);
      expect((await a.client.health()).actionableAlarmCount, 1);
    });

    // --- Keeping ours on a rollback: the upload is in flight ----------------

    /// The rollback recipe: the server forgets a write it had acknowledged.
    ///
    /// Two writes are acknowledged, the server drops the last one, and this
    /// device authors a third — so the flush is refused and the server says it
    /// expects a position this device has already written past.
    Future<IntegrityAlarmRow> rollTheServerBack() async {
      await a.authorLocal(workspace, 'one');
      await a.authorLocal(workspace, 'two');
      await a.sync();
      final ownSeqs = [
        for (final row in await a.loggedOps())
          if (row.authorMemberId == a.identity.memberId) row.seq,
      ]..sort();
      workspace.server.rollbackToSeq(ownSeqs.last - 1);
      await a.authorLocal(workspace, 'three');
      await a.sync();
      return (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
    }

    /// The author positions the server holds under this device's key.
    List<int> serverAuthorSeqs() => [
          for (final op in workspace.server.storedOps)
            if (op.workspaceId == workspace.workspaceId &&
                op.header?.authorMemberId == a.identity.memberId)
              op.header!.authorSeq,
        ];

    /// The outbox rows this device has yet to have acknowledged.
    Future<List<int>> unsentAuthorSeqs() async {
      final rows = await (a.database.select(a.database.outbox)
            ..where((row) => row.sentAt.isNull()))
          .get();
      return [for (final row in rows) row.authorSeq]..sort();
    }

    test('keeping ours on a rollback re-sends this device\'s own writes',
        () async {
      final rollback = await rollTheServerBack();
      expect(rollback.resolvedAt, isNull);
      expect(
        resolutionsOfferedForAlarmRow(rollback),
        [AlarmResolution.keptOurs],
        reason: 'the rollback knows the position to repost from',
      );
      final authoredBefore = await a.client.authoredEnvelopes();

      await a.client.resolveAlarm(rollback.id, AlarmResolution.keptOurs);

      // The decision is recorded; the accusation stands until the upload is
      // acknowledged.
      final decided =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(decided.resolution, AlarmResolution.keptOurs.code);
      expect(decided.resolutionDecidedAt, isNotNull);
      expect(decided.resolvedAt, isNull);

      // Two writes are queued again, so the device is busy rather than broken.
      final unsent = await unsentAuthorSeqs();
      expect(unsent.length, 2);
      final health = await a.client.health();
      expect(health.actionableAlarmCount, 0);
      expect(health.unresolvedAlarmCount, 1);
      expect(health.pendingOpCount, 2);
      expect(
        syncStatusFor(
          enrolment: EnrolmentState.enrolled,
          hasMemberCredential: true,
          health: [health],
        ),
        SyncStatus.syncing,
      );

      final after = await a.sync();

      // The server holds this device's writes again.
      expect(serverAuthorSeqs(), containsAll(unsent));
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(settled.resolvedAt, isNotNull);
      expect(settled.resolution, AlarmResolution.keptOurs.code);
      expect(after.clean, isTrue);
      expect(
        syncStatusFor(
          enrolment: EnrolmentState.enrolled,
          hasMemberCredential: true,
          health: [after],
        ),
        SyncStatus.synced,
      );

      // The same signed bytes: nothing was rebuilt, re-signed or re-numbered.
      final authoredAfter = await a.client.authoredEnvelopes();
      expect(authoredAfter.length, authoredBefore.length);
      for (var index = 0; index < authoredBefore.length; index++) {
        expect(
          sameBytes(authoredAfter[index], authoredBefore[index]),
          isTrue,
          reason: 'op $index is the bytes this device signed the first time',
        );
      }
    });

    test('a flush that read its queue before the answer does not settle it',
        () async {
      final rollback = await rollTheServerBack();
      final from = rollback.repostFromAuthorSeq!;

      // The server holds this device's write at the agreed position again — a
      // restore, the same bytes this device signed. The queued write can go
      // out, so the flush below is accepted.
      final lost = await _outboxEnvelope(a, from);
      workspace.server.injectUnchecked(workspace.workspaceId, lost);

      // A flush is already running when the User answers: it read its queue
      // before the answer, so it carries the queued write and not the re-send
      // the answer asked for.
      final gate = Completer<void>();
      a.link.postGate = gate;
      final flush = a.client.flushOutbox();
      await a.link.postGateReached.future;

      // The User answers while the flush is holding its batch. The gate is
      // released and the flush joined on every path, so a failed answer leaves
      // no upload waiting behind it — and is still the failure that is seen.
      try {
        await a.client.resolveAlarm(rollback.id, AlarmResolution.keptOurs);
      } finally {
        if (!gate.isCompleted) gate.complete();
        a.link.postGate = null;
        await flush;
      }

      // The decision is recorded, but the re-send has not been acknowledged:
      // the flush never carried the bytes from the agreed position.
      final decided =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(decided.resolution, AlarmResolution.keptOurs.code);
      expect(decided.resolvedAt, isNull);
      expect(
        await unsentAuthorSeqs(),
        contains(from),
        reason: 'the write from the agreed position is still queued',
      );
      // The acknowledgement the old flush brought back belongs to the old
      // queue: the write it carried was re-queued with the rest, and the
      // server may have lost it in the rollback the answer is about.
      expect(
        await unsentAuthorSeqs(),
        [from, from + 1],
        reason: 'a pre-answer acknowledgement does not count toward the re-send',
      );

      // The re-send goes out, and only then does the accusation close.
      await a.client.flushOutbox();
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(settled.resolvedAt, isNotNull);
    });

    test('a re-raise behind the settlement does not close the new accusation',
        () async {
      final rollback = await rollTheServerBack();
      final from = rollback.repostFromAuthorSeq!;

      await a.client.resolveAlarm(rollback.id, AlarmResolution.keptOurs);

      // The re-send goes out, and the settlement that follows it is the moment
      // the accusation is closed. A refusal that arrives in that window is a
      // new accusation — the server forgot this device's writes again, and
      // further back — and the answer the User gave was about the smaller one.
      seams.arrival.arrival = (executor) async {
        final store = SyncDatabase(executor);
        await (store.update(store.integrityAlarms)
              ..where((row) => row.id.equals(rollback.id)))
            .write(IntegrityAlarmsCompanion(
          occurrenceCount: Value(rollback.occurrenceCount + 1),
          resolvedAt: const Value(null),
          resolution: const Value(null),
          resolutionDecidedAt: const Value(null),
          repostFromAuthorSeq: Value(from - 1),
        ));
      };

      await a.client.flushOutbox();

      // The new accusation stands: it is a question, and the answer to the
      // older one cannot close it.
      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(after.resolvedAt, isNull);
      expect(after.resolution, isNull);
      expect(after.resolutionDecidedAt, isNull);
      expect(after.occurrenceCount, rollback.occurrenceCount + 1);
      expect(after.repostFromAuthorSeq, from - 1);
      expect((await a.client.health()).actionableAlarmCount, 1);
    });

    test('a re-raise before the answer is recorded leaves the new accusation '
        'and the outbox alone', () async {
      final rollback = await rollTheServerBack();
      final from = rollback.repostFromAuthorSeq!;
      final unsentBefore = await unsentAuthorSeqs();

      // The server forgets this device's writes again while the User is
      // answering: a new accusation, about a position further back, and the
      // answer the User gave was about the smaller one. It lands on the first
      // write to the accusation table — the moment the decision is stamped —
      // which is inside the very transaction that records the answer.
      seams.arrival.arrival = (executor) async {
        final store = SyncDatabase(executor);
        await (store.update(store.integrityAlarms)
              ..where((row) => row.id.equals(rollback.id)))
            .write(IntegrityAlarmsCompanion(
          occurrenceCount: Value(rollback.occurrenceCount + 1),
          resolvedAt: const Value(null),
          resolution: const Value(null),
          resolutionDecidedAt: const Value(null),
          repostFromAuthorSeq: Value(from - 1),
        ));
      };

      await expectLater(
        a.client.resolveAlarm(rollback.id, AlarmResolution.keptOurs),
        throwsA(isA<StateError>()),
        reason: 'the answer was about an accusation that no longer stands',
      );

      // The new accusation stands unanswered: it is a question, and the stale
      // answer cannot close it.
      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(after.resolvedAt, isNull);
      expect(after.resolution, isNull);
      expect(after.resolutionDecidedAt, isNull);
      expect(after.occurrenceCount, rollback.occurrenceCount + 1);
      expect(after.repostFromAuthorSeq, from - 1);

      // And the outbox is untouched: a stale answer queues no range, so the
      // writes the server expects are not re-sent on the old position.
      expect(await unsentAuthorSeqs(), unsentBefore);
      expect((await a.client.health()).actionableAlarmCount, 1);
    });

    test('a server holding a position this device never wrote is offered '
        're-enrolment and nothing else', () async {
      // The other half of the rollback verdict: the server holds a position
      // under this device's key that this device never wrote. There is no
      // agreed position to repost from, so there is nothing to keep posting
      // under the same key — the answer is that this device is set up again
      // under a new one.
      final ahead = await a.identity.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: _uuid.v4(),
          authorMemberId: a.identity.memberId,
          authorKeyId: a.identity.keyId,
          authorSeq: 9,
        ),
        frameBody(Uint8List.fromList(utf8.encode('{"collection":"test"}'))),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, ahead);
      await a.sync();
      await a.authorLocal(workspace, 'mine');
      await peerSession.postOps(
        workspace.workspaceId,
        [await _op(workspace, peer, 'from the peer')],
      );
      await a.sync();

      final rollback =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(rollback.repostFromAuthorSeq, isNull);
      expect(
        resolutionsOfferedForAlarmRow(rollback),
        [AlarmResolution.reEnrolled],
        reason: 'there is no agreed position to repost from, so the only '
            'answer is a new key',
      );
      // *Keep ours* is not offered, and asking for it anyway is refused.
      await expectLater(
        a.client.resolveAlarm(rollback.id, AlarmResolution.keptOurs),
        throwsA(isA<StateError>()),
      );
      // And re-enrolment is not something a client can record: the work is an
      // enrolment, and only the re-enrolment itself records the decision.
      await expectLater(
        a.client.resolveAlarm(rollback.id, AlarmResolution.reEnrolled),
        throwsA(isA<UnsupportedError>()),
      );
    });

    // --- A server only slightly ahead of this device -------------------------

    /// The server holds one write under this device's key that this device never
    /// sent, at the next position, and this device then authors [localWrites]
    /// writes of its own. The refusal that follows names a position this device
    /// has authored but not yet sent.
    Future<IntegrityAlarmRow?> serverHoldsOneWriteThisDeviceNeverSent({
      int localWrites = 1,
    }) async {
      await a.sync();
      final authored = await a.client.authoredEnvelopes();
      final unsent = await a.identity.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: _uuid.v4(),
          authorMemberId: a.identity.memberId,
          authorKeyId: a.identity.keyId,
          authorSeq: authored.length + 1,
          prevAuthorHash: envelopeHash(authored.last),
        ),
        frameBody(Uint8List.fromList(utf8.encode(jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'written elsewhere'},
          },
          'hlc': [workspace.clock.nowMs, 0, a.identity.memberIdHex],
        })))),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, unsent);
      for (var write = 0; write < localWrites; write++) {
        await a.authorLocal(workspace, 'mine $write');
      }
      await a.sync();
      return (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code];
    }

    test('a server one write ahead of this device raises the rollback alarm',
        () async {
      final rollback = await serverHoldsOneWriteThisDeviceNeverSent();

      expect(rollback, isNotNull);
      expect(rollback!.resolvedAt, isNull);
      expect(rollback.authorMemberId, a.identity.memberId);
      expect(rollback.repostFromAuthorSeq, isNull);
      final health = await a.client.health();
      expect(health.pendingOpCount, 1);
      expect(health.clean, isFalse);
      expect(health.actionableAlarmCount, greaterThan(0));
      expect(await unsentAuthorSeqs(), hasLength(1));
    });

    test('the re-enrolment decision is recorded on the server-ahead row and '
        'can be taken back', () async {
      final rollback = await serverHoldsOneWriteThisDeviceNeverSent();
      expect(rollback, isNotNull);
      expect(rollback!.repostFromAuthorSeq, isNull);

      expect(await a.client.recordReEnrolmentDecision(), 1);
      final decided =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(decided.resolution, AlarmResolution.reEnrolled.code);
      expect(decided.resolutionDecidedAt, isNotNull);
      expect(
        resolutionsOfferedForAlarmRow(decided),
        isEmpty,
        reason: 'a decided row is not asked again',
      );

      expect(await a.client.withdrawReEnrolmentDecision(), 1);
      final withdrawn =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(withdrawn.resolution, isNull);
      expect(withdrawn.resolutionDecidedAt, isNull);
      expect(
        resolutionsOfferedForAlarmRow(withdrawn),
        [AlarmResolution.reEnrolled],
        reason: 'the choice is offered again',
      );
    });

    test('the re-enrolment alarm is settled only once this device is a new '
        'Member and nothing is owed', () async {
      final rollback = await serverHoldsOneWriteThisDeviceNeverSent();
      expect(rollback, isNotNull);
      await a.client.recordReEnrolmentDecision();
      final second = await a.clientUnderNewKey();

      // The former key's write is still owed: the server has not
      // acknowledged it, so the accusation is not settled.
      await second.flushOutbox();
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!
            .resolvedAt,
        isNull,
        reason: 'a write the server has not acknowledged is not settled',
      );

      // The write is sent. This device is still the Member the alarm is
      // about, so the accusation is not answered either.
      await (a.database.update(a.database.outbox)
            ..where((row) => row.sentAt.isNull()))
          .write(OutboxCompanion(sentAt: Value(DateTime.utc(2026, 8, 2))));
      await a.client.flushOutbox();
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!
            .resolvedAt,
        isNull,
        reason: 'this device is still the Member the alarm is about',
      );

      // A different Member — the one the re-enrolment makes — settles it.
      await second.flushOutbox();
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!
            .resolvedAt,
        isNotNull,
      );
    });

    test(
        'a server ahead by less than this device\'s unsent writes offers what '
        'the server-ahead case offers', () async {
      final rollback =
          await serverHoldsOneWriteThisDeviceNeverSent(localWrites: 2);
      expect(rollback, isNotNull);
      expect(rollback!.repostFromAuthorSeq, isNull);
      final offered = resolutionsOfferedForAlarmRow(rollback);

      // Now push the same device far ahead, the way the server-ahead case does.
      final far = await a.identity.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: _uuid.v4(),
          authorMemberId: a.identity.memberId,
          authorKeyId: a.identity.keyId,
          authorSeq: 40,
        ),
        frameBody(Uint8List.fromList(utf8.encode('{"collection":"test"}'))),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, far);
      await a.sync();

      final farRow =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(farRow.detail, contains('authoring under'));
      expect(farRow.repostFromAuthorSeq, isNull);
      expect(resolutionsOfferedForAlarmRow(farRow), offered);
    });

    test('a lost response is not a rollback', () async {
      await a.authorLocal(workspace, 'one');
      a.link.dropPostResponse = true;
      await expectLater(a.sync(), throwsA(isA<SyncTransportException>()));
      await a.authorLocal(workspace, 'two');
      await a.sync();

      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code],
        isNull,
      );
      final health = await a.client.health();
      expect(health.pendingOpCount, 0);
      expect(health.clean, isTrue);
    });

    test('a refusal at exactly the next unsent position raises nothing',
        () async {
      final rollback = await rollTheServerBack();
      final repostFrom = rollback.repostFromAuthorSeq;

      // A flush reads its queue, and is held at the gate.
      final gate = Completer<void>();
      a.link.postGate = gate;
      final flush = a.client.flushOutbox();
      await a.link.postGateReached.future;

      // The User answers while it is held: the older rows go back to unsent, so
      // the held flush (which carries only the newest) is refused at exactly the
      // first unsent position. The server is not given the lost write back.
      try {
        await a.client.resolveAlarm(rollback.id, AlarmResolution.keptOurs);
      } finally {
        if (!gate.isCompleted) gate.complete();
        a.link.postGate = null;
        await flush;
      }

      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(after.resolution, AlarmResolution.keptOurs.code);
      expect(after.repostFromAuthorSeq, repostFrom);
      expect(after.resolvedAt, isNull);

      await a.sync();
      final settled =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(settled.resolvedAt, isNotNull);
      expect((await a.client.health()).clean, isTrue);
    });

    test('a rollback again before the upload stands the alarm again', () async {
      final rollback = await rollTheServerBack();
      await a.client.resolveAlarm(rollback.id, AlarmResolution.keptOurs);

      // The server forgets this device's writes again, before the re-send goes
      // out. The refusal is a new accusation, and it takes the decision with
      // it: the last answer was about the writes the server had then.
      workspace.server.rollbackToSeq(0);
      await a.sync();

      final after =
          (await a.alarmsByKind())[IntegrityAlarmKind.ownWritesRollback.code]!;
      expect(after.resolution, isNull);
      expect(after.resolutionDecidedAt, isNull);
      expect(after.resolvedAt, isNull);
      expect((await a.client.health()).actionableAlarmCount, 1);
    });
  });

  // --- An accepted hole: the chain floor bridges what the user accepted -------

  group('an accepted hole', () {
    /// The peer's three content changes, with the server holding the second and
    /// the third back.
    ///
    /// The peer's content positions are 3, 4 and 5 — the enrolment spent the
    /// first two on the register and the grant — so only the first arrives, the
    /// logged head is 3, and the change that never came is at 4.
    Future<
            ({
              Uint8List withheld,
              int withheldTransportSeq,
              Uint8List third,
              int thirdTransportSeq,
            })>
        withholdTwoChanges() async {
      final first = await _op(workspace, peer, 'one');
      final withheld = await _op(workspace, peer, 'two');
      final third = await _op(workspace, peer, 'three');
      final appended = await peerSession.postOps(
        workspace.workspaceId,
        [first, withheld, third],
      );
      workspace.server.omitSeqs.add(appended[1].seq);
      workspace.server.omitSeqs.add(appended[2].seq);
      await a.sync();
      return (
        withheld: withheld,
        withheldTransportSeq: appended[1].seq,
        third: third,
        thirdTransportSeq: appended[2].seq,
      );
    }

    /// The hole the user accepted: the range of the chain that never arrived,
    /// and the hash of the change just past it.
    Future<void> acceptHole({
      required int firstMissingAuthorSeq,
      required int lastMissingAuthorSeq,
      required Uint8List lastMissingEnvelopeHash,
    }) async {
      await a.database.into(a.database.acceptedChainHoles).insert(
            AcceptedChainHolesCompanion.insert(
              workspaceId: a.client.workspaceId,
              authorMemberId: peer.memberId,
              firstMissingAuthorSeq: firstMissingAuthorSeq,
              lastMissingAuthorSeq: lastMissingAuthorSeq,
              lastMissingEnvelopeHash: lastMissingEnvelopeHash,
              // Nothing held this hole down yet: the user accepted it before
              // anything was quarantined for it.
              definingQuarantineOpRowId: 0,
              decidedAt: DateTime.utc(2026, 11, 26),
            ),
          );
    }

    test('a v15 sync store upgrades to the current version and keeps every row',
        () async {
      final directory = Directory.systemTemp.createTempSync('sync-v15-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/sync.sqlite');

      final seed = SyncDatabase(NativeDatabase(file));
      // A v15 store is the one the take-upstream work shipped: it holds the
      // projection marker and neither of the tables that came after it.
      await dropColumnsAddedAfter(seed, 15);
      await seed.customStatement(
        'INSERT INTO integrity_alarms (workspace_id, kind, detail, '
        'occurrence_count, first_detected_at, last_detected_at) '
        "VALUES ('workspace-1', 'own_writes_rollback', 'the server lost a write', "
        "1, '2026-08-01T00:00:00.000Z', '2026-08-01T00:00:00.000Z')",
      );
      await seed.customStatement(
        'INSERT INTO quarantined_ops (workspace_id, reason, detail, envelope, '
        "detected_at) VALUES ('workspace-1', 'bad_signature', 'forged', X'', "
        "'2026-08-01T00:00:00.000Z')",
      );
      await seed.customStatement('PRAGMA user_version = 15');
      await seed.close();

      final upgraded = SyncDatabase(NativeDatabase(file));
      addTearDown(upgraded.close);
      expect(upgraded.schemaVersion, SyncDatabase.supportedSchemaVersion);

      final alarm = await upgraded.select(upgraded.integrityAlarms).getSingle();
      expect(alarm.kind, IntegrityAlarmKind.ownWritesRollback.code);
      expect(alarm.detail, 'the server lost a write');
      expect(alarm.occurrenceCount, 1);

      final quarantine =
          await upgraded.select(upgraded.quarantinedOps).getSingle();
      expect(quarantine.reason, SyncRejectionReason.badSignature.code);
      expect(quarantine.detail, 'forged');

      final holes = await upgraded.select(upgraded.acceptedChainHoles).get();
      expect(
        holes,
        isEmpty,
        reason: 'no hole was accepted before the table existed',
      );
    });

    test('the floor bridges a hole the user accepted', () async {
      final withheld = await withholdTwoChanges();

      // Only the first change arrived, and nothing is accused: the server
      // withheld the rest, so there is nothing to accuse it of yet.
      expect(await _doc(a, workspace), {'step': 'one'});
      expect(await a.alarmsByKind(), isEmpty);
      expect(
        await a.client.effectiveChainHeadSeq(peer.memberId),
        firstPeerContentAuthorSeq,
        reason: 'the logged head is where the chain stops',
      );

      await acceptHole(
        firstMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
        lastMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
        lastMissingEnvelopeHash: envelopeHash(withheld.withheld),
      );

      // The floor now reaches the end of the hole.
      expect(
        await a.client.effectiveChainHeadSeq(peer.memberId),
        firstPeerContentAuthorSeq + 1,
      );
      final holes = await a.client.acceptedChainHoles(
        authorMemberId: peer.memberId,
      );
      expect(holes.single.firstMissingAuthorSeq, firstPeerContentAuthorSeq + 1);
      expect(holes.single.lastMissingAuthorSeq, firstPeerContentAuthorSeq + 1);

      // The change after the hole turns up. It names the hash the hole carries,
      // so it verifies and applies like any other.
      workspace.server.omitSeqs.remove(withheld.thirdTransportSeq);
      await a.sync();

      expect(await _doc(a, workspace), {'step': 'three'});
      final logged = await a.loggedOps();
      final third = logged.firstWhere(
        (row) => row.authorSeq == firstPeerContentAuthorSeq + 2,
      );
      expect(third.appliedAt, isNotNull);
      expect(third.refusedReason, isNull);
      expect(await a.alarmsByKind(), isEmpty);
      expect(await a.client.quarantined(), isEmpty);
    });

    test('a hole with the wrong hash refuses the change after it', () async {
      final withheld = await withholdTwoChanges();

      await acceptHole(
        firstMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
        lastMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
        // A hash no change ever signed for.
        lastMissingEnvelopeHash:
            Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x7f)),
      );

      workspace.server.omitSeqs.remove(withheld.thirdTransportSeq);
      await a.sync();

      // The change after the hole does not name the hash the hole claims, so it
      // is refused under its own name and nothing is applied.
      final refused = await a.client.quarantined();
      expect(
        refused.single.reason,
        SyncRejectionReason.prevAuthorHashMismatch.code,
      );
      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.prevAuthorHashMismatch.code],
        isNotNull,
      );
      expect(await _doc(a, workspace), {'step': 'one'});
    });

    test('a hole that does not start at the head bridges nothing', () async {
      final withheld = await withholdTwoChanges();

      // The hole starts one position later than the head's next position, so
      // the walk from the head never reaches it.
      await acceptHole(
        firstMissingAuthorSeq: firstPeerContentAuthorSeq + 2,
        lastMissingAuthorSeq: firstPeerContentAuthorSeq + 2,
        lastMissingEnvelopeHash: envelopeHash(withheld.third),
      );

      expect(
        await a.client.effectiveChainHeadSeq(peer.memberId),
        firstPeerContentAuthorSeq,
        reason: 'a hole that does not start at the head is not a bridge',
      );
    });

    test('a missing change that arrives later fills the hole', () async {
      final withheld = await withholdTwoChanges();
      await acceptHole(
        firstMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
        lastMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
        lastMissingEnvelopeHash: envelopeHash(withheld.withheld),
      );
      workspace.server.omitSeqs.remove(withheld.thirdTransportSeq);
      await a.sync();
      expect(await _doc(a, workspace), {'step': 'three'});

      // The change the hole stands for turns up after all.
      workspace.server.omitSeqs.remove(withheld.withheldTransportSeq);
      await a.client.resetCursorForReplay();
      await a.sync();

      final logged = await a.loggedOps();
      final filled = logged.where(
        (row) => row.authorSeq == firstPeerContentAuthorSeq + 1,
      );
      expect(filled, hasLength(1));
      expect(filled.single.envelope, withheld.withheld);
      expect(
        await _doc(a, workspace),
        {'step': 'three'},
        reason: 'the later change still wins; the filled one is older history',
      );
      expect(await a.alarmsByKind(), isEmpty);
    });

    test('a different change at a position inside the hole is refused', () async {
      final withheld = await withholdTwoChanges();
      await acceptHole(
        firstMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
        lastMissingAuthorSeq: firstPeerContentAuthorSeq + 1,
        lastMissingEnvelopeHash: envelopeHash(withheld.withheld),
      );
      workspace.server.omitSeqs.remove(withheld.thirdTransportSeq);
      await a.sync();

      // A different envelope minted at the position the missing change held.
      final forgedAlternate = await peer.nextEnvelope(
        workspace.workspaceId,
        authorSeq: firstPeerContentAuthorSeq + 1,
        advance: false,
        payloadJson: jsonEncode({
          'collection': _harnessCollection,
          'id': _docId(workspace),
          'fields': {
            'step': {'v': 'forged'},
          },
          'hlc': [workspace.clock.nowMs + 1, 0, memberIdToHex(peer.memberId)],
        }),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, forgedAlternate);
      await a.sync();

      expect(
        (await a.alarmsByKind())[IntegrityAlarmKind.authorChainRewrite.code],
        isNotNull,
      );
      expect(
        (await a.loggedOps())
            .where((row) => row.authorSeq == firstPeerContentAuthorSeq + 1),
        isEmpty,
      );
      expect(await _doc(a, workspace), {'step': 'three'});
    });
  });

  // --- AC 3: refusals are inspectable and survive restart -------------------

  test('quarantine rows and alarms survive a restart', () async {
    final device = await SimDevice.create(
      label: 'R',
      userId: workspace.userId,
      server: workspace.server,
      clock: workspace.clock,
      passphrase: workspace.passphrase,
      fileBacked: true,
    );
    addTearDown(device.close);
    await device.sync();

    peer.lastEnvelopeHash =
        Uint8List.fromList(List<int>.filled(prevAuthorHashBytes, 0x5a));
    workspace.server.injectUnchecked(
      workspace.workspaceId,
      await _op(workspace, peer, 'forged linkage'),
    );
    await device.sync();
    expect(await device.client.quarantined(), isNotEmpty);

    final reopened = await device.reopenSyncStore();

    final refused = await reopened.quarantined();
    expect(refused.single.reason, SyncRejectionReason.prevAuthorHashMismatch.code);
    expect(refused.single.envelope, isNotEmpty);
    final alarms = await reopened.integrityAlarms();
    expect(
      alarms.single.kind,
      IntegrityAlarmKind.prevAuthorHashMismatch.code,
    );
    // The stream re-emits over the reopened store, so a relaunched app surfaces
    // what the previous run refused rather than starting clean.
    expect((await reopened.watchIntegrityAlarms().first).single.kind,
        IntegrityAlarmKind.prevAuthorHashMismatch.code);
    expect((await reopened.health()).unresolvedAlarmCount, 1);
  });

  // --- Regression guards ----------------------------------------------------

  test('a reducer-guard refusal is logged, and does not false-gap the next op',
      () async {
    // Without logging the refused envelope, the author's honest next op would
    // read as a chain gap — a fail-closed rule turning into a fault of its own.
    final future = workspace.clock.nowMs + 3600000;
    final refusedEnvelope = await peer.nextEnvelope(
      workspace.workspaceId,
      payloadJson: jsonEncode({
        'collection': _harnessCollection,
        'id': _docId(workspace),
        'fields': {
          'step': {'v': 'from the future'},
        },
        'hlc': [future, 0, memberIdToHex(peer.memberId)],
      }),
    );
    final honest = await _op(workspace, peer, 'honest');
    await peerSession.postOps(workspace.workspaceId, [refusedEnvelope, honest]);

    await a.sync();

    // The honest successor applied: no gap was manufactured.
    expect(await _doc(a, workspace), {'step': 'honest'});
    expect(await a.alarmsByKind(), isEmpty);
    expect(
      (await a.client.quarantined()).single.reason,
      SyncRejectionReason.hlcInTheFuture.code,
    );

    final logged = await a.loggedOps();
    final refusedRow =
        logged.firstWhere((row) => row.authorSeq == firstPeerContentAuthorSeq);
    expect(refusedRow.refusedReason, SyncRejectionReason.hlcInTheFuture.code);
    expect(refusedRow.appliedAt, isNull, reason: 'logged as evidence, never applied');
    final appliedRow =
        logged.firstWhere((row) => row.authorSeq == firstPeerContentAuthorSeq + 1);
    expect(appliedRow.appliedAt, isNotNull);
    expect(appliedRow.refusedReason, isNull);

    // The refused timestamp did not drag the local clock with it: a guard that
    // poisons the clock it just defended is no guard at all.
    expect(a.hlc.send().wallMs, lessThan(future));
  });

  test('honest multi-device convergence is untouched by the verifier', () async {
    await peerSession.postOps(
      workspace.workspaceId,
      [await _op(workspace, peer, 'from the peer')],
    );
    await a.preferences.set('theme', '"dark"');
    await workspace.syncAll();

    for (final device in workspace.devices) {
      expect(await device.client.quarantined(), isEmpty, reason: device.label);
      expect(await device.alarmsByKind(), isEmpty, reason: device.label);
      expect((await device.client.health()).clean, isTrue, reason: device.label);
      for (final row in await device.loggedOps()) {
        expect(row.appliedAt, isNotNull, reason: '${device.label} seq ${row.seq}');
        expect(row.refusedReason, isNull);
      }
    }
    expect(await _doc(workspace.b, workspace), {'step': 'from the peer'});
    expect(await workspace.b.preferences.get('theme'), '"dark"');
  });
}
