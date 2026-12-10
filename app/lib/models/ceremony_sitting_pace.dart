/// What one completed ceremony sitting cost the user, by item kind.
///
/// A sitting records how long the user spent on Captures and on Outcomes, and
/// how many of each it handled. From those records the per-item cost of each
/// kind is learned: the median of the last [kMinQualifyingSittings] sittings
/// that handled at least [kMinItemsPerSitting] items of that kind.
///
/// The records are stored one per sitting, under its own synced preference
/// key, so two devices that complete sittings offline both keep their own
/// record and every device works out the same costs from the same rows.
///
/// Vocabulary: `Capture` and `Outcome` in CONTEXT.md; the ceremonies in
/// docs/CEREMONIES.md.
library;

import 'ceremony_item_cost.dart';

/// The preference-key family a sitting's pace is stored under:
/// `ceremony_sitting_pace.<sitting id>`.
///
/// One key per sitting, so two devices never write the same key and a
/// concurrent sitting on each device survives.
const String ceremonySittingPaceKeyPrefix = 'ceremony_sitting_pace.';

/// The preference key holding the sitting with [id].
String ceremonySittingPaceKey(String id) =>
    '$ceremonySittingPaceKeyPrefix$id';

/// How many qualifying sittings are needed before the learned cost replaces
/// the default.
const int kMinQualifyingSittings = 5;

/// How many items of a kind a sitting must have handled to say anything
/// about that kind's cost.
const int kMinItemsPerSitting = 5;

/// Which ceremony a sitting belongs to.
enum CeremonyKind {
  weeklyReview('weekly_review'),
  dailyPlanning('daily_planning');

  const CeremonyKind(this.storedName);

  /// The name this ceremony is stored under.
  final String storedName;

  /// The ceremony stored under [name], or null when the name is unknown.
  static CeremonyKind? fromStoredName(String name) {
    for (final kind in CeremonyKind.values) {
      if (kind.storedName == name) return kind;
    }
    return null;
  }
}

/// What one completed sitting cost the user.
///
/// Only time the ceremony was on screen counts: the app in the foreground,
/// the ceremony on screen. Time with the app in the background is not the
/// user's pace.
class CeremonySittingPace {
  const CeremonySittingPace({
    required this.id,
    required this.ceremony,
    required this.completedAt,
    required this.captureCount,
    required this.captureForegroundMs,
    required this.outcomeCount,
    required this.outcomeForegroundMs,
  });

  /// The sitting's own id, and the suffix of the key it is stored under.
  final String id;

  /// Which ceremony the sitting belonged to.
  final CeremonyKind ceremony;

  /// When the sitting was completed, in UTC.
  final DateTime completedAt;

  /// How many Captures the sitting handled.
  final int captureCount;

  /// How long the sitting spent on Captures, in milliseconds.
  final int captureForegroundMs;

  /// How many Outcomes the sitting handled.
  final int outcomeCount;

  /// How long the sitting spent on Outcomes, in milliseconds.
  final int outcomeForegroundMs;

  /// The stored value of this sitting: one JSON object, so a device can never
  /// end up with a count from one sitting and a time from another.
  Map<String, dynamic> toStored() => {
        'ceremony': ceremony.storedName,
        'completed_at': completedAt.toUtc().toIso8601String(),
        'capture_count': captureCount,
        'capture_foreground_ms': captureForegroundMs,
        'outcome_count': outcomeCount,
        'outcome_foreground_ms': outcomeForegroundMs,
      };

