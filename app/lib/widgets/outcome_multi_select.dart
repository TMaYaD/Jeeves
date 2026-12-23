import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/tag_dao.dart' show sublistTagType;
import '../database/daos/todo_dao.dart'
    show FollowUpDateNotApplicableException, StalePersonSelectionException;
import '../database/gtd_database.dart';
import '../models/routing_kind.dart';
import '../providers/auth_provider.dart';
import '../providers/database_provider.dart';
import '../providers/task_detail_provider.dart';
import 'context_tag_picker.dart';
import 'filing_report.dart';
import 'outcome_row.dart';
import 'person_tag_picker.dart' show PersonPickerResult;
import 'project_picker.dart';
import 'select_all_checkbox.dart';
import 'waiting_for_picker.dart';

/// An [OutcomeRow] that follows the list multi-select convention: out of
/// selection mode a tap opens the Outcome and a long-press enters the mode with
/// this Outcome selected (a null [onEnterSelection] disables that); in the mode the row shows a leading checkbox, hides
/// its chevron and a tap toggles it.
///
/// [secondary] is the line under the title, for a surface that has something
/// to say about the row.
///
/// [enabled] is false for a row the user may not tick — an Outcome that is
/// already in the target of a bulk add, say. The checkbox then shows as
/// ticked and disabled, and the row does not toggle.
Widget selectableOutcomeRow({
  Key? key,
  required Todo todo,
  required bool selectionActive,
  required bool selected,
  required VoidCallback onOpen,
  required VoidCallback onToggle,
  required VoidCallback? onEnterSelection,
  String? placeName,
  Widget? secondary,
  bool enabled = true,
}) {
  return OutcomeRow(
    key: key,
    title: todo.title,
    priority: todo.priority,
    secondary: secondary,
    energyLevel: todo.energyLevel,
    timeEstimateMinutes: todo.timeEstimate,
    dueDate: todo.dueDate,
    placeName: placeName,
    leading: selectionActive
        ? Checkbox(value: selected, onChanged: enabled ? (_) => onToggle() : null)
        : null,
    trailing: selectionActive ? const SizedBox.shrink() : null,
    onTap: selectionActive ? (enabled ? onToggle : null) : onOpen,
    onLongPress: selectionActive ? null : onEnterSelection,
  );
}

/// Bar above a list while Outcomes are selected: count, the Select all /
/// Deselect all checkbox, and the three bulk actions (Project, Tags, Status).
/// Each action is one DAO call that writes in a single transaction and skips
/// any Outcome deleted meanwhile.
class OutcomeSelectionBar extends ConsumerWidget {
  const OutcomeSelectionBar({
    super.key,
    required this.selectedIds,
    required this.allIds,
    required this.onClear,
    required this.onSelectAll,
    this.extraActions = const [],
  });

  final Set<String> selectedIds;

  /// The ids of the rows the list shows. The screen keeps [selectedIds] inside
  /// them.
  final Set<String> allIds;
  final VoidCallback onClear;
  final VoidCallback onSelectAll;

  /// Actions of the screen's own, after the three bulk ones. Most screens
  /// have none.
  final List<Widget> extraActions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = selectedIds.length;
    // Resolved while this bar is alive: the pickers below finish later, and
    // sync can drop the last selected Outcome (unmounting the bar) meanwhile.
    final database = ref.read(databaseProvider);
    final userId = ref.read(currentUserIdProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    return Semantics(
      label: '$count selected',
      container: true,
      child: Material(
        color: const Color(0xFFEFF6FF),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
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
                  SelectAllCheckbox(
                    key: const Key('selection_bar_select_all'),
                    visibleIds: allIds,
                    selectedIds: selectedIds,
                    onSelectAll: onSelectAll,
                    // The screen keeps the selection inside the listed rows, so
                    // unticking every listed row is clearing the selection,
                    // which ends the mode.
                    onDeselectAll: onClear,
                  ),
                ],
              ),
              // Wrap, not Row: the three actions flow onto a second line rather
              // than overflow on a narrow phone.
              Wrap(
                alignment: WrapAlignment.spaceEvenly,
                children: [
                  ProjectPickerWidget(
                    currentTag: null,
                    onClear: () {},
                    onAssign: (tag) => unawaited(fileAndReport(
                      messenger: messenger,
                      destinationNoun: 'Folder',
                      write: () async => (await database.tagDao
                              .setProjectForOutcomes(
                                  selectedIds, tag.id, userId))
                          .outcome,
                    )),
                    customChild: const _BarButton(
                        icon: Icons.folder_outlined, label: 'Folder'),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _showTagsSheet(context, selectedIds),
                    child: const _BarButton(
                        icon: Icons.sell_outlined, label: 'Labels'),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _showStatusSheet(
                        context, database, userId, selectedIds, onClear),
                    child: const _BarButton(
                        icon: Icons.flag_outlined, label: 'Status'),
                  ),
                  ...extraActions,
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The bulk action that files the selected Outcomes under a Sublist.
///
/// Only the lists where a Sublist means something offer it: Someday/Maybe and
/// the Sublist lists. The chooser clears back to the default list, so the way
/// back is on offer whatever the selected Outcomes hold between them.
///
/// Filing is Organising, not clarifying: it stamps no clarification time.
class SublistBulkAction extends ConsumerWidget {
  const SublistBulkAction({super.key, required this.selectedIds});

  /// The Outcomes the action files.
  final Set<String> selectedIds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final database = ref.read(databaseProvider);
    final userId = ref.read(currentUserIdProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    return ProjectPickerWidget(
      tagType: sublistTagType,
      // The Outcomes may sit in different Sublists, so no one of them is
      // "current"; the chooser offers the way back regardless.
      currentTag: null,
      showClearRow: true,
      onAssign: (tag) => unawaited(fileAndReport(
        messenger: messenger,
        destinationNoun: 'Sublist',
        write: () async => (await database.tagDao
                .setSublistForOutcomes(selectedIds, tag.id, userId))
            .outcome,
      )),
      onClear: () => unawaited(fileAndReport(
        messenger: messenger,
        destinationNoun: 'Sublist',
        write: () async => (await database.tagDao
                .setSublistForOutcomes(selectedIds, null, userId))
            .outcome,
      )),
      customChild: const _BarButton(
          icon: Icons.bookmark_outlined, label: 'Sublist'),
    );
  }
}

/// An action of a screen's own on the selection bar, drawn like the bulk ones.
class SelectionBarAction extends StatelessWidget {
  const SelectionBarAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: _BarButton(icon: icon, label: label),
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: const Color(0xFF2563EB)),
          const SizedBox(width: 4),
          Text(label,
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF2563EB))),
        ],
      ),
    );
  }
}

