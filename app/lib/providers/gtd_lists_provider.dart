import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../models/outcome_list_order.dart';
import 'database_provider.dart';
import 'outcome_filter_provider.dart';
import 'place_gate_provider.dart';
import 'time_context_provider.dart';
import 'time_gate_provider.dart';

export '../database/gtd_database.dart' show Capture, Todo;

/// Stream of next-action todos.
///
/// Automatically filtered by [outcomeFilterProvider], the filter sidebar's
/// selection: every selected Label (AND semantics), any selected energy level,
/// and a time estimate at or under the ceiling.
///
/// Outcomes whose current Action's time is not open right now — a Time context
/// that is not satisfied, a named time window that is closed, or a named Place
/// whose hours are closed — are hidden ([timeGateProvider]); they come back on
/// their own.
///
/// Outcomes whose current Action is at a Place the user is not at are hidden
/// too ([awayFromPlaceOutcomeIdsProvider]); they come back when the user
/// arrives. With no location, nothing is hidden by place.
///
/// Hiding is on Next: Daily Planning's Up Next and Add to Today's Plan apply
/// the rule of the day being planned instead, through the same gate. Where the
/// user is hides an Outcome on Next only.
///
/// Outcomes are drawn by Priority (High, Medium, Low, then the ones with no
/// Priority) and, inside one Priority, by the earliest due date, with the
/// Outcomes that carry no due date last. Outcomes that tie keep the order the
/// list already had (#1313).
final nextProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  final hidden = _hiddenOutcomeIds(ref);
  return db.todoDao
      .watchNext(filter: filter, followUpDay: followUpDay)
      .map((visible) {
    final kept = hidden.isEmpty
        ? visible
        : visible.where((t) => !hidden.contains(t.id)).toList();
    return sortedByPriorityThenDue(kept, (todo) => todo);
  });
});

/// The Outcome ids that keep an Outcome off the Next list right now: a time
/// that is not open at this instant ([timeGateProvider]), or a Place the user
/// is not at.
///
/// One union, read by the Next list and by [nextAllHiddenProvider] alike, so
/// the two can never disagree about what hides an Outcome.
Set<String> _hiddenOutcomeIds(Ref ref) => {
      ...ref.watch(timeGateProvider(TimeGateMode.now)).notOpenOutcomeIds,
      ...ref.watch(awayFromPlaceOutcomeIdsProvider),
    };

/// The Next list before time and place hide anything: the Outcomes the Next
/// list would show, with the user's sidebar filters applied, but with none of
/// them taken off it.
///
/// Only the empty state reads it. It is what tells "there is nothing on Next"
/// from "everything on Next is waiting for its time or its place" (#1076).
///
/// The Outcomes are in the same order as on Next: by Priority, then by the
/// earliest due date (#1313). The Time page reads this list, so it inherits
/// that order.
final nextBeforeHidingProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  return db.todoDao
      .watchNext(filter: filter, followUpDay: followUpDay)
      .map((visible) => sortedByPriorityThenDue(visible, (todo) => todo));
});

/// Whether every Outcome on Next is hidden by time or by place (#1076).
///
/// True only when there is at least one Outcome on Next before hiding and
/// every one of them is hidden. A Label filter that matches no Outcome keeps
/// the ordinary empty state: the user is filtering, not waiting.
final nextAllHiddenProvider = Provider<bool>((ref) {
  final before = ref.watch(nextBeforeHidingProvider).value ?? const <Todo>[];
  if (before.isEmpty) return false;
  final hidden = _hiddenOutcomeIds(ref);
  return before.every((t) => hidden.contains(t.id));
});

/// Stream of waiting-for todos (todos with at least one person-typed tag).
///
/// Automatically filtered by [outcomeFilterProvider], the filter sidebar's
/// selection: every selected Label (AND semantics), any selected energy level,
/// and a time estimate at or under the ceiling.
///
/// The Outcomes are drawn by Priority, then by the earliest due date (#1313).
final waitingForProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return db.todoDao
      .watchPersonTagged(filter: filter)
      .map((all) => sortedByPriorityThenDue(all, (todo) => todo));
});

