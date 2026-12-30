import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/ceremony_item_cost.dart';
import 'package:jeeves/providers/periodic_review_ranker.dart';

PeriodicReviewCandidate candidate(
  String id, {
  PeriodicReviewStepKind step = PeriodicReviewStepKind.next,
  DateTime? clarified,
  DateTime? created,
}) => PeriodicReviewCandidate(
  step: step,
  id: id,
  lastClarifiedAt: clarified,
  createdAt: created ?? DateTime.utc(2026),
);

void main() {
  const ranker = FreshnessPeriodicReviewRanker();

  test('Inbox first, then Bypassed, then every step interleaves by least recent clarification', () async {
    final day = DateTime.utc(2026, 3, 10);
    final inputs = [
      candidate('someday-oldest', step: PeriodicReviewStepKind.someday,
          clarified: day.subtract(const Duration(days: 80))),
      candidate('next-old', clarified: day.subtract(const Duration(days: 60))),
      candidate('waiting-recent', step: PeriodicReviewStepKind.waitingFor,
          clarified: day.subtract(const Duration(days: 1))),
      candidate('next-never', created: day),
      candidate('capture-late', step: PeriodicReviewStepKind.inbox,
          created: day.add(const Duration(days: 5))),
      candidate('capture-early', step: PeriodicReviewStepKind.inbox, created: day),
      candidate('someday-recent', step: PeriodicReviewStepKind.someday, clarified: day),
      candidate('bypassed', step: PeriodicReviewStepKind.bypassed,
          clarified: day.subtract(const Duration(days: 1))),
    ];
    const expected = ['capture-early', 'capture-late', 'bypassed', 'next-never',
      'someday-oldest', 'next-old', 'waiting-recent', 'someday-recent'];
    for (var seed = 0; seed < 10; seed++) {
      final shuffled = [...inputs]..shuffle(Random(seed));
      expect((await ranker.rank(shuffled)).map((c) => c.id), expected);
    }
  });

  test('ties fall to creation, id, then step order', () async {
    final date = DateTime.utc(2026);
    final inputs = [
      candidate('x', step: PeriodicReviewStepKind.someday, clarified: date),
      candidate('x', step: PeriodicReviewStepKind.waitingFor, clarified: date),
      candidate('b', clarified: date),
      candidate('a', clarified: date, created: date.add(const Duration(days: 1))),
    ];
    final ranked = await ranker.rank(inputs);
    expect(ranked.map((c) => (c.step, c.id)), [
      (PeriodicReviewStepKind.next, 'b'),
      (PeriodicReviewStepKind.waitingFor, 'x'),
      (PeriodicReviewStepKind.someday, 'x'),
      (PeriodicReviewStepKind.next, 'a'),
    ]);
  });

  test('null clarification first, then clarification, creation and id', () async {
    final date = DateTime.utc(2026);
    final inputs = [
      candidate('z', clarified: date),
      candidate('a', clarified: date),
      candidate('older-created', clarified: date, created: date.subtract(const Duration(days: 1))),
      candidate('older-clarified', clarified: date.subtract(const Duration(days: 1))),
      candidate('never'),
    ];
    expect((await ranker.rank(inputs)).map((c) => c.id),
      ['never', 'older-clarified', 'older-created', 'a', 'z']);
  });

  test('a Sprint length is offered only below the full estimate', () {
    List<int> counts(Duration totalCost, {int sprintDurationMinutes = 20}) =>
        weeklyReviewBudgetSprintCounts(totalCost,
            sprintDurationMinutes: sprintDurationMinutes,
            costliestItemCost: kCaptureClarifyCost);

    expect(counts(Duration.zero), isEmpty);
    expect(counts(const Duration(minutes: 20)), isEmpty);
    expect(counts(const Duration(minutes: 20, seconds: 30)), [1]);
    expect(counts(const Duration(minutes: 40)), [1]);
    expect(counts(const Duration(minutes: 60)), [1, 2]);
    expect(counts(const Duration(minutes: 60, seconds: 30)), [1, 2, 3]);
    expect(counts(const Duration(minutes: 75), sprintDurationMinutes: 25),
        [1, 2]);
    expect(counts(const Duration(hours: 2), sprintDurationMinutes: 25),
        [1, 2, 3]);
  });

  test('a length too short for the costliest item is not offered', () {
    List<int> counts(Duration costliestItemCost) =>
        weeklyReviewBudgetSprintCounts(const Duration(hours: 1),
            sprintDurationMinutes: 5, costliestItemCost: costliestItemCost);

    expect(counts(const Duration(minutes: 6)), [2, 3]);
    expect(counts(const Duration(minutes: 5)), [1, 2, 3]);
  });

  group('fillWeeklyReviewBudget', () {
    test('a 20-minute budget holds the first 10 of 30 Captures', () {
      final ranked = [
        for (var index = 0; index < 30; index++)
          candidate('c$index', step: PeriodicReviewStepKind.inbox),
      ];
      final filled = fillWeeklyReviewBudget(
          ranked, const Duration(minutes: 20), CeremonyItemCosts.defaults);
      expect(filled.map((c) => c.id),
          [for (var index = 0; index < 10; index++) 'c$index']);
    });

    test('a 20-minute budget holds the first 40 of 100 Outcomes', () {
      final ranked = [
        for (var index = 0; index < 100; index++) candidate('o$index'),
      ];
      final filled = fillWeeklyReviewBudget(
          ranked, const Duration(minutes: 20), CeremonyItemCosts.defaults);
      expect(filled.map((c) => c.id),
          [for (var index = 0; index < 40; index++) 'o$index']);
    });

    test('30 Captures in 30 minutes hold the first 15', () {
      final ranked = [
        for (var index = 0; index < 30; index++)
          candidate('c$index', step: PeriodicReviewStepKind.inbox),
      ];
      final filled =
          fillWeeklyReviewBudget(
              ranked, const Duration(minutes: 30), CeremonyItemCosts.defaults);
      expect(filled.map((c) => c.id),
          [for (var index = 0; index < 15; index++) 'c$index']);
    });

    test('10 Captures and 100 Outcomes in 30 minutes hold the 10 and the '
        'first 20', () {
      final ranked = [
        for (var index = 0; index < 10; index++)
          candidate('c$index', step: PeriodicReviewStepKind.inbox),
        for (var index = 0; index < 100; index++) candidate('o$index'),
      ];
      final filled =
          fillWeeklyReviewBudget(
              ranked, const Duration(minutes: 30), CeremonyItemCosts.defaults);
      expect(filled.map((c) => c.id), [
        for (var index = 0; index < 10; index++) 'c$index',
        for (var index = 0; index < 20; index++) 'o$index',
      ]);
    });

    test('a Capture that does not fit ends the run, and no cheaper Outcome '
        'takes its place', () {
      final ranked = [
        for (var index = 0; index < 8; index++)
          candidate('c$index', step: PeriodicReviewStepKind.inbox),
        for (var index = 0; index < 5; index++) candidate('o$index'),
      ];
      final filled =
          fillWeeklyReviewBudget(
              ranked, const Duration(minutes: 15), CeremonyItemCosts.defaults);
      expect(filled.map((c) => c.id),
          [for (var index = 0; index < 7; index++) 'c$index']);
    });

    test('every Outcome step kind costs 30 seconds', () {
      final ranked = [
        candidate('b', step: PeriodicReviewStepKind.bypassed),
        candidate('w', step: PeriodicReviewStepKind.waitingFor),
        candidate('n', step: PeriodicReviewStepKind.next),
        candidate('s', step: PeriodicReviewStepKind.someday),
      ];
      final filled = fillWeeklyReviewBudget(
          ranked, const Duration(minutes: 1), CeremonyItemCosts.defaults);
      expect(filled.map((c) => c.id), ['b', 'w']);
    });

    test('the learned costs decide what fits', () {
      const costs = CeremonyItemCosts(
        captureCost: Duration(minutes: 2),
        outcomeCost: Duration(seconds: 5),
      );
      final ranked = [
        candidate('c', step: PeriodicReviewStepKind.inbox),
        for (var index = 0; index < 200; index++) candidate('o$index'),
      ];
      // 15 minutes hold the Capture (2 minutes) and 156 Outcomes at 5 seconds.
      final filled = fillWeeklyReviewBudget(
          ranked, const Duration(minutes: 15), costs);
      expect(filled.length, 157);
      expect(filled.last.id, 'o155');
    });

    test('a Capture costs two minutes', () {
      final ranked = [
        candidate('c', step: PeriodicReviewStepKind.inbox),
        candidate('n', step: PeriodicReviewStepKind.next),
      ];
      expect(
          fillWeeklyReviewBudget(ranked, const Duration(minutes: 1),
              CeremonyItemCosts.defaults),
          isEmpty);
      expect(
          fillWeeklyReviewBudget(ranked, const Duration(minutes: 2),
                  CeremonyItemCosts.defaults)
              .map((c) => c.id),
          ['c']);
    });
  });
}
