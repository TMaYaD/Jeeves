import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/todo_dao.dart' show OutcomeAlreadyDoneException;
import '../database/gtd_database.dart';
import '../models/routing_kind.dart';
import '../models/shown_follow_up.dart';
import '../models/sublist_choice.dart';
import '../providers/database_provider.dart';
import '../providers/task_detail_provider.dart';
import 'outcome_status.dart';
import 'routing_destination_style.dart';
import 'sublist_chooser_sheet.dart';
import 'waiting_for_picker.dart';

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
    final status = outcomeStatusStyle(todo, widget.tags);
    // The pill names the people it waits on; every other status reads the
    // shared status name.
    final label = outcomeStatusOf(todo, widget.tags) == RoutingKind.waitingFor
        ? 'Waiting For ${personTags.map((t) => t.name).join(' & ')}'
        : status.label;
    final color = status.color;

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

  Future<void> _showStatusMenu(List<Tag> personTags) async {
    // Made here, not in the builder, so a rebuild of the open menu keeps it.
    final use = _MenuUse(_taps);
    // Read before the first await: the notifier holds its own database and
    // user id, so it stays usable once the sheet has closed.
    final db = ref.read(databaseProvider);
    final notifier = ref.read(taskDetailNotifierProvider(todo.id));
    // As the menu is about to show it: a completion that lands from here on
    // is one the user has not seen.
    final wasDone = todo.doneAt != null;
    final choice = await showModalBottomSheet<_StatusChoice>(
      context: context,
      backgroundColor: Colors.white,
      builder: (ctx) => _StatusMenuSheet(
        todo: todo,
        personTags: personTags,
        use: use,
      ),
    );
    if (choice != _StatusChoice.waitingFor) return;
    // The sheet is gone; the row's own context is what opens the picker.
    if (!mounted) return;
    // One guard over the read, the picker and the write. The picker closes
    // before the route is written, and the read happens before it opens, so
    // nothing on screen is left to report a failure in either: an uncaught
    // error would lose the chosen Person and date — or stop the route before
    // the user was asked — without a word. Say the operation did not land, as
    // the routing bar does; the Outcome is left as it was, so the user can
    // choose again.
    try {
      final currentAction = await db.actionDao.getCurrentAction(todo.id);
      if (!mounted) return;
      final shownDate = followUpDateOf(currentAction);
      final timeWindows =
          await db.actionDao.currentTimeWindowsOf({todo.id});
      if (!mounted) return;
      final picked = await showWaitingForPicker(
        context,
        currentPeople: personTags,
        currentFollowUpDate: shownDate,
        currentTimeWindows: timeWindows,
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
              : ShownFollowUp(actionId: currentAction.id, date: shownDate),
          refuseIfDone: !wasDone);
    } on OutcomeAlreadyDoneException {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text(kOutcomeAlreadyDoneMessage)),
      );
    } catch (e) {
      debugPrint('TaskStatusRow: routing to Waiting For failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(isStaleFollowUp(e)
              ? kOutcomeChangedMessage
              : _kWriteFailedMessage),
        ),
      );
    }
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

    // Read now: the menu has closed by the time a refused move is reported.
    final messenger = ScaffoldMessenger.maybeOf(context);

    Future<void> reportingRefusal(Future<bool> Function() move) async {
      try {
        await move();
      } on OutcomeAlreadyDoneException {
        messenger?.showSnackBar(
          const SnackBar(content: Text(kOutcomeAlreadyDoneMessage)),
        );
      }
    }

    Future<void> route(
      RoutingKind to, {
      SublistChoice? sublist,
      required bool refuseIfDone,
    }) =>
        reportingRefusal(() => notifier.routeTo(to,
            sublist: sublist, refuseIfDone: refuseIfDone));

    // Someday/Maybe asks for the Sublist over the still-open menu, so a
    // dismissed chooser leaves the user where they were (issue #1521).
    Future<void> routeToSomeday({required bool refuseIfDone}) async {
      if (use.askingSomeday) return;
      use.askingSomeday = true;
      final tap = ++use.taps.count;
      final answer = await askSublistForSomedayWithRef(
        context,
        ref,
        messenger: messenger,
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
      await route(RoutingKind.maybe,
          sublist: answer.sublist, refuseIfDone: refuseIfDone);
    }

    return SafeArea(
      child: SingleChildScrollView(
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
                // Next — only shown when currently waiting or in Someday/Maybe
                if (isWaiting || isMaybe)
                  ListTile(
                    leading: Icon(next.icon, color: next.color),
                    title: Text(next.label),
                    onTap: () async {
                      closeForOtherTile();
                      await reportingRefusal(
                          () => notifier.routeToNextAction(refuseIfDone: !isDone));
                    },
                  ),
                // Waiting For >
                ListTile(
                  leading: Icon(waitingFor.icon, color: waitingFor.color),
                  title: Text('${waitingFor.label} ›'),
                  onTap: () {
                    // The sheet closes first: the row then opens the Person
                    // picker on its own context and routes the Outcome.
                    use.taps.count++;
                    Navigator.pop(context, _StatusChoice.waitingFor);
                  },
                ),
                // Someday — not shown when already someday/done/trashed
                if (!isMaybe && !isDone && !isTrashed)
                  ListTile(
                    leading: Icon(someday.icon, color: someday.color),
                    title: Text(someday.label),
                    onTap: () => routeToSomeday(refuseIfDone: true),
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
                    onTap: () => routeToSomeday(refuseIfDone: false),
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
      ),
    );
  }
}
