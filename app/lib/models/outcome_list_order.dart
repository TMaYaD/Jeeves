/// The order every Outcome list is drawn in: by Priority, then by due date.
///
/// High → Medium → Low → no Priority, and inside one Priority the earliest
/// due date first, with the Outcomes that carry none last. Outcomes that tie
/// keep the order the list already had, so a list ordered by creation date
/// stays ordered that way inside a Priority (issue #1313).
///
/// Next, a Folder's page, Time, Places and Waiting For then keep each
/// Project's Outcomes together under its name, where the first of them
/// stands, before the Outcomes with no Project (issue #1342). That grouping
/// is `groupedByProject` in `project_groups.dart`.
library;

import 'package:collection/collection.dart';

import '../database/gtd_database.dart' show Todo;
import 'outcome_priority.dart';

/// Sorts [items] by their Outcome's Priority, then by earliest due date.
///
/// Stable: Outcomes with the same Priority and the same due date keep the
/// order they came in. The caller's list is not sorted in place — a stream's
/// value may be shared with another listener.
///
/// [outcomeOf] picks the Outcome out of an item, so the same order serves a
/// list of Outcomes, a list of rows that carry one and a list of search hits.
List<T> sortedByPriorityThenDue<T>(
  Iterable<T> items,
  Todo Function(T item) outcomeOf,
) {
  // `mergeSort` sorts the list it is given, so it gets a copy: a stream's
  // value may be shared with another listener.
  final sorted = items.toList();
  mergeSort(
    sorted,
    compare: (a, b) => _compare(outcomeOf(a), outcomeOf(b)),
  );
  return sorted;
}

/// Compares two Outcomes: by Priority first, then by due date.
int _compare(Todo a, Todo b) {
  final byPriority = _comparePriority(a.priority, b.priority);
  if (byPriority != 0) return byPriority;
  return _compareDueDate(a.dueDate, b.dueDate);
}

/// High before Medium before Low before no Priority.
///
/// A stored rank that is not one of the levels has no level, so it sorts
/// with the Outcomes that carry none.
int _comparePriority(int? rankA, int? rankB) {
  final levelA = OutcomePriority.fromStoredRank(rankA)?.storedRank;
  final levelB = OutcomePriority.fromStoredRank(rankB)?.storedRank;
  if (levelA == null && levelB == null) return 0;
  if (levelA == null) return 1;
  if (levelB == null) return -1;
  return levelA.compareTo(levelB);
}

/// The earliest due date first, and no due date after every date.
int _compareDueDate(DateTime? dueA, DateTime? dueB) {
  if (dueA == null && dueB == null) return 0;
  if (dueA == null) return 1;
  if (dueB == null) return -1;
  return dueA.compareTo(dueB);
}
