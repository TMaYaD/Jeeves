import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/gtd_database.dart';
import '../../models/project_groups.dart';
import '../../providers/gtd_lists_provider.dart';
import '../../providers/projects_provider.dart';
import '../../widgets/async_list.dart';
import '../../widgets/outcome_multi_select.dart';
import '../../widgets/project_group_frame.dart';

class WaitingForScreen extends ConsumerStatefulWidget {
  const WaitingForScreen({super.key});

  @override
  ConsumerState<WaitingForScreen> createState() => _WaitingForScreenState();
}

class _WaitingForScreenState extends ConsumerState<WaitingForScreen> {
  // Selection is by Outcome id: an Outcome waiting on two people appears under
  // both, shows checked in both, and counts once.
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
    final asyncGrouped = ref.watch(waitingListGroupedProvider);
    final visibleGroups =
        asyncGrouped.asData?.value ?? const <Tag, List<Todo>>{};
    final visibleIds = {
      for (final todos in visibleGroups.values)
        for (final t in todos) t.id,
    };
    _selectedIds = _selectedIds.intersection(visibleIds);
    final selectionActive = _selectedIds.isNotEmpty;
    // Null while the Project names are still on their way: the rows cannot be
    // grouped without them, and a list drawn half-grouped would jump.
    final projectNames = projectNamesFor(ref, [
      for (final todos in visibleGroups.values) ...todos,
    ]);
    // Flatten the map into its entries so the standard AsyncList builder can
    // own the loading / error / empty surfaces. The data builder reassembles
    // the grouped layout from the entries.
    final asyncEntries = projectNames == null
        ? const AsyncLoading<List<MapEntry<Tag, List<Todo>>>>()
        : asyncGrouped.whenData((grouped) => grouped.entries.toList());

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
              child: AsyncList<MapEntry<Tag, List<Todo>>>(
                asyncValue: asyncEntries,
                emptyIcon: Icons.people_outline,
                emptyTitle: 'Nothing waiting on anyone',
                emptySubtitle:
                    'Items you delegate or are blocked on land here.',
                dataBuilder: (context, entries) => CustomScrollView(
                  // The list gives way to a loading surface while the
                  // Project names are on their way, and is built again when
                  // they arrive: the key puts the user back where they were.
                  key: const PageStorageKey('waiting_for_scroll'),
                  slivers: [
                    for (final entry in entries) ...[
                      SliverToBoxAdapter(
                        child: _SectionHeader(name: entry.key.name),
                      ),
                      _personSliver(entry.value, projectNames!,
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

  /// The rows under one Person, with the Outcomes of a Project together
  /// (issue #1342). An Outcome that waits for two People is drawn under both,
  /// each time with its Project's name.
  SliverList _personSliver(
    List<Todo> todos,
    Map<String, String> projectNames, {
    required bool selectionActive,
  }) {
    // Grouped once, before the delegate is made: the rows are the provider's
    // rows, only moved into their Projects.
    final rows = groupedByProject(
      todos,
      outcomeOf: (todo) => todo,
      projectNames: projectNames,
    );
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (_, i) {
          final row = rows[i];
          final todo = row.item;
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
            ),
          );
        },
        childCount: rows.length,
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
      child: Text(
        name,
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
