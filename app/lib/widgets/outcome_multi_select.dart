import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../database/daos/tag_dao.dart' show sublistTagType;
import '../database/daos/todo_dao.dart'
    show
        FollowUpDateNotApplicableException,
        StaleFollowUpActionException,
        StaleFollowUpDateException,
        StalePersonSelectionException,
        UnmentionedTimeWindowException;
import '../database/gtd_database.dart';
import '../models/routing_kind.dart';
import '../models/shown_follow_up.dart';
import '../models/sublist_choice.dart';
import '../models/time_context.dart';
import '../providers/auth_provider.dart';
import '../providers/database_provider.dart';
import '../providers/projects_provider.dart';
import '../providers/task_detail_provider.dart';
import 'filing_report.dart';
import 'outcome_attribute_editors.dart';
import 'outcome_row.dart';
import 'person_tag_picker.dart' show PersonPickerResult;
import 'folder_picker.dart';
import 'project_batch_change.dart';
import 'project_messages.dart';
import 'project_picker_sheet.dart';
import 'routing_destination_style.dart';
import 'select_all_checkbox.dart';
import 'sublist_chooser_sheet.dart';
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
/// Deselect all checkbox, and the bulk actions (Folder, Project, Labels,
/// Status).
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

  /// Actions of the screen's own, after the bulk ones. Most screens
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
              // Wrap, not Row: the actions flow onto a second line rather
              // than overflow on a narrow phone.
              Wrap(
                alignment: WrapAlignment.spaceEvenly,
                children: [
                  FolderPickerWidget(
                    currentTag: null,
                    onClear: () {},
                    onAssign: (tag) => unawaited(fileAndReport(
                      messenger: messenger,
                      destinationNoun: 'Folder',
                      write: () async => (await database.tagDao
                              .setFolderForOutcomes(
                                  selectedIds, tag.id, userId))
                          .outcome,
                    )),
                    customChild: const _BarButton(
                        icon: Icons.folder_outlined, label: 'Folder'),
                  ),
                  ProjectBulkAction(
                      selectedIds: selectedIds, onChanged: onClear),
                  InkWell(
                    borderRadius: BorderRadius.circular(2),
                    onTap: () => _showLabelsSheet(context, selectedIds),
                    child: const _BarButton(
                        icon: Icons.sell_outlined, label: 'Labels'),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(2),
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

/// The bulk action that puts the selected Outcomes in one Project, or takes
/// them out of theirs.
class ProjectBulkAction extends ConsumerStatefulWidget {
  const ProjectBulkAction({
    super.key,
    required this.selectedIds,
    required this.onChanged,
  });

  final Set<String> selectedIds;

  /// Called once a change is written: the selection has done its work.
  final VoidCallback onChanged;

  @override
  ConsumerState<ProjectBulkAction> createState() => _ProjectBulkActionState();
}

class _ProjectBulkActionState extends ConsumerState<ProjectBulkAction> {
  /// A tap is still reading the selection; another would open a second sheet.
  bool _reading = false;

  @override
  Widget build(BuildContext context) {
    return SelectionBarAction(
      icon: Icons.account_tree_outlined,
      label: 'Project',
      onTap: () => unawaited(_pick()),
    );
  }

  /// Opens the sheet for the selection and makes the change chosen in it.
  ///
  /// Everything is read before the first `await`: sync can drop the last
  /// selected Outcome, and the bar with it, while the sheet is open.
  Future<void> _pick() {
    final actions = ref.read(projectActionsProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final router = GoRouter.maybeOf(context);
    final box = context.findRenderObject()! as RenderBox;
    final buttonRect = box.localToGlobal(Offset.zero) & box.size;
    final ids = widget.selectedIds.toList();
    final onChanged = widget.onChanged;

    Future<void> pick() async {
      if (_reading) return;
      _reading = true;
      final List<ChosenOutcome> chosen;
      try {
        chosen = await actions.outcomesForPlacement(ids);
      } catch (error, stackTrace) {
        debugPrint('Reading the selection failed: $error\n$stackTrace');
        sayProjectNotSaved(messenger, () => unawaited(pick()));
        return;
      } finally {
        _reading = false;
      }
      // Every one of them has closed or gone: there is nothing to place.
      if (chosen.isEmpty || !navigator.mounted) return;
      final choice = await showProjectPickerSheet(
        navigator.context,
        chosen: chosen,
        lineRect: buttonRect,
      );
      if (choice == null) return;
      await ProjectBatchChange(
        actions: actions,
        messenger: messenger,
        outcomeIds: ids,
        onChanged: onChanged,
        onChooseAgain: () => unawaited(pick()),
        onOpen: router == null
            ? null
            : (projectId) => unawaited(router.push('/projects/$projectId')),
      ).apply(choice);
    }

    return pick();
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
    return FolderPickerWidget(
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
      borderRadius: BorderRadius.circular(2),
      onTap: onTap,
      child: _BarButton(icon: icon, label: label),
    );
  }
}

/// One action of the bar: its glyph, with its word under it. The bar's [Wrap]
/// moves a whole action to a second line, so a word is never cut.
class _BarButton extends StatelessWidget {
  const _BarButton({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 48, minHeight: 52),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: const Color(0xFF2563EB)),
            const SizedBox(height: 2),
            Text(label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF2563EB))),
          ],
        ),
      ),
    );
  }
}

