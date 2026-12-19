/// The energy rule the Daily Planning uses to hide work that asks more than
/// the user has today, and the two-minute offer asks before it offers.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/energy_fit.dart';

void main() {
  group('energyFits', () {
    test('a missing day energy fits everything', () {
      // The day's energy is only known during Daily Planning, so everywhere
      // else nothing is held back.
      expect(energyFits('high', null), isTrue);
      expect(energyFits(null, null), isTrue);
    });

    test('a missing Outcome energy fits', () {
      expect(energyFits(null, 'low'), isTrue);
    });

    test('unknown values on either side fit', () {
      // An unknown value must never hide work.
      expect(energyFits('enormous', 'low'), isTrue);
      expect(energyFits('high', 'sleepy'), isTrue);
      expect(energyFits('high', ''), isTrue);
    });

    test('low fits a medium or a high day', () {
      expect(energyFits('low', 'medium'), isTrue);
      expect(energyFits('low', 'high'), isTrue);
    });

    test('medium fits a medium or a high day, but not a low one', () {
      expect(energyFits('medium', 'medium'), isTrue);
      expect(energyFits('medium', 'high'), isTrue);
      expect(energyFits('medium', 'low'), isFalse);
    });

    test('high fits only a high day', () {
      expect(energyFits('high', 'high'), isTrue);
      expect(energyFits('high', 'medium'), isFalse);
      expect(energyFits('high', 'low'), isFalse);
    });
  });
}
