/// Projects (issue #1761): the reads the screens watch and the writes they
/// make.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/project_dao.dart';
import '../database/daos/starts_after_dao.dart';
import '../database/gtd_database.dart' show Project;
import '../models/project_placement.dart';
import 'auth_provider.dart';
import 'database_provider.dart';

export '../database/daos/project_dao.dart'
    show
        IgnoredLink,
        LaterOutcome,
        ProjectOrder,
        ProjectOutcomes,
        ProjectWithCounts,
        WaitingOutcome;
export '../database/daos/starts_after_dao.dart'
    show LinksChanged, LinksRefused, LinksResult, StartsAfterChange;
export '../models/outcome_order.dart' show StartsAfterLink;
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

/// A Project's Outcomes and the order their Starts after links give them.
final projectOrderProvider = StreamProvider.autoDispose
    .family<ProjectOrder, String>((ref, projectId) {
  return ref.watch(databaseProvider).projectDao.watchProjectOrder(projectId);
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
}

final projectActionsProvider =
    Provider<ProjectActions>((ref) => ProjectActions(ref));

/// The writes of [startsAfterActionsProvider]: what an Outcome starts after.
/// Held on to as [ProjectActions] is.
class StartsAfterActions {
  const StartsAfterActions(this._ref);

  final Ref _ref;

  StartsAfterDao get _dao => _ref.read(databaseProvider).startsAfterDao;

  Future<LinksResult> change(
    String outcomeId, {
    Iterable<String> add = const [],
    Iterable<String> remove = const [],
  }) =>
      _dao.changeLinks(outcomeId: outcomeId, add: add, remove: remove);

  Future<void> undo(StartsAfterChange change) => _dao.undoChange(change);
}

final startsAfterActionsProvider =
    Provider<StartsAfterActions>((ref) => StartsAfterActions(ref));
