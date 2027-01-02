/// Keeping the Outcomes of a Project together in a list (issue #1342).
///
/// A list that shows Projects draws its rows in groups: the rows of a Project
/// stand together under its name, and the Outcomes with no Project follow,
/// behind a rule. The list arrives filtered and sorted already, so this only
/// moves rows into their groups — nothing inside a group is reordered.
///
/// The function is pure, so a screen groups the rows its provider gave it and
/// no provider changes the order it hands out.
library;

import '../database/gtd_database.dart' show Todo;

/// One row of a list that keeps the Outcomes of a Project together.
typedef ProjectGroupedRow<T> = ({
  /// The row the list drew.
  T item,

  /// The name of the row's Project, or null when the Outcome is in none.
  String? projectName,

  /// Whether the row is the first of its Project's rows here.
  bool isFirstOfProject,

  /// Whether the row is the last of its Project's rows here.
  bool isLastOfProject,

  /// Whether the rule stands above the row: the first Outcome with no
  /// Project, and only when a Project stands above it.
  bool startsNoProject,
});

/// [rows] in the order a list that groups by Project draws them.
///
/// The Projects stand in the order in which their first row appears, the rows
/// inside a Project keep the order they came in, and the rows with no Project
/// keep theirs, after every Project.
///
/// A `projectId` that [projectNames] does not know — an Outcome that arrived
/// by sync before its Project — counts as no Project.
///
/// The list handed in is left as it is: a stream's value may be shared with
/// another listener.
List<ProjectGroupedRow<T>> groupedByProject<T>(
  List<T> rows, {
  required Todo Function(T) outcomeOf,
  required Map<String, String> projectNames,
}) {
  final projectIds = <String>[];
  final rowsOfProject = <String, List<T>>{};
  final rowsWithNoProject = <T>[];
  for (final row in rows) {
    final projectId = outcomeOf(row).projectId;
    if (projectId == null || !projectNames.containsKey(projectId)) {
      rowsWithNoProject.add(row);
      continue;
    }
    final group = rowsOfProject[projectId];
    if (group == null) {
      projectIds.add(projectId);
      rowsOfProject[projectId] = [row];
    } else {
      group.add(row);
    }
  }

  final grouped = <ProjectGroupedRow<T>>[];
  for (final projectId in projectIds) {
    final group = rowsOfProject[projectId]!;
    for (final (index, row) in group.indexed) {
      grouped.add((
        item: row,
        projectName: projectNames[projectId],
        isFirstOfProject: index == 0,
        isLastOfProject: index == group.length - 1,
        startsNoProject: false,
      ));
    }
  }
  final hasProjects = projectIds.isNotEmpty;
  for (final (index, row) in rowsWithNoProject.indexed) {
    grouped.add((
      item: row,
      projectName: null,
      isFirstOfProject: false,
      isLastOfProject: false,
      // The rule only separates the Projects from the rest, so it needs a
      // Project above it.
      startsNoProject: hasProjects && index == 0,
    ));
  }
  return grouped;
}
