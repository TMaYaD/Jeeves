/// The order every Outcome list is drawn in: by Priority, then by due date
/// (issue #1313).
///
/// The function is pure, so it is tested on its own: the levels, the due
/// dates inside a level, the tie that keeps the list's own order and the
/// promise that the caller's list is left alone.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_list_order.dart';
import 'package:jeeves/models/outcome_priority.dart';

/// An Outcome carrying [priority] (the stored rank) and [dueDate].
Todo _outcome(
  String id, {
  int? priority,
  DateTime? dueDate,
}) =>
    Todo(
      id: id,
      title: id,
      priority: priority,
      dueDate: dueDate,
      createdAt: DateTime(2026, 12, 1),
      intent: 'next',
      userId: 'local',
    );

/// The ids of [todos], in the order they come in.
List<String> _ids(List<Todo> todos) => todos.map((t) => t.id).toList();

void main() {
  test('High comes before Medium, Medium before Low, Low before no Priority',
      () {
    final todos = [
      _outcome('none'),
      _outcome('low', priority: OutcomePriority.low.storedRank),
      _outcome('medium', priority: OutcomePriority.medium.storedRank),
      _outcome('high', priority: OutcomePriority.high.storedRank),
    ];

    expect(
      _ids(sortedByPriorityThenDue(todos, (t) => t)),
      ['high', 'medium', 'low', 'none'],
    );
  });

  test('a stored rank with no level sorts with no Priority', () {
    // A rank outside the known levels has no level, so it sorts with the
    // Outcomes that carry none — and keeps its place among them.
    final todos = [
      _outcome('unknown', priority: 7),
      _outcome('none'),
      _outcome('high', priority: OutcomePriority.high.storedRank),
    ];

    expect(
      _ids(sortedByPriorityThenDue(todos, (t) => t)),
      ['high', 'unknown', 'none'],
    );
  });

  test('inside one Priority the earliest due date comes first', () {
    final todos = [
      _outcome('later', priority: OutcomePriority.high.storedRank,
          dueDate: DateTime(2026, 12, 20)),
      _outcome('earlier', priority: OutcomePriority.high.storedRank,
          dueDate: DateTime(2026, 12, 2)),
      _outcome('middle', priority: OutcomePriority.high.storedRank,
          dueDate: DateTime(2026, 12, 10)),
    ];

    expect(
      _ids(sortedByPriorityThenDue(todos, (t) => t)),
      ['earlier', 'middle', 'later'],
    );
  });

  test('inside one Priority the Outcomes with no due date come last', () {
    final todos = [
      _outcome('no due date', priority: OutcomePriority.high.storedRank),
      _outcome('dated', priority: OutcomePriority.high.storedRank,
          dueDate: DateTime(2026, 12, 2)),
    ];

    expect(
      _ids(sortedByPriorityThenDue(todos, (t) => t)),
      ['dated', 'no due date'],
    );
  });

  test('Priority comes before the due date', () {
    // A due date never lifts an Outcome above a higher Priority.
    final todos = [
      _outcome('low with a due date',
          priority: OutcomePriority.low.storedRank,
          dueDate: DateTime(2026, 12, 2)),
      _outcome('high with no due date',
          priority: OutcomePriority.high.storedRank),
    ];

    expect(
      _ids(sortedByPriorityThenDue(todos, (t) => t)),
      ['high with no due date', 'low with a due date'],
    );
  });

  test('Outcomes that tie keep the order they came in', () {
    final todos = [
      _outcome('first', priority: OutcomePriority.medium.storedRank,
          dueDate: DateTime(2026, 12, 2)),
      _outcome('second', priority: OutcomePriority.medium.storedRank,
          dueDate: DateTime(2026, 12, 2)),
      _outcome('third', priority: OutcomePriority.medium.storedRank,
          dueDate: DateTime(2026, 12, 2)),
    ];

    expect(
      _ids(sortedByPriorityThenDue(todos, (t) => t)),
      ['first', 'second', 'third'],
    );
  });

  test('the list handed in is not sorted in place', () {
    // A stream's value may be shared with another listener, so the order
    // must come back as a new list.
    final todos = [
      _outcome('none'),
      _outcome('high', priority: OutcomePriority.high.storedRank),
    ];

    final sorted = sortedByPriorityThenDue(todos, (t) => t);

    expect(_ids(todos), ['none', 'high']);
    expect(_ids(sorted), ['high', 'none']);
  });
}
