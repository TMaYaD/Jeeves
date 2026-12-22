library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/focus_session_planning_provider.dart';
import '../../../providers/focus_session_planning_settings_provider.dart';
import '../../../providers/place_gate_provider.dart';
import '../../../providers/time_gate_provider.dart';
import '../../../widgets/active_filter_bar.dart';
import '../../../widgets/capacity_bar.dart';
import '../../../widgets/meta_chip.dart';
import '../../../widgets/outcome_row.dart';
import '../../../widgets/outcome_peek_sheet.dart';
import '../../../widgets/select_all_checkbox.dart';
import 'estimate_note.dart';
import 'plan_habits_row.dart';

class PlanSummaryStep extends ConsumerStatefulWidget {
  const PlanSummaryStep({super.key});

  @override
  ConsumerState<PlanSummaryStep> createState() => _PlanSummaryStepState();
}

class _PlanSummaryStepState extends ConsumerState<PlanSummaryStep> {
  final Set<String> _selectedIds = {};
  final TextEditingController _searchController = TextEditingController();

  /// Trimmed, lower-cased search text. Lives in widget state: the query
  /// belongs to this visit of the step.
  String get _query => _searchController.text.trim().toLowerCase();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matchesQuery(Todo t) => t.title.toLowerCase().contains(_query);

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
    HapticFeedback.selectionClick();
  }

  void _enterSelectionMode(String id) {
    if (_selectedIds.contains(id)) return;
    setState(() => _selectedIds.add(id));
    HapticFeedback.selectionClick();
  }

  void _clearSelection() {
    setState(_selectedIds.clear);
  }

  /// Selects every row the user can see. `pendingTasks` is already the
  /// filtered list: a row the filters have hidden is not on screen, so it is
  /// not selected.
  void _selectAll(List<Todo> pendingTasks) {
    setState(() {
      _selectedIds
        ..clear()
        ..addAll(pendingTasks.map((t) => t.id));
    });
    HapticFeedback.selectionClick();
  }

  void _addSelectedToToday(List<Todo> pendingTasks) {
    final pendingIds = pendingTasks.map((t) => t.id).toSet();
    final notifier = ref.read(focusSessionPlanningProvider.notifier);
    // Filter against the live pending snapshot so a stale id (row deleted
    // between selection and commit) cannot be falsely reported as added.
    final committable = _selectedIds.intersection(pendingIds);
    // Commit in one state publish so the list rebuilds once, not N times.
    notifier.selectTasks(committable.toList());
    setState(_selectedIds.clear);
  }

  @override
  Widget build(BuildContext context) {
    final planningState = ref.watch(focusSessionPlanningProvider);
    final availableMinutes = planningState.availableMinutes;
    final asyncSelected = ref.watch(focusSessionPlanningSelectedTasksProvider);
    final asyncPending = ref.watch(nextForFocusSessionPlanningProvider);
    final asyncSkipped = ref.watch(skippedNextForFocusSessionPlanningProvider);

    // Gate the spinner on "no data yet", not "a reload is in flight". Riverpod
    // retains the previous value while a watched stream re-executes, so after
    // the initial load `hasValue` stays true and this list is never unmounted
    // again — Select, Skip, Undo, and multi-select all reorganise in place
    // instead of flashing a spinner that would reset the scroll offset (#459).
    if (!asyncSelected.hasValue ||
        !asyncPending.hasValue ||
        !asyncSkipped.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }

    final selectedTasks = _sortTasks(asyncSelected.requireValue);
    final pendingTasks = asyncPending.requireValue;
    final skippedTasks = asyncSkipped.requireValue;

    // A filter that hides a selected row takes it out of the selection, so
    // the count and the preview match what "Add to Today" commits (the
    // hidden row is not on screen, so it is not part of today's plan).
    final visibleIds = pendingTasks.map((t) => t.id).toSet();
    final selectedIds = _selectedIds.intersection(visibleIds);
    if (selectedIds.length != _selectedIds.length) {
      // The prune lands after the frame: the build must not change the
      // selection it is reading.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _selectedIds.retainAll(visibleIds));
      });
    }
    final selectionMode = selectedIds.isNotEmpty;

    // Estimate-less Outcomes are counted at the configurable default (never
    // written onto the Outcome — this fold is the only place the default lands).
    final defaultEstimate = ref.watch(
      focusSessionPlanningSettingsProvider
          .select((s) => s.defaultTimeEstimate),
    );

    // When each Outcome's time opens in the day being planned, so an Up Next
    // row can say when its window opens.
    final opensLaterAt = ref.watch(timeGateProvider(TimeGateMode.plannedDay)
        .select((t) => t.opensLaterAt));
    // The Place each Outcome is at, so an Up Next row says where it can be done.
    final placeNames = ref.watch(currentPlaceNamesProvider);

    // Split the capacity into real-estimate minutes and default-counted
    // minutes so the bar can render them as two segments. The summary total is
    // their sum, exactly as before.
    final realMinutes = selectedTasks.fold<int>(
        0, (sum, t) => sum + (t.timeEstimate ?? 0));
    final defaultMinutes = selectedTasks
        .where((t) => t.timeEstimate == null)
        .length *
        defaultEstimate;
    final totalMinutes = realMinutes + defaultMinutes;

    final previewMinutes = selectionMode
        ? pendingTasks
            .where((t) => selectedIds.contains(t.id))
            .fold<int>(0, (sum, t) => sum + (t.timeEstimate ?? defaultEstimate))
        : 0;

    final searching = _query.isNotEmpty;
    // Watched only while searching, so the default view depends on nothing new.
    final offUpNext = searching
        ? ref
            .watch(offUpNextForFocusSessionPlanningProvider)
            .where((c) => _matchesQuery(c.todo))
            .toList()
        : const <OffUpNextCandidate>[];
    final matchingPending =
        searching ? pendingTasks.where(_matchesQuery).toList() : pendingTasks;
    final matchingSkipped =
        searching ? skippedTasks.where(_matchesQuery).toList() : skippedTasks;

    return Column(
      children: [
        // --- Sticky capacity bar ---
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionLabel('Capacity'),
              const SizedBox(height: 8),
              CapacityBar(
                realMinutes: realMinutes,
                defaultMinutes: defaultMinutes,
                availableMinutes: availableMinutes,
              ),
              const SizedBox(height: 6),
              Text(
                _capacitySummary(
                    selectedTasks.length, totalMinutes, availableMinutes),
                style: TextStyle(fontSize: 13, color: Colors.grey[600]),
              ),
              // The note about the last seven days, under the capacity
              // summary. It adds its own gap, so a week that needs no note
              // leaves the block exactly as it was.
              const EstimateNote(),
            ],
          ),
        ),
        const Divider(height: 1, color: Color(0xFFF3F4F6)),

        _SearchField(
          controller: _searchController,
          enabled: !selectionMode,
          onChanged: (_) => setState(() {}),
          onClear: () => setState(_searchController.clear),
        ),

        // The active-filter strip: what narrowed the list, and a way to clear
        // it without opening the sidebar again.
        const ActiveFilterBar(),

        if (selectionMode)
          _MultiSelectActionBar(
            visibleIds: visibleIds,
            selectedIds: selectedIds,
            previewMinutes: previewMinutes,
            onClear: _clearSelection,
            onSelectAll: () => _selectAll(pendingTasks),
            // The step keeps the selection inside the visible rows, so
            // unticking them all clears the selection, which ends the mode.
            onDeselectAll: _clearSelection,
            onAddToToday: () => _addSelectedToToday(pendingTasks),
          ),

        // --- Scrollable task list ---
        Expanded(
          child: ScrollConfiguration(
            // Disable the M3 stretch (and legacy glow) overscroll indicator.
            // ClampingScrollPhysics already clamps the scroll position, but it
            // still dispatches an OverscrollNotification that would trigger the
            // StretchingOverscrollIndicator unless we opt out here.
            behavior:
                ScrollConfiguration.of(context).copyWith(overscroll: false),
            child: ListView(
              physics: const ClampingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                // Read-only; outside the capacity block and its maths.
                if (!searching) const PlanHabitsRow(),

                if (searching)
                  ..._searchResults(
                    matchingPending,
                    matchingSkipped,
                    offUpNext,
                    opensLaterAt,
                    placeNames,
                  ),

                // Today's tasks (selected)
                if (!searching && selectedTasks.isNotEmpty) ...[
                  _SectionLabel('Today\'s Plan (${selectedTasks.length})'),
                  const SizedBox(height: 8),
                  ...selectedTasks.map((t) => _planOutcomeRow(
                        todo: t,
                        isSelected: true,
                        onUndo: () => _handleUndo(t),
                        onSkip: () => _handleSkip(t),
                        onPeek: selectionMode ? null : () => _peek(t),
                      )),
                  const SizedBox(height: 16),
                ],

                // Up Next — the undecided pool
                if (!searching && pendingTasks.isNotEmpty) ...[
                  _SectionLabel('Up Next (${pendingTasks.length})'),
                  const SizedBox(height: 8),
                  ...pendingTasks.map((t) => _planOutcomeRow(
                        todo: t,
                        opensAt: opensLaterAt[t.id],
                        placeName: placeNames[t.id],
                        onSelect: () => _handleSelect(t),
                        onSkip: () => _handleSkip(t),
                        selectionMode: selectionMode,
                        isChecked: selectedIds.contains(t.id),
                        onLongPress: () => _enterSelectionMode(t.id),
                        onTapInSelectionMode: () => _toggleSelection(t.id),
                        onPeek: selectionMode ? null : () => _peek(t),
                      )),
                  const SizedBox(height: 16),
                ],

                // Skipped
                if (!searching && skippedTasks.isNotEmpty) ...[
                  _SectionLabel('Skipped (${skippedTasks.length})'),
                  const SizedBox(height: 8),
                  ...skippedTasks.map((t) => _planOutcomeRow(
                        todo: t,
                        isSkipped: true,
                        onSelect: () => _handleSelect(t),
                        onUndo: () => _handleUndo(t),
                        onPeek: selectionMode ? null : () => _peek(t),
                      )),
                ],

                if (!searching &&
                    selectedTasks.isEmpty &&
                    pendingTasks.isEmpty &&
                    skippedTasks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Nothing to plan.',
                      style: TextStyle(fontSize: 14, color: Colors.grey[400]),
                      textAlign: TextAlign.center,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// The list while a search is active: Up Next matches (then Skipped
  /// matches), then the visually separate group from outside Up Next. Rows
  /// carry Select and peek only — no long-press, so no multi-select here.
  List<Widget> _searchResults(
    List<Todo> pending,
    List<Todo> skipped,
    List<OffUpNextCandidate> offUpNext,
    Map<String, DateTime> opensLaterAt,
    Map<String, String> placeNames,
  ) {
    final upNextCount = pending.length + skipped.length;
    return [
      if (upNextCount > 0) ...[
        _SectionLabel('Up Next ($upNextCount)'),
        const SizedBox(height: 8),
        ...pending.map((t) => _planOutcomeRow(
              todo: t,
              opensAt: opensLaterAt[t.id],
              placeName: placeNames[t.id],
              onSelect: () => _handleSelect(t),
              onSkip: () => _handleSkip(t),
              onPeek: () => _peek(t),
            )),
        ...skipped.map((t) => _planOutcomeRow(
              todo: t,
              isSkipped: true,
              onSelect: () => _handleSelect(t),
              onUndo: () => _handleUndo(t),
              onPeek: () => _peek(t),
            )),
        const SizedBox(height: 16),
      ],
      if (offUpNext.isNotEmpty) ...[
        _SectionLabel('Not in Up Next (${offUpNext.length})'),
        const SizedBox(height: 8),
        ...offUpNext.map((c) => _planOutcomeRow(
              todo: c.todo,
              offUpNextReason: c.reason,
              onSelect: () => _handleSelect(c.todo),
              onPeek: () => _peek(c.todo),
            )),
      ],
      if (upNextCount == 0 && offUpNext.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Text(
            'No matches.',
            style: TextStyle(fontSize: 14, color: Colors.grey[400]),
            textAlign: TextAlign.center,
          ),
        ),
    ];
  }

  void _handleSelect(Todo todo) {
    ref.read(focusSessionPlanningProvider.notifier).selectTask(todo.id);
  }

  /// Opens the peek editor for [todo], then reconciles the draft.
  ///
  /// The peek editor can move a **Follow-up** date in place, and that takes
  /// the Outcome off Next: an automatic default the pre-selection added no
  /// longer holds, so it leaves the draft (CONTEXT.md § Next). The edit
  /// writes through the task detail notifier, so nothing else would notice.
  Future<void> _peek(Todo todo) async {
    await OutcomePeekSheet.show(context, todo);
    if (!mounted) return;
    await ref
        .read(focusSessionPlanningProvider.notifier)
        .reconcileRolloverSelections();
  }

  void _handleSkip(Todo todo) {
    ref.read(focusSessionPlanningProvider.notifier).skipTask(todo.id);
  }

  void _handleUndo(Todo todo) {
    ref.read(focusSessionPlanningProvider.notifier).undoTaskReview(todo.id);
  }

  List<Todo> _sortTasks(List<Todo> tasks) {
    final withDue = tasks.where((t) => t.dueDate != null).toList()
      ..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
    final noDue = tasks.where((t) => t.dueDate == null).toList();
    return [...withDue, ...noDue];
  }

  String _capacitySummary(int count, int totalMinutes, int availableMinutes) {
    final planned = formatMinutesLabel(totalMinutes);
    final available = formatMinutesLabel(availableMinutes);
    return '$count task${count == 1 ? '' : 's'} · $planned planned of $available available';
  }
}

// ---------------------------------------------------------------------------
// Widgets
// ---------------------------------------------------------------------------

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label.toUpperCase(),
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.2,
        color: Color(0xFF9CA3AF),
      ),
    );
  }
}

