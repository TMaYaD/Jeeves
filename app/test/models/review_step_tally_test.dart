/// Tests for [ReviewStepTally] and [reviewStepTallyText] — the counts the
/// Weekly Review's summary reports for each list-driven step.
///
/// The rules under test: a verdict naming another destination is a move, a
/// verdict that leaves the Outcome on the List under review is a keep, and
/// an Outcome with no verdict is skipped. An Outcome counts once.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/review_step_tally.dart';
import 'package:jeeves/models/routing_kind.dart';

void main() {
  group('ReviewStepTally.fromSnapshot', () {
    test('counts fifteen kept Outcomes as fifteen kept', () {
      final ids = [for (var index = 0; index < 15; index++) 'outcome-$index'];
      final tally = ReviewStepTally.fromSnapshot(
        outcomeIds: ids,
        routings: const {},
        keptOutcomeIds: ids.toSet(),
        reviewedList: RoutingKind.nextAction,
      );

      expect(tally.keptCount, 15);
      expect(tally.movedCount, 0);
      expect(tally.skippedCount, 0);
      expect(tally.totalCount, 15);
      expect(reviewStepTallyText(tally), '15 kept');
    });

    test('counts kept, moved and untouched Outcomes on one step', () {
      final tally = ReviewStepTally.fromSnapshot(
        outcomeIds: const ['a', 'b', 'c', 'd', 'e', 'f'],
        // 'd' was marked Done and 'e' moved to Someday/Maybe; 'a', 'b' and
        // 'c' were kept; 'f' was walked past without a verdict.
        routings: const {
          3: RoutingKind.done,
          4: RoutingKind.maybe,
        },
        keptOutcomeIds: const {'a', 'b', 'c'},
        reviewedList: RoutingKind.nextAction,
      );

      expect(tally.keptCount, 3);
      expect(tally.movedCount, 2);
      expect(tally.skippedCount, 1);
      expect(reviewStepTallyText(tally), '3 kept · 2 moved · 1 skipped');
    });

    test('a routing back onto the List under review counts as kept', () {
      final tally = ReviewStepTally.fromSnapshot(
        outcomeIds: const ['a'],
        routings: const {0: RoutingKind.nextAction},
        keptOutcomeIds: const {},
        reviewedList: RoutingKind.nextAction,
      );

      expect(tally.keptCount, 1);
      expect(tally.movedCount, 0);
      expect(reviewStepTallyText(tally), '1 kept');
    });

    test('an Outcome both moved and kept counts once, as moved', () {
      final tally = ReviewStepTally.fromSnapshot(
        outcomeIds: const ['a'],
        routings: const {0: RoutingKind.trash},
        keptOutcomeIds: const {'a'},
        reviewedList: RoutingKind.nextAction,
      );

      expect(tally.movedCount, 1);
      expect(tally.keptCount, 0);
      expect(tally.totalCount, 1);
      expect(reviewStepTallyText(tally), '1 moved');
    });

    test('Outcomes with no verdict are skipped', () {
      final tally = ReviewStepTally.fromSnapshot(
        outcomeIds: const ['a', 'b', 'c', 'd'],
        routings: const {},
        keptOutcomeIds: const {},
        reviewedList: RoutingKind.nextAction,
      );

      expect(tally.skippedCount, 4);
      expect(reviewStepTallyText(tally), '4 skipped');
    });

    test('an empty step holds nothing', () {
      final tally = ReviewStepTally.fromSnapshot(
        outcomeIds: const [],
        routings: const {},
        keptOutcomeIds: const {},
        reviewedList: RoutingKind.nextAction,
      );

      expect(tally.totalCount, 0);
      expect(reviewStepTallyText(tally), 'Nothing to review');
    });
  });

  group('reviewStepTallyText', () {
    test('leaves out the counts that are zero', () {
      expect(
        reviewStepTallyText(const ReviewStepTally(
          keptCount: 15,
          movedCount: 0,
          skippedCount: 0,
        )),
        '15 kept',
      );
      expect(
        reviewStepTallyText(const ReviewStepTally(
          keptCount: 0,
          movedCount: 2,
          skippedCount: 0,
        )),
        '2 moved',
      );
      expect(
        reviewStepTallyText(const ReviewStepTally(
          keptCount: 0,
          movedCount: 0,
          skippedCount: 3,
        )),
        '3 skipped',
      );
    });

    test('reads kept, moved and skipped in that order', () {
      expect(
        reviewStepTallyText(const ReviewStepTally(
          keptCount: 3,
          movedCount: 2,
          skippedCount: 1,
        )),
        '3 kept · 2 moved · 1 skipped',
      );
    });
  });
}
