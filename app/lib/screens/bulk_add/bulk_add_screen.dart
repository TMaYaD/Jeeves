import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/daos/todo_dao.dart' show BulkAddCandidate;
import '../../providers/bulk_add_provider.dart';
import '../../providers/database_provider.dart';
import '../../providers/outcome_filter_provider.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/outcome_multi_select.dart';
import '../common/filter_sidebar.dart';

/// The bulk add page: every open Outcome in one searchable, filterable list,
/// ticked and added to a Project or a Label in one action.
///
/// The target is the Tag in the route. A Project or a Label can be filled; any
/// other Tag, and a Tag that is gone (deleted or merged away), ends the
/// visit without writing anything.
class BulkAddScreen extends ConsumerStatefulWidget {
  const BulkAddScreen({super.key, required this.targetTagId});

  /// The id of the Project or the Label to fill.
  final String targetTagId;

  /// The route, outside the shell like the other pushed pages.
  static const routePath = '/bulk-add/:tagId';

  @override
  ConsumerState<BulkAddScreen> createState() => _BulkAddScreenState();
}

class _BulkAddScreenState extends ConsumerState<BulkAddScreen> {
  final TextEditingController _searchController = TextEditingController();

  /// The Outcomes the user has ticked. Kept apart from the visible list, so
  /// searching or filtering never drops a selection.
  Set<String> _selectedIds = {};

  /// Set once the page has asked to leave, so a rebuild cannot ask twice.
  bool _leaving = false;

  /// Set while a write is in flight, so a second tap cannot start a second
  /// write (and a second pop).
  bool _confirming = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// The line shown when the list shows nothing.
  ///
  /// The three cases are different: the list is still loading, the list is
  /// empty because there are no open Outcomes, or the search term and the
  /// filters hide every Outcome.
  String _emptyMessage(
      AsyncValue<List<BulkAddCandidate>> candidatesAsync,
      List<BulkAddCandidate> candidates,
      String term) {
    if (candidatesAsync.isLoading && candidates.isEmpty) {
      return 'Loading Outcomes…';
    }
    if (candidatesAsync.hasError && candidates.isEmpty) {
      return 'Could not load the Outcomes';
    }
    if (candidates.isEmpty) {
      // The sidebar filters narrow the query, so an empty list with a filter
      // set means the filters hide every Outcome, not that there are none.
      if (term.isNotEmpty || ref.read(outcomeFilterActiveProvider)) {
        return 'No Outcomes match the search and filters';
      }
      return 'No open Outcomes';
    }
    return 'No Outcomes match the search and filters';
  }

  void _toggle(String id) {
    setState(() {
      final next = {..._selectedIds};
      if (!next.remove(id)) next.add(id);
      _selectedIds = next;
    });
  }

  void _clear() {
    setState(() => _selectedIds = {});
  }

  /// Puts every ticked Outcome into the target, in one action.
  ///
  /// The DAO and the user id are read before the await: the page can be
  /// disposed while the write is in flight, which invalidates `ref`.
  Future<void> _confirm() async {
    if (_selectedIds.isEmpty || _confirming) return;
    setState(() => _confirming = true);
    final db = ref.read(databaseProvider);
    final userId = ref.read(currentUserIdProvider);
    final target = ref.read(bulkAddTargetProvider(widget.targetTagId)).value;
    if (target == null) {
      if (mounted) _leave();
      return;
    }
    try {
      // A ticked Outcome that a sync completed or trashed while the page was
      // open is no longer open, so it is not written. One hidden by the
      // search term or a filter stays ticked: it is still open.
      final open = await db.todoDao.openOutcomeIds(_selectedIds);
      final selected = _selectedIds.intersection(open);
      // An Outcome already in the target is not written again.
      final already = await db.tagDao.outcomeIdsCarryingTag(selected, target.id);
      final toWrite = selected.difference(already);
      if (toWrite.isEmpty) {
        if (mounted) _leave();
        return;
      }
      if (target.type == 'project') {
        // The single-Project rule: an Outcome that sat in another Project
        // moves, and its old link is tombstoned.
        await db.tagDao.setProjectForOutcomes(toWrite, target.id, userId);
      } else {
        await db.tagDao.assignTagToOutcomes(toWrite, target.id, userId);
      }
    } catch (_) {
      // The page and the selection stay: nothing is lost, and the user can
      // try again.
      if (!mounted) return;
      setState(() => _confirming = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not add the Outcomes')),
      );
      return;
    }
    if (!mounted) return;
    _leave();
  }

