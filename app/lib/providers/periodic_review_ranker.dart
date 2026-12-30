import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/ceremony_item_cost.dart';

enum PeriodicReviewStepKind { inbox, bypassed, waitingFor, next, someday }

class PeriodicReviewCandidate {
  const PeriodicReviewCandidate({
    required this.step,
    required this.id,
    required this.lastClarifiedAt,
    required this.createdAt,
  });

  final PeriodicReviewStepKind step;
  final String id;
  final DateTime? lastClarifiedAt;
  final DateTime createdAt;
}

/// What reviewing one candidate asks of the user at [costs]: a Capture costs a
/// clarification, an Outcome a quick look.
Duration periodicReviewCandidateCost(
  PeriodicReviewCandidate candidate,
  CeremonyItemCosts costs,
) =>
    candidate.step == PeriodicReviewStepKind.inbox
        ? costs.captureCost
        : costs.outcomeCost;

/// How many Sprint lengths a session may last, when the whole review would
/// take [totalCost]: each one shorter than the whole, and long enough for an
/// item of [costliestItemCost].
List<int> weeklyReviewBudgetSprintCounts(
  Duration totalCost, {
  required int sprintDurationMinutes,
  required Duration costliestItemCost,
}) {
  bool isOffered(Duration length) =>
      length < totalCost && length >= costliestItemCost;
  return [
    for (final sprintCount in const [1, 2, 3])
      if (isOffered(Duration(minutes: sprintCount * sprintDurationMinutes)))
        sprintCount,
  ];
}

/// The longest run of [ranked], from the top, whose costs fit in [budget].
///
/// The run stops at the first item that does not fit: a cheaper item further
/// down never takes its place, so a session keeps the rank order it was
/// given.
List<PeriodicReviewCandidate> fillWeeklyReviewBudget(
  Iterable<PeriodicReviewCandidate> ranked,
  Duration budget,
  CeremonyItemCosts costs,
) {
  final selected = <PeriodicReviewCandidate>[];
  var spent = Duration.zero;
  for (final candidate in ranked) {
    final cost = periodicReviewCandidateCost(candidate, costs);
    if (spent + cost > budget) break;
    selected.add(candidate);
    spent += cost;
  }
  return selected;
}

abstract interface class PeriodicReviewRanker {
  Future<List<PeriodicReviewCandidate>> rank(List<PeriodicReviewCandidate> candidates);
}

final periodicReviewRankerProvider = Provider<PeriodicReviewRanker>(
  (ref) => const FreshnessPeriodicReviewRanker(),
);

/// Inbox first, then Bypassed Outcomes, then least recently clarified; see CEREMONIES.md, Weekly Review sessions.
class FreshnessPeriodicReviewRanker implements PeriodicReviewRanker {
  const FreshnessPeriodicReviewRanker();

  @override
  Future<List<PeriodicReviewCandidate>> rank(List<PeriodicReviewCandidate> candidates) async {
    return [...candidates]..sort((a, b) {
      final aIsInbox = a.step == PeriodicReviewStepKind.inbox;
      final bIsInbox = b.step == PeriodicReviewStepKind.inbox;
      if (aIsInbox != bIsInbox) return aIsInbox ? -1 : 1;
      final aIsBypassed = a.step == PeriodicReviewStepKind.bypassed;
      final bIsBypassed = b.step == PeriodicReviewStepKind.bypassed;
      if (aIsBypassed != bIsBypassed) return aIsBypassed ? -1 : 1;
      final aClarified = a.lastClarifiedAt;
      final bClarified = b.lastClarifiedAt;
      var order = aClarified == null
          ? (bClarified == null ? 0 : -1)
          : (bClarified == null ? 1 : aClarified.compareTo(bClarified));
      if (order != 0) return order;
      order = a.createdAt.compareTo(b.createdAt);
      if (order != 0) return order;
      order = a.id.compareTo(b.id);
      return order != 0 ? order : a.step.index.compareTo(b.step.index);
    });
  }
}