/// Opens the Labels sheet for the selected Outcomes: the same sheet one
/// Outcome opens, straight onto the searchable tag cloud.
void _showLabelsSheet(BuildContext context, Set<String> ids) {
  showLabelEditorSheet(
    context,
    cloudOnly: true,
    watchAssignedTags: (ref) => _labelsOnEvery(ref, ids),
    // The sheet's own ref, not the selection bar's: sync can drop the last
    // selected Outcome (unmounting the bar) while the sheet is open.
    onAssign: (ref, tag) => ref
        .read(databaseProvider)
        .tagDao
        .assignTagToOutcomes(ids, tag.id, ref.read(currentUserIdProvider))
        .ignore(),
    onRemove: (ref, tag) => ref
        .read(databaseProvider)
        .tagDao
        .removeTagFromOutcomes(ids, tag.id)
        .ignore(),
  );
}

/// The Labels every selected Outcome that is still open carries. A Tag shows
/// ticked only when **every** such Outcome carries it; one tap on an unticked
/// Tag applies it to all.
List<Tag> _labelsOnEvery(WidgetRef ref, Set<String> ids) {
  Set<String>? common;
  final byId = <String, Tag>{};
  for (final id in ids) {
    // Deleted, completed or trashed while the sheet is open: the add and the
    // remove both leave it alone, so it has no say in what the rest carry.
    // A row still loading counts as open.
    final isNoLongerOpen =
        ref.watch(taskDetailTodoProvider(id).select((todo) {
      if (!todo.hasValue) return false;
      final outcome = todo.value;
      return outcome == null ||
          outcome.doneAt != null ||
          outcome.intent == 'trash';
    }));
    if (isNoLongerOpen) continue;
    final tags = ref.watch(taskTagsProvider(id)).asData?.value ?? const <Tag>[];
    final contextTags = tags.where((t) => t.type == 'context');
    for (final t in contextTags) {
      byId[t.id] = t;
    }
    final idsHere = {for (final t in contextTags) t.id};
    common = common == null ? idsHere : common.intersection(idsHere);
  }
  return [for (final id in common ?? <String>{}) byId[id]!];
}

/// Shown when a bulk status change fails to save: the routing bar's words for
/// a write that did not land.
const _kWriteFailedMessage = 'Operation failed. Please try again.';

