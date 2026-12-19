/// The two-minute ring: the Sprint ring's look, without the Sprint.
///
/// It draws the same ring the Focus screen draws, in the same colours, so a
/// two-minute Capture reads as the same kind of clock. It has no Sprint
/// number, no skip button and no dots: this is not a Sprint, and it records
/// nothing.
library;

import 'package:flutter/material.dart';

import '../sprint_ring.dart';
import 'two_minute_clock.dart';

/// The two-minute timer, drawn as a ring.
class TwoMinuteRing extends StatelessWidget {
  const TwoMinuteRing({super.key, required this.reading, required this.size});

  /// The clock's current reading.
  final TwoMinuteClockReading reading;

  /// The ring's diameter.
  final double size;

  @override
  Widget build(BuildContext context) {
    final countingDown = reading.phase == TwoMinutePhase.countdown;
    final ringColor = countingDown
        ? kSprintRingColor
        : sprintOvertimeColor(
            reading.phase == TwoMinutePhase.timeUp ? 1 : reading.progress,
          );
    final trackColor = countingDown
        ? kSprintCountdownTrackColor
        : kSprintOvertimeTrackColor;

    final minutes = reading.display.inMinutes
        .remainder(60)
        .toString()
        .padLeft(2, '0');
    final seconds = reading.display.inSeconds
        .remainder(60)
        .toString()
        .padLeft(2, '0');

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: RingPainter(
          progress: reading.progress,
          ringColor: ringColor,
          trackColor: trackColor,
          // The countdown runs from a full ring to an empty one, so it runs
          // anticlockwise; the extra minute fills the ring, so it runs the
          // other way.
          clockwise: !countingDown,
        ),
        child: Center(
          child: Text(
            '$minutes:$seconds',
            style: TextStyle(
              fontSize: size * 0.17,
              fontWeight: FontWeight.bold,
              color: ringColor,
              letterSpacing: -1,
            ),
          ),
        ),
      ),
    );
  }
}
