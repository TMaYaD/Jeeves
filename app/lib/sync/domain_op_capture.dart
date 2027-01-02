/// The seam every DAO write path describes its domain effect through.
///
/// The production binding is [WorkspaceRoutingOpCapture]: one instance built at
/// the `GtdDatabase` construction site, buffering the ops it is handed until the
/// enrolment decision is made — bound to this device's two Workspace clients once
/// it is enrolled (which drains the buffer), settled silent once it is not (which
/// discards it). A *decision*, never launch timing, disposes of an op, so a write
/// on the very first turn of a cold start cannot fall through the window before
/// the lifecycle binds. [NoopDomainOpCapture] remains what a caller passes when it
/// means "never author", which is every test that is not about capture.
///
/// **The scope is the transaction.** `GtdDatabase.capturing` runs its body
/// inside a real transaction, so a capture scope and a transaction have the
/// same lifetime. Calls made inside it accumulate and are emitted only once the
/// transaction commits — a rolled-back write is never signed and queued, and a
/// committed write can never lose its op (the two directions issue #598
/// closed). The flush coalesces every write to one entity within the scope into
/// a single op, so a method that touches a row three times authors one op, not
/// three. A bare `GtdDatabase.transaction` opened outside a capturing zone is
/// refused; the projector's op-free writes use `GtdDatabase.uncapturedTransaction`.
/// That guard binds db-object callers only (a DAO is a `DatabaseAccessor`, so a
/// DAO-internal bare `transaction` would dispatch past the override) — moot in
/// practice, since no DAO spells `transaction`.
///
/// **A scope is named by its token and found by its zone.** Two `capturing`
/// calls overlap routinely: `capturing` opens its scope as its first synchronous
/// statement, while a drift body cannot run until `transaction` has awaited
/// `ensureOpen`, so two un-awaited calls always both open before either body
/// runs. Neither "the innermost scope" nor "the scope begun most recently"
/// therefore names the scope a write belongs to. The token names one exact scope
/// for closing it, and the zone `capturing` runs its body in carries that same
/// token — so a described effect is filed into the scope of the execution
/// context that described it, at any nesting depth and across every `await`
/// (see [CaptureScope] and [DomainOpCapture.runInScope]).
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:drift/drift.dart' show GeneratedDatabase;

import 'collection_codecs.dart' show userPreferencesCollection;
import 'host/change.dart';
import 'hlc.dart';
import 'ids.dart' show preferenceEntityId;
import 'sync_client.dart';
import 'sync_rejection.dart';

/// One coalesced domain effect, ready to be authored as an op.
class CapturedOp {
  CapturedOp._(this.collection, this.entityId);

  final String collection;
  final String entityId;

  final Map<String, Object?> fields = <String, Object?>{};
  bool tombstone = false;

  /// The clock the sync host stamped on this effect at commit, when it came from
  /// the host. Null for an effect described straight through the seam.
  Hlc? clock;

  /// The clock of the link this removal removes, when the removal is re-asserted
  /// at an earlier clock rather than stamped with the clock of the removal.
  ///
  /// A removal says "this link is gone", and the link's own clock is when it was
  /// last asserted. A removal stamped with the removing device's *fresh* clock
  /// would also say "and nothing after this ever happened", burying a later
  /// assignment made elsewhere while the repair was in flight. So a repair's
  /// removal carries the link's clock, and the op's own fresh clock says when
  /// the repair happened.
  ///
  /// Null for every other effect, including an ordinary user-initiated
  /// removal — that one is about the removal, not about an earlier link.
  Hlc? reassertedTombstoneClock;

  /// The clock these fields were first asserted at, for a write that carries an
  /// earlier assertion over to this entity. The fields keep it whole, member
  /// included, and the op's own fresh clock says when the write was carried
  /// over. Null for every other effect.
  Hlc? assertedAt;

  @override
  String toString() => tombstone
      ? 'CapturedOp($collection/$entityId, tombstone)'
      : 'CapturedOp($collection/$entityId, $fields)';
}