Future<void> _showStatusSheet(BuildContext context, GtdDatabase database,
    String userId, Set<String> ids, VoidCallback onDone) async {
  final choice = await showModalBottomSheet<RoutingKind>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final kind in const [
            RoutingKind.nextAction,
            RoutingKind.waitingFor,
            RoutingKind.maybe,
            RoutingKind.done,
            RoutingKind.trash,
          ])
            ListTile(
              leading: Icon(kind.destinationStyle.icon,
                  color: kind.destinationStyle.color),
              title: Text(kind.destinationStyle.label),
              onTap: () => Navigator.of(ctx).pop(kind),
            ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  PersonPickerResult? picked;
  Map<String, ShownFollowUp?>? shownFollowUps;
  if (choice == RoutingKind.waitingFor) {
    try {
      shownFollowUps = await database.todoDao.followUpsShownFor(ids);
    } catch (e) {
      debugPrint('Failed to read follow-up dates: $e');
      messenger?.showSnackBar(const SnackBar(
          content: Text('Operation failed. Please try again.')));
      return;
    }
    if (!context.mounted) return;
    // "No date" counts as a value: a date only part of the selection has is
    // not one they share.
    final shownDays = {
      for (final shown in shownFollowUps.values)
        shown == null ? null : TimeContext.dateKey(shown.date),
    };
    final datesDiffer = shownDays.length > 1;
    // The one Waiting For picker: a Person is required, and the follow-up
    // date is on offer.
    final Map<String, TimeWindow> timeWindows;
    try {
      timeWindows = await database.actionDao.currentTimeWindowsOf(ids);
    } catch (e) {
      debugPrint('Bulk Waiting For: reading time windows failed: $e');
      messenger?.showSnackBar(const SnackBar(
          content: Text('Operation failed. Please try again.')));
      return;
    }
    if (!context.mounted) return;
    picked = await showWaitingForPicker(
      context,
      currentFollowUpDate: datesDiffer
          ? null
          : shownFollowUps.values.nonNulls.firstOrNull?.date,
      followUpDatesDiffer: datesDiffer,
      currentTimeWindows: timeWindows,
      outcomeCount: ids.length,
    );
    if (picked == null) return; // cancelled: nothing is written
    if (!context.mounted) return;
  }
  SublistChoice? sublist;
  if (choice == RoutingKind.maybe) {
    // Nothing is preselected: the Outcomes may sit in different Sublists.
    final answer = await askSublistForSomeday(
      context,
      database: database,
      userId: userId,
      messenger: messenger,
      markCurrent: false,
    );
    if (answer == null) return; // nothing is written; the selection stays
    sublist = answer.sublist;
  }
  final dao = database.todoDao;
  const staleFollowUp = SnackBar(
      content: Text('A follow-up date changed. Nothing was saved. '
          'Choose again.'));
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
      sublist: sublist,
      followUp: picked?.followUp,
      shownFollowUps: shownFollowUps,
      userId: userId,
    );
  } on StalePersonSelectionException {
    // Nothing was written; keep the selection so the user can choose again.
    messenger?.showSnackBar(const SnackBar(
        content: Text('That Person no longer exists. Choose again.')));
    return;
  } on UnmentionedTimeWindowException {
    // Nothing was written; keep the selection so the user can choose again.
    messenger?.showSnackBar(const SnackBar(
        content: Text('A time window changed on a selected Outcome. Nothing '
            'was changed. Choose again.')));
    return;
  } on StaleFollowUpActionException {
    // Nothing was written; keep the selection so the user can choose again.
    messenger?.showSnackBar(staleFollowUp);
    return;
  } on StaleFollowUpDateException {
    messenger?.showSnackBar(staleFollowUp);
    return;
  } on FollowUpDateNotApplicableException {
    // Nothing was written; keep the selection so the user can choose again.
    messenger?.showSnackBar(const SnackBar(
        content: Text('An Outcome has no Action and no title, so the follow-up '
            'date cannot be saved. Nothing was changed.')));
    return;
  } catch (error, stackTrace) {
    // The batch is one transaction, so nothing was written; keep the
    // selection so the user can choose again.
    debugPrint('Bulk status change failed: $error\n$stackTrace');
    messenger?.showSnackBar(
        const SnackBar(content: Text(_kWriteFailedMessage)));
    return;
  }
  onDone();
}
