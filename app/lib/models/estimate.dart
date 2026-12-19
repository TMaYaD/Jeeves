/// The estimate ladder: the values an estimate can take.
///
/// One ladder, so an estimate means the same number of minutes wherever it
/// was set. The options are the coarse picks every estimate surface offers;
/// the stepper walks the whole ladder, because an estimate that means "most
/// of the morning" has to be sayable.
library;

/// The time-estimate options, in minutes, every effort picker offers.
///
/// One list so the clarify card, the standalone clarify screen, the n-m New
/// Outcome form and the Plan section's action sheet cannot drift apart — a
/// user who learns the ladder on one surface meets the same one everywhere.
///
/// These are coarse picks, a subset of the ladder: 2, 10, 30 and 60 minutes,
/// then 2, 4 and 8 hours. Two minutes is the smallest pick, so a small thing
/// can be started rather than deferred.
const List<int> kEstimateOptionsMinutes = [2, 10, 30, 60, 120, 240, 480];

/// The largest estimate the ladder offers: ten hours.
const int kMaxEstimateMinutes = 600;

/// The whole ladder: the fine-grained steps, then half hours to the top.
///
/// The ladder is the stepper's own list, not the options' list: it keeps the
/// half-hour grain, so a Timeboxed raise steps by half an hour rather than
/// jumping from 2h to 4h. The top is ten hours, so a raise can pass the 8h
/// option.
List<int> get estimateLadderMinutes => [
  2,
  5,
  10,
  15,
  30,
  45,
  60,
  90,
  for (var m = 120; m <= kMaxEstimateMinutes; m += 30) m,
];

/// The value one step below [minutes] on the ladder; null for "no estimate".
///
/// Stepping below the shortest value clears the estimate rather than
/// inventing a shorter one: two minutes is the shortest Action there is.
/// From a value that is not on the ladder, the step is to the nearest ladder
/// value below it — 25 minutes steps down to 15, not to 30.
int? stepEstimateDown(int? minutes) {
  if (minutes == null) return null;
  int? below;
  for (final value in estimateLadderMinutes) {
    if (value < minutes) below = value;
  }
  return below;
}

/// The value one step above [minutes] on the ladder; null at the top.
///
/// From a value that is not on the ladder, the step is to the nearest ladder
/// value above it — 25 minutes steps up to 30.
int? stepEstimateUp(int? minutes) {
  final ladder = estimateLadderMinutes;
  if (minutes == null) return ladder.first;
  for (final value in ladder) {
    if (value > minutes) return value;
  }
  return null;
}
