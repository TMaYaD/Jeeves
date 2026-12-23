import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../models/routing_kind.dart';
import '../models/shown_follow_up.dart';
import '../providers/database_provider.dart';
import '../providers/task_detail_provider.dart';
import 'routing_destination_style.dart';
import 'waiting_for_picker.dart';

/// Tappable status pill for the task detail header.
///
/// Derives a human-readable label from the todo's state and person-tags, and
/// opens a status-menu sheet on tap that lets the user change the intent or
/// manage Waiting For assignments.
class TaskStatusRow extends ConsumerWidget {
  const TaskStatusRow({
    super.key,
    required this.todo,
    required this.tags,
  });

  final Todo todo;
  final List<Tag> tags;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final personTags = tags.where((t) => t.type == 'person').toList();
    final label = _label(personTags);
    final color = _dotColor(personTags);

    return GestureDetector(
      onTap: () => _showStatusMenu(context, ref, personTags),
      child: Container(
        key: const Key('status_pill'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFF3F4F6),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 6,
              height: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF4B5563),
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Trash is checked before Completion: a completed-then-trashed Outcome
  // surfaces in Trash only — the discard stance wins over the historical
  // Completion fact (CONTEXT.md § Done / Trash).
  String _label(List<Tag> personTags) {
    if (todo.intent == 'trash') return 'Trashed';
    if (todo.doneAt != null) return 'Done';
    if (todo.intent == 'maybe') return 'Someday';
    if (personTags.isNotEmpty) {
      final names = personTags.map((t) => t.name).join(' & ');
      return 'Waiting For $names';
    }
    return 'Next';
  }

  Color _dotColor(List<Tag> personTags) {
    // The dot carries the destination's colour — the same colour the routing
    // bar and the bulk sheet draw that destination with.
    final kind = todo.intent == 'trash'
        ? RoutingKind.trash
        : todo.doneAt != null
            ? RoutingKind.done
            : todo.intent == 'maybe'
                ? RoutingKind.maybe
                : personTags.isNotEmpty
                    ? RoutingKind.waitingFor
                    : RoutingKind.nextAction;
    return kind.destinationStyle.color;
  }

  Future<void> _showStatusMenu(
      BuildContext context, WidgetRef ref, List<Tag> personTags) async {
    // Read before the first await: the notifier holds its own database and
    // user id, so it stays usable once the sheet has closed.
    final db = ref.read(databaseProvider);
    final notifier = ref.read(taskDetailNotifierProvider(todo.id));
    final choice = await showModalBottomSheet<_StatusChoice>(
      context: context,
      backgroundColor: Colors.white,
      builder: (ctx) => _StatusMenuSheet(
        todo: todo,
        personTags: personTags,
      ),
    );
    if (choice != _StatusChoice.waitingFor) return;
    // The sheet is gone; the row's own context is what opens the picker.
    if (!context.mounted) return;
    // One guard over the read, the picker and the write. The picker closes
    // before the route is written, and the read happens before it opens, so
    // nothing on screen is left to report a failure in either: an uncaught
    // error would lose the chosen Person and date — or stop the route before
    // the user was asked — without a word. Say the operation did not land, as
    // the routing bar does; the Outcome is left as it was, so the user can
    // choose again.
    try {
      final currentAction = await db.actionDao.getCurrentAction(todo.id);
      if (!context.mounted) return;
      final shownDate = followUpDateOf(currentAction);
      final picked = await showWaitingForPicker(
        context,
        currentPeople: personTags,
        currentFollowUpDate: shownDate,
      );
      if (picked == null) return;
      // The picker showed the date this Action carried when it opened, so a
      // removal is bound to both: neither another Action becoming current
      // meanwhile nor a newer date on this one may be cleared by a × the user
      // never saw on it. An Action with no date offers no × to press.
      await notifier.routeToWaitingFor(picked.people,
          followUp: picked.followUp,
          shownFollowUp: currentAction == null || shownDate == null
              ? null
              : ShownFollowUp(actionId: currentAction.id, date: shownDate));
    } catch (e) {
      debugPrint('TaskStatusRow: routing to Waiting For failed: $e');
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text(_kWriteFailedMessage)),
      );
    }
  }
}

/// Shown when the Waiting For route fails to save. The routing bar's words for
/// a write that did not land, so every Waiting For route reports a failure the
/// same way.
const _kWriteFailedMessage = 'Operation failed. Please try again.';