/// A handle to one open capture scope.
///
/// Scopes are **token-bound**, not a bare stack of marks, because two
/// `capturing` calls can be in flight at once: each awaits its own body, but
/// nothing stops two un-awaited callers from overlapping. A stack that closed
/// "the innermost scope" closed whichever scope opened *last* — so an
/// overlapping rollback discarded the other scope's bookkeeping, left its own
/// rolled-back writes in the buffer, and the other scope's commit signed them.
/// A token names one exact scope, so a rollback can only ever discard the writes
/// recorded in that scope.
///
/// A token alone cannot say which of two overlapping scopes a *write* belongs
/// to, nor which scope a nested one nests inside. Both of those are answered by
/// the zone the token rides in, so overlapping scopes are strangers rather than
/// relatives; see [DomainOpCapture.runInScope].
class CaptureScope {
  CaptureScope._(this._parent);

  /// The scope this one's execution context was inside when it began, if any —
  /// its real enclosing scope, because the ambient scope is the zone's and a
  /// stranger's scope is never ambient here. Recorded at begin, so a later
  /// out-of-order close cannot re-parent anybody.
  final CaptureScope? _parent;

  /// This scope's own buffer. Ops merge into the parent's on commit, so the
  /// coalescing a flat buffer gave across nested scopes is preserved.
  final List<CapturedOp> _pending = <CapturedOp>[];

  bool _isOpen = true;

  /// The clock the sync host stamped on this scope's effect on the entity, or
  /// null when it stamped none. Set by [DomainOpCapture.stageInTransaction], so
  /// it can be read once the outermost scope has committed.
  Hlc? stampOf(String collection, String entityId) {
    for (final op in _pending) {
      if (op.collection == collection && op.entityId == entityId) {
        return op.clock;
      }
    }
    return null;
  }

  /// The innermost still-open ancestor this one's ops belong to on commit, or
  /// null when no ancestor is still open and this scope must therefore flush.
  ///
  /// Every ancestor here is a genuine one: [_parent] is the scope of the
  /// execution context this scope began in, so an *overlapping* scope is not an
  /// ancestor at all and its commit can never be handed these ops. Real nesting
  /// is LIFO — a nested `capturing` is awaited inside its parent's body — so
  /// walking past a closed ancestor is a safety net rather than a case
  /// `GtdDatabase.capturing` produces: a caller driving [beginScope] by hand can
  /// close an outer scope early, and these ops must then flush on their own
  /// rather than merge into a buffer nobody will emit.
  CaptureScope? get _flushTarget {
    for (var scope = _parent; scope != null; scope = scope._parent) {
      if (scope._isOpen) return scope;
    }
    return null;
  }
}

/// What a DAO write path calls; what a transaction scope flushes.
///
/// [write] and [tombstone] are the two verbs of the log — an assertion of
/// fields, and a deletion that is an op rather than row absence. The three
/// lifecycle members are how the buffer-until-commit rule is enforced;
/// [GtdDatabase.capturing] is the only caller that should touch them.
abstract interface class DomainOpCapture {
  /// Assert [fields] on `(collection, entityId)`: snake_case column names,
  /// values already encoded per `collection_codecs.dart`.
  ///
  /// [assertedAt] is for a write that carries an earlier assertion over to
  /// another entity: it is ordered as made then, not now, so a choice made
  /// since and not yet delivered here still wins. Null for every other write.
  void write({
    required String collection,
    required String entityId,
    required Map<String, Object?> fields,
    Hlc? assertedAt,
  });

  /// Delete `(collection, entityId)` — a tombstone op, never row absence.
  ///
  /// [reassertAt] names the clock the removal is *about*, for a removal that
  /// removes a link rather than an entity: the removal is re-asserted at that
  /// clock, so a later assignment of the same link beats it. Null for an
  /// ordinary removal, which is stamped with the clock of the removal itself.
  ///
  /// [identityFields] say which row the deletion is about, for a deletion whose
  /// row stays behind. They travel at the tombstone's own clock, so the merge
  /// hides them and they revive nothing.
  void tombstone({
    required String collection,
    required String entityId,
    Hlc? reassertAt,
    Map<String, Object?> identityFields = const {},
  });

  /// The scope this execution context is in, or null: what a caller keeps to
  /// ask [CaptureScope.stampOf] about its own write.
  CaptureScope? get currentScope;

  /// The clock merge state holds for each field of `(collection, entityId)`,
  /// once every write waiting to be merged is in. Null where nothing can be
  /// told: no sync host, so no write of another device can arrive.
  ///
  /// Call it outside a capture scope: it may write the domain store.
  Future<Map<String, Hlc>?> heldClocks(String collection, String entityId);