/// Stream of waiting-for todos grouped by person-tag.
///
/// Each entry maps a person [Tag] to the list of active todos assigned to
/// that person. A todo with two person-tags appears under both keys.
/// Tags are ordered alphabetically; todos within each group are ordered by
/// Priority, then by the earliest due date (#1313).
///
/// Automatically filtered by [outcomeFilterProvider], the filter sidebar's
/// selection. A person whose Outcomes are all filtered out has no group at
/// all.
final waitingListGroupedProvider = StreamProvider<Map<Tag, List<Todo>>>((ref) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return db.todoDao.watchPersonTaggedGrouped(filter: filter).map(
        (grouped) => grouped.map((person, todos) =>
            MapEntry(person, sortedByPriorityThenDue(todos, (todo) => todo))),
      );
});

/// Stream of the Someday/Maybe Outcomes in the **default list**: the `maybe`
/// Outcomes in no Sublist.
///
/// Automatically filtered by [outcomeFilterProvider], the filter sidebar's
/// selection.
///
/// Someday/Maybe is the default list, so an Outcome in a Sublist is not on it:
/// that Outcome is on its Sublist's own list ([sublistOutcomesProvider]).
///
/// The Outcomes are drawn by Priority, then by the earliest due date (#1313).
final somedayMaybeProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return db.todoDao
      .watchSomedayDefaultList(filter: filter)
      .map((all) => sortedByPriorityThenDue(all, (todo) => todo));
});

/// Stream of the Outcomes in the Sublist [sublistTagId].
///
/// Automatically filtered by [outcomeFilterProvider], the filter sidebar's
/// selection, exactly as Someday/Maybe is.
///
/// The Outcomes are drawn by Priority, then by the earliest due date (#1313).
final sublistOutcomesProvider =
    StreamProvider.family<List<Todo>, String>((ref, sublistTagId) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return db.todoDao
      .watchSublistOutcomes(sublistTagId, filter: filter)
      .map((all) => sortedByPriorityThenDue(all, (todo) => todo));
});

/// Stream of every active Outcome tagged with the Project [projectTagId],
/// whether it is on the Next List, Waiting For or Maybe.
///
/// Deliberately ignores [outcomeFilterProvider], the filter sidebar's
/// selection: the Project page is a place of its own, not a filtered view of
/// Next.
///
/// The Outcomes are drawn by Priority, then by the earliest due date (#1313).
final projectOutcomesProvider =
    StreamProvider.family<List<Todo>, String>((ref, projectTagId) {
  final db = ref.watch(databaseProvider);
  return db.todoDao
      .watchByProject(projectTagId)
      .map((all) => sortedByPriorityThenDue(all, (todo) => todo));
});

/// Stream of completed todos ordered by done_at descending.
///
/// Automatically filtered by [outcomeFilterProvider], the filter sidebar's
/// selection.
final doneProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return db.todoDao.watchDone(filter: filter);
});

/// Stream of trashed Outcomes (intent = 'trash'), newest-trashed first.
///
/// Automatically filtered by [outcomeFilterProvider], the filter sidebar's
/// selection.
final trashProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final filter = ref.watch(outcomeFilterProvider);
  return db.todoDao.watchTrash(filter: filter);
});

/// Stream of next-action todos — no sidebar filter.
///
/// Unlike [nextProvider], this ignores [outcomeFilterProvider] so it covers
/// the user's full next-action list. Used by the Daily Planning Cadence
/// Trigger to decide whether there is anything to plan.
final unfilteredNextProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  return db.todoDao.watchNext(followUpDay: followUpDay);
});

/// Stream of waiting-for todos — no sidebar filter.
///
/// Unlike [waitingForProvider], this ignores [outcomeFilterProvider] so it
/// covers the user's full waiting-for list. Used by the Weekly Review
/// Content-state Trigger to decide whether the empty-actionable trigger should
/// fire.
final unfilteredWaitingForProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.todoDao.watchPersonTagged();
});

/// Stream of maybe-intent todos — no sidebar filter.
///
/// Unlike [somedayMaybeProvider], this ignores [outcomeFilterProvider] so it
/// covers the user's full someday/maybe list. Used by the Weekly Review
/// Content-state Trigger to decide whether the empty-actionable trigger should
/// fire.
final unfilteredSomedayMaybeProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.todoDao.watchSomedayMaybe();
});
