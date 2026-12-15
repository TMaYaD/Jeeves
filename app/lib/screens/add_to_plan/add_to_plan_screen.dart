import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/plan_capacity.dart';
import '../../providers/clock_provider.dart';
import '../../providers/database_provider.dart';
import '../../providers/focus_session_planning_provider.dart';
import '../../providers/focus_session_planning_settings_provider.dart';
import '../../providers/nudge_clock_provider.dart';
import '../../providers/outcome_filter_provider.dart';
import '../../providers/tag_filter_provider.dart';
import '../../providers/time_context_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/meta_chip.dart';
import '../../widgets/outcome_row.dart';
import '../../widgets/select_all_checkbox.dart';
import '../common/filter_sidebar.dart';
import '../common/tag_cloud.dart';

/// Next Outcomes (everything in the Next list, whatever its time context).
final _addToPlanNextPoolProvider = StreamProvider.autoDispose<List<Todo>>(
    (ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchNext(followUpDay: followUpDay);
});

/// Someday/Maybe and Waiting For Outcomes, offered only through search.
final _addToPlanOffNextPoolProvider = StreamProvider.autoDispose<List<Todo>>(
    (ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchOffUpNextPlanningCandidates(followUpDay: followUpDay);
});

/// The Next pool, narrowed by the filter sidebar: an Outcome shows when it
/// carries **all** the selected Labels, and passes the energy levels and the
/// time-estimate ceiling.
///
/// The narrow is taken in the provider body, so the filters are read once per
/// change and the stream re-subscribes when they change.
final _addToPlanFilteredNextProvider = StreamProvider.autoDispose<List<Todo>>(
    (ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchNext(tagIds: tagIds, followUpDay: followUpDay)
      .map(narrow);
});

/// The off-Next pool, narrowed by the same filters as the Next pool.
final _addToPlanFilteredOffNextProvider =
    StreamProvider.autoDispose<List<Todo>>((ref) {
  final followUpDay = ref.watch(followUpDayProvider);
  final tagIds = ref.watch(tagFilterProvider);
  final narrow = watchOutcomeFilter(ref);
  return ref
      .watch(databaseProvider)
      .todoDao
      .watchOffUpNextPlanningCandidates(tagIds: tagIds, followUpDay: followUpDay)
      .map(narrow);
});

/// "Add to Today's Plan": the deliberate way to put one or more Outcomes on the
/// open session's Plan (issue #700). The capacity note is advisory; adding is
/// never refused for it.
class AddToPlanScreen extends ConsumerStatefulWidget {
  const AddToPlanScreen({super.key});

  @override
  ConsumerState<AddToPlanScreen> createState() => _AddToPlanScreenState();
}

class _AddToPlanScreenState extends ConsumerState<AddToPlanScreen> {
  final _searchController = TextEditingController();
  String _query = '';

  /// The ticked Outcomes, in the order they were ticked. Insertion-ordered, so
  /// the Plan gains them in that order. The search never touches it.
  final Set<String> _selectedIds = <String>{};
  bool _adding = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matches(Todo t) => t.title.toLowerCase().contains(_query);

  void _toggle(String id) {
    setState(() {
      if (!_selectedIds.remove(id)) _selectedIds.add(id);
    });
  }

  /// Ticks every Outcome on show. The ticks on the rows the search hides stay
  /// where they are.
  void _selectAll(Set<String> visibleIds) {
    setState(() => _selectedIds.addAll(visibleIds));
  }

  /// Unticks every Outcome on show. The ticks on the rows the search hides
  /// stay where they are.
  void _deselectAll(Set<String> visibleIds) {
    setState(() => _selectedIds.removeAll(visibleIds));
  }

