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
        ceremonyItemsCost(
          captureCount: 10,
          outcomeCount: 100,
          costs: CeremonyItemCosts.defaults,
        ),
        const Duration(minutes: 70),
      );
    });

    test('no items cost nothing', () {
      expect(
        ceremonyItemsCost(
          captureCount: 0,
          outcomeCount: 0,
          costs: CeremonyItemCosts.defaults,
        ),
        Duration.zero,
      );
    });

    test('one Outcome costs 30 seconds', () {
      expect(
        ceremonyItemsCost(
          captureCount: 0,
          outcomeCount: 1,
          costs: CeremonyItemCosts.defaults,
        ),
        const Duration(seconds: 30),
      );
    });

    test('the learned costs are used instead of the defaults', () {
      expect(
        ceremonyItemsCost(
          captureCount: 1,
          outcomeCount: 2,
          costs: const CeremonyItemCosts(
            captureCost: Duration(seconds: 10),
            outcomeCost: Duration(seconds: 5),
          ),
        ),
        const Duration(seconds: 20),
      );
    });
  });

  group('CeremonyItemCosts', () {
    test('the defaults are 2 minutes per Capture and 30 seconds per Outcome',
        () {
      expect(CeremonyItemCosts.defaults.captureCost, kCaptureClarifyCost);
      expect(CeremonyItemCosts.defaults.outcomeCost, kOutcomeReviewCost);
    });

    test('costFor answers for each kind', () {
      const costs = CeremonyItemCosts(
        captureCost: Duration(seconds: 10),
        outcomeCost: Duration(seconds: 5),
      );
      expect(costs.costFor(CeremonyItemKind.capture), const Duration(seconds: 10));
      expect(costs.costFor(CeremonyItemKind.outcome), const Duration(seconds: 5));
    });
  });

  group('ceremonyCostMinutesRoundedUp', () {
    test('rounds up to whole minutes', () {
      expect(ceremonyCostMinutesRoundedUp(Duration.zero), 0);
      expect(ceremonyCostMinutesRoundedUp(const Duration(seconds: 30)), 1);
      expect(ceremonyCostMinutesRoundedUp(const Duration(minutes: 1)), 1);
      expect(ceremonyCostMinutesRoundedUp(const Duration(seconds: 90)), 2);
    });

    test('keeps the sub-second part when rounding up', () {
      // A learned cost carries milliseconds, so a total can sit just over a
      // minute boundary. Rounding that down would read as a minute less than
      // the sitting takes.
      expect(
        ceremonyCostMinutesRoundedUp(const Duration(milliseconds: 300500)),
        6,
      );
      expect(
        ceremonyCostMinutesRoundedUp(const Duration(milliseconds: 599999)),
        10,
      );
      expect(
        ceremonyCostMinutesRoundedUp(const Duration(milliseconds: 600000)),
        10,
      );
      expect(
        ceremonyCostMinutesRoundedUp(const Duration(milliseconds: 600001)),
        11,
      );
    });

    test('a learned cost just over a minute boundary rounds up', () {
      final total = ceremonyItemsCost(
        captureCount: 5,
        outcomeCount: 0,
        costs: const CeremonyItemCosts(
          captureCost: Duration(milliseconds: 60100),
          outcomeCost: Duration(milliseconds: 5000),
        ),
      );

      expect(total, const Duration(milliseconds: 300500));
      expect(ceremonyCostMinutesRoundedUp(total), 6);
    });
  });
}