Future<void> _showTagsSheet(BuildContext context, Set<String> ids) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
          left: 24,
          right: 24,
          top: 24),
      child: _BulkTagsSheet(ids: ids),
    ),
  );
}

/// Hosts the context-tag picker. A Tag shows ticked only when **every**
/// selected Outcome carries it; one tap on an unticked Tag applies it to all.
class _BulkTagsSheet extends ConsumerWidget {
  const _BulkTagsSheet({required this.ids});
  final Set<String> ids;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Set<String>? common;
    final byId = <String, Tag>{};
    for (final id in ids) {
      final tags = ref.watch(taskTagsProvider(id)).asData?.value ?? const <Tag>[];
      final contextTags = tags.where((t) => t.type == 'context');
      for (final t in contextTags) {
        byId[t.id] = t;
      }
      final idsHere = {for (final t in contextTags) t.id};
      common = common == null ? idsHere : common.intersection(idsHere);
    }
    final assigned = [for (final id in common ?? <String>{}) byId[id]!];
    final tagDao = ref.read(databaseProvider).tagDao;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Labels for ${ids.length} selected',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 16),
        ContextTagPickerWidget(
          assignedTags: assigned,
          onAssign: (tag) => tagDao
              .assignTagToOutcomes(ids, tag.id, ref.read(currentUserIdProvider))
              .ignore(),
          onRemove: (tag) => tagDao.removeTagFromOutcomes(ids, tag.id).ignore(),
        ),
      ],
    );
  }
}

Future<void> _showStatusSheet(BuildContext context, GtdDatabase database,
    String? userId, Set<String> ids, VoidCallback onDone) async {
  final choice = await showModalBottomSheet<RoutingKind>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (kind, label, icon) in const [
            (RoutingKind.nextAction, 'Next', Icons.play_arrow_outlined),
            (RoutingKind.waitingFor, 'Waiting For', Icons.people_outline),
            (RoutingKind.maybe, 'Someday/Maybe', Icons.cloud_outlined),
            (RoutingKind.done, 'Done', Icons.check_circle_outline),
            (RoutingKind.trash, 'Trash', Icons.delete_outline),
          ])
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              onTap: () => Navigator.of(ctx).pop(kind),
            ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  PersonPickerResult? picked;
  if (choice == RoutingKind.waitingFor) {
    // The one Waiting For picker: a Person is required, and the follow-up
    // date is on offer.
    picked = await showWaitingForPicker(context);
    if (picked == null) return; // cancelled: nothing is written
    if (!context.mounted) return;
  }
  final dao = database.todoDao;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await dao.applyRoutingToOutcomes(
      ids,
      to: choice,
      // Next clears PersonBlockers and Waiting For replaces them, so the status
      // pill reads the chosen status afterwards; the other routes keep them.
      personTagIds: switch (choice) {
        RoutingKind.nextAction => const <String>{},
        RoutingKind.waitingFor => picked!.people,
        _ => null,
      },
      followUp: picked?.followUp,
      userId: userId,
    );
  } on StalePersonSelectionException {
    // Nothing was written; keep the selection so the user can choose again.
    messenger?.showSnackBar(const SnackBar(
        content: Text('That Person no longer exists. Choose again.')));
    return;
  } on FollowUpDateNotApplicableException {
    // Nothing was written; keep the selection so the user can choose again.
    messenger?.showSnackBar(const SnackBar(
        content: Text('An Outcome has no Action and no title, so the follow-up '
            'date cannot be saved. Nothing was changed.')));
    return;
  }
  onDone();
}