/// What the status sheet hands back to the row that opened it.
///
/// Only Waiting For needs the row to act: the sheet closes first, and the
/// row then asks who the Outcome waits on. Every other tile writes inside the
/// sheet and closes with nothing.
enum _StatusChoice { waitingFor }

class _StatusMenuSheet extends ConsumerWidget {
  const _StatusMenuSheet({
    required this.todo,
    required this.personTags,
  });

  final Todo todo;
  final List<Tag> personTags;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(taskDetailNotifierProvider(todo.id));
    final isDone = todo.doneAt != null;
    final isTrashed = todo.intent == 'trash';
    final isMaybe = todo.intent == 'maybe';
    final isWaiting = personTags.isNotEmpty;

    // Every destination tile reads the one routing-destination table, so the
    // status menu names and draws a destination exactly as the routing bar
    // and the bulk status sheet do.
    final next = RoutingKind.nextAction.destinationStyle;
    final waitingFor = RoutingKind.waitingFor.destinationStyle;
    final someday = RoutingKind.maybe.destinationStyle;
    final done = RoutingKind.done.destinationStyle;
    final trash = RoutingKind.trash.destinationStyle;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Text(
                'Set Status',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            const Divider(color: Color(0xFFF3F4F6)),
            // Next — only shown when currently waiting
            if (isWaiting)
              ListTile(
                leading: Icon(next.icon, color: next.color),
                title: Text(next.label),
                onTap: () async {
                  Navigator.pop(context);
                  await notifier.clearAllPersonTags();
                },
              ),
            // Next — only shown when currently in Someday/Maybe
            if (isMaybe)
              ListTile(
                leading: Icon(next.icon, color: next.color),
                title: Text(next.label),
                onTap: () async {
                  Navigator.pop(context);
                  await notifier.routeTo(RoutingKind.nextAction);
                },
              ),
            // Waiting For >
            ListTile(
              leading: Icon(waitingFor.icon, color: waitingFor.color),
              title: Text('${waitingFor.label} ›'),
              onTap: () {
                // The sheet closes first: the row then opens the Person
                // picker on its own context and routes the Outcome.
                Navigator.pop(context, _StatusChoice.waitingFor);
              },
            ),
            // Someday — not shown when already someday/done/trashed
            if (!isMaybe && !isDone && !isTrashed)
              ListTile(
                leading: Icon(someday.icon, color: someday.color),
                title: Text(someday.label),
                onTap: () async {
                  Navigator.pop(context);
                  await notifier.routeTo(RoutingKind.maybe);
                },
              ),
            // Done — not shown when already done
            if (!isDone)
              ListTile(
                leading: Icon(done.icon, color: done.color),
                title: Text(done.label),
                onTap: () async {
                  Navigator.pop(context);
                  await notifier.routeTo(RoutingKind.done);
                },
              ),
            // Trash — not shown when already trashed
            if (!isTrashed)
              ListTile(
                leading: Icon(trash.icon, color: trash.color),
                title: Text(trash.label),
                onTap: () async {
                  Navigator.pop(context);
                  await notifier.routeTo(RoutingKind.trash);
                },
              ),
            // Restore — a trashed Outcome chooses the Intent to return to
            // (issue #408); a done-only Outcome keeps single-tap restore to
            // Next. Both paths route through applyRouting, which clears
            // done_at and stamps last_clarified_at.
            if (isTrashed) ...[
              ListTile(
                leading: const Icon(Icons.restore, color: Color(0xFF2563EB)),
                title: const Text('Restore to Next'),
                onTap: () async {
                  Navigator.pop(context);
                  await notifier.routeTo(RoutingKind.nextAction);
                },
              ),
              ListTile(
                leading: const Icon(Icons.restore, color: Color(0xFF2563EB)),
                title: const Text('Restore to Someday/Maybe'),
                onTap: () async {
                  Navigator.pop(context);
                  await notifier.routeTo(RoutingKind.maybe);
                },
              ),
            ] else if (isDone)
              ListTile(
                leading: const Icon(Icons.restore, color: Color(0xFF2563EB)),
                title: const Text('Restore'),
                onTap: () async {
                  Navigator.pop(context);
                  await notifier.routeTo(RoutingKind.nextAction);
                },
              ),
          ],
        ),
      ),
    );
  }
}
