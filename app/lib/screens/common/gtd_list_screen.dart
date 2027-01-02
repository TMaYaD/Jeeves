import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/gtd_database.dart';
import '../../models/project_groups.dart';
import '../../providers/place_gate_provider.dart';
import '../../providers/projects_provider.dart';
import '../../widgets/async_list.dart';
import '../../widgets/outcome_multi_select.dart';
import '../../widgets/project_group_frame.dart';

/// Shared list screen for all GTD views (Next, Someday/Maybe, Folder, etc.).
///
/// Displays todos in a scrollable list. Tapping a todo navigates to
/// `/task/:id` for editing and state transitions. Where [selectable], a
/// long-press enters multi-select for bulk Folder, Tag and status changes.
class GtdListScreen extends ConsumerStatefulWidget {
  const GtdListScreen({
    super.key,
    required this.provider,
    this.emptyIcon = Icons.inbox_outlined,
    this.emptyTitle = 'Nothing here yet',
    this.emptySubtitle,
    this.selectable = true,
    this.showPlaceName = false,
    this.groupByProject = false,
    this.header,
    this.emptyBuilder,
    this.selectionActions,
  });

  final StreamProvider<List<Todo>> provider;
  final IconData? emptyIcon;
  final String emptyTitle;
  final String? emptySubtitle;

  /// Whether long-press enters multi-select. Done and Trash are read-oriented
  /// record surfaces and pass false.
  final bool selectable;

  /// Whether each row names the Place its Outcome is at (issue #55). Only the
  /// Next list does: the other lists are unchanged by a Place.
  final bool showPlaceName;

  /// Whether the Outcomes of a Project stand together under its name, before
  /// the Outcomes with no Project (issue #1342).
  ///
  /// The list arrives filtered and sorted already, so grouping moves rows
  /// into Projects and leaves every other order alone. Off by default: only
  /// the lists the story names group.
  final bool groupByProject;

  /// A line above the list — the Next list's calm note about not knowing
  /// where the user is (issue #55).
  final Widget? header;

  /// A fully custom empty surface, for a list whose empty state has to say
  /// something the shared surface cannot — the Next list's "everything on it
  /// is waiting for its time or its place" (issue #1076).
  ///
  /// When it is given it replaces the standard empty layout entirely, and the
  /// callsite owns its copy: [emptyIcon], [emptyTitle] and [emptySubtitle]
  /// are not read.
  final WidgetBuilder? emptyBuilder;

  /// The screen's own actions on the selection bar, after the three bulk
  /// ones, built with the ids that are selected. Most screens have none.
  ///
  /// A builder rather than a list of widgets: the selection lives in this
  /// screen, so only it knows which Outcomes an action would apply to.
  final List<Widget> Function(Set<String> selectedIds)? selectionActions;

  @override
  ConsumerState<GtdListScreen> createState() => _GtdListScreenState();
}

class _GtdListScreenState extends ConsumerState<GtdListScreen> {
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

  @override
  Widget build(BuildContext context) {
    final asyncItems = ref.watch(widget.provider);
    // The retained value, not the resolved one: a list that is reloading —
    // because the location changed, say — still holds the rows it had, and
    // the selection must survive that window.
    final items = asyncItems.value ?? const <Todo>[];
    // The Place names are only read where the rows show them.
    final placeNames = widget.showPlaceName
        ? ref.watch(currentPlaceNamesProvider)
        : const <String, String>{};
    final visibleIds = {for (final t in items) t.id};
    // Null while the Project names are still on their way: the rows cannot be
    // grouped without them, and a list drawn half-grouped would jump.
    final projectNames = widget.groupByProject
        ? projectNamesFor(ref, items)
        : const <String, String>{};
    // An Outcome that left the list (status change, filter, sync delete) drops
    // out of the selection; an empty selection is "not in the mode".
    _selectedIds = _selectedIds.intersection(visibleIds);
    final selectionActive = _selectedIds.isNotEmpty;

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
                  extraActions:
                      widget.selectionActions?.call(_selectedIds) ?? const [],
                ),
              if (widget.header != null) widget.header!,
              Expanded(
                child: AsyncList<Todo>(
                  asyncValue: projectNames == null
                      ? const AsyncLoading<List<Todo>>()
                      : asyncItems,
                  emptyIcon: widget.emptyIcon,
                  emptyTitle: widget.emptyTitle,
                  emptySubtitle: widget.emptySubtitle,
                  emptyBuilder: widget.emptyBuilder,
                  dataBuilder: (context, items) {
                    final rows = widget.groupByProject
                        ? groupedByProject(
                            items,
                            outcomeOf: (todo) => todo,
                            projectNames: projectNames!,
                          )
                        : null;
                    return ListView.builder(
                      // A grouped list gives way to a loading surface while
                      // the Project names are on their way, and is built
                      // again when they arrive: the key puts the user back
                      // where they were. A list that does not group keeps
                      // the behaviour it had.
                      key: widget.groupByProject
                          ? const PageStorageKey('gtd_list_scroll')
                          : null,
                      padding: const EdgeInsets.only(top: 8, bottom: 24),
                      itemCount: rows?.length ?? items.length,
                      itemBuilder: (_, i) {
                        final row = rows?[i];
                        final todo = row?.item ?? items[i];
                        final outcomeRow = selectableOutcomeRow(
                          todo: todo,
                          selectionActive: selectionActive,
                          selected: _selectedIds.contains(todo.id),
                          placeName: placeNames[todo.id],
                          projectName: row?.projectName,
                          showsProjectName: row?.isFirstOfProject ?? false,
                          onOpen: () => context.push('/task/${todo.id}'),
                          onToggle: () => _toggle(todo.id),
                          onEnterSelection: widget.selectable
                              ? () => _toggle(todo.id)
                              : null,
                        );
                        if (row == null) return outcomeRow;
                        return ProjectGroupFrame(
                          isInProject: row.projectName != null,
                          isFirstOfProject: row.isFirstOfProject,
                          isLastOfProject: row.isLastOfProject,
                          showsRule: row.startsNoProject,
                          child: outcomeRow,
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