  /// Open a capture scope, returning the token that closes it. Scopes nest;
  /// only the outermost flushes.
  ///
  /// The new scope's parent is the scope ambient at this call — so call it
  /// *outside* the [runInScope] that makes it ambient, which is what makes a
  /// nested `capturing` a child of its enclosing one and two overlapping
  /// top-level calls strangers.
  CaptureScope beginScope();

  /// Run [body] with [scope] as the ambient capture scope: the scope [write] and
  /// [tombstone] file into, and the scope a [beginScope] made inside [body]
  /// parents to.
  ///
  /// Ambient rather than a parameter on the write verbs because attribution has
  /// to reach write sites that do not exist yet: threading a handle would need a
  /// forgettable optional parameter on `capturing` and on every public DAO
  /// method, and a forgotten one is silently the misattribution this exists to
  /// prevent.
  ///
  /// A `null` [scope] **masks**: nothing is ambient inside [body], so a
  /// described effect throws instead of being filed into the enclosing scope.
  /// That is how `GtdDatabase.uncapturedTransaction` and schema migrations make
  /// "authors nothing" enforced rather than incidental.
  Future<T> runInScope<T>(CaptureScope? scope, Future<T> Function() body);

  /// Called by [GtdDatabase.capturing] at the end of the **outermost** body,
  /// still inside the transaction: the point at which a binding may write the
  /// scope's coalesced effects into the same store the domain rows went to, so the
  /// two commit or roll back together. A nested scope is not asked — it merges into
  /// its parent, which is.
  Future<void> stageInTransaction(CaptureScope scope, GeneratedDatabase db);

  /// Close [scope], emitting its coalesced ops when it was the outermost and
  /// merging them into its parent otherwise. Awaited inside the same
  /// continuation as the commit so op authoring order matches domain write
  /// order.
  Future<void> commitScope(CaptureScope scope);

  /// Abandon [scope], discarding everything recorded inside it.
  void rollbackScope(CaptureScope scope);
}

/// The constructor default: records nothing, emits nothing.
///
/// **Not the production binding** — production wires
/// [WorkspaceRoutingOpCapture] into `GtdDatabase` via `domainOpCaptureProvider`
/// (see `providers/database_provider.dart`). `GtdDatabase`'s `opCapture`
/// parameter falls back to `NoopDomainOpCapture` for any direct
/// `GtdDatabase(...)` caller that omits it (`database/gtd_database.dart`),
/// capture-related tests included.
class NoopDomainOpCapture implements DomainOpCapture {
  const NoopDomainOpCapture();

  @override
  void write({
    required String collection,
    required String entityId,
    required Map<String, Object?> fields,
    Hlc? assertedAt,
  }) {}

  @override
  void tombstone({
    required String collection,
    required String entityId,
    Hlc? reassertAt,
    Map<String, Object?> identityFields = const {},
  }) {}

  @override
  CaptureScope? get currentScope => null;

  @override
  Future<Map<String, Hlc>?> heldClocks(
          String collection, String entityId) async =>
      null;

  @override
  CaptureScope beginScope() => _scope;

  @override
  Future<void> commitScope(CaptureScope scope) async {}

  @override
  Future<void> stageInTransaction(CaptureScope scope, GeneratedDatabase db) async {}

  @override
  void rollbackScope(CaptureScope scope) {}

  /// Reads no zone and needs none: nothing is recorded, so there is no
  /// attribution to get right. The body runs in the caller's own zone.
  @override
  Future<T> runInScope<T>(CaptureScope? scope, Future<T> Function() body) =>
      body();

  /// One shared token: the no-op keeps no state, so there is nothing for a
  /// per-call token to identify, and every DAO write path opens a scope.
  static final CaptureScope _scope = CaptureScope._(null);
}

/// Buffering, coalescing and scope bookkeeping — shared by every real binding.
///
/// Coalescing is order-sensitive on purpose: within one transaction a tombstone
/// clears the fields accumulated before it, and a later write revives the
/// entity and clears the tombstone. The emitted op is therefore the
/// transaction's *net* effect on that entity, which is what a single HLC can
/// honestly represent (a tombstone and a field write sharing one clock would
/// leave the field hidden).
abstract class BufferedDomainOpCapture implements DomainOpCapture {
  /// Where the live scope rides. **Per instance**, so two seam instances can
  /// never read each other's scope even when one's zone nests inside the other's.
  final Object _scopeZoneKey = Object();

