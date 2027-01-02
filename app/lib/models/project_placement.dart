/// What a change of an Outcome's Project did (issue #1761).
library;

import '../sync/hlc.dart';
import 'outcome_order.dart';

/// The result of putting an Outcome in a Project or taking it out.
sealed class PlacementResult {
  const PlacementResult();
}

/// The change was written. [change] is what Undo puts back.
class Placed extends PlacementResult {
  const Placed(this.change);

  final ProjectPlacement change;
}

/// The Outcome was already there, so nothing was written.
class PlacementUnchanged extends PlacementResult {
  const PlacementUnchanged();
}

/// The Outcome no longer exists. Nothing was written.
class OutcomeGone extends PlacementResult {
  const OutcomeGone();
}

/// The chosen Project no longer exists. Nothing was written.
class ProjectGone extends PlacementResult {
  const ProjectGone();
}

/// The name of a new Project was blank or too long. Nothing was written.
class NameRefused extends PlacementResult {
  const NameRefused();
}

/// What one change wrote, and what was there before it.
class ProjectPlacement {
  const ProjectPlacement({
    required this.outcomeId,
    required this.projectId,
    required this.previousProjectId,
    this.movedFromMaybe = false,
    this.madeProjectId,
    this.writtenAt,
    this.cutLinks = const [],
    this.cutTies = false,
  });

  final String outcomeId;

  /// The Project written on the Outcome; null when it was taken out.
  final String? projectId;

  final String? previousProjectId;

  /// Whether the change also moved the Outcome from Someday/Maybe to Next.
  final bool movedFromMaybe;

  /// The Project this change made, if it made one.
  final String? madeProjectId;

  /// The clock of the write on the Outcome, by which Undo knows it from a later
  /// one of the same value. Null where nothing stamps writes.
  final Hlc? writtenAt;

  /// Every Starts after link the change cut (issue #1334), for Undo.
  final List<StartsAfterLink> cutLinks;

  /// Whether one of [cutLinks] tied the Outcome to another one in the Project
  /// it left.
  final bool cutTies;

  ProjectPlacement stamped(Hlc? clock) => ProjectPlacement(
        outcomeId: outcomeId,
        projectId: projectId,
        previousProjectId: previousProjectId,
        movedFromMaybe: movedFromMaybe,
        madeProjectId: madeProjectId,
        writtenAt: clock,
        cutLinks: cutLinks,
        cutTies: cutTies,
      );
}
