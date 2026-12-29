/// The kept / moved / skipped counts of one list-driven review step.
///
/// A Weekly Review step walks a stable snapshot one Outcome at a time. The
/// summary says what the sitting did with them, so this value counts a
/// step's Outcomes three ways:
///
/// - **kept** — the Outcome stayed on the List under review: a Keep, or a
///   Re-clarify… that sent it back to the same List.
/// - **moved** — the last verdict named another destination: another List,
///   Done or Trash.
/// - **skipped** — the step walked past the Outcome without a verdict.
///
/// An Outcome counts once. One that was moved and then skipped still counts as
/// moved: a later Skip does not undo the move. A later Keep does, and the
/// sitting drops the routing when it records one, except Waiting For chosen on
/// the Next step, which stays moved.
library;

import 'routing_kind.dart';

class ReviewStepTally {
  const ReviewStepTally({
    required this.keptCount,
    required this.movedCount,
    required this.skippedCount,
  });

  /// How many Outcomes stayed on the List under review.
  final int keptCount;

  /// How many Outcomes were sent somewhere else.
  final int movedCount;

  /// How many Outcomes the step walked past without a verdict.
  final int skippedCount;

  /// How many Outcomes the step held in all.
  int get totalCount => keptCount + movedCount + skippedCount;

  /// Counts one step's snapshot.
  ///
  /// [outcomeIds] are the step's Outcomes in snapshot order. [routings] is the
  /// in-session routing history, keyed by snapshot index; an absent key means
  /// the Outcome at that position has no verdict yet. [keptOutcomeIds] is the
  /// set of Outcomes the user kept this sitting. [reviewedList] is the
  /// [RoutingKind] that means "stays on this List".
  ///
  /// Exactly one of the three counts applies to each Outcome, decided in this
  /// order:
  ///
  /// 1. it has a routing other than [reviewedList] — moved;
  /// 2. it has a routing equal to [reviewedList], or its id is in
  ///    [keptOutcomeIds] — kept;
  /// 3. otherwise — skipped.
  ///
  /// The order is what makes an Outcome that was kept and then moved count
  /// once, as moved.
  factory ReviewStepTally.fromSnapshot({
    required List<String> outcomeIds,
    required Map<int, RoutingKind> routings,
    required Set<String> keptOutcomeIds,
    required RoutingKind reviewedList,
  }) {
    var keptCount = 0;
    var movedCount = 0;
    var skippedCount = 0;
    for (var index = 0; index < outcomeIds.length; index++) {
      final routing = routings[index];
      if (routing != null && routing != reviewedList) {
        movedCount++;
      } else if (routing == reviewedList ||
          keptOutcomeIds.contains(outcomeIds[index])) {
        keptCount++;
      } else {
        skippedCount++;
      }
    }
    return ReviewStepTally(
      keptCount: keptCount,
      movedCount: movedCount,
      skippedCount: skippedCount,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReviewStepTally &&
      other.keptCount == keptCount &&
      other.movedCount == movedCount &&
      other.skippedCount == skippedCount;

  @override
  int get hashCode => Object.hash(keptCount, movedCount, skippedCount);

  @override
  String toString() => 'ReviewStepTally(kept: $keptCount, moved: $movedCount, '
      'skipped: $skippedCount)';
}

/// The summary line for a step's [tally]: the counts that are not zero, in
/// kept, moved, skipped order ("3 kept · 2 moved · 1 skipped").
///
/// A step that held nothing reads "Nothing to review", the wizard's existing
/// wording for an empty step.
String reviewStepTallyText(ReviewStepTally tally) {
  if (tally.totalCount == 0) return 'Nothing to review';
  final parts = <String>[];
  if (tally.keptCount > 0) parts.add('${tally.keptCount} kept');
  if (tally.movedCount > 0) parts.add('${tally.movedCount} moved');
  if (tally.skippedCount > 0) parts.add('${tally.skippedCount} skipped');
  return parts.join(' · ');
}
