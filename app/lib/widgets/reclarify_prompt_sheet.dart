/// The re-clarification prompt floated when a Focus session's **Done** button
/// completes the current Action (issue #469).
///
/// Pressing Done in the focus session marks the current *Action* done — an
/// engagement signal, not a declaration that the *Outcome* is achieved
/// (CONTEXT.md § GTD Core). The Outcome enters the no-current-Action state;
/// rather than silently waiting for the next Daily Planning review, this sheet
/// floats immediately with execution-context copy ("strike while the iron is
/// hot — record what's next while context is fresh"). It is an explicit clarify
/// act deliberately interspersed into execution time, not a violation of the
/// no-clarify-at-execute-time principle.
///
/// The verdict surface is the canonical [ProcessToHandlers] bar over an
/// [OutcomeSubject], with `trash` excluded — leaving exactly the four ruled
/// verdicts: **Outcome achieved** (records the Outcome's Completion),
/// **More to do…** (opens [NextActionDialog]: when the Outcome has a planned
/// queue it offers those Actions for one-tap promotion *and* a field to name a
/// new one; with no queue it is the plain text field — issue #723), **Waiting
/// on someone…**, and **Defer**. Defer opens the chooser (issue #1234):
/// **Set a Time context** puts a time on the Outcome's next Action, and
/// **Someday/Maybe** is the old "Defer to Someday". The writes are owned by
/// [ProcessToHandlers] /
/// [ClarificationService]; this widget is only the sheet shell.
///
/// Dismissing the sheet (barrier tap / swipe) resolves to `null` and writes
/// nothing: the Outcome stays Actionless and un-stamped, so it surfaces in the
/// next DPR's review step (`TodoDao.getNeedsReview`).
library;

import 'dart:math';

import 'package:flutter/material.dart';

import '../database/gtd_database.dart';
import '../models/timeboxed.dart';
import 'process_to_handlers.dart';

class ReclarifyPromptSheet extends StatelessWidget {
  const ReclarifyPromptSheet({
    super.key,
    required this.todo,
    this.onVerdictCommitted,
    this.heading = 'Action complete',
    this.lead,
    this.semanticsLabel = 'Re-clarify outcome',
    this.stopsActionAtLimitId,
    this.onProcessingChanged,
  });

  final Todo todo;

  /// Called once a verdict's write has committed, even when the sheet was
  /// dismissed while that write was still pending (the sheet's own pop is then
  /// skipped, so the [show] result would be `null` for a verdict that landed).
  final void Function(ProcessAction verdict)? onVerdictCommitted;

  /// The sheet's heading. "Action complete" for the Done sheet, "Approach
  /// stopped" for the one the Timeboxed gate opens (issue #49).
  final String heading;

  /// The line under the heading. Null keeps the Done sheet's question about
  /// the Outcome; the stopped sheet puts a Jeeves line there instead.
  final String? lead;

  /// The screen-reader label for the sheet.
  final String semanticsLabel;

  /// The Action to close at its Timeboxed limit when the verdict commits
  /// (issue #49). Null leaves the Outcome's Action alone.
  final String? stopsActionAtLimitId;

  /// Told when a verdict's write starts and ends (see
  /// [ProcessToHandlers.onProcessingChanged]). The closing `false` fires even
  /// when the sheet was dismissed meanwhile, so a caller can wait for a write
  /// that is still in flight.
  final ValueChanged<bool>? onProcessingChanged;

  /// Floats the re-clarify prompt for [todo]. Resolves to the chosen
  /// [ProcessAction] once a verdict commits, or `null` when the user dismisses
  /// the sheet without choosing one.
  static Future<ProcessAction?> show(
    BuildContext context,
    Todo todo, {
    void Function(ProcessAction verdict)? onVerdictCommitted,
  }) {
    return showModalBottomSheet<ProcessAction>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        // Sheets sit at 6px on the canonical 2/4/6 scale (DESIGN.md §Roundedness).
        borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
      ),
      builder: (_) => ReclarifyPromptSheet(
        todo: todo,
        onVerdictCommitted: onVerdictCommitted,
      ),
    );
  }

  /// Floats the "Approach stopped" sheet for [todo] — the sheet the Timeboxed
  /// gate's "Right ho" opens when an approach has run out of time (issue #49).
  ///
  /// The choices are the Done sheet's four, unchanged, so their labels, colours
  /// and icons match. The subject carries the Action to close at its limit, so
  /// the verdict's own write closes it: dismissing the sheet writes nothing and
  /// the Action stays current.
  ///
  /// [jeevesLine] is the line under the heading; one is drawn from the pool
  /// when it is not given. Tests pass one to keep the sheet's copy fixed.
  static Future<ProcessAction?> showApproachStopped(
    BuildContext context,
    Todo todo, {
    required String stoppingActionId,
    String? jeevesLine,
    void Function(ProcessAction verdict)? onVerdictCommitted,
    ValueChanged<bool>? onProcessingChanged,
  }) {
    return showModalBottomSheet<ProcessAction>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
      ),
      builder: (_) => ReclarifyPromptSheet(
        todo: todo,
        heading: 'Approach stopped',
        lead: jeevesLine ?? approachStoppedLine(Random()),
        semanticsLabel: 'Approach stopped',
        stopsActionAtLimitId: stoppingActionId,
        onVerdictCommitted: onVerdictCommitted,
        onProcessingChanged: onProcessingChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticsLabel,
      container: true,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle for affordance.
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE5E7EB),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              // Header: names the just-finished *Action*, disambiguating from
              // the Outcome-Done verdict below (and #457's shutdown Done).
              Text(
                heading,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                lead ?? "While it's fresh — where does '${todo.title}' stand now?",
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.4,
                  color: Color(0xFF6B7280),
                ),
              ),
              const SizedBox(height: 16),
              // The canonical verdict bar, minus Trash. `nextActionDialog`
              // stays on (default), and no `currentActionText` is passed, so
              // "More to do…" opens the next-action dialog with no prefilled
              // phrase — but it offers the Outcome's planned queue for one-tap
              // promotion when there is one (issue #723). The current Action's
              // cursor was already cleared by `completeCurrentAction`.
              ProcessToHandlers(
                subject: OutcomeSubject(
                  todo,
                  stopsActionAtLimitId: stopsActionAtLimitId,
                ),
                except: const {ProcessAction.trash},
                // "Defer" is a choice, not a destination: until a time, or
                // with no date at all (issue #1234). The switch is opt-in, so
                // only this sheet offers it — Daily Planning, Weekly Review
                // and the clarify surfaces keep their plain "Someday".
                include: const {ProcessAction.deferUntilTime},
                onProcessingChanged: onProcessingChanged,
                labels: const {
                  // The one branch that records an Outcome Completion — same
                  // green `task_alt` icon as every other Outcome-Done
                  // affordance. Plain "Done" here would recreate the
                  // Action/Outcome conflation this flow removes.
                  ProcessAction.done: 'Outcome achieved',
                  ProcessAction.next: 'More to do…',
                  ProcessAction.waitingFor: 'Waiting on someone…',
                  ProcessAction.someday: 'Defer',
                },
                onAfterRoute: (action) async {
                  onVerdictCommitted?.call(action);
                  // onAfterRoute runs after the routing write is awaited, so
                  // the sheet's context may already be deactivated. Guard
                  // before touching the Navigator — an unmounted context leaves
                  // the sheet gone and nothing left to pop.
                  if (!context.mounted) return;
                  if (Navigator.of(context).canPop()) {
                    Navigator.of(context).pop(action);
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
