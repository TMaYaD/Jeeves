/// Per-key conflict-resolution registry for the `user_preferences` synced
/// key-value store.
///
/// This is the executable source of truth for the conflict matrix documented
/// in `docs/SYNC.md`. It answers a single question as a pure function:
///
///   given a preference [key], the local row, and the server row, which value
///   should the reconciled row hold?
///
/// ## Why a registry rather than blanket last-write-wins
///
/// Most `user_preferences` keys are scalars where the latest intent on any
/// device is the correct winner — plain last-write-wins on `updated_at`. A few
/// keys are not scalars-in-the-usual-sense: a "snooze until X" value is a
/// *floor* the user should never see regressed, so it arbitrates by the later
/// **value**, not the later write (see [ConflictStrategy.maxTimestampValue]).
/// Future list/set-shaped keys (filter selections, pinned items) would silently
/// drop concurrent additions under naive LWW, so they get a merge
/// ([ConflictStrategy.setMerge]).
///
/// The registry keeps these exceptions in one auditable place and makes the
/// default — `lww`, which is non-destructive — apply to every current and
/// future key that is not explicitly registered otherwise. New *set* keys
/// **must** be registered as [ConflictStrategy.setMerge] before use; an ordered,
/// capped list (recent searches) is the explicit [ConflictStrategy.lww] case.
///
/// A key may also register [ConflictStrategy.lww] *explicitly* in
/// [preferenceConflictRegistry]. That is redundant at runtime — it is what the
/// key would fall through to anyway — but it records that the strategy was
/// chosen and reviewed rather than inherited by default, which is the bar
/// the registry sets for keys whose arbitration a reader would otherwise have to
/// reason about from scratch.
///
/// ## Tombstone invariant (why "server-absent → keep local" is always safe)
///
/// Deletion in this store is modelled as a *tombstone* — a present row with
/// `value = NULL` — never a physical row removal. A genuinely absent server row
/// therefore can only mean "the server has never heard of this key", i.e. the
/// local-only data-loss case. A real cross-device delete arrives as a tombstone
/// **row**, not an absence. So the rule "server-absent → keep local" cannot ever
/// swallow a legitimate delete.
library;

import 'dart:convert';

import '../models/clarify_layout.dart' show kClarifyLayoutPrefKey;
import '../models/clarify_mode.dart' show kClarifyModePrefKey;
import '../models/bypassed_outcome.dart' show kBypassThresholdPrefKey;
import '../models/focus_settings.dart'
    show
        kFocusLongBreakDurationMinutesPrefKey,
        kFocusSprintsBeforeLongBreakPrefKey;
import '../models/search_query.dart' show kRecentSearchesPrefKey;
import '../models/sublist_choice.dart' show kSublistOrderPrefKey;

/// How two conflicting rows for the same `user_preferences` key are reconciled.
enum ConflictStrategy {
  /// Last-write-wins on `updated_at`. The default; non-destructive for scalars.
  lww,

  /// The later *value* (parsed as a timestamp) wins among two live rows, so a
  /// stale write can never regress an active snooze floor and re-fire a silenced
  /// notification. A tombstone (clear / un-snooze) is arbitrated against a live
  /// value by LWW on `updated_at` — a clear silences the snooze, but a later
  /// re-snooze survives a stale clear. Used for snooze "until" floors.
  maxTimestampValue,

  /// Union of the two JSON-list values, so concurrent additions on two devices
  /// both survive. Provisioned for future list/set-shaped keys; no such key
  /// exists today.
  setMerge,
}

/// One side of a conflict: the row as it exists locally or in the server
/// snapshot.
///
/// A `null` [PreferenceRow] means **no row exists on this side** (server-absent
/// or local-absent). A present row whose [value] is `null` is a **tombstone**
/// (a deliberate clear/delete) — semantically distinct from an absent row.
class PreferenceRow {
  const PreferenceRow({required this.value, required this.updatedAt});

