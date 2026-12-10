/// Tests for the foreground clock that banks a sitting's time by item kind.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/ceremony_item_cost.dart';
import 'package:jeeves/models/ceremony_sitting_clock.dart';

void main() {
  final base = DateTime.utc(2026, 1, 1);
  DateTime at(int seconds) => base.add(Duration(seconds: seconds));

  group('CeremonySittingClock', () {
    test('a stopped clock banks nothing', () {
      final clock = CeremonySittingClock();
      expect(clock.total, Duration.zero);
      expect(clock.foregroundFor(CeremonyItemKind.capture), Duration.zero);
      expect(clock.isRunning, isFalse);
    });

    test('time is banked into the kind the clock was counting', () {
      final clock = CeremonySittingClock();
      clock.start(at(0), CeremonyItemKind.capture);
      clock.stop(at(60));
      expect(clock.foregroundFor(CeremonyItemKind.capture),
          const Duration(minutes: 1));
      expect(clock.foregroundFor(CeremonyItemKind.outcome), Duration.zero);
      expect(clock.total, const Duration(minutes: 1));
    });

    test('a step that is neither kind banks no item time, but still counts '
        'towards the sitting', () {
      final clock = CeremonySittingClock();
      clock.start(at(0), null);
      clock.stop(at(60));
      expect(clock.foregroundFor(CeremonyItemKind.capture), Duration.zero);
      expect(clock.foregroundFor(CeremonyItemKind.outcome), Duration.zero);
      expect(clock.total, const Duration(minutes: 1));
    });

    test('stopping a stopped clock does nothing', () {
      final clock = CeremonySittingClock();
      clock.start(at(0), CeremonyItemKind.capture);
      clock.stop(at(60));
      clock.stop(at(120));
      expect(clock.foregroundFor(CeremonyItemKind.capture),
          const Duration(minutes: 1));
    });

    test('switching kind banks the previous stretch', () {
      final clock = CeremonySittingClock();
      clock.start(at(0), CeremonyItemKind.capture);
      clock.switchKind(at(60), CeremonyItemKind.outcome);
      clock.stop(at(90));
      expect(clock.foregroundFor(CeremonyItemKind.capture),
          const Duration(minutes: 1));
      expect(clock.foregroundFor(CeremonyItemKind.outcome),
          const Duration(seconds: 30));
    });

    test('switching kind while stopped keeps the clock stopped', () {
      final clock = CeremonySittingClock();
      clock.switchKind(at(0), CeremonyItemKind.outcome);
      expect(clock.isRunning, isFalse);
      expect(clock.total, Duration.zero);
    });

    test('a clock set back banks no time', () {
      final clock = CeremonySittingClock();
      clock.start(at(60), CeremonyItemKind.capture);
      clock.stop(at(0));
      expect(clock.foregroundFor(CeremonyItemKind.capture), Duration.zero);
    });

    test('reset forgets everything', () {
      final clock = CeremonySittingClock();
      clock.start(at(0), CeremonyItemKind.capture);
      clock.stop(at(60));
      clock.reset();
      expect(clock.total, Duration.zero);
      expect(clock.isRunning, isFalse);
    });
  });
}