  /// The scope of the execution context this call is in, or null when none is —
  /// which includes a [runInScope] that deliberately masked one.
  CaptureScope? get _ambientScope =>
      Zone.current[_scopeZoneKey] as CaptureScope?;

  @override
  Future<T> runInScope<T>(CaptureScope? scope, Future<T> Function() body) =>
      runZoned(body, zoneValues: {_scopeZoneKey: scope});

  /// Emit one coalesced op. Called in recorded order, after commit.
  Future<void> emit(CapturedOp op);

  /// A write that coalesced away to nothing (all its fields overwritten by a
  /// later tombstone, then revived with no fields) carries no effect.
  static bool _hasEffect(CapturedOp op) => op.tombstone || op.fields.isNotEmpty;

  static CapturedOp _slotIn(
    CaptureScope scope,
    String collection,
    String entityId,
  ) {
    for (var index = scope._pending.length - 1; index >= 0; index--) {
      final candidate = scope._pending[index];
      if (candidate.collection == collection && candidate.entityId == entityId) {
        return candidate;
      }
    }
    final fresh = CapturedOp._(collection, entityId);
    scope._pending.add(fresh);
    return fresh;
  }

  /// The buffer this effect belongs in: the ambient scope's, never "the scope
  /// begun most recently".
  ///
  /// Absent or already closed ⇒ **throw**. Fail closed, because the alternative
  /// is the failure this seam exists to prevent: a dropped op leaves a committed
  /// local row that nothing will ever author, invisible and unrecoverable, while
  /// a throw is loud and local to the call site that caused it.
  CapturedOp _slotFor(String collection, String entityId) {
    final scope = _ambientScope;
    if (scope == null) {
      throw StateError(
        'Domain effect described outside a capture scope: $collection/$entityId. '
        'Wrap the DAO write path in GtdDatabase.capturing.',
      );
    }
    if (!scope._isOpen) {
      throw StateError(
        'Domain effect described in a closed capture scope: '
        '$collection/$entityId. The scope this execution context belongs to has '
        'already committed or rolled back, so the effect would never be '
        'authored; describe it inside the scope that owns the write.',
      );
    }
    return _slotIn(scope, collection, entityId);
  }

  @override
  void write({
    required String collection,
    required String entityId,
    required Map<String, Object?> fields,
    Hlc? assertedAt,
  }) {
    final slot = _slotFor(collection, entityId);
    slot.assertedAt = assertedAt;
    slot.tombstone = false;
    slot.fields.addAll(fields);
    // A write revives the link, so the net effect is no longer the removal —
    // and the clock that removal named would bury this write.
    slot.reassertedTombstoneClock = null;
  }

  @override
  void tombstone({
    required String collection,
    required String entityId,
    Hlc? reassertAt,
    Map<String, Object?> identityFields = const {},
  }) {
    final slot = _slotFor(collection, entityId);
    slot.tombstone = true;
    slot.assertedAt = null;
    slot.fields
      ..clear()
      ..addAll(identityFields);
    // The later tombstone is the net effect, and it replaces the clock an
    // earlier one named: a plain tombstone says nothing about an earlier clock.
    slot.reassertedTombstoneClock = reassertAt;
  }

  @override
  CaptureScope? get currentScope => _ambientScope;

  @override
  Future<Map<String, Hlc>?> heldClocks(
          String collection, String entityId) async =>
      null;

  @override
  CaptureScope beginScope() => CaptureScope._(_ambientScope);

  @override
  Future<void> stageInTransaction(CaptureScope scope, GeneratedDatabase db) async {}

  /// Whether [scope] is the outermost open scope — the one whose commit flushes.
  bool isOutermost(CaptureScope scope) => scope._flushTarget == null;

  /// [scope]'s coalesced effects that carry any effect, in recorded order.
  List<CapturedOp> effectsOf(CaptureScope scope) =>
      [for (final op in scope._pending) if (_hasEffect(op)) op];

