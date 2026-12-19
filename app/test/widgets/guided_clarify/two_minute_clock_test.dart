/// The two-minute clock, as pure data.
///
/// The clock is read from the wall, never from counted ticks: a phone that
/// slept or was backgrounded still reads the right time when it comes back.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/guided_clarify/two_minute_clock.dart';

void main() {
  final start = DateTime.utc(2026, 12, 18, 9);

  TwoMinuteClockReading at(int seconds) => TwoMinuteClockReading.at(
    start,
    start.add(Duration(seconds: seconds)),
  );

  test('the countdown starts at two minutes on a full ring', () {
    final reading = at(0);
    expect(reading.phase, TwoMinutePhase.countdown);
    expect(reading.display, const Duration(minutes: 2));
    expect(reading.progress, 1.0);
  });

  test('the countdown runs down towards an empty ring', () {
    final reading = at(119);
    expect(reading.phase, TwoMinutePhase.countdown);
    expect(reading.display, const Duration(seconds: 1));
    expect(reading.progress, closeTo(1 / 120, 0.0001));
  });

  test('the extra minute starts the moment the two are up', () {
    final reading = at(120);
    expect(reading.phase, TwoMinutePhase.extraMinute);
    expect(reading.display, Duration.zero);
    expect(reading.progress, 0);
  });

  test('the extra minute fills the ring as it runs', () {
    final reading = at(150);
    expect(reading.phase, TwoMinutePhase.extraMinute);
    expect(reading.display, const Duration(seconds: 30));
    expect(reading.progress, 0.5);
  });

  test('the clock stops on a full ring at three minutes', () {
    final reading = at(180);
    expect(reading.phase, TwoMinutePhase.timeUp);
    expect(reading.display, const Duration(minutes: 1));
    expect(reading.progress, 1);
  });

  test('a clock that jumped ahead reads time up', () {
    final reading = at(400);
    expect(reading.phase, TwoMinutePhase.timeUp);
    expect(reading.display, const Duration(minutes: 1));
    expect(reading.progress, 1);
  });

  test('a clock that moved backwards reads the start', () {
    final reading = at(-30);
    expect(reading.phase, TwoMinutePhase.countdown);
    expect(reading.display, const Duration(minutes: 2));
    expect(reading.progress, 1.0);
  });

  test('the countdown is two minutes and the extra minute is one', () {
    expect(kTwoMinuteCountdown, const Duration(minutes: 2));
    expect(kTwoMinuteExtraMinute, const Duration(minutes: 1));
    expect(kTwoMinuteTotal, const Duration(minutes: 3));
  });
}
