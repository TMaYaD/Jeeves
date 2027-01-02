/// What a change of an Outcome's Project did (issue #1761).
library;

import '../sync/hlc.dart';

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

  ProjectPlacement stamped(Hlc? clock) => ProjectPlacement(
        outcomeId: outcomeId,
        projectId: projectId,
        previousProjectId: previousProjectId,
        movedFromMaybe: movedFromMaybe,
        madeProjectId: madeProjectId,
        writtenAt: clock,
      );
}

/// How a change of several Outcomes at once ended.
enum BatchPlacementStatus {
  written,

  /// No chosen Outcome needed a write: each was already there, or none is
  /// still open. Nothing was written.
  nothingToWrite,

  /// The chosen Project no longer exists. Nothing was written.
  projectGone,

  /// The name of a new Project was blank or too long. Nothing was written.
  nameRefused,
}

/// What one change of several Outcomes wrote, and what was there before it.
class BatchPlacement {
  const BatchPlacement({
    required this.status,
    this.changes = const [],
    this.projectId,
    this.outcomeCount = 0,
    this.madeProjectId,
  });

  final BatchPlacementStatus status;

  /// One entry for each Outcome written, in the order they were chosen.
  final List<ProjectPlacement> changes;

  /// The Project the Outcomes were put in; null when they were taken out.
  final String? projectId;

  /// How many chosen Outcomes are now in the Project, or were taken out.
  final int outcomeCount;

  /// The Project this change made, if it made one.
  final String? madeProjectId;

  BatchPlacement withChanges(List<ProjectPlacement> changes) => BatchPlacement(
        status: status,
        changes: changes,
        projectId: projectId,
        outcomeCount: outcomeCount,
        madeProjectId: madeProjectId,
      );
}

/// One chosen Outcome, as the Project sheet for several speaks of it.
typedef ChosenOutcome = ({String id, String title, String? projectId});