  Future<void> _add(FocusSession session, List<String> taskIds) async {
    if (_adding) return;
    setState(() => _adding = true);
    try {
      await ref.read(databaseProvider).focusSessionDao.addOutcomesToPlan(
            sessionId: session.id,
            taskIds: taskIds,
            now: ref.read(clockProvider)(),
          );
      if (mounted) context.pop();
    } catch (_) {
      if (mounted) {
        setState(() => _adding = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't add those to today's plan.")),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(activeSessionProvider).value;
    final plan = ref.watch(activeSessionTasksProvider).value ?? const <Todo>[];
    final planIds = plan.map((t) => t.id).toSet();
    final outsideTimeContext = ref.watch(outsideTimeContextOutcomeIdsProvider);
    final nextPool =
        ref.watch(_addToPlanNextPoolProvider).value ?? const <Todo>[];
    // Watched whatever the search says, so a ticked Someday or Waiting For
    // Outcome keeps its estimate after the search that found it is cleared.
    final offNextPool =
        ref.watch(_addToPlanOffNextPoolProvider).value ?? const <Todo>[];
    // The pools the filter sidebar narrows: the rows on show come from
    // these, so a filter set here narrows the rows and the search results
    // alike, the off-Next group included.
    final filteredNextPool =
        ref.watch(_addToPlanFilteredNextProvider).value ?? const <Todo>[];
    final filteredOffNextPool =
        ref.watch(_addToPlanFilteredOffNextProvider).value ?? const <Todo>[];
    final searching = _query.isNotEmpty;
    final nextRows = filteredNextPool
        .where((t) =>
            !planIds.contains(t.id) &&
            t.doneAt == null &&
            !outsideTimeContext.contains(t.id))
        .where((t) => !searching || _matches(t))
        .toList();
    final offNext = !searching
        ? const <OffUpNextCandidate>[]
        : [
            for (final t in filteredOffNextPool)
              if (!planIds.contains(t.id) && t.doneAt == null && _matches(t))
                (
                  todo: t,
                  reason: t.intent == 'maybe'
                      ? OffUpNextReason.someday
                      : OffUpNextReason.waitingFor,
                ),
            for (final t in filteredNextPool)
              if (!planIds.contains(t.id) &&
                  t.doneAt == null &&
                  outsideTimeContext.contains(t.id) &&
                  _matches(t))
                (todo: t, reason: OffUpNextReason.outsideTimeContext),
          ];

    // The Outcomes on show, in the order they are shown. Select all and
    // Deselect all act on these and on no others.
    final visibleIds = <String>{
      for (final t in nextRows) t.id,
      for (final c in offNext) c.todo.id,
    };

    // Every Outcome that may be ticked, by id, whatever the search and the
    // filter say: the Next pool and the off-Next pool, each minus the Plan
    // and the done. The pools are the unfiltered ones, so a tick the filter
    // hides stays, and counts.
    final candidatesById = <String, Todo>{
      for (final t in [...nextPool, ...offNextPool])
        if (!planIds.contains(t.id) && t.doneAt == null) t.id: t,
    };
    // The ticked Outcomes still on offer, in tick order. One that left the
    // pool meanwhile drops out of the count, the note and the write.
    final selectedOutcomes = <Todo>[
      for (final id in _selectedIds)
        if (candidatesById[id] != null) candidatesById[id]!,
    ];

    final defaultEstimate = ref.watch(
      focusSessionPlanningSettingsProvider
          .select((s) => s.defaultTimeEstimate),
    );

    String? warning;
    if (session != null && selectedOutcomes.isNotEmpty) {
      final timeLeft = planTimeLeftMinutes(
        sessionStartedAt: DateTime.parse(session.startedAt).toLocal(),
        availableMinutes: ref.watch(openSessionAvailableMinutesProvider),
        now: ref.watch(clockProvider)(),
      );
      final planMinutes = unfinishedPlanEstimateMinutes(plan, defaultEstimate);
      final candidateMinutes = selectedOutcomes.fold<int>(
        0,
        (sum, t) => sum + (t.timeEstimate ?? defaultEstimate),
      );
      if (planExceedsTimeLeft(
        unfinishedPlanMinutes: planMinutes,
        candidateEstimateMinutes: candidateMinutes,
        timeLeftMinutes: timeLeft,
      )) {
        warning = 'That would exceed the time left. Estimates total '
            '${formatMinutesLabel(planMinutes + candidateMinutes)}; '
            '${formatMinutesLabel(timeLeft)} remain. '
            'You may add ${selectedOutcomes.length == 1 ? 'it' : 'them'} '
            'regardless.';
      }
    }

    Widget row(Todo t, {String? reasonLabel}) {
      final isSelected = _selectedIds.contains(t.id);
      return OutcomeRow(
        key: ValueKey('add_to_plan_row_${t.id}'),
        title: t.title,
        priority: t.priority,
        framed: true,
        borderColor:
            isSelected ? const Color(0xFF2667B7) : const Color(0xFFE5E7EB),
        leading: Checkbox(
          value: isSelected,
          onChanged: (_) => _toggle(t.id),
        ),
        meta: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutcomeMetaLine(timeEstimateMinutes: t.timeEstimate),
            if (reasonLabel != null)
              Text(reasonLabel,
                  style: const TextStyle(
                      fontSize: 12, color: Color(0xFF6B7280))),
          ],
        ),
        onTap: () => _toggle(t.id),
      );
    }

    final selectionCount = selectedOutcomes.length;
    final confirmLabel = selectionCount == 0
        ? 'Add'
        : warning == null
            ? 'Add $selectionCount'
            : 'Add $selectionCount anyway';

    return Scaffold(
      // The sidebar's filters narrow the rows below, so the sidebar belongs
      // on this screen.
      endDrawer: const FilterSidebar(),
      onEndDrawerChanged: (isOpen) {
        if (!isOpen) {
          ref.read(tagCloudDrawerClosedCountProvider.notifier).recordClose();
        }
      },
      appBar: AppTitleBar(
        title: "Add to Today's Plan",
        // The way out says what it does: it leaves the screen for Now.
        leadingTooltip: 'Cancel',
        onLeadingPressed: () => context.pop(),
        filter: AppTitleBarFilter(
          active: ref.watch(outcomeFilterActiveProvider),
        ),
      ),
      body: session == null
          ? const Center(child: Text('No session is open.'))
          : Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Text(
                    'Another for the day, sir? Tick the Outcomes to add. Each '
                    'will be marked as added during the day.',
                    style: TextStyle(fontSize: 14, color: Color(0xFF4B5563)),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: TextField(
                    key: const Key('add_to_plan_search'),
                    controller: _searchController,
                    textInputAction: TextInputAction.search,
                    onChanged: (v) =>
                        setState(() => _query = v.trim().toLowerCase()),
                    decoration: const InputDecoration(
                      hintText: 'Search tasks',
                      prefixIcon: Icon(Icons.search, size: 20),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SelectAllCheckbox(
                      key: const Key('add_to_plan_select_all'),
                      visibleIds: visibleIds,
                      selectedIds: _selectedIds,
                      onSelectAll: () => _selectAll(visibleIds),
                      onDeselectAll: () => _deselectAll(visibleIds),
                    ),
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (nextRows.isEmpty && offNext.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Text('Nothing else to add.'),
                        ),
                      ...nextRows.map(row),
                      if (offNext.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.only(top: 16, bottom: 8),
                          child: Text(
                            'Not in Up Next',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        ...offNext
                            .map((c) => row(c.todo, reasonLabel: c.reason.label)),
                      ],
                    ],
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (warning != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(
                              warning,
                              key: const Key('add_to_plan_warning'),
                              style: const TextStyle(
                                color: Color(0xFFB91C1C),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        FilledButton(
                          key: const Key('add_to_plan_confirm'),
                          onPressed: selectedOutcomes.isEmpty || _adding
                              ? null
                              : () => _add(
                                  session,
                                  selectedOutcomes.map((t) => t.id).toList(),
                                ),
                          child: Text(confirmLabel),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