  /// JSON-encoded preference value; `null` marks a tombstone.
  final String? value;

  /// Timestamp the row was last written. Drives LWW arbitration.
  final DateTime? updatedAt;

  /// A present row with a null value — a deliberate clear/delete.
  bool get isTombstone => value == null;
}

/// The reconciled outcome: the value and timestamp the row should hold after
/// arbitration. A `null` [value] is a tombstone.
class ResolvedPreference {
  const ResolvedPreference({required this.value, required this.updatedAt});

  final String? value;
  final DateTime? updatedAt;
}

// ---------------------------------------------------------------------------
// Registry
// ---------------------------------------------------------------------------

/// Keys whose strategy is registered explicitly, by exact match.
///
/// Consulted before the suffix rule and before the default, so an entry here
/// always wins. An explicit [ConflictStrategy.lww] entry is a deliberate
/// record that the strategy was considered for that key — see the library doc
/// comment.
const preferenceConflictRegistry = <String, ConflictStrategy>{
  // Scalar mode selection. The latest intent on any device is the right winner:
  // both modes read the same many-to-many storage, so an arbitration that lands
  // on either value leaves every Capture and link valid (issue #433).
  kClarifyModePrefKey: ConflictStrategy.lww,
  // Scalar layout selection: both layouts make the same clarify writes, so
  // the latest choice on any device wins.
  kClarifyLayoutPrefKey: ConflictStrategy.lww,
  // A scalar setting: the latest value on any device is the right winner.
  kBypassThresholdPrefKey: ConflictStrategy.lww,
  // The long Break length and the number of Sprints before it (issue #911).
  // Each is one number the user chose, so the latest choice on any device is
  // the right winner — and each travels as its own key, so a concurrent edit
  // to one never drops the other's.
  kFocusLongBreakDurationMinutesPrefKey: ConflictStrategy.lww,
  kFocusSprintsBeforeLongBreakPrefKey: ConflictStrategy.lww,
  // An ordered, capped list with removals: a union would sort it alphabetically,
  // grow it past the cap and bring removed entries back. The latest whole list
  // wins; the cost is that two simultaneous searches on two devices keep one.
  kRecentSearchesPrefKey: ConflictStrategy.lww,
  // The order of the Sublists (issue #1305): an ordered list of Tag ids. A
  // union would interleave two devices' orders instead of keeping one of
  // them, so the latest whole list wins.
  kSublistOrderPrefKey: ConflictStrategy.lww,
};

/// Returns the [ConflictStrategy] for [key].
///
/// Resolution order: an exact entry in [preferenceConflictRegistry] wins; then
/// any key ending in `snoozed_until` is a snooze floor and arbitrates by
/// [ConflictStrategy.maxTimestampValue] (this deliberately covers future snooze
/// keys — e.g. the Nudge `snoozed_until` migrated onto this contract in #323 —
/// without a code change); every other key defaults to [ConflictStrategy.lww].
ConflictStrategy strategyForKey(String key) {
  final registered = preferenceConflictRegistry[key];
  if (registered != null) return registered;
  if (key.endsWith('snoozed_until')) return ConflictStrategy.maxTimestampValue;
  return ConflictStrategy.lww;
}

// ---------------------------------------------------------------------------
// Resolver
// ---------------------------------------------------------------------------

/// Reconciles the [local] and [server] rows for [key] into the value that
/// should be persisted. Pure and side-effect free.
///
/// Covers the three cases the conflict matrix enumerates:
///   * **local-only** (server row absent) → keep local — safe by the tombstone
///     invariant.
///   * **server-only** (local row absent) → adopt server.
///   * **both present** → arbitrate per the key's [ConflictStrategy].
ResolvedPreference resolvePreferenceConflict(
  String key, {
  required PreferenceRow? local,
  required PreferenceRow? server,
}) {
  // Neither side has a row — nothing to reconcile.
  if (local == null && server == null) {
    return const ResolvedPreference(value: null, updatedAt: null);
  }
  // Local-only: the server snapshot omits the row. Keep local. A legitimate
  // cross-device delete would arrive as a present tombstone, not an absence,
  // so this can never swallow a real delete.
  if (server == null) {
    return ResolvedPreference(value: local!.value, updatedAt: local.updatedAt);
  }
  // Server-only: adopt the server row.
  if (local == null) {
    return ResolvedPreference(value: server.value, updatedAt: server.updatedAt);
  }
  // Both present: arbitrate per the key's registered strategy.
  return resolveWithStrategy(strategyForKey(key), local: local, server: server);
}

