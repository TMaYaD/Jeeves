/// The place page: every Outcome and Habit with a Place, grouped by the Places
/// that are near each other (issues #1090, #1094).
///
/// This is where an Outcome hidden because the user is somewhere else can be
/// found. It has no map yet.
///
/// The list follows the same multi-select convention as the other grouped
/// lists: a tap opens the Outcome, a long-press enters the mode, and the bar
/// above the list carries the bulk actions. On this page the bar also has
/// Navigate (issue #60): the Places of the chosen Outcomes are the stops of
/// an errand, handed to Google Maps or Waze. Jeeves plans no route.
///
/// A Habit is listed under its Place, marked as a Habit. It is not an Outcome:
/// a tap opens it, and it cannot be selected or become an errand stop.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/daos/habit_dao.dart' show HabitState;
import '../../models/project_groups.dart';
import '../../providers/place_page_provider.dart';
import '../../providers/projects_provider.dart';
import '../../widgets/async_list.dart';
import '../../widgets/outcome_multi_select.dart';
import '../../widgets/outcome_row.dart';
import '../../widgets/project_group_frame.dart';
import '../habits/habit_routes.dart';
import 'navigate_sheet.dart';

/// The list of every Outcome with a Place.
class PlacePageScreen extends ConsumerStatefulWidget {
  const PlacePageScreen({super.key, this.focusPlaceId});

  /// The Place the page opens at: that Place's section opens at the top of the
  /// list, and the sections above it are reached by scrolling up.
  ///
  /// An id that is not on the page — or none at all — opens the page as it
  /// opens without one.
  final String? focusPlaceId;

  /// The page, opened at the Place the query string names.
  ///
  /// The route and the journey test share this builder, so `?place=<id>` is
  /// exercised where the page is driven rather than restated there.
  static Widget buildRoute(BuildContext context, GoRouterState state) =>
      PlacePageScreen(focusPlaceId: state.uri.queryParameters['place']);

  @override
  ConsumerState<PlacePageScreen> createState() => _PlacePageScreenState();
}

class _PlacePageScreenState extends ConsumerState<PlacePageScreen> {
  /// Selection is by Outcome id: an Outcome with two Places would appear under
  /// both, show checked in both, and count once.
  Set<String> _selectedIds = {};

