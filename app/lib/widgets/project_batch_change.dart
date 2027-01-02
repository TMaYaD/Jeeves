/// One change of the Project of several Outcomes (issue #1775): made once,
/// said once, with one Undo.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../providers/projects_provider.dart';
import 'project_messages.dart';
import 'project_picker_sheet.dart';

/// Holds everything a change needs, read at the tap: the surface that offered
/// it may be gone by the time Undo or "Try again" is tapped.
class ProjectBatchChange {
  const ProjectBatchChange({
    required this.actions,
    required this.messenger,
    required this.outcomeIds,
    required this.onChanged,
    required this.onChooseAgain,
    this.onNothing,
    this.onOpen,
  });

  final ProjectActions actions;
  final ScaffoldMessengerState? messenger;

  /// The chosen Outcomes, in the order they were chosen.
  final List<String> outcomeIds;

  /// Called once the change is written.
  final VoidCallback onChanged;

  /// Called by "Try again" when the choice has to be made again.
  final VoidCallback onChooseAgain;

  /// Called when no chosen Outcome needed a write.
  final VoidCallback? onNothing;

  /// Goes to a Project; null where the message offers no "Open".
  final void Function(String projectId)? onOpen;

  Future<void> apply(ProjectChoice choice) async {
    try {
      final result = await switch (choice) {
        ChosenProject() => actions.putAll(outcomeIds, choice.projectId),
        NewProjectName() => actions.putAllInNew(outcomeIds, choice.name),
        TakeOutOfProject() => actions.takeAllOut(outcomeIds),
      };
      switch (result.status) {
        case BatchPlacementStatus.written:
          onChanged();
          await _sayChanged(choice, result);
        // The selection stays, and the choice has to be made again.
        case BatchPlacementStatus.projectGone ||
              BatchPlacementStatus.nameRefused:
          sayProjectNotSaved(messenger, onChooseAgain);
        case BatchPlacementStatus.nothingToWrite:
          onNothing?.call();
      }
    } catch (error, stackTrace) {
      debugPrint('Project change failed: $error\n$stackTrace');
      sayProjectNotSaved(messenger, () => unawaited(apply(choice)));
    }
  }

  Future<void> _sayChanged(ProjectChoice choice, BatchPlacement result) async {
    final name = switch (choice) {
      ChosenProject() => choice.name,
      NewProjectName() => choice.name,
      TakeOutOfProject() => null,
    };
    final open = onOpen;
    final projectId = result.projectId;
    sayProjectChanged(
      messenger,
      name != null
          ? outcomesPutMessage(
              result.outcomeCount,
              name,
              fromMaybe: result.changes.where((c) => c.movedFromMaybe).length,
            )
          : outcomesTakenOutMessage(
              result.outcomeCount, await _nameLeft(result)),
      onUndo: () => unawaited(_undo(result)),
      onOpen: open == null || projectId == null ? null : () => open(projectId),
    );
  }

  /// The one Project the Outcomes left; null when they left several, or when
  /// its name cannot be read. The change is written by now, so a failed read
  /// must not be said as a failed change, which would take its Undo away.
  Future<String?> _nameLeft(BatchPlacement result) async {
    final left = {for (final c in result.changes) c.previousProjectId!};
    if (left.length != 1) return null;
    try {
      return await actions.nameOf(left.single);
    } catch (error, stackTrace) {
      debugPrint('Reading a Project name failed: $error\n$stackTrace');
      return null;
    }
  }

  Future<void> _undo(BatchPlacement change) async {
    try {
      await actions.undoAll(change);
    } catch (error, stackTrace) {
      debugPrint('Project undo failed: $error\n$stackTrace');
      sayProjectNotSaved(messenger, () => unawaited(_undo(change)));
    }
  }
}
