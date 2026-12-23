import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/new_outcome_draft.dart';
import '../../models/plan_capacity.dart';
import '../../providers/add_to_plan_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/focus_session_actions_provider.dart';
import '../../providers/focus_session_planning_provider.dart';
import '../../providers/focus_session_planning_settings_provider.dart';
import '../../providers/nudge_clock_provider.dart';
import '../../providers/outcome_filter_provider.dart';
import '../../providers/time_gate_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/meta_chip.dart';
import '../../widgets/outcome_row.dart';
import '../../widgets/select_all_checkbox.dart';
import '../common/filter_sidebar.dart';
import '../common/tag_cloud.dart';
import '../task_detail/new_outcome_screen.dart';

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

  /// The draft of a create that failed, and the term it was made from.
  ///
  /// A create that fails writes nothing, but the user's typing would be lost
  /// with it. The draft stays here until a create succeeds, and the next
  /// create opens the form with it filled in again.
  ({String term, NewOutcomeDraft draft})? _failedDraft;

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
    // The selection is read again, so the write is what stands now rather
    // than what stood when the screen was drawn.
    final selection = _selectionNow(taskIds);
    try {
      await ref
          .read(focusSessionActionsProvider)
          .addOutcomesToPlan(session.id, selection.taskIds);
      if (mounted) {
        _sayNotAdded(selection.dropped.toSet());
        context.pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _adding = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't add those to today's plan.")),
        );
      }
    }
  }

  /// Opens the create state of the Outcome detail page on the term the user
  /// searched for, and puts the Outcome it holds on the open session's Plan.
  ///
  /// The user's ticks go on the Plan too, in the same write and before the
  /// new Outcome: the search hid nothing of their selection, so their
  /// selection is not silently dropped.
  ///
  /// Backing out of the create state writes nothing, so the screen stays as
  /// it was — the search and the ticks where they were.
  Future<void> _create(FocusSession session, List<String> tickedIds) async {
    if (_adding) return;
    // The guard goes up before the push: a second tap on the Create row
    // must not open a second create screen.
    setState(() => _adding = true);
    // The term as the user typed it: trimmed, and with its case kept.
    final term = _searchController.text.trim();
    // The draft of a create that failed comes back with the form, so the
    // typing is not lost with the failure. It is reused for the term it was
    // made from, and for no other.
    final failed = _failedDraft;
    final draft = await context.push<NewOutcomeDraft>(
      NewOutcomeScreen.location(term),
      extra: failed != null && failed.term == term ? failed.draft : null,
    );
    if (draft == null) {
      // The user backed out: nothing was written, so the row can be tapped
      // again.
      if (mounted) setState(() => _adding = false);
      return;
    }
    if (!mounted) return;
    // The ticks are read again: the user was away in the create state, and
    // an Outcome that was done, put on the Plan, or taken out of the pool
    // meanwhile does not join the Plan now.
    final selection = _selectionNow(tickedIds);
    try {
      final created =
          await ref.read(focusSessionActionsProvider).createOutcomeOnPlan(
                session.id,
                draft,
                selection.taskIds,
              );
      // The Outcome is created: the draft is spent.
      _failedDraft = null;
      if (mounted) {
        _sayNotAdded({...selection.dropped, ...created.omittedTaskIds});
        context.pop();
      }
    } catch (_) {
      // The create failed: nothing was written, and the draft is kept, so
      // the next create opens with it filled in.
      _failedDraft = (term: term, draft: draft);
      if (mounted) {
        setState(() => _adding = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't add that to today's plan.")),
        );
      }
    }
  }

  /// The Outcomes that may be ticked, by id, whatever the search and the
  /// filter say: the Next pool and the off-Next pool, each minus the Plan
  /// and the done. The pools are the unfiltered ones, so a tick the filter
  /// hides stays, and counts.
  static Map<String, Todo> _candidatesById({
    required List<Todo> nextPool,
    required List<Todo> offNextPool,
    required Set<String> planIds,
  }) =>
      {
        for (final t in [...nextPool, ...offNextPool])
          if (!planIds.contains(t.id) && t.doneAt == null) t.id: t,
      };

  /// The selection as it stands now, and the ticks that no longer stand.
  ///
  /// The pools are read again here, so a tick whose Outcome has since been
  /// done, put on the Plan, or taken out of the pool drops out of the write:
  /// what stands at the time of the write is what is written, not what stood
  /// when the screen was drawn. The unfiltered pools are read, so a tick the
  /// search or the filter hides stays, and keeps its place in the order.
  ///
  /// [intendedIds] are the ticks the write is for, in tick order. The ones
  /// that no longer stand come back as [dropped].
  ({List<String> taskIds, List<String> dropped}) _selectionNow(
    List<String> intendedIds,
  ) {
    final planIds =
        (ref.read(activeSessionTasksProvider).value ?? const <Todo>[])
            .map((t) => t.id)
            .toSet();
    final candidatesById = _candidatesById(
      nextPool: ref.read(addToPlanNextPoolProvider).value ?? const <Todo>[],
      offNextPool:
          ref.read(addToPlanOffNextPoolProvider).value ?? const <Todo>[],
      planIds: planIds,
    );
    final standing = <String>[
      for (final id in intendedIds)
        if (candidatesById[id] != null) id,
    ];
    final standingIds = standing.toSet();
    return (
      taskIds: standing,
      dropped: intendedIds.where((id) => !standingIds.contains(id)).toList(),
    );
  }

  /// Says what the Plan did not take, so a tick that did not join is not
  /// lost quietly.
  void _sayNotAdded(Set<String> notAddedIds) {
    if (notAddedIds.isEmpty) return;
    final count = notAddedIds.length;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(count == 1
            ? '1 ticked Outcome was no longer on offer and was not added.'
            : '$count ticked Outcomes were no longer on offer and were not '
                'added.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(activeSessionProvider).value;
    final plan = ref.watch(activeSessionTasksProvider).value ?? const <Todo>[];
    final planIds = plan.map((t) => t.id).toSet();
    // The same gate Daily Planning's Up Next reads, so the two answer "can I
    // do this today?" the same way.
    final timeGate = ref.watch(timeGateProvider(TimeGateMode.plannedDay));
    final nextPool =
        ref.watch(addToPlanNextPoolProvider).value ?? const <Todo>[];
    // Watched whatever the search says, so a ticked Someday or Waiting For
    // Outcome keeps its estimate after the search that found it is cleared.
    final offNextPool =
        ref.watch(addToPlanOffNextPoolProvider).value ?? const <Todo>[];
    // The pools the filter sidebar narrows: the rows on show come from
    // these, so a filter set here narrows the rows and the search results
    // alike, the off-Next group included.
    final filteredNextPool =
        ref.watch(addToPlanFilteredNextPoolProvider).value ?? const <Todo>[];
    final filteredOffNextPool =
        ref.watch(addToPlanFilteredOffNextPoolProvider).value ?? const <Todo>[];
    final searching = _query.isNotEmpty;
    // The term as the user typed it: trimmed, and with its case kept. The
    // search query is lowercased, so it cannot carry the label.
    final searchTerm = _searchController.text.trim();
    final nextRows = filteredNextPool
        .where((t) =>
            !planIds.contains(t.id) &&
            t.doneAt == null &&
            !timeGate.notOpenOutcomeIds.contains(t.id))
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
                  timeGate.notOpenOutcomeIds.contains(t.id) &&
                  _matches(t))
                (todo: t, reason: OffUpNextReason.notOpenBeforeShutdown),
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
    final candidatesById = _candidatesById(
      nextPool: nextPool,
      offNextPool: offNextPool,
      planIds: planIds,
    );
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

    /// [opensAt] is set for an Outcome whose time opens later in the day being
    /// planned: its row carries the mark Up Next's rows carry.
    Widget row(Todo t, {String? reasonLabel, DateTime? opensAt}) {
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
            if (opensAt != null) OpensLaterChip(opensAt: opensAt),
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

    /// The row that creates the Outcome the search found nothing for. It is
    /// not an Outcome, so it carries no tick: Select all ignores it.
    Widget createRow(FocusSession session) {
      return OutcomeRow(
        key: const Key('add_to_plan_create_row'),
        title: 'Create "$searchTerm"',
        priority: null,
        framed: true,
        borderColor: const Color(0xFF2563EB),
        leading: const Icon(Icons.add, color: Color(0xFF2563EB)),
        onTap: () =>
            _create(session, selectedOutcomes.map((t) => t.id).toList()),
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
                      if (nextRows.isEmpty && offNext.isEmpty && !searching)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Text('Nothing else to add.'),
                        ),
                      ...nextRows.map(
                        (t) => row(t, opensAt: timeGate.opensLaterAt[t.id]),
                      ),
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
                      // The create row comes last, so the Outcomes the user
                      // can add today come before the one they would have to
                      // create. While there is a search, it replaces the
                      // empty list rather than sitting under it.
                      if (searching) createRow(session),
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
