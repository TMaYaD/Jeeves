/// The clarified / skipped tally of one ceremony's inbox snapshot.
///
/// Read from the database rather than from session bookkeeping: a Capture
/// counts as **clarified** once `captures.clarified_at` is stamped — a
/// routing, a discard or an n-m completion — and as **skipped** while it is
/// still in the Inbox. The skipped Captures are exactly the ones that come
/// back at the next sitting, so the tally also says what the user has left
/// to do without the ceremony keeping a second bookkeeping of its own.
library;

/// How a ceremony's inbox snapshot ended up.
class ClarifyTally {
  const ClarifyTally({
    required this.clarifiedCount,
    required this.skippedCount,
  }) : unavailable = false;

  /// The count could not be read.
  ///
  /// A read that fails leaves the counts unknown rather than zero, and the
  /// surfaces that show them say so — a zero would be a lie, and a spinner
  /// for ever would be a stall.
  const ClarifyTally.unavailable()
      : clarifiedCount = 0,
        skippedCount = 0,
        unavailable = true;

  /// Snapshot Captures that were clarified — routed, discarded, or completed
  /// in n-m mode.
  final int clarifiedCount;

  /// Snapshot Captures still in the Inbox — set aside, to be picked up at
  /// the next sitting.
  final int skippedCount;

  /// True when the database did not answer the count.
  final bool unavailable;

  @override
  bool operator ==(Object other) =>
      other is ClarifyTally &&
      other.clarifiedCount == clarifiedCount &&
      other.skippedCount == skippedCount &&
      other.unavailable == unavailable;

  @override
  int get hashCode => Object.hash(clarifiedCount, skippedCount, unavailable);

  @override
  String toString() => unavailable
      ? 'ClarifyTally(unavailable)'
      : 'ClarifyTally(clarified: $clarifiedCount, skipped: $skippedCount)';
}

/// The subtitle suffix of a clarify step, built from its [ClarifyTally].
///
/// While the walk is on, it reads how many of the snapshot's Captures are
/// clarified so far. On the last page it reports the sitting: how many were
/// clarified, and — only when Captures were set aside — how many were left
/// for the next sitting.
String clarifyTallySubtitle(
  ClarifyTally tally, {
  required int snapshotLength,
  required bool onLastPage,
}) {
  if (tally.unavailable) return 'Inbox counts unavailable';
  if (!onLastPage) {
    return '${tally.clarifiedCount} of $snapshotLength clarified';
  }
  if (tally.skippedCount == 0) {
    return '${tally.clarifiedCount} clarified';
  }
  return '${tally.clarifiedCount} clarified · ${tally.skippedCount} skipped';
}