  /// The sitting stored under [id] as [value], or null when the value is not
  /// one.
  ///
  /// A read tolerates a row it does not understand: a tombstone, a malformed
  /// value, or one missing a field reads as nothing rather than breaking
  /// every other sitting.
  static CeremonySittingPace? fromStored(String id, Object? value) {
    if (value is! Map) return null;
    final ceremonyName = value['ceremony'];
    if (ceremonyName is! String) return null;
    final ceremony = CeremonyKind.fromStoredName(ceremonyName);
    if (ceremony == null) return null;
    final completedAtRaw = value['completed_at'];
    if (completedAtRaw is! String) return null;
    final completedAt = DateTime.tryParse(completedAtRaw)?.toUtc();
    if (completedAt == null) return null;
    final captureCount = _countOrNull(value['capture_count']);
    final captureForegroundMs = _countOrNull(value['capture_foreground_ms']);
    final outcomeCount = _countOrNull(value['outcome_count']);
    final outcomeForegroundMs = _countOrNull(value['outcome_foreground_ms']);
    if (captureCount == null ||
        captureForegroundMs == null ||
        outcomeCount == null ||
        outcomeForegroundMs == null) {
      return null;
    }
    return CeremonySittingPace(
      id: id,
      ceremony: ceremony,
      completedAt: completedAt,
      captureCount: captureCount,
      captureForegroundMs: captureForegroundMs,
      outcomeCount: outcomeCount,
      outcomeForegroundMs: outcomeForegroundMs,
    );
  }

  /// What one item of [kind] asked of the user in this sitting, or null when
  /// the sitting handled no item of that kind or spent no time on it.
  ///
  /// A zero time means a recording fault, not a fast user, so it says
  /// nothing.
  Duration? costPerItem(CeremonyItemKind kind) {
    final count = switch (kind) {
      CeremonyItemKind.capture => captureCount,
      CeremonyItemKind.outcome => outcomeCount,
    };
    final foregroundMs = switch (kind) {
      CeremonyItemKind.capture => captureForegroundMs,
      CeremonyItemKind.outcome => outcomeForegroundMs,
    };
    if (count < kMinItemsPerSitting || foregroundMs <= 0) return null;
    return Duration(milliseconds: foregroundMs ~/ count);
  }

  @override
  bool operator ==(Object other) =>
      other is CeremonySittingPace &&
      other.id == id &&
      other.ceremony == ceremony &&
      other.completedAt == completedAt &&
      other.captureCount == captureCount &&
      other.captureForegroundMs == captureForegroundMs &&
      other.outcomeCount == outcomeCount &&
      other.outcomeForegroundMs == outcomeForegroundMs;

  @override
  int get hashCode => Object.hash(
        id,
        ceremony,
        completedAt,
        captureCount,
        captureForegroundMs,
        outcomeCount,
        outcomeForegroundMs,
      );

  @override
  String toString() =>
      'CeremonySittingPace($id, ${ceremony.storedName}, $completedAt, '
      '$captureCount captures, $outcomeCount outcomes)';
}

/// What each kind of item asks, learned from [sittings].
///
/// Sittings from both ceremonies feed one cost per kind, so the two intros
/// cannot disagree about what an Outcome costs. For each kind: the sittings
/// that handled at least [kMinItemsPerSitting] items of that kind and spent
/// time on it are taken, newest first; the cost is the median of the newest
/// [kMinQualifyingSittings] of them. Fewer than that many qualifying sittings
/// leaves the kind at its default.
CeremonyItemCosts learnCeremonyItemCosts(
  Iterable<CeremonySittingPace> sittings,
) {
  final sorted = [...sittings]
    ..sort((a, b) {
      final byTime = b.completedAt.compareTo(a.completedAt);
      if (byTime != 0) return byTime;
      return b.id.compareTo(a.id);
    });
  return CeremonyItemCosts(
    captureCost: _learnedCost(
          sorted
              .map((s) => s.costPerItem(CeremonyItemKind.capture))
              .whereType<Duration>(),
        ) ??
        kCaptureClarifyCost,
    outcomeCost: _learnedCost(
          sorted
              .map((s) => s.costPerItem(CeremonyItemKind.outcome))
              .whereType<Duration>(),
        ) ??
        kOutcomeReviewCost,
  );
}

/// The median of the newest qualifying per-item costs, or null when there are
/// not enough of them.
Duration? _learnedCost(Iterable<Duration> costs) {
  if (costs.length < kMinQualifyingSittings) return null;
  final newest = costs.take(kMinQualifyingSittings).toList()..sort();
  return newest[newest.length ~/ 2];
}

int? _countOrNull(Object? value) {
  if (value is! int) return null;
  if (value < 0) return null;
  return value;
}
