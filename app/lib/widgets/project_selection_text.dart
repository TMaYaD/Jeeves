/// What the Project sheet says about several chosen Outcomes (issue #1775).
///
/// Pure words: which Project each Outcome is in decides the title, the line
/// under it, the ticked row and the foot.
library;

import '../models/project_placement.dart';

/// The parts of the sheet that the chosen Outcomes decide.
typedef ProjectSelectionText = ({
  String title,
  String line,
  String? tickedProjectId,
  String? takeOutLabel,
});

const noProjectTitle = 'What would you call the whole thing?';

/// [projectNames] holds every Project by id. An id that is not in it counts as
/// no Project.
ProjectSelectionText describeProjectSelection(
  List<ChosenOutcome> chosen,
  Map<String, String> projectNames,
) {
  // The Projects left, each once, in the order of the selection.
  final projectIds = <String>{};
  var withoutProject = 0;
  for (final outcome in chosen) {
    if (projectNames.containsKey(outcome.projectId)) {
      projectIds.add(outcome.projectId!);
    } else {
      withoutProject++;
    }
  }
  final them = chosen.length == 1 ? 'it' : 'them';

  if (projectIds.isEmpty) {
    return (
      title: noProjectTitle,
      line: _forOutcomes(chosen),
      tickedProjectId: null,
      takeOutLabel: null,
    );
  }
  final only = projectIds.length == 1 ? projectIds.single : null;
  final allInOne = only != null && withoutProject == 0;
  return (
    title: 'Project',
    line: allInOne
        ? _forOutcomes(chosen)
        : _fromProjects(chosen.length, [
            for (final id in projectIds) projectNames[id]!,
          ], withoutProject),
    tickedProjectId: allInOne ? only : null,
    takeOutLabel: only != null
        ? 'Take $them out of ${projectNames[only]}'
        : 'Take $them out of their Projects',
  );
}

/// Up to three Outcomes by name; from four on, two names and the rest counted.
String _forOutcomes(List<ChosenOutcome> chosen) {
  final titles = [for (final outcome in chosen) outcome.title];
  return switch (titles) {
    [final one] => 'For $one',
    [final one, final two] => 'For $one and $two',
    [final one, final two, final three] => 'For $one, $two and $three',
    _ => 'For ${titles[0]}, ${titles[1]} and ${titles.length - 2} more',
  };
}

String _fromProjects(int count, List<String> names, int withoutProject) {
  final parts = [
    for (final name in names) 'from $name',
    if (withoutProject > 0)
      '${withoutProject == 1 ? 'one' : withoutProject} with no Project',
  ];
  final list = parts.length == 2
      ? parts.join(' and ')
      : '${parts.sublist(0, parts.length - 1).join(', ')}, and ${parts.last}';
  return '$count Outcomes: $list.';
}
