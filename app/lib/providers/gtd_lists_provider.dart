import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../models/outcome_list_order.dart';
import 'database_provider.dart';
import 'outcome_filter_provider.dart';
import 'place_gate_provider.dart';
import 'place_hours_provider.dart';
import 'tag_filter_provider.dart';
import 'time_context_provider.dart';
import 'time_window_provider.dart';

export '../database/gtd_database.dart' show Capture, Todo;

/// Stream of next-action todos.
///
/// Automatically filtered by the active context tag set from
/// [tagFilterProvider] (AND semantics when multiple tags are selected) and by
/// the sidebar's energy and time-estimate filters (an Outcome shows if its
/// energy is any selected level and its estimate is at or under the ceiling).
///
/// Outcomes whose current Action's TimeContext is not satisfied right now, or
/// whose current Action's named time window is closed right now, are hidden
/// ([outsideTimeContextOutcomeIdsProvider],
/// [outsideTimeWindowOutcomeIdsProvider]); they come back on their own.
///
/// Outcomes whose current Action is at a Place that carries hours are hidden
/// while those hours are closed ([outsidePlaceHoursOutcomeIdsProvider]); they
/// come back when the Place opens.
///
/// Outcomes whose current Action is at a Place the user is not at are hidden
/// too ([awayFromPlaceOutcomeIdsProvider]); they come back when the user
/// arrives. With no location, nothing is hidden by place.
///
/// Hiding is on Next: Daily Planning's Up Next applies the rule of the day
/// being planned, and reads a Place's hours as a time, while Add to Plan reads
/// the Time context set alone. Where the user is hides an Outcome on Next
/// only.
///
/// Outcomes are drawn by Priority (High, Medium, Low, then the ones with no
/// Priority) and, inside one Priority, by the earliest due date, with the
/// Outcomes that carry no due date last. Outcomes that tie keep the order the
/// list already had (#1313).
final nextProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  final narrow = watchOutcomeFilter(ref);
  final hidden = _hiddenOutcomeIds(ref);
  return db.todoDao.watchNext(tagIds: tagIds, followUpDay: followUpDay).map((all) {
    final visible = narrow(all);
    final kept = hidden.isEmpty
        ? visible
        : visible.where((t) => !hidden.contains(t.id)).toList();
    return sortedByPriorityThenDue(kept, (todo) => todo);
  });
});

/// The Outcome ids that keep an Outcome off the Next list right now: a Time
/// context that is not satisfied, a named time window that is closed, a named
/// Place whose hours are closed, or a Place the user is not at.
///
/// One union, read by the Next list and by [nextAllHiddenProvider] alike, so
/// the two can never disagree about what hides an Outcome.
Set<String> _hiddenOutcomeIds(Ref ref) => {
      ...ref.watch(outsideTimeContextOutcomeIdsProvider),
      ...ref.watch(outsideTimeWindowOutcomeIdsProvider),
      ...ref.watch(outsidePlaceHoursOutcomeIdsProvider),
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
  final tagIds = ref.watch(tagFilterProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  final narrow = watchOutcomeFilter(ref);
  return db.todoDao
      .watchNext(tagIds: tagIds, followUpDay: followUpDay)
      .map((all) => sortedByPriorityThenDue(narrow(all), (todo) => todo));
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
/// Automatically filtered by the active context tag set from
/// [tagFilterProvider] (AND semantics when multiple tags are selected) and by
/// the sidebar's energy and time-estimate filters.
///
/// The Outcomes are drawn by Priority, then by the earliest due date (#1313).
final waitingForProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return db.todoDao
      .watchPersonTagged(tagIds: tagIds)
      .map((all) => sortedByPriorityThenDue(narrow(all), (todo) => todo));
});