  /// Leaves the page: pops it, or goes to the Inbox when there is nothing to
  /// pop (the page was opened directly, not pushed).
  void _leave() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  /// The line under a row's title: where the Outcome is now, and what a
  /// confirm would do to it.
  Widget? _secondaryLine(BulkAddCandidate candidate, String targetName,
      {required bool targetIsProject}) {
    final String? text;
    if (candidate.inTarget) {
      text = 'Already in $targetName';
    } else {
      final projectName = candidate.projectName;
      if (projectName == null) return null;
      // Only a Project moves: a Label joins the Outcome where it is.
      text = targetIsProject ? 'In $projectName · moves here' : 'In $projectName';
    }
    return Text(
      text,
      style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final targetAsync = ref.watch(bulkAddTargetProvider(widget.targetTagId));
    final target = targetAsync.value;
    final targetIsProject = target?.type == 'project';
    final targetName = target?.name ?? '';

    // A target that cannot be filled — gone, a Person, or an Area — ends the
    // visit: there is nothing to add to.
    if (targetAsync.hasValue &&
        (target == null || (!targetIsProject && target.type != 'context')) &&
        !_leaving) {
      _leaving = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _leave();
      });
    }

    final candidatesAsync =
        ref.watch(bulkAddCandidatesProvider(widget.targetTagId));
    final candidates = candidatesAsync.value ?? const <BulkAddCandidate>[];
    final term = _searchController.text;
    final visible = candidates
        .where((c) => bulkAddMatches(c.outcome, term))
        .toList();
    final selectableIds = {
      for (final c in visible)
        if (!c.inTarget) c.outcome.id
    };

    return Scaffold(
      // The sidebar filters narrow the list, so the sidebar belongs here.
      endDrawer: const FilterSidebar(),
      appBar: AppTitleBar(
        title: 'Add to $targetName',
        filter: AppTitleBarFilter(
          active: ref.watch(outcomeFilterActiveProvider),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: TextField(
                key: const Key('bulk_add_search'),
                controller: _searchController,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Search Outcomes',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: term.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _searchController.clear();
                            setState(() {});
                          },
                        ),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            _BulkAddBar(
              count: _selectedIds.length,
              allSelected: selectableIds.isNotEmpty &&
                  _selectedIds.containsAll(selectableIds),
              onClear: _clear,
              onSelectAll: () => setState(() {
                _selectedIds = {..._selectedIds, ...selectableIds};
              }),
              onConfirm: (_selectedIds.isEmpty || _confirming) ? null : _confirm,
            ),
            Expanded(
              child: visible.isEmpty
                  ? Center(
                      child: Text(
                        _emptyMessage(candidatesAsync, candidates, term),
                        style: const TextStyle(color: Color(0xFF9CA3AF)),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.only(top: 8, bottom: 24),
                      itemCount: visible.length,
                      itemBuilder: (_, i) {
                        final candidate = visible[i];
                        final outcome = candidate.outcome;
                        return selectableOutcomeRow(
                          key: Key('bulk_add_row_${outcome.id}'),
                          todo: outcome,
                          selectionActive: true,
                          selected: candidate.inTarget ||
                              _selectedIds.contains(outcome.id),
                          enabled: !candidate.inTarget,
                          secondary: _secondaryLine(candidate, targetName,
                              targetIsProject: targetIsProject),
                          onOpen: () {},
                          onToggle: () => _toggle(outcome.id),
                          onEnterSelection: null,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The bar over the list: how many Outcomes are ticked, and the one action
/// that puts them in the target.
class _BulkAddBar extends StatelessWidget {
  const _BulkAddBar({
    required this.count,
    required this.allSelected,
    required this.onClear,
    required this.onSelectAll,
    required this.onConfirm,
  });

  final int count;
  final bool allSelected;
  final VoidCallback onClear;
  final VoidCallback onSelectAll;

  /// Null while the page cannot confirm yet — the button is then disabled.
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFEFF6FF),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Clear selection',
              icon: const Icon(Icons.close, size: 20),
              color: const Color(0xFF374151),
              onPressed: onClear,
            ),
            Expanded(
              child: Text(
                '$count selected',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                ),
              ),
            ),
            if (!allSelected)
              TextButton(onPressed: onSelectAll, child: const Text('Select all')),
            const SizedBox(width: 8),
            FilledButton(
              key: const Key('bulk_add_confirm'),
              onPressed: onConfirm,
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
  }
}