  void _toggle(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      final next = {..._selectedIds};
      if (!next.remove(id)) next.add(id);
      _selectedIds = next;
    });
  }

  // Also runs after an awaited bulk write; the screen may be gone by then.
  void _clear() {
    if (!mounted) return;
    setState(() => _selectedIds = {});
  }

  /// The key of a section's header sliver. It names the Place, so a section
  /// keeps its identity as the list changes.
  Key _sectionHeaderKey(String placeId) =>
      ValueKey('place_page_header_$placeId');

  /// The key of the header of the section the page opens at.
  ///
  /// Null when the page is not asked to open at a Place, and when the Place it
  /// is asked for is not on the page: the page then opens at the top, as it
  /// always did.
  Key? _focusHeaderKey(List<PlacePageGroup> groups) {
    final focusPlaceId = widget.focusPlaceId;
    if (focusPlaceId == null) return null;
    for (final group in groups) {
      for (final place in group.places) {
        if (place.placeId == focusPlaceId) return _sectionHeaderKey(focusPlaceId);
      }
    }
    return null;
  }

  /// Whether the Place with [placeId] comes before the one the page opens at.
  ///
  /// The sections above the centre are laid out in the opposite direction, so
  /// their rows are counted from the end: the page keeps the order it lists
  /// them in. Nothing is above the centre when the page does not open at a
  /// Place, or at a Place that is not on the page.
  bool _isAboveTheCentre(List<PlacePageGroup> groups, String placeId) {
    final focusPlaceId = widget.focusPlaceId;
    if (focusPlaceId == null) return false;
    for (final group in groups) {
      for (final place in group.places) {
        // The centre itself is not above it, and nothing after it is.
        if (place.placeId == focusPlaceId) return false;
        if (place.placeId == placeId) return true;
      }
    }
    return false;
  }

  /// The row the page draws at [index] of a list of [count] rows.
  ///
  /// The sections above the centre are laid out in the opposite direction, so
  /// their rows are counted from the end: the page keeps the order it lists
  /// them in.
  static int _rowIndex(int count, int index, {required bool aboveCentre}) =>
      aboveCentre ? count - 1 - index : index;

  @override
  Widget build(BuildContext context) {
    final groups = ref.watch(placePageGroupsProvider);
    final visibleGroups = groups.value ?? const <PlacePageGroup>[];
    final visibleIds = {
      for (final group in visibleGroups)
        for (final place in group.places)
          for (final row in place.rows)
            row.todo.id,
    };
    _selectedIds = _selectedIds.intersection(visibleIds);
    final selectionActive = _selectedIds.isNotEmpty;
    // Null while the Project names are still on their way: the rows cannot be
    // grouped without them, and a list drawn half-grouped would jump.
    final projectNames = projectNamesFor(ref, [
      for (final group in visibleGroups)
        for (final place in group.places)
          for (final row in place.rows) row.todo,
    ]);

    return PopScope(
      canPop: !selectionActive,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _clear();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (selectionActive)
                OutcomeSelectionBar(
                  selectedIds: _selectedIds,
                  allIds: visibleIds,
                  onClear: _clear,
                  onSelectAll: () => setState(() => _selectedIds = visibleIds),
                  extraActions: [
                    SelectionBarAction(
                      key: const Key('place_page_navigate'),
                      icon: Icons.directions,
                      label: 'Navigate',
                      onTap: () => showNavigateSheet(
                        context,
                        errandStopsFrom(groups.value ?? const [], _selectedIds),
                      ),
                    ),
                  ],
                ),
              Expanded(
                child: AsyncList<PlacePageGroup>(
                  asyncValue: projectNames == null
                      ? const AsyncLoading<List<PlacePageGroup>>()
                      : groups,
                  emptyIcon: Icons.place_outlined,
                  emptyTitle: 'Nothing at a place',
                  emptySubtitle:
                      'Outcomes and Habits you give a place to are listed here.',
                  dataBuilder: (context, entries) => CustomScrollView(
                    // The list gives way to a loading surface while the
                    // Project names are on their way, and is built again
                    // when they arrive: the key puts the user back where
                    // they were.
                    //
                    // A new requested Place starts a new scroll view, so one
                    // Place's offset does not carry over to another.
                    key: PageStorageKey(
                      'place_page_scroll_${widget.focusPlaceId}',
                    ),
                    // The section the page opens at is the scroll view's
                    // centre, pinned at the top: what is above it sits above
                    // the top, and the user reaches it by scrolling up.
                    center: _focusHeaderKey(entries),
                    anchor: 0,
                    slivers: [
                      for (final (index, entry) in entries.indexed) ...[
                        if (index > 0)
                          const SliverToBoxAdapter(
                            child: Divider(height: 24),
                          ),
                        if (entry.places.length > 1)
                          SliverToBoxAdapter(
                            child: _NearbyGroupNote(
                              firstPlaceId: entry.places.first.placeId,
                            ),
                          ),
                        for (final place in entry.places) ...[
                          SliverToBoxAdapter(
                            key: _sectionHeaderKey(place.placeId),
                            child: _SectionHeader(
                              name: place.label,
                              placeId: place.placeId,
                            ),
                          ),
                          _outcomeRowsSliver(place, entries, projectNames!,
                              selectionActive: selectionActive),
                          if (place.habits.isNotEmpty)
                            SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (_, i) {
                                  final row = place.habits[_rowIndex(
                                    place.habits.length, i,
                                    aboveCentre: _isAboveTheCentre(
                                      entries,
                                      place.placeId,
                                    ),
                                  )];
                                  final paused =
                                      row.state == HabitState.paused;
                                  return OutcomeRow(
                                    key: Key(
                                        'place_page_habit_row_${row.habit.id}'),
                                    title: row.habit.title,
                                    // A Habit is not an Outcome and has no
                                    // Priority of its own.
                                    priority: null,
                                    energyLevel: row.habit.energyLevel,
                                    timeEstimateMinutes:
                                        row.habit.timeEstimateMinutes,
                                    leading: const Icon(Icons.repeat),
                                    secondary: HabitMarker(paused: paused),
                                    muted: paused,
                                    // A Habit is not an Outcome: it cannot be
                                    // selected, so it does nothing while a
                                    // selection is going.
                                    onTap: selectionActive
                                        ? null
                                        : () => openHabitDetail(
                                            context, row.habit.id),
                                  );
                                },
                                childCount: place.habits.length,
                              ),
                            ),
                        ],
                      ],
                      const SliverToBoxAdapter(child: SizedBox(height: 24)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The Outcome rows of one Place, with the Outcomes of a Project together
  /// (issue #1342).
  ///
  /// The rows are the Place's own rows, grouped once before the delegate is
  /// made and counted the same way as before: a section above the centre is
  /// drawn the other way up, and keeps the order the page lists it in. Habits
  /// are not Outcomes, so they are listed after these rows as they always
  /// were, with no rule.
  SliverList _outcomeRowsSliver(
    PlacePageSection place,
    List<PlacePageGroup> groups,
    Map<String, String> projectNames, {
    required bool selectionActive,
  }) {
    final rows = groupedByProject(
      place.rows,
      outcomeOf: (row) => row.todo,
      projectNames: projectNames,
    );
    final aboveCentre = _isAboveTheCentre(groups, place.placeId);
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (_, i) {
          final row = rows[_rowIndex(rows.length, i, aboveCentre: aboveCentre)];
          final todo = row.item.todo;
          return ProjectGroupFrame(
            isInProject: row.projectName != null,
            isFirstOfProject: row.isFirstOfProject,
            isLastOfProject: row.isLastOfProject,
            showsRule: row.startsNoProject,
            child: selectableOutcomeRow(
              key: Key('place_page_row_${todo.id}'),
              todo: todo,
              selectionActive: selectionActive,
              selected: _selectedIds.contains(todo.id),
              projectName: row.projectName,
              showsProjectName: row.isFirstOfProject,
              onOpen: () => context.push('/task/${todo.id}'),
              onToggle: () => _toggle(todo.id),
              onEnterSelection: () => _toggle(todo.id),
              secondary: PlaceMarker(isOnNext: row.item.isOnNext),
            ),
          );
        },
        childCount: rows.length,
      ),
    );
  }
}

/// The marker that says where a row stands: "On Next" or "Elsewhere".
///
/// The text carries the state, not the colour: the two markers differ in
/// their words and their shape.
class PlaceMarker extends StatelessWidget {
  const PlaceMarker({super.key, required this.isOnNext});

  /// Whether the Outcome is on the Next list right now.
  final bool isOnNext;

  @override
  Widget build(BuildContext context) {
    return Row(
      key: Key(isOnNext ? 'place_marker_on_next' : 'place_marker_elsewhere'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          isOnNext ? Icons.check_circle_outline : Icons.place_outlined,
          size: 14,
          color: const Color(0xFF9CA3AF),
        ),
        const SizedBox(width: 4),
        Text(
          isOnNext ? 'On Next' : 'Elsewhere',
          style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
        ),
      ],
    );
  }
}

/// The marker of a Habit's row: "Habit", or "Paused Habit".
///
/// A Habit is never on Next, so it carries this in place of [PlaceMarker]. The
/// words carry the state, not the colour.
class HabitMarker extends StatelessWidget {
  const HabitMarker({super.key, required this.paused});

  /// Whether the Habit is paused.
  final bool paused;

  @override
  Widget build(BuildContext context) {
    return Row(
      key: const Key('place_marker_habit'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.repeat, size: 14, color: Color(0xFF9CA3AF)),
        const SizedBox(width: 4),
        Text(
          paused ? 'Paused Habit' : 'Habit',
          style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.name, required this.placeId});
  final String name;

  /// The Place the header names.
  final String placeId;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
      child: Text(
        name,
        key: Key('place_page_place_$placeId'),
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: Color(0xFF374151),
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

/// The quiet line that opens a group of Places that are near each other.
///
/// It says what the group is, and nothing more: the words and the look are
/// a stand-in for the design pass.
class _NearbyGroupNote extends StatelessWidget {
  const _NearbyGroupNote({required this.firstPlaceId});

  /// The first Place of the group, which names the group in the key.
  final String firstPlaceId;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Text(
        'Near each other',
        key: Key('place_page_nearby_group_$firstPlaceId'),
        style: const TextStyle(
          fontSize: 12,
          color: Color(0xFF9CA3AF),
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}
