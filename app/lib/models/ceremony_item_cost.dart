/// The time each kind of item asks of the user in a ceremony.
///
/// One place, so the Daily Planning and Weekly Review intros estimate the
/// same way and cannot disagree about what an Outcome costs. A Capture asks
/// for a couple of minutes of clarification; an Outcome to review asks for a
/// quick look.
///
/// The costs are [Duration]s because half a minute is not a whole number of
/// minutes. Convert to minutes only for display; compare budgets with the
/// exact duration.
library;

/// What one Inbox Capture asks: clarifying it takes a couple of minutes.
const Duration kCaptureClarifyCost = Duration(minutes: 2);

/// What one Outcome to review asks: one look, half a minute.
const Duration kOutcomeReviewCost = Duration(seconds: 30);

/// The total cost of a set of items: [captureCount] Captures and
/// [outcomeCount] Outcomes to review.
Duration ceremonyItemsCost({
  required int captureCount,
  required int outcomeCount,
}) =>
    kCaptureClarifyCost * captureCount + kOutcomeReviewCost * outcomeCount;

/// The cost as whole minutes, rounded up — for an estimate that reads in
/// minutes. Zero stays zero.
int ceremonyCostMinutesRoundedUp(Duration cost) => (cost.inSeconds / 60).ceil();