  @override
  Future<void> commitScope(CaptureScope scope) async {
    _close(scope);
    final parent = scope._flushTarget;
    if (parent != null) {
      // Replaying through the same two verbs is what keeps a nested write to an
      // entity the parent already touched one op rather than two.
      for (final op in scope._pending) {
        if (!_hasEffect(op)) continue;
        final slot = _slotIn(parent, op.collection, op.entityId);
        slot.tombstone = op.tombstone;
        slot.assertedAt = op.assertedAt;
        if (op.tombstone) {
          slot.fields
            ..clear()
            ..addAll(op.fields);
          // The clock travels with the tombstone it belongs to.
          slot.reassertedTombstoneClock = op.reassertedTombstoneClock;
        } else {
          slot.fields.addAll(op.fields);
          slot.reassertedTombstoneClock = null;
        }
      }
      return;
    }
    for (final op in scope._pending) {
      if (!_hasEffect(op)) continue;
      await emit(op);
    }
  }

  @override
  void rollbackScope(CaptureScope scope) {
    _close(scope);
    scope._pending.clear();
  }

  void _close(CaptureScope scope) {
    if (!scope._isOpen) {
      throw StateError('Capture scope closed twice.');
    }
    scope._isOpen = false;
  }
}

/// One client, every collection: the single-Workspace binding the harness and the
/// capture-contract tests drive. Production uses [WorkspaceRoutingOpCapture],
/// which cannot mis-route a preference write.
class SyncOpCapture extends BufferedDomainOpCapture {
  SyncOpCapture(this.client);

  final SyncClient client;

  @override
  Future<void> emit(CapturedOp op) async {
    // An earlier clock, of a removal or of the fields, needs the op class that
    // can carry it beside the op's own — a class-1 op has no room for it.
    final reassertAt = op.reassertedTombstoneClock;
    if (reassertAt != null) {
      await client.captureReassertedTombstone(
        collection: op.collection,
        entityId: op.entityId,
        tombstoneClock: reassertAt,
        fields: op.fields,
        clock: op.clock,
      );
      return;
    }
    final assertedAt = op.assertedAt;
    if (assertedAt != null) {
      await client.captureReassertedFields(
        collection: op.collection,
        entityId: op.entityId,
        fieldClock: assertedAt,
        fields: op.fields,
        clock: op.clock,
      );
      return;
    }
    await client.capture(
      collection: op.collection,
      entityId: op.entityId,
      fields: op.fields,
      tombstone: op.tombstone,
    );
  }
}

/// Which disposition the routing seam has reached for the ops it is handed.
///
/// The seam is constructed at process start — before sign-in, before the
/// enrolment status has even been read — so its very first state is *neither*
/// "author" nor "drop" but "not yet decided". What disposes of an op is the
/// **decision**, never launch timing: an op emitted before the decision is held,
/// not lost, so no write can fall through the window between the store becoming
/// writable and the lifecycle reaching its bind step.
enum _CaptureDecision {
  /// The enrolment decision has not been made yet. Emitted ops accumulate in
  /// [WorkspaceRoutingOpCapture._pending] until [WorkspaceRoutingOpCapture.bind]
  /// or [WorkspaceRoutingOpCapture.unbind] settles it.
  undecided,

  /// Enrolled: route each op to its Workspace client and author it.
  bound,

  /// Not enrolled (or signed out): author nothing, drop the pending buffer.
  silent,
}

/// The production binding: routes each coalesced effect to the Workspace whose
/// log its entity id belongs to, buffering until the enrolment decision is made
/// and dropping once it is made "author nothing".
///
/// Four reasons this exists rather than `SyncOpCapture(client)`:
///
/// * **Routing.** `UserPreferencesDao` describes its effects into
///   `user_preferences`, whose entity id is `uuid5(preferences_workspace_id,
///   key)`. An op authored into the *GTD* Workspace would land in a log whose id
///   derivation nobody there shares, so two devices would converge on an id
///   neither Workspace holds. Everything else goes to the default Workspace.
/// * **Whose preference.** The preferences Workspace belongs to *one* user, and
///   a row stored under another user id — the signed-out `'local'` id, or a
///   previous account's — derives its entity id from that other user's
///   preferences Workspace. Routing it by collection alone would put it on the
///   account's log under another user's id, where the account's other devices
///   would read it. A preference is authored only when its key derives to its
///   entity id in the bound Workspace.
/// * **Late binding.** `GtdDatabase` is constructed at process start — before
///   sign-in, before enrolment — so at construction there is no client to route
///   to. `sync_lifecycle.dart` [bind]s it once a device is enrolled, and
///   [unbind] settles it silent on sign-out or an un-enrolled launch.
/// * **A decision, never timing, disposes of an op.** The seam exists before the
///   app can render a frame, so an enrolled device that writes on the very first
///   turn of a cold start must not lose that write to the async chain the
///   lifecycle runs before it reaches [bind]. While [undecided] every emitted op
///   is buffered; [bind] drains the buffer in write order (authoring each, firing
///   [onOpAuthored] so the debounced flush is scheduled) before any live op; and
///   [unbind] discards it, handing the host-clocked ops it will never author
///   back to the sync host. A write landing mid-drain is appended behind the
///   pending tail, so authoring order always matches domain write order.
///
/// * **A settled change is reported.** The sync host keeps a record of every
///   change that still needs an op, and that record is noise once the op has
///   been authored or refused for good. The bridge reports each settled change
///   to [onChangeAuthoredOrRefused] — the authored one and the refused one
///   alike, and nothing else — so the host can forget it.
///
/// It extends [BufferedDomainOpCapture] rather than reimplementing the buffer, so
/// scope, coalescing and rollback semantics are the ones every other binding is
/// tested under; only [emit] varies.
class WorkspaceRoutingOpCapture extends BufferedDomainOpCapture {
  SyncClient? _gtdClient;
  SyncClient? _preferencesClient;

