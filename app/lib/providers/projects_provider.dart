/// Projects (issue #1761): the reads the screens watch and the writes they
/// make.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/project_dao.dart';
import '../database/gtd_database.dart' show Project, Todo;
import '../models/project_placement.dart';
import 'auth_provider.dart';
import 'database_provider.dart';

export '../database/daos/project_dao.dart'
    show ProjectOutcomes, ProjectWithCounts, WaitingOutcome;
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

/// Every Project's id and name.
///
/// Not `autoDispose`, like the list providers: going back to a list does not
/// load the names again.
final projectNamesProvider = StreamProvider<Map<String, String>>((ref) {
  return ref.watch(databaseProvider).projectDao.watchProjectNames();
});

/// The Project names a list needs to group [outcomes] by Project, or null
/// while they are still on their way.
///
/// The names are watched first, for a list with something in it. The read
/// starts when the list is drawn, so the names are usually here already by
/// the time the first Outcome joins a Project — and a list that has to group
/// is then never taken away from under the user to be built again (issue
/// #1342).
///
/// A list with no Outcome in a Project draws at once, with an empty map: it
/// needs no names to draw. A list with nothing in it draws at once too, and
/// reads no names at all. A read that failed gets an empty map as well, so
/// the list is shown ungrouped rather than not at all.
Map<String, String>? projectNamesFor(WidgetRef ref, Iterable<Todo> outcomes) {
  // A list with nothing in it has nothing to group: it draws at once, and
  // it reads no names.
  if (outcomes.isEmpty) return const <String, String>{};
  final names = ref.watch(projectNamesProvider);
  // The error is looked at first, so a failed read never reaches `.value`.
  if (names.hasError) return const <String, String>{};
  final loaded = names.value;
  if (loaded != null) return loaded;
  // The names are still on their way. A list with no Outcome in a Project
  // draws at once; one that has to group waits for them.
  if (outcomes.every((outcome) => outcome.projectId == null)) {
    return const <String, String>{};
  }
  return null;
}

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