/// Stream of waiting-for todos grouped by person-tag.
///
/// Each entry maps a person [Tag] to the list of active todos assigned to
/// that person. A todo with two person-tags appears under both keys.
/// Tags are ordered alphabetically; todos within each group are ordered by
/// Priority, then by the earliest due date (#1313).
///
/// Automatically filtered by the active context tag set from
/// [tagFilterProvider] (AND semantics when multiple tags are selected) and by
/// the sidebar's energy and time-estimate filters. A person whose Outcomes
/// are all filtered out by the sidebar filters has no group at all.
final waitingListGroupedProvider = StreamProvider<Map<Tag, List<Todo>>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return db.todoDao.watchPersonTaggedGrouped(tagIds: tagIds).map((grouped) {
    final narrowed = <Tag, List<Todo>>{};
    grouped.forEach((person, todos) {
      final kept = narrow(todos);
      if (kept.isNotEmpty) {
        narrowed[person] = sortedByPriorityThenDue(kept, (todo) => todo);
      }
    });
    return narrowed;
  });
});

/// Stream of the Someday/Maybe Outcomes in the **default list**: the `maybe`
/// Outcomes in no Sublist.
///
/// Automatically filtered by the sidebar's Labels ([tagFilterProvider]) and by
/// the sidebar's energy and time-estimate filters.
///
/// Someday/Maybe is the default list, so an Outcome in a Sublist is not on it:
/// that Outcome is on its Sublist's own list ([sublistOutcomesProvider]).
///
/// The Outcomes are drawn by Priority, then by the earliest due date (#1313).
final somedayMaybeProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return db.todoDao
      .watchSomedayDefaultList(tagIds: tagIds)
      .map((all) => sortedByPriorityThenDue(narrow(all), (todo) => todo));
});

/// Stream of the Outcomes in the Sublist [sublistTagId].
///
/// Automatically filtered by the sidebar's Labels ([tagFilterProvider]) and by
/// the sidebar's energy and time-estimate filters, exactly as Someday/Maybe
/// is.
///
/// The Outcomes are drawn by Priority, then by the earliest due date (#1313).
final sublistOutcomesProvider =
    StreamProvider.family<List<Todo>, String>((ref, sublistTagId) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return db.todoDao
      .watchSublistOutcomes(sublistTagId, tagIds: tagIds)
      .map((all) => sortedByPriorityThenDue(narrow(all), (todo) => todo));
});

/// Stream of every active Outcome tagged with the Project [projectTagId],
/// whether it is on the Next List, Waiting For or Maybe.
///
/// Deliberately ignores [tagFilterProvider] and the sidebar's energy and
/// time-estimate filters: the Project page is a place of its own, not a
/// filtered view of Next.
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
/// Automatically filtered by the active context tag set from
/// [tagFilterProvider] (AND semantics when multiple tags are selected) and by
/// the sidebar's energy and time-estimate filters.
final doneProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return db.todoDao
      .watchDone(tagIds: tagIds)
      .map((all) => narrow(all));
});

/// Stream of trashed Outcomes (intent = 'trash'), newest-trashed first.
///
/// Automatically filtered by the active context tag set from
/// [tagFilterProvider] (AND semantics when multiple tags are selected) and by
/// the sidebar's energy and time-estimate filters.
final trashProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return db.todoDao
      .watchTrash(tagIds: tagIds)
      .map((all) => narrow(all));
});

/// Stream of next-action todos — no sidebar filter.
///
/// Unlike [nextProvider], this ignores [tagFilterProvider] and the sidebar's
/// energy and time-estimate filters so it covers the user's full next-action
/// list. Used by the Daily Planning Cadence Trigger to
/// decide whether there is anything to plan.
final unfilteredNextProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final followUpDay = ref.watch(followUpDayProvider);
  return db.todoDao.watchNext(followUpDay: followUpDay);
});

/// Stream of waiting-for todos — no sidebar filter.
///
/// Unlike [waitingForProvider], this ignores [tagFilterProvider] and
/// the sidebar's energy and time-estimate filters so it covers
/// the user's full waiting-for list. Used by the Weekly Review Content-state Trigger to decide
/// whether the empty-actionable trigger should fire.
final unfilteredWaitingForProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.todoDao.watchPersonTagged();
});

/// Stream of maybe-intent todos — no sidebar filter.
///
/// Unlike [somedayMaybeProvider], this ignores [tagFilterProvider] and
/// the sidebar's energy and time-estimate filters so it covers the
/// user's full someday/maybe list. Used by the Weekly Review Content-state Trigger to decide
/// whether the empty-actionable trigger should fire.
final unfilteredSomedayMaybeProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.todoDao.watchSomedayMaybe();
});