/// Arbitrates two present rows under an explicit [strategy], independent of the
/// registry. Exposed so a future reconciliation pass (or a key that hasn't been
/// added to the registry yet) can reconcile with a known strategy directly.
ResolvedPreference resolveWithStrategy(
  ConflictStrategy strategy, {
  required PreferenceRow local,
  required PreferenceRow server,
}) {
  switch (strategy) {
    case ConflictStrategy.lww:
      return _lww(local, server);
    case ConflictStrategy.maxTimestampValue:
      return _maxTimestampValue(local, server);
    case ConflictStrategy.setMerge:
      return _setMerge(local, server);
  }
}

// ---------------------------------------------------------------------------
// Strategy implementations
// ---------------------------------------------------------------------------

ResolvedPreference _lww(PreferenceRow local, PreferenceRow server) {
  final winner = _newer(local, server);
  return ResolvedPreference(value: winner.value, updatedAt: winner.updatedAt);
}

ResolvedPreference _maxTimestampValue(
  PreferenceRow local,
  PreferenceRow server,
) {
  // Tombstone (clear/un-snooze) vs live value arbitrates by LWW on updated_at:
  // a clear silences the snooze, but a *later* re-snooze must survive a stale
  // clear (and vice versa). Among two clears, keep the newer. The non-regress
  // rule below applies only between two *live* floors.
  if (local.isTombstone || server.isTombstone) {
    return _lww(local, server);
  }
  // Both live: the later "until" value wins so an active snooze floor never
  // regresses. Fall back to LWW if either value isn't a parseable timestamp.
  final localUntil = _parseTimestampValue(local.value);
  final serverUntil = _parseTimestampValue(server.value);
  if (localUntil == null || serverUntil == null) {
    return _lww(local, server);
  }
  if (localUntil.isAfter(serverUntil)) {
    return ResolvedPreference(value: local.value, updatedAt: local.updatedAt);
  }
  if (serverUntil.isAfter(localUntil)) {
    return ResolvedPreference(value: server.value, updatedAt: server.updatedAt);
  }
  // Equal "until" floors — break the tie by LWW on updated_at so the newer
  // write's timestamp is preserved rather than always taking the server.
  return _lww(local, server);
}

