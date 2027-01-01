/// The order of a Project's Outcomes (issue #1334): which Starts after links
/// count, which one a loop makes every device ignore, and what may be chosen.
///
/// Two devices can each add a link while apart that together make a loop. The
/// links all stay stored. Every device runs this on the same rows, so all of
/// them ignore the same newer link, and none writes anything to say so.
library;

import 'package:flutter/foundation.dart';

import '../sync/ids.dart';

/// [outcomeId] starts after [startsAfterOutcomeId].
@immutable
class StartsAfterLink {
  const StartsAfterLink({
    required this.outcomeId,
    required this.startsAfterOutcomeId,
    required this.linkedAt,
  });

  /// The later Outcome: the one that waits.
  final String outcomeId;

  /// The earlier Outcome: the one that has to finish first.
  final String startsAfterOutcomeId;

  /// ISO-8601 UTC text: when the user made the link.
  final String linkedAt;

  /// The id of the link's row and merge entity.
  String get id => startsAfterIdFor(outcomeId, startsAfterOutcomeId);

  /// Older first, then by id, so links made at one instant order alike on every
  /// device.
  static int compare(StartsAfterLink a, StartsAfterLink b) {
    final byTime = a.linkedAt.compareTo(b.linkedAt);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }

  @override
  bool operator ==(Object other) =>
      other is StartsAfterLink &&
      other.outcomeId == outcomeId &&
      other.startsAfterOutcomeId == startsAfterOutcomeId &&
      other.linkedAt == linkedAt;

  @override
  int get hashCode => Object.hash(outcomeId, startsAfterOutcomeId, linkedAt);

  @override
  String toString() => '$outcomeId after $startsAfterOutcomeId at $linkedAt';
}

/// The links of one Project, sorted into those that count and those ignored.
class OutcomeOrder {
  /// [memberIds] are **all** the Project's Outcomes, done and trashed ones
  /// included, so that finishing or restoring one never changes which link is
  /// ignored. A link with an end outside them does not count at all.
  factory OutcomeOrder({
    required Iterable<String> memberIds,
    required Iterable<StartsAfterLink> links,
  }) {
    final members = memberIds.toSet();
    final sorted = [
      for (final link in links)
        if (members.contains(link.outcomeId) &&
            members.contains(link.startsAfterOutcomeId))
          link,
    ]..sort(StartsAfterLink.compare);
    final order = OutcomeOrder._();
    for (final link in sorted) {
      if (order.closesLoop(link.outcomeId, link.startsAfterOutcomeId)) {
        order.ignored.add(link);
      } else {
        order.kept.add(link);
        (order._earlier[link.outcomeId] ??= [])
            .add(link.startsAfterOutcomeId);
      }
    }
    return order;
  }

  OutcomeOrder._();

  /// The links that count, oldest first.
  final List<StartsAfterLink> kept = [];

  /// The links each of which would close a loop with older ones, oldest first.
  final List<StartsAfterLink> ignored = [];

  /// Each Outcome's direct earlier Outcomes, in link order.
  final Map<String, List<String>> _earlier = {};

  /// What [outcomeId] directly starts after, in link order.
  List<String> startsAfter(String outcomeId) =>
      List.unmodifiable(_earlier[outcomeId] ?? const []);

  /// What directly starts after [outcomeId], in link order.
  List<String> startedAfter(String outcomeId) => [
        for (final link in kept)
          if (link.startsAfterOutcomeId == outcomeId) link.outcomeId,
      ];

  /// Whether [later] starts after [earlier], directly or through others.
  bool comesAfter(String later, String earlier) {
    final seen = <String>{};
    final open = [later];
    while (open.isNotEmpty) {
      for (final id in _earlier[open.removeLast()] ?? const <String>[]) {
        if (id == earlier) return true;
        if (seen.add(id)) open.add(id);
      }
    }
    return false;
  }

  /// Whether "[outcomeId] starts after [startsAfterOutcomeId]" would close a
  /// loop with the links that count.
  bool closesLoop(String outcomeId, String startsAfterOutcomeId) =>
      outcomeId == startsAfterOutcomeId ||
      comesAfter(startsAfterOutcomeId, outcomeId);

  /// Those of [openIds] that [outcomeId] may be said to start after, in the
  /// order given.
  List<String> offeredFor(String outcomeId, Iterable<String> openIds) => [
        for (final id in openIds)
          if (!closesLoop(outcomeId, id)) id,
      ];

  /// [ids], given by creation, with each one after those of [ids] it starts
  /// after: the first whose earlier ones are all placed is taken next.
  List<String> inOrder(List<String> ids) {
    final left = [...ids];
    final shown = ids.toSet();
    final placed = <String>{};
    final result = <String>[];
    while (left.isNotEmpty) {
      // The kept links hold no loop, so one of those left is always ready.
      final next = left.indexWhere((id) => (_earlier[id] ?? const <String>[])
          .every((e) => !shown.contains(e) || placed.contains(e)));
      final id = left.removeAt(next);
      placed.add(id);
      result.add(id);
    }
    return result;
  }
}
