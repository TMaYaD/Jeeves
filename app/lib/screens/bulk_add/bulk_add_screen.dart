import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/daos/todo_dao.dart' show BulkAddCandidate;
import '../../database/gtd_database.dart' show folderTagType;
import '../../providers/bulk_add_provider.dart';
import '../../providers/outcome_filter_provider.dart';
import '../../providers/auth_provider.dart';
import '../../services/bulk_add_service.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/outcome_multi_select.dart';
import '../../widgets/select_all_checkbox.dart';
import '../common/filtered_scaffold.dart';

/// The bulk add page: every open Outcome in one searchable, filterable list,
/// ticked and added to a Folder or a Label in one action.
///
/// The target is the Tag in the route. A Folder or a Label can be filled; any
/// other Tag, and a Tag that is gone (deleted or merged away), ends the
/// visit without writing anything. A new target is a new page: the ticked
/// Outcomes belong to the old target and do not carry over.
class BulkAddScreen extends ConsumerStatefulWidget {
  const BulkAddScreen({super.key, required this.targetTagId});

  /// The id of the Folder or the Label to fill.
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

  /// The Scaffold, so the page can tell whether the filter sidebar is open.
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// Set once the page has really left: the route was popped (by the system
  /// Back, the back gesture, or this page) or the page went to the Inbox.
  ///
  /// The latch is set only when the route is really gone. A pop that the open
  /// filter sidebar swallows leaves the page standing, and then Back must
  /// still work.
  bool _left = false;

  /// Set while the page waits for the filter sidebar to close before it
  /// leaves, because a pop with the sidebar open closes the sidebar only.
  bool _leavingAfterSidebarCloses = false;

  /// How many times the page has tried to leave again after a pop was
  /// swallowed by the filter sidebar. A few tries are enough; after that the
  /// page stays and the user can leave with Back.
  int _leaveRetries = 0;

  /// Set once the target has been found to be unusable, so the rebuild that
  /// follows does not ask to leave again.
  bool _invalidTargetHandled = false;

  /// Set while a write is in flight, so a second tap cannot start a second
  /// write (and a second pop).
  bool _confirming = false;

  /// Set while the page waits for another route to close before it leaves.
  ///
  /// The Label sheet can stand above this page: a pop would close that sheet
  /// and leave this page standing. The route is remembered, so the exit
  /// belongs to this page and never pops a newer one.
  ModalRoute<Object?>? _exitWaitingFor;

