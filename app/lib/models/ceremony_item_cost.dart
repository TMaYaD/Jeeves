/// The time each kind of item asks of the user in a ceremony.
///
/// One place, so the Daily Planning and Weekly Review intros estimate the
/// same way and cannot disagree about what an Outcome costs. A Capture asks
/// for a couple of minutes of clarification; an Outcome to review asks for a
/// quick look.
///
/// The costs are learned from the user's own sittings (see
/// `models/ceremony_sitting_pace.dart`) and fall back to the defaults below
/// until enough sittings have been recorded.
///
/// The costs are [Duration]s because half a minute is not a whole number of
/// minutes. Convert to minutes only for display; compare budgets with the
/// exact duration.
library;

/// What one Inbox Capture asks: clarifying it takes a couple of minutes.
///
/// The default, used until the user's own sittings say otherwise.
const Duration kCaptureClarifyCost = Duration(minutes: 2);

/// What one Outcome to review asks: one look, half a minute.
///
/// The default, used until the user's own sittings say otherwise.
const Duration kOutcomeReviewCost = Duration(seconds: 30);

/// The kinds of item a ceremony costs time on.
enum CeremonyItemKind {
  /// A Capture to clarify.
  capture,

  /// An Outcome to review.
  outcome,
}

/// What one Capture and one Outcome ask, at the user's own pace.
///
/// [captureCost] and [outcomeCost] are learned from the recorded sittings;
/// [defaults] is what a user with no history pays.
class CeremonyItemCosts {
  const CeremonyItemCosts({
    required this.captureCost,
    required this.outcomeCost,
  });

  /// The default costs: 2 minutes per Capture, 30 seconds per Outcome.
  static const CeremonyItemCosts defaults = CeremonyItemCosts(
    captureCost: kCaptureClarifyCost,
    outcomeCost: kOutcomeReviewCost,
  );

  /// What one Capture to clarify asks.
  final Duration captureCost;

  /// What one Outcome to review asks.
  final Duration outcomeCost;

  /// What one item of [kind] asks.
  Duration costFor(CeremonyItemKind kind) => switch (kind) {
        CeremonyItemKind.capture => captureCost,
        CeremonyItemKind.outcome => outcomeCost,
      };

  @override
  bool operator ==(Object other) =>
      other is CeremonyItemCosts &&
      other.captureCost == captureCost &&
      other.outcomeCost == outcomeCost;

  @override
  int get hashCode => Object.hash(captureCost, outcomeCost);

  @override
  String toString() =>
      'CeremonyItemCosts(capture $captureCost, outcome $outcomeCost)';
}

/// The total cost of a set of items: [captureCount] Captures and
/// [outcomeCount] Outcomes to review, at [costs].
Duration ceremonyItemsCost({
  required int captureCount,
  required int outcomeCount,
  required CeremonyItemCosts costs,
}) =>
    costs.captureCost * captureCount + costs.outcomeCost * outcomeCount;

/// A minute in microseconds: the unit the rounding works in, so a cost with
/// a sub-second part is not rounded down to the minute.
const int _microsPerMinute = 60 * 1000 * 1000;

/// The cost as whole minutes, rounded up — for an estimate that reads in
/// minutes. Zero stays zero.
///
/// The rounding keeps the sub-second part: a learned cost carries
/// milliseconds, so 5 minutes and half a second reads as 6 minutes.
int ceremonyCostMinutesRoundedUp(Duration cost) =>
    (cost.inMicroseconds / _microsPerMinute).ceil();