/// Contextual bar shown above the Up Next list while multi-select is
/// active. Sits inside the step (not the screen-level app bar, which is owned
/// by [FocusSessionPlanningScreen] and renders step progress).
class _MultiSelectActionBar extends StatelessWidget {
  const _MultiSelectActionBar({
    required this.visibleIds,
    required this.selectedIds,
    required this.previewMinutes,
    required this.onClear,
    required this.onSelectAll,
    required this.onDeselectAll,
    required this.onAddToToday,
  });

  /// The ids of the Up Next rows on show: what Select all acts on.
  final Set<String> visibleIds;

  /// The ids of the ticked rows.
  final Set<String> selectedIds;

  final int previewMinutes;
  final VoidCallback onClear;
  final VoidCallback onSelectAll;
  final VoidCallback onDeselectAll;
  final VoidCallback onAddToToday;

  @override
  Widget build(BuildContext context) {
    final selectedCount = selectedIds.length;
    return Semantics(
      label: '$selectedCount task${selectedCount == 1 ? '' : 's'} selected',
      container: true,
      child: Material(
        color: const Color(0xFFEFF6FF),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          // Two lines: the count and the Select all box on the first, the
          // commit button on the second. The tri-state box brings its own
          // 48dp hit target and its label, so one row would squeeze the
          // count to nothing on a narrow phone.
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: double.infinity,
                child: Row(
                  children: [
                    Tooltip(
                      message: 'Clear selection',
                      child: IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        color: const Color(0xFF374151),
                        onPressed: onClear,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$selectedCount selected',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1A1A2E),
                            ),
                          ),
                          if (previewMinutes > 0)
                            Text(
                              '+${formatMinutesLabel(previewMinutes)} planned',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey[600],
                              ),
                            ),
                        ],
                      ),
                    ),
                    SelectAllCheckbox(
                      key: const Key('plan_summary_select_all'),
                      visibleIds: visibleIds,
                      selectedIds: selectedIds,
                      onSelectAll: onSelectAll,
                      onDeselectAll: onDeselectAll,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: Tooltip(
                  message:
                      'Add $selectedCount task${selectedCount == 1 ? '' : 's'} to today\'s plan',
                  child: FilledButton(
                    onPressed: onAddToToday,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF2563EB),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      minimumSize: Size.zero,
                    ),
                    child: const Text('Add to Today'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Card representing a task in the plan-summary review list.
///
/// Two buttons are always shown in fixed positions so the layout never shifts:
/// - **Left slot** — the "select" action or its undo:
///   - pending & skipped → Select (check icon)
///   - selected → Undo (un-select)
/// - **Right slot** — the "skip" action or its undo:
///   - pending & selected → Skip (minus icon)
///   - skipped → Undo (un-skip)
///
/// This means "only the button that was pressed changes to Undo".
///
/// When [selectionMode] is true, the trailing icon slot is hidden and a
/// leading checkbox is shown instead; the whole card responds to taps via
/// [onTapInSelectionMode]. [onLongPress] is the entry point into selection
/// mode and is only meaningful on Up Next rows.
///
/// [onPeek] — a plain tap outside selection mode opens the editable Outcome
/// peek sheet. Callers pass `null` while multi-select is active so the card
/// carries no gesture params in-mode: on Today's Plan / Skipped rows that
/// leaves the row without a gesture handler (tap inert, rendering and
/// the trailing action buttons untouched); Pending rows keep their in-mode
/// checkbox-toggle wiring. This is why the peek is gated at the call site
/// rather than by threading [selectionMode] here — [selectionMode] stays purely
/// a Pending-card rendering flag.
///
/// [opensAt] — the instant the Outcome's time opens in the day being planned,
/// when that is later than now. The row then says when its window opens, so a
/// reader knows it cannot be done yet. Only Up Next rows carry it.
///
/// [placeName] — the Place of the Outcome's current Action, when it has one.
/// Only Up Next rows carry it.
Widget _planOutcomeRow({
  required Todo todo,
  bool isSelected = false,
  bool isSkipped = false,
  VoidCallback? onSelect,
  VoidCallback? onSkip,
  VoidCallback? onUndo,
  bool selectionMode = false,
  bool isChecked = false,
  VoidCallback? onLongPress,
  VoidCallback? onTapInSelectionMode,
  VoidCallback? onPeek,
  OffUpNextReason? offUpNextReason,
  DateTime? opensAt,
  String? placeName,
}) {
  return OutcomeRow(
    title: todo.title,
    priority: todo.priority,
    framed: true,
    muted: isSkipped,
    backgroundColor: isSkipped || offUpNextReason != null
        ? const Color(0xFFF9FAFB)
        : Colors.white,
    borderColor: isSkipped ? const Color(0xFFF3F4F6) : const Color(0xFFE5E7EB),
    onTap: selectionMode ? onTapInSelectionMode : onPeek,
    onLongPress: onLongPress,
    leading: selectionMode
        ? Tooltip(
            message: 'Select',
            child: Checkbox(
              value: isChecked,
              onChanged: onTapInSelectionMode == null
                  ? null
                  : (_) => onTapInSelectionMode(),
              visualDensity: VisualDensity.compact,
            ),
          )
        : null,
    meta: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (opensAt != null)
          MetaChip(
            icon: Icons.schedule,
            label: 'from ${_formatClockTime(opensAt)}',
            color: const Color(0xFF6B7280),
          ),
        if (offUpNextReason != null)
          MetaChip(
            icon: Icons.inbox_outlined,
            label: offUpNextReason.label,
            color: const Color(0xFF6B7280),
          ),
        OutcomeMetaLine(
          muted: isSkipped,
          energyLevel: todo.energyLevel,
          timeEstimateMinutes: todo.timeEstimate,
          placeName: placeName,
        ),
      ],
    ),
    trailing: selectionMode
        ? const SizedBox.shrink()
        : SizedBox(
            width: 80,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                // Left slot: Select (pending/skipped) or Undo-of-select (planned)
                if (isSelected && onUndo != null)
                  _IconBtn(
                    icon: Icons.undo,
                    color: const Color(0xFF6B7280),
                    tooltip: 'Remove from today',
                    onTap: onUndo,
                  )
                else if (!isSelected && onSelect != null)
                  _IconBtn(
                    icon: Icons.check_circle_outline,
                    color: const Color(0xFF16A34A),
                    tooltip: 'Select for today',
                    onTap: onSelect,
                  ),
                // Right slot: Skip (pending/planned) or Undo-of-skip (skipped)
                if (isSkipped && onUndo != null)
                  _IconBtn(
                    icon: Icons.undo,
                    color: const Color(0xFF6B7280),
                    tooltip: 'Un-skip',
                    onTap: onUndo,
                  )
                else if (!isSkipped && onSkip != null)
                  _IconBtn(
                    icon: Icons.remove_circle_outline,
                    color: const Color(0xFF6B7280),
                    tooltip: 'Skip for today',
                    onTap: onSkip,
                  ),
              ],
            ),
          ),
  );
}

/// The clock of an instant on the wall, zero-padded and 24-hour: `09:05`.
///
/// The instant already carries the clock to show: the phone's for an Action's
/// own time, and the Place's for a Place's hours. Converting it to the local
/// clock would move a Place's opening time to another hour.
String _formatClockTime(DateTime time) {
  final hour = time.hour.toString().padLeft(2, '0');
  final minute = time.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.enabled,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: TextField(
        controller: controller,
        enabled: enabled,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Search tasks',
          prefixIcon: const Icon(Icons.search, size: 20),
          suffixIcon: controller.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear, size: 20),
                  tooltip: 'Clear search',
                  onPressed: enabled ? onClear : null,
                ),
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }
}

class _IconBtn extends StatelessWidget {
  const _IconBtn({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // Use InkWell + Padding instead of IconButton to avoid M3's 48px minimum
    // touch-target enforcement, which caused overflow in the fixed-width button
    // slot (2 × 48px = 96px > 80px SizedBox).
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, color: color, size: 22),
        ),
      ),
    );
  }
}
