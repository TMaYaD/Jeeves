import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/project_groups.dart';
import '../../providers/clock_provider.dart';
import '../../providers/projects_provider.dart';
import '../../providers/time_page_provider.dart';
import '../../widgets/async_list.dart';
import '../../widgets/outcome_multi_select.dart';
import '../../widgets/project_group_frame.dart';
import '../place_page/place_page_screen.dart' show PlaceMarker;

/// What Jeeves says when nothing carries a time. One of the pool is picked at
/// random, so the app does not repeat itself.
const timePageEmptyStatePool = <String>[
  'Nothing carries a time, sir.',
  'No times on the clock, sir.',
  'Nothing is waiting on the clock, sir.',
];

/// Every Outcome that carries a time, grouped by the time it carries — the
/// named windows in name order, then the one-time times.
///
/// This is where the Outcomes the clock is holding back are visible: they are
/// off Next while their time is closed, and here they are not.
class TimePageScreen extends ConsumerStatefulWidget {
  const TimePageScreen({super.key});

  @override
  ConsumerState<TimePageScreen> createState() => _TimePageScreenState();
}

class _TimePageScreenState extends ConsumerState<TimePageScreen> {
  Set<String> _selectedIds = {};

  void _toggle(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      final next = {..._selectedIds};
      if (!next.remove(id)) next.add(id);
      _selectedIds = next;
    });
  }

  void _clear() {
    if (!mounted) return;
    setState(() => _selectedIds = {});
  }

  @override
  Widget build(BuildContext context) {
    final groups = ref.watch(timePageGroupsProvider);
    final visibleGroups = groups.asData?.value ?? const <TimePageGroup>[];
    final visibleIds = {
      for (final group in visibleGroups)
        for (final row in group.rows)
          row.todo.id,
    };
    _selectedIds = _selectedIds.intersection(visibleIds);
    final selectionActive = _selectedIds.isNotEmpty;
    // Null while the Project names are still on their way: the rows cannot be
    // grouped without them, and a list drawn half-grouped would jump.
    final projectNames = projectNamesFor(ref, [
      for (final group in visibleGroups)
        for (final row in group.rows) row.todo,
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
                ),
              Expanded(
                child: AsyncList<TimePageGroup>(
                  asyncValue: projectNames == null
                      ? const AsyncLoading<List<TimePageGroup>>()
                      : groups,
                  emptyIcon: Icons.schedule_outlined,
                  emptyTitle: timePageEmptyStatePool[ref
                          .watch(clockProvider)()
                          .millisecondsSinceEpoch %
                      timePageEmptyStatePool.length],
                  emptySubtitle:
                      'Outcomes with a time on them land here, hidden or not.',
                  dataBuilder: (context, groups) => CustomScrollView(
                    // The list gives way to a loading surface while the
                    // Project names are on their way, and is built again
                    // when they arrive: the key puts the user back where
                    // they were.
                    key: const PageStorageKey('time_page_scroll'),
                    slivers: [
                      for (final group in groups) ...[
                        SliverToBoxAdapter(
                          child: _GroupHeader(
                            title: group.title,
                            hours: group.hours,
                          ),
                        ),
                        _groupSliver(group, projectNames!,
                            selectionActive: selectionActive),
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

  /// The rows of one time group, with the Outcomes of a Project together
  /// (issue #1342). A Project that spans two windows is drawn in both, each
  /// time with only its rows there.
  SliverList _groupSliver(
    TimePageGroup group,
    Map<String, String> projectNames, {
    required bool selectionActive,
  }) {
    // Grouped once, before the delegate is made: the rows are the provider's
    // rows, only moved into their Projects.
    final rows = groupedByProject(
      group.rows,
      outcomeOf: (row) => row.todo,
      projectNames: projectNames,
    );
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (_, i) {
          final row = rows[i];
          final todo = row.item.todo;
          return ProjectGroupFrame(
            isInProject: row.projectName != null,
            isFirstOfProject: row.isFirstOfProject,
            isLastOfProject: row.isLastOfProject,
            showsRule: row.startsNoProject,
            child: selectableOutcomeRow(
              todo: todo,
              selectionActive: selectionActive,
              selected: _selectedIds.contains(todo.id),
              projectName: row.projectName,
              showsProjectName: row.isFirstOfProject,
              onOpen: () => context.push('/task/${todo.id}'),
              onToggle: () => _toggle(todo.id),
              onEnterSelection: () => _toggle(todo.id),
              secondary: _TimeMarker(row: row.item),
            ),
          );
        },
        childCount: rows.length,
      ),
    );
  }
}

/// The group header: the window's name, with its hours beside it, so the rows
/// under it do not repeat them.
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.title, required this.hours});

  final String title;
  final String? hours;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
      child: Row(
        children: [
          // A window name may be a hundred characters long, so the title
          // wraps within the header instead of pushing the hours off the
          // screen.
          Flexible(
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Color(0xFF374151),
                letterSpacing: 0.5,
              ),
            ),
          ),
          if (hours != null) ...[
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hours!,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFF9CA3AF),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The marker under a row's title: where the Outcome stands, or when its
/// time opens. The glyph and the words carry it, never a colour.
///
/// "On Next" and "Elsewhere" are the Places page's own marker, so the two
/// pages cannot drift apart; the clock is this page's, for an Outcome whose
/// time is closed.
///
/// A closed time says when it opens, whatever the Next list last said: the
/// row's [TimePageRow.opensMarker] is worked out here from the clock, while
/// [TimePageRow.isOnNext] is the Next list's answer and can be a moment
/// behind. An open time takes Next's answer.
class _TimeMarker extends StatelessWidget {
  const _TimeMarker({required this.row});

  final TimePageRow row;

  @override
  Widget build(BuildContext context) {
    final opensMarker = row.opensMarker;
    if (opensMarker == null) return PlaceMarker(isOnNext: row.isOnNext);
    return Row(
      children: [
        const Icon(
          Icons.schedule_outlined,
          size: 14,
          color: Color(0xFF9CA3AF),
        ),
        const SizedBox(width: 4),
        Text(
          opensMarker,
          style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
        ),
      ],
    );
  }
}