  @override
  void didUpdateWidget(covariant BulkAddScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.targetTagId == widget.targetTagId) return;
    // A different target is a different page: the ticked Outcomes were
    // picked for the old target, so they do not carry over.
    _selectedIds = {};
    _searchController.clear();
  }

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

  /// Ticks every Outcome on show. The ticks on the rows the search or the
  /// filters hide stay where they are.
  void _selectAll(Set<String> selectableIds) {
    setState(() => _selectedIds = {..._selectedIds, ...selectableIds});
  }

  /// Unticks every Outcome on show. The ticks on the rows the search or the
  /// filters hide stay where they are.
  void _deselectAll(Set<String> selectableIds) {
    setState(() => _selectedIds = _selectedIds.difference(selectableIds));
  }

  /// Puts every ticked Outcome into the target, in one action.
  ///
  /// The DAO and the user id are read before the await: the page can be
  /// disposed while the write is in flight, which invalidates `ref`.
  Future<void> _confirm() async {
    if (_selectedIds.isEmpty || _confirming) return;
    setState(() => _confirming = true);
    final userId = ref.read(currentUserIdProvider);
    final target = ref.read(bulkAddTargetProvider(widget.targetTagId)).value;
    if (target == null) {
      if (mounted) _leave();
      return;
    }
    try {
      // The service decides which Outcomes are still eligible and which are
      // written: a ticked Outcome that a sync completed or trashed while the
      // page was open is not written, and an Outcome already in the target is
      // not written again. One hidden by the search term or a filter stays
      // ticked: it is still open.
      final written = await ref.read(bulkAddServiceProvider).addOutcomes(
            selectedIds: _selectedIds,
            targetTagId: target.id,
            targetType: target.type,
            userId: userId,
          );
      if (written.isEmpty) {
        // Nothing was written: every ticked Outcome is gone (a sync completed
        // or trashed it) or already in the target. The user is told, so an
        // empty result does not look like a successful one.
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nothing was added')),
        );
        _leave();
        return;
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
  ///
  /// The exit happens once: a second call does nothing. That matters when the
  /// platform pops the route while a write is still in flight — the write
  /// finishes and asks to leave, and the second pop would close the caller's
  /// page.
  ///
  /// The filter sidebar stands between the page and the pop: while it is
  /// open, the route holds a local history entry for it, and a pop removes
  /// that entry and closes the sidebar instead of the page. So the entry is
  /// gone before the page leaves.
  ///
  /// The entry exists while the sidebar is open and while it is being dragged
  /// open, which the route reports as [ModalRoute.willHandlePopInternally].
  /// The sidebar itself only reports that it is open when it is fully open, so
  /// the entry, not the sidebar, decides where a pop goes.
  void _leave() {
    if (_left) return;
    final route = ModalRoute.of<Object?>(context);
    if (route != null && !route.isCurrent) {
      // Another route stands above this page: the Label sheet, say. A pop
      // would close that route and leave this page standing, so the exit
      // waits until this page is the current route again.
      _exitWaitingFor = route;
      return;
    }
    _exitWaitingFor = null;
    if (route != null && route.willHandlePopInternally) {
      final scaffold = _scaffoldKey.currentState;
      if (scaffold != null && scaffold.isEndDrawerOpen) {
        // The sidebar is open. Closing it reports when it is closed, and the
        // page leaves then.
        _leavingAfterSidebarCloses = true;
        scaffold.closeEndDrawer();
        return;
      }
      // The sidebar is not open — it is being dragged open — so closing it
      // reports nothing. The pop removes the local history entry, which
      // closes the sidebar, and the page leaves on the next frame.
      if (!context.canPop()) {
        // Nothing to pop: the page was opened directly, so it goes to the
        // Inbox and the sidebar goes with it.
        _left = true;
        context.go('/inbox');
        return;
      }
      context.pop();
      _scheduleLeaveRetry();
      return;
    }
    if (context.canPop()) {
      context.pop();
    } else {
      _left = true;
      context.go('/inbox');
    }
  }

  /// Leaves again on the next frame.
  ///
  /// A pop can be swallowed by the filter sidebar's local history entry: the
  /// sidebar closes and the page stays. The page then leaves on the next
  /// attempt, with the `_left` latch still in place.
  void _scheduleLeaveRetry() {
    if (_leaveRetries >= 3) return;
    _leaveRetries++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _left) return;
      _leave();
    });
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
      // Only a Folder moves: a Label joins the Outcome where it is.
      text = targetIsProject ? 'In $projectName · moves here' : 'In $projectName';
    }
    return Text(
      text,
      style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
    );
  }

  @override
  Widget build(BuildContext context) {
    // An exit that waited for another route to close goes on now that this
    // page is the current route again.
    final waitingFor = _exitWaitingFor;
    if (waitingFor != null &&
        ModalRoute.isCurrentOf(context) == true &&
        ModalRoute.of<Object?>(context) == waitingFor) {
      _exitWaitingFor = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _leave();
      });
    }

    final targetAsync = ref.watch(bulkAddTargetProvider(widget.targetTagId));
    final target = targetAsync.value;
    final targetIsProject = target?.type == folderTagType;
    final targetName = target?.name ?? '';

    // A target that cannot be filled — gone, a Person, or an Area — ends the
    // visit: there is nothing to add to.
    if (targetAsync.hasValue &&
        (target == null || (!targetIsProject && target.type != 'context')) &&
        !_invalidTargetHandled) {
      _invalidTargetHandled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _leave();
      });
    }

    final candidatesAsync =
        ref.watch(bulkAddCandidatesProvider(widget.targetTagId));
    final candidates = candidatesAsync.value ?? const <BulkAddCandidate>[];
    // A filter change reloads the list. The rows on screen are then the rows
    // of the old filter, so nothing new can be ticked until the new result
    // arrives: a tick would land on a row the new filter hides. The rows
    // already ticked keep their tick.
    final bool listLoading = candidatesAsync.isLoading;
    final term = _searchController.text;
    final visible = candidates
        .where((c) => bulkAddMatches(c.outcome, term))
        .toList();
    final selectableIds = {
      for (final c in visible)
        if (!c.inTarget) c.outcome.id
    };

    return PopScope(
      // The platform Back pops the route without asking the page, so the
      // page learns about it here: a write that is still in flight then
      // finishes without popping a second time.
      onPopInvokedWithResult: (didPop, _) {
        // The route is really gone. A write that is still in flight then
        // finishes without popping a second time, which would close the
        // caller's page.
        if (didPop) _left = true;
      },
      child: FilteredScaffold(
        scaffoldKey: _scaffoldKey,
        // The page waits for the sidebar to close before it leaves, because a
        // pop with the sidebar open closes the sidebar only.
        onFilterSidebarClosed: () {
          if (_leavingAfterSidebarCloses) {
            _leavingAfterSidebarCloses = false;
            // The sidebar has closed, so the pop now reaches the page.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _leave();
            });
          }
        },
        appBarBuilder: (filter) => AppTitleBar(
          title: 'Add to $targetName',
          // Back leaves through the same exit as a confirm, so a page opened
          // directly (with nothing to pop) goes to the Inbox.
          onLeadingPressed: _leave,
          filter: filter,
        ),
        bodyBuilder: (context, activeFilterBar) => SafeArea(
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
              // The strip sits directly above the rows the filters narrow,
              // under the search field.
              activeFilterBar,
              _BulkAddBar(
                count: _selectedIds.length,
                // The rows on show that can be ticked. A row already in the
                // target is on show but cannot be ticked, so it neither
                // counts towards the box nor does a tap touch it.
                selectAll: SelectAllCheckbox(
                  key: const Key('bulk_add_select_all'),
                  visibleIds: selectableIds,
                  selectedIds: _selectedIds,
                  onSelectAll:
                      listLoading ? null : () => _selectAll(selectableIds),
                  onDeselectAll:
                      listLoading ? null : () => _deselectAll(selectableIds),
                ),
                onClear: _clear,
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
                            enabled: !candidate.inTarget && !listLoading,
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
      ),
    );
  }
}

/// The bar over the list: how many Outcomes are ticked, the Select all /
/// Deselect all box, and the one action that puts them in the target.
class _BulkAddBar extends StatelessWidget {
  const _BulkAddBar({
    required this.count,
    required this.selectAll,
    required this.onClear,
    required this.onConfirm,
  });

  final int count;

  /// The Select all / Deselect all box: it ticks or unticks the rows on
  /// show.
  final Widget selectAll;

  final VoidCallback onClear;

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
            selectAll,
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
