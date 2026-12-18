/// The two-minute clock, as pure data.
///
/// The clock is read from the wall, never from counted ticks: a phone that
/// slept or was backgrounded reads the right time when it comes back, because
/// every reading is computed from the instant the timer started.
///
/// Two minutes of countdown, then one minute of overtime, then the clock
/// stops. It records nothing: no TimeLog, no Sprint.
library;

/// The phase the two-minute clock is in.
enum TwoMinutePhase {
  /// The first two minutes, counting down.
  countdown,

  /// The extra minute after the two are up.
  extraMinute,

  /// The clock has stopped on a full ring.
  timeUp,
}

/// How long the countdown runs.
const Duration kTwoMinuteCountdown = Duration(minutes: 2);

/// How long the extra minute runs.
const Duration kTwoMinuteExtraMinute = Duration(minutes: 1);

/// How long the clock runs in all.
const Duration kTwoMinuteTotal = Duration(minutes: 3);

/// One reading of the two-minute clock.
class TwoMinuteClockReading {
  const TwoMinuteClockReading({
    required this.phase,
    required this.display,
    required this.progress,
  });

  /// The phase the clock is in.
  final TwoMinutePhase phase;

  /// The time the ring shows: the time left in the countdown, then the time
  /// taken in the extra minute. At time up it reads the whole extra minute.
  final Duration display;

  /// The ring's sweep, from 0 (empty) to 1 (full).
  final double progress;

  /// The clock's reading at [nowUtc] for a timer started at [startedAtUtc].
  ///
  /// The countdown runs from a full ring to an empty one, so the ring empties
  /// as the time runs out. The extra minute runs the other way, from empty to
  /// full, so the ring fills as the overtime runs.
  ///
  /// A clock that has moved backwards reads as the moment it started: the
  /// elapsed time is never negative.
  factory TwoMinuteClockReading.at(DateTime startedAtUtc, DateTime nowUtc) {
    final elapsedMs = nowUtc.difference(startedAtUtc).inMilliseconds;
    final elapsed = Duration(
      milliseconds: elapsedMs < 0 ? 0 : elapsedMs,
    );
    if (elapsed < kTwoMinuteCountdown) {
      final remaining = kTwoMinuteCountdown - elapsed;
      return TwoMinuteClockReading(
        phase: TwoMinutePhase.countdown,
        display: remaining,
        progress: remaining.inMilliseconds / kTwoMinuteCountdown.inMilliseconds,
      );
    }
    if (elapsed < kTwoMinuteTotal) {
      final overtime = elapsed - kTwoMinuteCountdown;
      return TwoMinuteClockReading(
        phase: TwoMinutePhase.extraMinute,
        display: overtime,
        progress: overtime.inMilliseconds / kTwoMinuteExtraMinute.inMilliseconds,
      );
    }
    return const TwoMinuteClockReading(
      phase: TwoMinutePhase.timeUp,
      display: kTwoMinuteExtraMinute,
      progress: 1,
    );
  }
}