/// Reduces any number of rows for one snooze-floor key (a
/// [ConflictStrategy.maxTimestampValue] key) to the one that holds, in a way
/// that does not depend on the order of [rows].
///
/// This follows the sync merge for these keys, where a clear is a deletion that
/// hides what was written before it, and the greatest value written after it
/// wins.
///
///   * the newest clear ends every snooze written no later than it;
///   * among the snoozes written after it the later snooze value wins, ties
///     going to the later write and then to the lexically greater value; a
///     value that is not a timestamp counts as the lowest;
///   * with no such snooze the newest clear is the result;
///   * a clear with no readable timestamp ends nothing.
///
/// Returns null only when [rows] is empty. The returned row is one of [rows].
PreferenceRow? resolveSnoozeFloorAmong(Iterable<PreferenceRow> rows) {
  PreferenceRow? newestClear;
  for (final row in rows) {
    if (!row.isTombstone) continue;
    // A clear with no readable timestamp is older than every clear with one.
    final at = row.updatedAt;
    final newestAt = newestClear?.updatedAt;
    if (newestClear == null ||
        (at != null && (newestAt == null || at.isAfter(newestAt)))) {
      newestClear = row;
    }
  }
  final clearedAt = newestClear?.updatedAt;
  PreferenceRow? best;
  DateTime? bestUntil;
  for (final row in rows) {
    if (row.isTombstone) continue;
    if (clearedAt != null && !(row.updatedAt ?? _epoch).isAfter(clearedAt)) {
      continue;
    }
    final until = _parseTimestampValue(row.value);
    if (best == null) {
      best = row;
      bestUntil = until;
      continue;
    }
    final bool wins;
    if (until != null && bestUntil == null) {
      wins = true;
    } else if (until == null && bestUntil != null) {
      wins = false;
    } else if (until != null && bestUntil != null && until != bestUntil) {
      wins = until.isAfter(bestUntil);
    } else {
      final rowAt = row.updatedAt ?? _epoch;
      final bestAt = best.updatedAt ?? _epoch;
      // Equal writes (two unreadable values, say) go to the lexically greater
      // value, so the result never depends on which row was read first.
      wins = rowAt.isAfter(bestAt) ||
          (rowAt == bestAt && (row.value ?? '').compareTo(best.value ?? '') > 0);
    }
    if (wins) {
      best = row;
      bestUntil = until;
    }
  }
  return best ?? newestClear;
}

ResolvedPreference _setMerge(PreferenceRow local, PreferenceRow server) {
  // A tombstone means the set was cleared. Unioning it with a live list would
  // resurrect deleted members, so tombstone-vs-live (and two tombstones)
  // arbitrate by LWW on updated_at; only two live lists are merged.
  if (local.isTombstone || server.isTombstone) {
    return _lww(local, server);
  }
  // Union both live list values so concurrent additions on two devices both
  // survive. Assumes scalar (comparable) elements — Set dedup and the string
  // sort below don't handle nested collections reliably, so any future setMerge
  // key must hold scalars.
  final localList = _decodeList(local.value);
  final serverList = _decodeList(server.value);
  // A malformed live value (non-list or invalid JSON) can't be merged without
  // silently dropping that side, so fall back to LWW — same posture as
  // [_maxTimestampValue] with unparseable timestamps.
  if (localList == null || serverList == null) {
    return _lww(local, server);
  }
  final merged = <dynamic>{}
    ..addAll(localList)
    ..addAll(serverList);
  // Sort for a canonical, order-independent encoding so both devices converge
  // on identical bytes rather than ping-ponging on member order.
  final ordered = merged.toList()
    ..sort((a, b) => a.toString().compareTo(b.toString()));
  return ResolvedPreference(
    value: jsonEncode(ordered),
    updatedAt: _newer(local, server).updatedAt,
  );
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

final DateTime _epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

/// The row with the later `updated_at`. Ties resolve to [server] so a redundant
/// local re-emit doesn't override an already-synced identical value.
PreferenceRow _newer(PreferenceRow local, PreferenceRow server) {
  final localAt = local.updatedAt ?? _epoch;
  final serverAt = server.updatedAt ?? _epoch;
  return localAt.isAfter(serverAt) ? local : server;
}

/// Decodes a JSON-encoded string value into a UTC [DateTime], or `null` if it
/// isn't a parseable ISO-8601 string.
DateTime? _parseTimestampValue(String? jsonValue) {
  if (jsonValue == null) return null;
  try {
    final decoded = jsonDecode(jsonValue);
    if (decoded is! String) return null;
    return DateTime.parse(decoded).toUtc();
  } catch (_) {
    return null;
  }
}

/// Decodes a JSON-encoded list value, or returns `null` if the value is absent,
/// not a JSON array, or not valid JSON. Callers treat `null` as "not mergeable"
/// and fall back to LWW rather than silently dropping the value.
List<dynamic>? _decodeList(String? jsonValue) {
  if (jsonValue == null) return null;
  try {
    final decoded = jsonDecode(jsonValue);
    return decoded is List ? decoded : null;
  } catch (_) {
    return null;
  }
}
