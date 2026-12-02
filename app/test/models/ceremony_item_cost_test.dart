/// Tests for the shared ceremony item costs.
///
/// A Capture asks for a couple of minutes of clarification, an Outcome for a
/// quick look. The Daily Planning and Weekly Review intros estimate from the
/// same two numbers, so they cannot disagree.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/ceremony_item_cost.dart';

void main() {
  group('ceremonyItemsCost', () {
    test('10 Captures and 100 Outcomes cost 70 minutes', () {
      expect(
        ceremonyItemsCost(captureCount: 10, outcomeCount: 100),
        const Duration(minutes: 70),
      );
    });

    test('no items cost nothing', () {
      expect(
        ceremonyItemsCost(captureCount: 0, outcomeCount: 0),
        Duration.zero,
      );
    });

    test('one Outcome costs 30 seconds', () {
      expect(
        ceremonyItemsCost(captureCount: 0, outcomeCount: 1),
        const Duration(seconds: 30),
      );
    });
  });

  group('ceremonyCostMinutesRoundedUp', () {
    test('rounds up to whole minutes', () {
      expect(ceremonyCostMinutesRoundedUp(Duration.zero), 0);
      expect(ceremonyCostMinutesRoundedUp(const Duration(seconds: 30)), 1);
      expect(ceremonyCostMinutesRoundedUp(const Duration(minutes: 1)), 1);
      expect(ceremonyCostMinutesRoundedUp(const Duration(seconds: 90)), 2);
    });
  });
}