  _CaptureDecision _decision = _CaptureDecision.undecided;

  /// Coalesced ops emitted before the enrolment decision, in emission order.
  /// Drained by [bind], discarded by [unbind]. Also the holding pen for a write
  /// that lands while [bind] is mid-drain, so it authors behind the tail rather
  /// than jumping the queue.
  final List<CapturedOp> _pending = <CapturedOp>[];

  /// True while [bind] is draining [_pending]. A live [emit] during the drain
  /// must append rather than author directly, or it would author ahead of ops
  /// buffered before it and break the write-order contract.
  bool _draining = false;

  /// Called after each authored op, so a caller can schedule an outbox flush
  /// without this class knowing what a flush is. Never called for a dropped op,
  /// and never for a buffered one — it fires at authoring, which for a buffered
  /// op is when [bind] drains it.
  void Function()? onOpAuthored;

  /// Where the changes this bridge will never author are handed back, so the
  /// sync host can take their clocks back under the device node id.
  ///
  /// A change the bridge drops leaves a clock in merge state that names a
  /// member no op ever carried, and only the host can re-stamp it. Null until
  /// the host is wired up, which is a bridge that reports nothing.
  Future<void> Function(List<UnauthoredClock> unauthored)? onChangesLeftUnauthored;

  /// Where a change this bridge has settled is reported, so the sync host can
  /// forget that it still needs an op.
  ///
  /// A change is settled when the wire has taken it or refused it for good:
  /// either way no op will ever carry it, so the host's record of it has
  /// nothing left to say. A change the bridge merely *holds* — buffered while
  /// the enrolment decision is unmade — is not settled, and neither is one
  /// whose capture failed for a reason that is not a refusal.
  ///
  /// Null until the host is wired up, which is a bridge that reports nothing.
  Future<void> Function(UnauthoredClock settled)? onChangeAuthoredOrRefused;

  /// The tail of the hand-back chain: every report made so far, in order.
  Future<void> _handBackTail = Future<void>.value();

  /// Completes once every op left unauthored so far has been reported.
  Future<void> get unauthoredHandedBack => _handBackTail;

  /// Report [ops] as changes this bridge will never author.
  ///
  /// Only the host-clocked ones: an op described straight through the seam
  /// carries no clock, so there is nothing in merge state to take back.
  ///
  /// The reports are chained, so one sink call follows another in the order the
  /// reports were made, and a sink that fails does not strand the ones behind
  /// it.
  Future<void> _leaveUnauthored(List<CapturedOp> ops) {
    final sink = onChangesLeftUnauthored;
    final clocks = <UnauthoredClock>[
      for (final op in ops)
        if (op.clock != null)
          (
            collection: op.collection,
            entityId: op.entityId,
            clock: op.clock!,
            // A removal re-asserted at an earlier clock is about the link that
            // clock names, so the clock it is about travels with it: the host
            // reads it to tell such a removal from a plain one, whose clock is
            // its own.
            tombstoneClock: op.reassertedTombstoneClock ??
                (op.tombstone ? op.clock! : null),
          ),
    ];
    if (sink == null || clocks.isEmpty) return _handBackTail;
    return _handBackTail = _handBackTail.then((_) async {
      try {
        await sink(clocks);
      } on Object catch (error) {
        debugPrint('op-log bridge: handing back unauthored clocks failed — $error');
      }
    });
  }

