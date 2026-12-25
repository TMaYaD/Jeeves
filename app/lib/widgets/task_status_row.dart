import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../models/routing_kind.dart';
import '../providers/task_detail_provider.dart';
import 'person_tag_picker.dart';
import 'routing_destination_style.dart';
import 'sublist_chooser_sheet.dart';

/// Tappable status pill for the task detail header.
///
/// Derives a human-readable label from the todo's state and person-tags, and
/// opens a status-menu sheet on tap that lets the user change the intent or
/// manage Waiting For assignments.
class TaskStatusRow extends ConsumerStatefulWidget {
  const TaskStatusRow({
    super.key,
    required this.todo,
    required this.tags,
  });

  final Todo todo;
  final List<Tag> tags;

  @override
  ConsumerState<TaskStatusRow> createState() => _TaskStatusRowState();
}

class _TaskStatusRowState extends ConsumerState<TaskStatusRow> {
  /// Held by the row, so it is counted over every opening of the menu.
  final _taps = _TileTaps();

  Todo get todo => widget.todo;

  @override
  Widget build(BuildContext context) {
    final personTags = widget.tags.where((t) => t.type == 'person').toList();
    final label = _label(personTags);
    final color = _dotColor(personTags);

    return GestureDetector(
      onTap: () => _showStatusMenu(personTags),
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

  void _showStatusMenu(List<Tag> personTags) {
    // Made here, not in the builder, so a rebuild of the open menu keeps it.
    final use = _MenuUse(_taps);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      builder: (ctx) => _StatusMenuSheet(
        todo: todo,
        personTags: personTags,
        use: use,
      ),
    );
  }
}

/// The tiles tapped in one row's status menu.
///
/// The two tiles that lead to Someday/Maybe write only after the Sublists are
/// read, and the user can meanwhile tap another tile, in this menu or in one
/// opened again: an earlier choice must not overwrite a later one.
class _TileTaps {
  int count = 0;
}

/// What one opening of the status menu has been used for.
class _MenuUse {
  _MenuUse(this.taps);

  final _TileTaps taps;

  /// True while a Someday/Maybe tap is being answered, so that a second tap
  /// neither asks nor writes again.
  bool askingSomeday = false;
}

class _StatusMenuSheet extends ConsumerWidget {
  const _StatusMenuSheet({
    required this.todo,
    required this.personTags,
    required this.use,
  });

  final Todo todo;
  final List<Tag> personTags;
  final _MenuUse use;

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

    // Every other tile leaves the menu through this.
    void closeForOtherTile() {
      use.taps.count++;
      Navigator.pop(context);
    }

    // Someday/Maybe asks for the Sublist over the still-open menu, so a
    // dismissed chooser leaves the user where they were (issue #1521).
    Future<void> routeToSomeday() async {
      if (use.askingSomeday) return;
      use.askingSomeday = true;
      final tap = ++use.taps.count;
      final answer = await askSublistForSomedayWithRef(
        context,
        ref,
        messenger: ScaffoldMessenger.maybeOf(context),
        outcomeId: todo.id,
      ).whenComplete(() => use.askingSomeday = false);
      // Nothing is written for a dismissed chooser, or once the user has
      // tapped a later tile.
      if (answer == null || tap != use.taps.count) return;
      // Otherwise the answer is a whole verdict: it is written even when the
      // menu has closed meanwhile. Only a menu still on top is popped, so that
      // neither a dismissal nor a second tap takes the screen under it.
      if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
      await notifier.routeTo(RoutingKind.maybe, sublist: answer.sublist);
    }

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
                  closeForOtherTile();
                  await notifier.clearAllPersonTags();
                },
              ),
            // Next — only shown when currently in Someday/Maybe
            if (isMaybe)
              ListTile(
                leading: Icon(next.icon, color: next.color),
                title: Text(next.label),
                onTap: () async {
                  closeForOtherTile();
                  await notifier.routeTo(RoutingKind.nextAction);
                },
              ),
            // Waiting For >
            ListTile(
              leading: Icon(waitingFor.icon, color: waitingFor.color),
              title: Text('${waitingFor.label} ›'),
              onTap: () {
                closeForOtherTile();
                showPersonTagPicker(
                  context,
                  todoId: todo.id,
                  assignedPersonTagIds:
                      personTags.map((t) => t.id).toSet(),
                  assignedPersonTags: personTags,
                );
              },
            ),
            // Someday — not shown when already someday/done/trashed
            if (!isMaybe && !isDone && !isTrashed)
              ListTile(
                leading: Icon(someday.icon, color: someday.color),
                title: Text(someday.label),
                onTap: routeToSomeday,
              ),
            // Done — not shown when already done
            if (!isDone)
              ListTile(
                leading: Icon(done.icon, color: done.color),
                title: Text(done.label),
                onTap: () async {
                  closeForOtherTile();
                  await notifier.routeTo(RoutingKind.done);
                },
              ),
            // Trash — not shown when already trashed
            if (!isTrashed)
              ListTile(
                leading: Icon(trash.icon, color: trash.color),
                title: Text(trash.label),
                onTap: () async {
                  closeForOtherTile();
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
                  closeForOtherTile();
                  await notifier.routeTo(RoutingKind.nextAction);
                },
              ),
              ListTile(
                leading: const Icon(Icons.restore, color: Color(0xFF2563EB)),
                title: const Text('Restore to Someday/Maybe'),
                onTap: routeToSomeday,
              ),
            ] else if (isDone)
              ListTile(
                leading: const Icon(Icons.restore, color: Color(0xFF2563EB)),
                title: const Text('Restore'),
                onTap: () async {
                  closeForOtherTile();
                  await notifier.routeTo(RoutingKind.nextAction);
                },
              ),
          ],
        ),
      ),
    );
  }
}
