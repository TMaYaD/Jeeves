/// Keeping the Outcomes of a Project together in a list (issue #1342).
///
/// The function is pure, so it is tested on its own: the order of the
/// Projects, the order kept inside a Project and among the Outcomes with no
/// Project, the name and the line each row carries, and the rule that stands
/// between the Projects and the rest.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/project_groups.dart';

/// An Outcome in the Project [projectId], carrying [priority] (the stored
/// rank).
Todo _outcome(String id, {String? projectId, int? priority}) => Todo(
      id: id,
      title: id,
      projectId: projectId,
      priority: priority,
      createdAt: DateTime(2026, 12, 1),
      intent: 'next',
      userId: 'local',
    );

/// The Projects the tests group by: `a` is "Move house" and `b` is "Pack".
const _names = {'a': 'Move house', 'b': 'Pack'};

List<ProjectGroupedRow<Todo>> _group(
  List<Todo> rows, {
  Map<String, String> names = _names,
}) =>
    groupedByProject(rows, outcomeOf: (t) => t, projectNames: names);

/// The ids of the grouped rows, in the order they come out.
List<String> _ids(List<ProjectGroupedRow<Todo>> rows) =>
    [for (final row in rows) row.item.id];

void main() {
  test('two Projects whose rows alternate stand together', () {
    final rows = [
      _outcome('a-1', projectId: 'a'),
      _outcome('b-1', projectId: 'b'),
      _outcome('a-2', projectId: 'a'),
      _outcome('b-2', projectId: 'b'),
    ];

    final grouped = _group(rows);

    expect(_ids(grouped), ['a-1', 'a-2', 'b-1', 'b-2']);
    expect([for (final row in grouped) row.projectName],
        ['Move house', 'Move house', 'Pack', 'Pack']);
    expect([for (final row in grouped) row.isFirstOfProject],
        [true, false, true, false]);
    expect([for (final row in grouped) row.isLastOfProject],
        [false, true, false, true]);
  });

  test('a Project whose first Outcome is High stands before one whose first '
      'is Low', () {
    // The list comes in sorted by Priority, so the Project that owns the High
    // Outcome is the one whose first row comes first.
    final rows = [
      _outcome('b-high',
          projectId: 'b', priority: OutcomePriority.high.storedRank),
      _outcome('a-low',
          projectId: 'a', priority: OutcomePriority.low.storedRank),
      _outcome('b-none', projectId: 'b'),
    ];

    expect(_ids(_group(rows)), ['b-high', 'b-none', 'a-low']);
  });

  test('the order is kept inside a Project and among the Outcomes with no '
      'Project', () {
    final rows = [
      _outcome('none-1'),
      _outcome('a-1', projectId: 'a'),
      _outcome('none-2'),
      _outcome('a-2', projectId: 'a'),
      _outcome('none-3'),
    ];

    final grouped = _group(rows);

    expect(_ids(grouped), ['a-1', 'a-2', 'none-1', 'none-2', 'none-3']);
    // The rule stands above the first Outcome with no Project, and nowhere
    // else.
    expect([for (final row in grouped) row.startsNoProject],
        [false, false, true, false, false]);
    expect([for (final row in grouped) row.projectName],
        ['Move house', 'Move house', null, null, null]);
  });

  test('a Project of one Outcome is both its first and its last row', () {
    final grouped = _group([_outcome('a-1', projectId: 'a')]);

    expect(grouped.single.projectName, 'Move house');
    expect(grouped.single.isFirstOfProject, isTrue);
    expect(grouped.single.isLastOfProject, isTrue);
    expect(grouped.single.startsNoProject, isFalse);
  });

  test('a list with no Project has no rule and no line', () {
    final rows = [_outcome('none-1'), _outcome('none-2')];

    final grouped = _group(rows);

    expect(_ids(grouped), ['none-1', 'none-2']);
    expect([for (final row in grouped) row.projectName], [null, null]);
    expect([for (final row in grouped) row.startsNoProject], [false, false]);
    expect([for (final row in grouped) row.isFirstOfProject], [false, false]);
    expect([for (final row in grouped) row.isLastOfProject], [false, false]);
  });

  test('a list of Projects only has no rule', () {
    final rows = [
      _outcome('a-1', projectId: 'a'),
      _outcome('b-1', projectId: 'b'),
    ];

    expect([for (final row in _group(rows)) row.startsNoProject],
        [false, false]);
  });

  test('a Project id that names no Project counts as no Project', () {
    // An Outcome can arrive by sync before its Project does.
    final rows = [
      _outcome('a-1', projectId: 'a'),
      _outcome('ghost', projectId: 'gone'),
      _outcome('none-1'),
    ];

    final grouped = _group(rows);

    expect(_ids(grouped), ['a-1', 'ghost', 'none-1']);
    expect(grouped[1].projectName, isNull);
    expect(grouped[1].isFirstOfProject, isFalse);
    expect(grouped[1].isLastOfProject, isFalse);
    expect([for (final row in grouped) row.startsNoProject],
        [false, true, false]);
  });

  test('an empty list stays empty', () {
    expect(_group([]), isEmpty);
  });

  test('the list handed in is not reordered', () {
    // A stream's value may be shared with another listener, so the order
    // must come back as a new list.
    final rows = [
      _outcome('none-1'),
      _outcome('a-1', projectId: 'a'),
    ];

    _group(rows);

    expect([for (final row in rows) row.id], ['none-1', 'a-1']);
  });
}