  bool get isBound => _decision == _CaptureDecision.bound;

  /// Settle the decision to "author": record the clients, arm [onOpAuthored]
  /// (before the drain, so buffered ops schedule the flush they need), and drain
  /// the pending buffer in write order. Awaited by the lifecycle so a caller can
  /// know the buffer is flushed.
  Future<void> bind({
    required SyncClient gtdClient,
    required SyncClient preferencesClient,
    void Function()? onOpAuthored,
  }) async {
    _gtdClient = gtdClient;
    _preferencesClient = preferencesClient;
    if (onOpAuthored != null) this.onOpAuthored = onOpAuthored;
    _decision = _CaptureDecision.bound;
    await _drainPending();
  }

  /// Settle the decision to "author nothing": drop the clients, discard the
  /// pending buffer, and drop every op from here on. Idempotent — a second call,
  /// or a call from [_CaptureDecision.undecided], is a no-op beyond clearing.
  /// A scope open across the transition still closes cleanly; its ops are
  /// dropped. A later [bind] authors only the writes made after it.
  ///
  /// The host-clocked ops it discards are handed back to the sync host, so
  /// their clocks stop naming a member no op ever carried. The report is not
  /// awaited: this stays synchronous, and [unauthoredHandedBack] is how a
  /// caller waits for it.
  void unbind() {
    _gtdClient = null;
    _preferencesClient = null;
    unawaited(_leaveUnauthored(List.of(_pending)));
    _pending.clear();
    _decision = _CaptureDecision.silent;
  }

