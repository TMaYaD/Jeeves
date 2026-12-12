/// Tests for learning the per-item ceremony cost from recorded sittings.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/ceremony_item_cost.dart';
import 'package:jeeves/models/ceremony_sitting_pace.dart';

CeremonySittingPace _sitting({
  required String id,
  required DateTime completedAt,
  int captureCount = 5,
  int captureForegroundMs = 5 * 60000,
  int outcomeCount = 5,
  int outcomeForegroundMs = 5 * 30000,
}) =>
    CeremonySittingPace(
      id: id,
      ceremony: CeremonyKind.weeklyReview,
      completedAt: completedAt,
      captureCount: captureCount,
      captureForegroundMs: captureForegroundMs,
      outcomeCount: outcomeCount,
      outcomeForegroundMs: outcomeForegroundMs,
    );

void main() {
  final base = DateTime.utc(2026, 1, 1);

  group('learnCeremonyItemCosts', () {
    test('no sittings leave both kinds at the defaults', () {
      final costs = learnCeremonyItemCosts(const []);
      expect(costs, CeremonyItemCosts.defaults);
    });

    test('5 sittings at 5 seconds per Outcome learn that cost', () {
      final sittings = [
        for (var index = 0; index < 5; index++)
          _sitting(
            id: 'sitting-$index',
            completedAt: base.add(Duration(days: index)),
            outcomeCount: 5,
            outcomeForegroundMs: 5 * 5000,
          ),
      ];
      final costs = learnCeremonyItemCosts(sittings);
      expect(costs.outcomeCost, const Duration(seconds: 5));
      // The Captures were learned too: 5 captures at 1 minute each.
      expect(costs.captureCost, const Duration(minutes: 1));
    });

    test('a sitting with fewer than 5 items of a kind does not move that '
        'kind, but still counts for the other kind', () {
      final sittings = [
        for (var index = 0; index < 4; index++)
          _sitting(
            id: 'sitting-$index',
            completedAt: base.add(Duration(days: index)),
            outcomeCount: 4,
            outcomeForegroundMs: 4 * 5000,
            captureCount: 5,
            captureForegroundMs: 5 * 60000,
          ),
        _sitting(
          id: 'sitting-4',
          completedAt: base.add(const Duration(days: 4)),
          outcomeCount: 4,
          outcomeForegroundMs: 4 * 5000,
          captureCount: 5,
          captureForegroundMs: 5 * 60000,
        ),
      ];
      final costs = learnCeremonyItemCosts(sittings);
      expect(costs.outcomeCost, kOutcomeReviewCost);
      expect(costs.captureCost, const Duration(minutes: 1));
    });

    test('only the newest 5 sittings count', () {
      final sittings = [
        // An old, slow sitting: it must not be counted.
        _sitting(
          id: 'old',
          completedAt: base,
          outcomeCount: 5,
          outcomeForegroundMs: 5 * 600000,
        ),
        for (var index = 0; index < 5; index++)
          _sitting(
            id: 'new-$index',
            completedAt: base.add(Duration(days: index + 1)),
            outcomeCount: 5,
            outcomeForegroundMs: 5 * 5000,
          ),
      ];
      expect(
        learnCeremonyItemCosts(sittings).outcomeCost,
        const Duration(seconds: 5),
      );
    });

    test('the median is used, not the mean: one slow sitting does not move '
        'it', () {
      final sittings = [
        for (var index = 0; index < 4; index++)
          _sitting(
            id: 'fast-$index',
            completedAt: base.add(Duration(days: index)),
            outcomeCount: 5,
            outcomeForegroundMs: 5 * 5000,
          ),
        _sitting(
          id: 'slow',
          completedAt: base.add(const Duration(days: 4)),
          outcomeCount: 5,
          outcomeForegroundMs: 5 * 600000,
        ),
      ];
      expect(
        learnCeremonyItemCosts(sittings).outcomeCost,
        const Duration(seconds: 5),
      );
    });

    test('a sitting with no time spent says nothing', () {
      final sittings = [
        for (var index = 0; index < 5; index++)
          _sitting(
            id: 'sitting-$index',
            completedAt: base.add(Duration(days: index)),
            outcomeCount: 5,
            outcomeForegroundMs: 0,
          ),
      ];
      expect(
        learnCeremonyItemCosts(sittings).outcomeCost,
        kOutcomeReviewCost,
      );
    });

    test('fewer than 5 qualifying sittings leave the default in place', () {
      final sittings = [
        for (var index = 0; index < 4; index++)
          _sitting(
            id: 'sitting-$index',
            completedAt: base.add(Duration(days: index)),
            outcomeCount: 5,
            outcomeForegroundMs: 5 * 5000,
          ),
      ];
      expect(
        learnCeremonyItemCosts(sittings).outcomeCost,
        kOutcomeReviewCost,
      );
    });

    test('sittings from both ceremonies feed one cost per kind', () {
      final sittings = [
        for (var index = 0; index < 3; index++)
          _sitting(
            id: 'wr-$index',
            completedAt: base.add(Duration(days: index)),
            outcomeCount: 5,
            outcomeForegroundMs: 5 * 5000,
          ),
        for (var index = 0; index < 2; index++)
          CeremonySittingPace(
            id: 'dp-$index',
            ceremony: CeremonyKind.dailyPlanning,
            completedAt: base.add(Duration(days: index + 10)),
            captureCount: 5,
            captureForegroundMs: 5 * 60000,
            outcomeCount: 5,
            outcomeForegroundMs: 5 * 5000,
          ),
      ];
      expect(
        learnCeremonyItemCosts(sittings).outcomeCost,
        const Duration(seconds: 5),
      );
    });
  });

  group('CeremonySittingPace', () {
    test('a stored value round trips', () {
      final sitting = _sitting(id: 'sitting-1', completedAt: base);
      final restored =
          CeremonySittingPace.fromStored('sitting-1', sitting.toStored());
      expect(restored, sitting);
    });

    test('a tombstone reads as nothing', () {
      expect(CeremonySittingPace.fromStored('sitting-1', null), isNull);
    });

    test('a malformed value reads as nothing', () {
      expect(CeremonySittingPace.fromStored('sitting-1', 'nonsense'), isNull);
      expect(CeremonySittingPace.fromStored('sitting-1', const {}), isNull);
      final missingField = _sitting(id: 'sitting-1', completedAt: base).toStored()
        ..remove('outcome_count');
      expect(CeremonySittingPace.fromStored('sitting-1', missingField), isNull);
    });

    test('a negative field reads as nothing', () {
      final negative = _sitting(id: 'sitting-1', completedAt: base).toStored()
        ..['capture_count'] = -1;
      expect(CeremonySittingPace.fromStored('sitting-1', negative), isNull);
    });

    test('an unknown ceremony reads as nothing', () {
      final unknown = _sitting(id: 'sitting-1', completedAt: base).toStored()
        ..['ceremony'] = 'shutdown';
      expect(CeremonySittingPace.fromStored('sitting-1', unknown), isNull);
    });
  });

  group('the preference key', () {
    test('each sitting has its own key under the family prefix', () {
      expect(ceremonySittingPaceKey('abc'), 'ceremony_sitting_pace.abc');
      expect(ceremonySittingPaceKey('abc'),
          startsWith(ceremonySittingPaceKeyPrefix));
    });
  });
}
