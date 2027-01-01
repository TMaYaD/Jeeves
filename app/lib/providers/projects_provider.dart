/// Projects (issue #1761): the reads the screens watch and the writes they
/// make.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/project_dao.dart';
import '../database/gtd_database.dart' show Project;
import '../models/project_placement.dart';
import 'auth_provider.dart';
import 'database_provider.dart';

export '../database/daos/project_dao.dart'
    show OutcomeToAdd, ProjectOutcomes, ProjectWithCounts, WaitingOutcome;
export '../models/project_placement.dart';

/// Every Project with its open and done counts, by name.
final projectsProvider =
    StreamProvider.autoDispose<List<ProjectWithCounts>>((ref) {
  return ref.watch(databaseProvider).projectDao.watchProjects();
});

/// One Project, or null when there is none with that id.
final projectProvider =
    StreamProvider.autoDispose.family<Project?, String>((ref, projectId) {
  return ref.watch(databaseProvider).projectDao.watchProject(projectId);
});

/// The Outcomes of one Project, in the groups its page shows.
final projectOutcomesProvider = StreamProvider.autoDispose
    .family<ProjectOutcomes, String>((ref, projectId) {
  return ref.watch(databaseProvider).projectDao.watchProjectOutcomes(projectId);
});

/// The open Outcomes that the Project can take in.
final outcomesToAddProvider = StreamProvider.autoDispose
    .family<List<OutcomeToAdd>, String>((ref, projectId) {
  return ref.watch(databaseProvider).projectDao.watchOutcomesToAdd(projectId);
});

/// The writes of [projectActionsProvider].
///
/// Hold on to the object, not to a `ref`: an Undo or a retry runs after the
/// surface that offered it has closed.
class ProjectActions {
  const ProjectActions(this._ref);

  final Ref _ref;

  ProjectDao get _dao => _ref.read(databaseProvider).projectDao;

  Future<PlacementResult> put(String outcomeId, String projectId) =>
      _dao.putOutcomeInProject(outcomeId: outcomeId, projectId: projectId);

  Future<PlacementResult> putInNew(String outcomeId, String name) =>
      _dao.putOutcomeInNewProject(
        outcomeId: outcomeId,
        name: name,
        userId: _ref.read(currentUserIdProvider),
      );

  Future<PlacementResult> takeOut(String outcomeId) =>
      _dao.takeOutcomeOut(outcomeId: outcomeId);

  Future<void> undo(ProjectPlacement change) => _dao.undoPlacement(change);

  Future<bool> rename(String projectId, String name) =>
      _dao.renameProject(projectId: projectId, name: name);

  Future<List<ChosenOutcome>> outcomesForPlacement(List<String> outcomeIds) =>
      _dao.outcomesForPlacement(outcomeIds);

  Future<BatchPlacement> putAll(List<String> outcomeIds, String projectId) =>
      _dao.putOutcomesInProject(outcomeIds, projectId);

  Future<BatchPlacement> putAllInNew(List<String> outcomeIds, String name) =>
      _dao.putOutcomesInNewProject(
          outcomeIds, name, _ref.read(currentUserIdProvider));

  Future<BatchPlacement> takeAllOut(List<String> outcomeIds) =>
      _dao.takeOutcomesOut(outcomeIds);

  /// The name of the Project, or null when there is none with that id.
  Future<String?> nameOf(String projectId) async =>
      (await _dao.watchProject(projectId).first)?.name;

  Future<void> undoAll(BatchPlacement change) =>
      _dao.undoBatchPlacement(change);
}

final projectActionsProvider =
    Provider<ProjectActions>((ref) => ProjectActions(ref));