  Future<void> _drainPending() async {
    _draining = true;
    try {
      while (_pending.isNotEmpty) {
        // A deactivate can land mid-drain (its synchronous `unbind` clears the
        // list and settles silent): stop rather than author into a nulled client
        // for an account nobody is signed into any more.
        if (_decision != _CaptureDecision.bound) {
          _pending.clear();
          return;
        }
        final op = _pending.removeAt(0);
        try {
          await _author(op);
        } on Object {
          // Skip-and-continue: a buffered op `capture()` refuses (#573) is a
          // permanent anomaly on that one entity, not a reason to strand every
          // op queued behind it — the same stance as "a refusal does not hold
          // the marker open".
          continue;
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> _author(CapturedOp op) async {
    final client = op.collection == userPreferencesCollection
        ? _preferencesClient
        : _gtdClient;
    if (client == null) return;
    // A preference's entity id is derived from the preferences Workspace of the
    // user the row is stored under, so a row written under another user id —
    // the signed-out `'local'` id, or a previous account's — names an entity
    // this Workspace does not hold. Authoring it would put a row under another
    // user's id on this account's log, where the account's other devices would
    // read it.
    //
    // The rule is the derivation itself, not a list of user ids: the op is
    // authored only when its key derives to its entity id *in this Workspace*.
    // An op that names no key cannot be checked against the derivation, so it
    // is not authored.
    if (op.collection == userPreferencesCollection) {
      final key = op.fields['key'];
      if (key is! String ||
          preferenceEntityId(client.workspaceId, key) != op.entityId) {
        // Never authored, so a host-clocked record of it is handed back like
        // any other change this bridge will not author.
        await _leaveUnauthored([op]);
        return;
      }
    }
    final hostClock = op.clock;
    // A change the host clocked under the device node id (made before this
    // device enrolled) is not this member's to author: the wire refuses an op
    // whose clock does not name its author. It reaches the log through the
    // enrolment upload instead.
    if (hostClock != null && hostClock.memberIdHex != client.identity.memberIdHex) {
      // The clock names a member this device cannot author for, so the change
      // is handed back to the host rather than lost with the member it names.
      await _leaveUnauthored([op]);
      return;
    }
    try {
      final reassertAt = op.reassertedTombstoneClock;
      if (reassertAt != null) {
        // A removal re-asserted at an earlier clock needs the op class that
        // can carry that clock beside the op's own — a class-1 op has no room
        // for it, and a removal stamped with the host's fresh clock would bury
        // a later assignment.
        //
        // The host's stamp is named only when it can carry the removal: an op
        // whose own clock does not sort after the clock the removal is about
        // is not a removal of that link. A stamp that cannot is left to the
        // client, which mints one of its own and advances its clock past the
        // removal when this device can reach it — the host's stamp was made
        // when the removal was staged, and this device's wall clock may have
        // caught up with the removal since.
        await client.captureReassertedTombstone(
          collection: op.collection,
          entityId: op.entityId,
          tombstoneClock: reassertAt,
          fields: op.fields,
          clock: hostClock != null && reassertAt < hostClock ? hostClock : null,
        );
      } else if (op.assertedAt case final assertedAt?) {
        // Fields carried over keep their own clock, beside the op's, and the
        // host's stamp is named on the same terms as for a removal.
        await client.captureReassertedFields(
          collection: op.collection,
          entityId: op.entityId,
          fieldClock: assertedAt,
          fields: op.fields,
          clock: hostClock != null && assertedAt < hostClock ? hostClock : null,
        );
      } else {
        await client.capture(
          collection: op.collection,
          entityId: op.entityId,
          fields: op.fields,
          tombstone: op.tombstone,
          clock: hostClock,
        );
      }
    } on SyncRejection {
      // The wire refused the op for good, so no op will ever carry this
      // change: it is settled, and the host's record of it has nothing left to
      // say. The refusal itself still travels to the caller.
      await _reportSettled(op);
      rethrow;
    }
    await _reportSettled(op);
    onOpAuthored?.call();
  }

  /// Report [op] as settled, so the host can forget that it still needs an op.
  ///
  /// Only an op the host clocked: one described straight through the seam
  /// carries no clock, so there is no record to forget. A sink that fails is
  /// contained — the change is settled whatever the host does with the report,
  /// and a failed report must not lose the op.
  Future<void> _reportSettled(CapturedOp op) async {
    final clock = op.clock;
    if (clock == null) return;
    final sink = onChangeAuthoredOrRefused;
    if (sink == null) return;
    try {
      await sink((
        collection: op.collection,
        entityId: op.entityId,
        clock: clock,
        // The report forgets the record, which is keyed on the author's clock.
        tombstoneClock: null,
      ));
    } on Object catch (error) {
      debugPrint('op-log bridge: reporting a settled change failed — $error');
    }
  }

  /// The sync host's hand-off: each change the host still needs an op for, in
  /// order. A refusal is contained per change — the domain write and the host's
  /// merge have both committed, and sync is not a correctness dependency
  /// (ADR-0040).
  Future<void> onLocalChanges(List<Change> changes) async {
    for (final change in changes) {
      final op = CapturedOp._(change.collection, change.entityId)
        ..tombstone = change.tombstone != null
        ..clock = change.authorClock;
      if (change.stampedAt != null) {
        // The change carries a stamp of its own, so what it says is older than
        // that stamp, which is when this device wrote it: a removal re-asserted
        // at the clock of the link it removes, or a link's fields carried over
        // at the clock they were asserted at.
        if (change.tombstone != null) {
          op.reassertedTombstoneClock = change.tombstone;
        } else {
          op.assertedAt = change.highestClock;
        }
      }
      for (final entry in change.fields.entries) {
        op.fields[entry.key] = entry.value.value;
      }
      try {
        await emit(op);
      } on Object catch (error) {
        debugPrint('op-log bridge: skipped ${change.collection}/${change.entityId} — $error');
      }
    }
  }

  @override
  Future<void> emit(CapturedOp op) async {
    switch (_decision) {
      case _CaptureDecision.undecided:
        _pending.add(op);
      case _CaptureDecision.silent:
        // The decision is settled and this op will never be authored, so its
        // clock is handed back to the host rather than left naming a member
        // no op carried.
        await _leaveUnauthored([op]);
        return;
      case _CaptureDecision.bound:
        if (_draining) {
          _pending.add(op);
        } else {
          await _author(op);
        }
    }
  }
}

/// Records the coalesced ops without authoring them — the substrate of the
/// per-DAO capture-contract tests.
class RecordingDomainOpCapture extends BufferedDomainOpCapture {
  final List<CapturedOp> recorded = <CapturedOp>[];

  @override
  Future<void> emit(CapturedOp op) async => recorded.add(op);

  /// `collection/entityId` pairs in emission order — the shape the contract
  /// tests assert against.
  List<String> get keys =>
      [for (final op in recorded) '${op.collection}/${op.entityId}'];

  List<CapturedOp> forCollection(String collection) =>
      [for (final op in recorded) if (op.collection == collection) op];

  void clear() => recorded.clear();
}
