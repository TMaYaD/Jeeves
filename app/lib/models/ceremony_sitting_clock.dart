/// A clock that banks how long a ceremony sitting spent on each kind of item.
///
/// The clock runs only while the ceremony is on screen with the app in the
/// foreground: the caller starts and stops it. Time is banked into the
/// bucket of the kind the screen was showing, so one total can be split by
/// item kind afterwards. Time spent on a step that is neither Captures nor
/// Outcomes — the intro, the summary — is banked apart, so the sitting's
/// total still reports every foreground minute.
library;

import 'ceremony_item_cost.dart';

/// A foreground clock with one bucket per item kind.
///
/// A clock set back banks no time at all for that stretch, so a device clock
/// change cannot make a sitting look long.
class CeremonySittingClock {
  final Map<CeremonyItemKind, Duration> _banked = {
    CeremonyItemKind.capture: Duration.zero,
    CeremonyItemKind.outcome: Duration.zero,
  };

  /// Time spent on a step that is neither Captures nor Outcomes.
  Duration _bankedOther = Duration.zero;

  DateTime? _startedAt;
  CeremonyItemKind? _kind;

  /// The kind the clock is currently counting, or null while it is stopped
  /// or counting a step that is neither kind.
  CeremonyItemKind? get currentKind => _kind;

  /// Whether the clock is running.
  bool get isRunning => _startedAt != null;

  /// The total time banked, across every kind and the other steps.
  Duration get total =>
      _banked.values.fold(_bankedOther, (sum, value) => sum + value);

  /// The time banked for [kind].
  Duration foregroundFor(CeremonyItemKind kind) => _banked[kind]!;

  /// Starts the clock at [now], counting [kind] — or nothing, when [kind] is
  /// null (a step that is neither Captures nor Outcomes).
  ///
  /// Does nothing when the clock is already running.
  void start(DateTime now, CeremonyItemKind? kind) {
    if (_startedAt != null) return;
    _startedAt = now;
    _kind = kind;
  }

  /// Stops the clock at [now], banking the time since it started.
  ///
  /// A clock that is already stopped is left alone.
  void stop(DateTime now) {
    final startedAt = _startedAt;
    if (startedAt == null) return;
    final elapsed = now.difference(startedAt);
    _bank(startedAt, elapsed);
    _startedAt = null;
    _kind = null;
  }

  /// Moves the clock from what it was counting to [kind], at [now].
  ///
  /// A stopped clock stays stopped; a running one banks the time it spent on
  /// the previous kind and starts counting the new one.
  void switchKind(DateTime now, CeremonyItemKind? kind) {
    if (_startedAt == null) return;
    stop(now);
    start(now, kind);
  }

  /// Forgets every banked second and stops the clock.
  void reset() {
    _banked[CeremonyItemKind.capture] = Duration.zero;
    _banked[CeremonyItemKind.outcome] = Duration.zero;
    _bankedOther = Duration.zero;
    _startedAt = null;
    _kind = null;
  }

  void _bank(DateTime startedAt, Duration elapsed) {
    if (elapsed.isNegative) return;
    final kind = _kind;
    if (kind == null) {
      _bankedOther += elapsed;
      return;
    }
    _banked[kind] = _banked[kind]! + elapsed;
  }
}
