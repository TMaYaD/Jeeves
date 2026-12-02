import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import 'database_provider.dart';
import 'energy_filter_provider.dart';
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
/// the energy levels from [energyFilterProvider] (an Outcome shows if its
/// energy is any selected level).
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
/// Hiding is on Next only: Daily Planning's Up Next applies the rule of the
/// day being planned, and Add to Plan reads the Time context set alone.
final nextProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final energyLevels = ref.watch(energyFilterProvider);
  final hidden = _hiddenOutcomeIds(ref);
  return db.todoDao.watchNext(tagIds: tagIds).map((all) {
    final visible = outcomesAtEnergy(all, energyLevels);
    return hidden.isEmpty
        ? visible
        : visible.where((t) => !hidden.contains(t.id)).toList();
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
final nextBeforeHidingProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final energyLevels = ref.watch(energyFilterProvider);
  return db.todoDao
      .watchNext(tagIds: tagIds)
      .map((all) => outcomesAtEnergy(all, energyLevels));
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
/// the energy levels from [energyFilterProvider].
final waitingForProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final energyLevels = ref.watch(energyFilterProvider);
  return db.todoDao
      .watchPersonTagged(tagIds: tagIds)
      .map((all) => outcomesAtEnergy(all, energyLevels));
});

/// Stream of waiting-for todos grouped by person-tag.
///
/// Each entry maps a person [Tag] to the list of active todos assigned to
/// that person. A todo with two person-tags appears under both keys.
/// Tags are ordered alphabetically; todos within each group are ordered by
/// creation date.
///
/// Automatically filtered by the active context tag set from
/// [tagFilterProvider] (AND semantics when multiple tags are selected) and by
/// the energy levels from [energyFilterProvider]. A person whose Outcomes are
/// all filtered out by energy has no group at all.
final waitingListGroupedProvider = StreamProvider<Map<Tag, List<Todo>>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final energyLevels = ref.watch(energyFilterProvider);
  return db.todoDao.watchPersonTaggedGrouped(tagIds: tagIds).map((grouped) {
    if (energyLevels.isEmpty) return grouped;
    final narrowed = <Tag, List<Todo>>{};
    grouped.forEach((person, todos) {
      final kept = outcomesAtEnergy(todos, energyLevels);
      if (kept.isNotEmpty) narrowed[person] = kept;
    });
    return narrowed;
  });
});

/// Stream of maybe-intent todos (intent = 'maybe', done_at IS NULL).
///
/// Automatically filtered by the sidebar's Labels ([tagFilterProvider]) and by
/// the energy levels from [energyFilterProvider].
final somedayMaybeProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final energyLevels = ref.watch(energyFilterProvider);
  return db.todoDao
      .watchSomedayMaybe(tagIds: tagIds)
      .map((all) => outcomesAtEnergy(all, energyLevels));
});

/// Stream of every active Outcome tagged with the Project [projectTagId],
/// whether it is on the Next List, Waiting For or Maybe.
///
/// Deliberately ignores [tagFilterProvider] and [energyFilterProvider]: the
/// Project page is a place of its own, not a filtered view of Next.
final projectOutcomesProvider =
    StreamProvider.family<List<Todo>, String>((ref, projectTagId) {
  final db = ref.watch(databaseProvider);
  return db.todoDao.watchByProject(projectTagId);
});

/// Stream of completed todos ordered by done_at descending.
///
/// Automatically filtered by the active context tag set from
/// [tagFilterProvider] (AND semantics when multiple tags are selected) and by
/// the energy levels from [energyFilterProvider].
final doneProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final energyLevels = ref.watch(energyFilterProvider);
  return db.todoDao
      .watchDone(tagIds: tagIds)
      .map((all) => outcomesAtEnergy(all, energyLevels));
});

/// Stream of trashed Outcomes (intent = 'trash'), newest-trashed first.
///
/// Automatically filtered by the active context tag set from
/// [tagFilterProvider] (AND semantics when multiple tags are selected) and by
/// the energy levels from [energyFilterProvider].
final trashProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final energyLevels = ref.watch(energyFilterProvider);
  return db.todoDao
      .watchTrash(tagIds: tagIds)
      .map((all) => outcomesAtEnergy(all, energyLevels));
});

/// Stream of next-action todos — no sidebar filter.
///
/// Unlike [nextProvider], this ignores [tagFilterProvider] and
/// [energyFilterProvider] so it covers the user's full next-action list. Used
/// by the Daily Planning Cadence Trigger to
/// decide whether there is anything to plan.
final unfilteredNextProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.todoDao.watchNext();
});

/// Stream of waiting-for todos — no sidebar filter.
///
/// Unlike [waitingForProvider], this ignores [tagFilterProvider] and
/// [energyFilterProvider] so it covers
/// the user's full waiting-for list. Used by the Weekly Review Content-state Trigger to decide
/// whether the empty-actionable trigger should fire.
final unfilteredWaitingForProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.todoDao.watchPersonTagged();
});

/// Stream of maybe-intent todos — no sidebar filter.
///
/// Unlike [somedayMaybeProvider], this ignores [tagFilterProvider] and
/// [energyFilterProvider] so it covers the
/// user's full someday/maybe list. Used by the Weekly Review Content-state Trigger to decide
/// whether the empty-actionable trigger should fire.
final unfilteredSomedayMaybeProvider = StreamProvider<List<Todo>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.todoDao.watchSomedayMaybe();
});
