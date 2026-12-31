/// What a change of an Outcome's Project did (issue #1761).
library;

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
  });

  final String outcomeId;

  /// The Project written on the Outcome; null when it was taken out.
  final String? projectId;

  final String? previousProjectId;

  /// Whether the change also moved the Outcome from Someday/Maybe to Next.
  final bool movedFromMaybe;

  /// The Project this change made, if it made one.
  final String? madeProjectId;
}
