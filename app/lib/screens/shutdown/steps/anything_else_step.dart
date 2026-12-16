/// The Evening Shutdown question: **"Did you work on anything else today?"**
/// (issue #1349).
///
/// Some work happens off the Plan: the user fixed the bike, they read the
/// chapter, they answered the mail, and nothing on the Plan says so. This
/// step asks whether any of it happened, and takes the time it took.
///
/// The entries are **held**, not written. A pick and a duration go into the
/// ritual's state and stay there until Close Day, like the Dispositions and
/// the held Defer times: a user who goes back and changes their mind has
/// nothing to undo, and the Outcome does not appear in Resolve Unfinished
/// before the session closes.
///
/// The picker leaves out the Outcomes already on the Review surface — the
/// Plan members and the Outcomes already worked on off-Plan. Those were
/// reviewed in this ritual; the time on them belongs to the card that asked
/// for it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/evening_shutdown_provider.dart';
import '../../../widgets/logged_time_sheet.dart';
import '../../../widgets/meta_chip.dart';
import '../../../widgets/outcome_picker_sheet.dart';

/// The question, in the user's words.
const _kAnythingElseQuestion = 'Did you work on anything else today?';

/// The heading of the Outcome search sheet: the question the picker asks.
const _kAnythingElsePickerTitle = 'What did you work on?';

class AnythingElseStep extends ConsumerStatefulWidget {
  const AnythingElseStep({super.key, required this.onNo, this.busy = false});

  /// The user answered "no": nothing else was worked on, so the ritual goes
  /// on to the next step.
  final VoidCallback onNo;

  /// A close is saving: the entries cannot be edited under it.
  ///
  /// The close reads the held entries and writes them in one transaction, so
  /// an entry added or taken back while it runs would be written, or dropped,
  /// without the user knowing.
  final bool busy;

  @override
  ConsumerState<AnythingElseStep> createState() => _AnythingElseStepState();
}

class _AnythingElseStepState extends ConsumerState<AnythingElseStep> {
  /// A pick is under way: the picker and the time sheet are open.
  ///
  /// One sheet at a time is the contract: a double tap cannot open two
  /// pickers, and two entries would be held for one tap.
  bool _picking = false;

  /// Opens the Outcome search, then the time sheet, and holds the entry.
  ///
  /// Backing out of either sheet changes nothing: the picker writes nothing,
  /// and so does the time sheet. Only the sheet that answers holds an entry.
  Future<void> _logTime() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final notifier = ref.read(eveningShutdownProvider.notifier);
      // The Outcomes already on the Review surface were reviewed in this
      // ritual; they are not offered here.
      final excluded = await notifier.reviewSurfaceOutcomeIds();
      if (!mounted) return;
      final outcome = await showOutcomePickerSheet(
        context,
        excludedOutcomeIds: excluded,
        title: _kAnythingElsePickerTitle,
      );
      if (outcome == null || !mounted) return;
      final minutes = await showLoggedTimeSheet(
        context,
        outcomeTitle: outcome.title,
      );
      if (minutes == null || !mounted) return;
      await notifier.holdOffPlanTime(outcome, minutes);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final notifier = ref.read(eveningShutdownProvider.notifier);
    final held = ref.watch(
      eveningShutdownProvider.select((s) => s.heldOffPlanTimes),
    );
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      children: [
        Text(
          _kAnythingElseQuestion,
          key: const Key('anything_else_step_question'),
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 16),
        for (final entry in held.entries) ...[
          _HeldEntryRow(
            key: Key('anything_else_entry_${entry.key}'),
            outcomeId: entry.key,
            title: entry.value.outcome.title,
            minutes: entry.value.minutes,
            onRemove: widget.busy
                ? null
                : () => notifier.removeOffPlanTime(entry.key),
          ),
          const SizedBox(height: 8),
        ],
        const SizedBox(height: 16),
        FilledButton(
          key: const Key('anything_else_step_log_time'),
          onPressed: _picking || widget.busy ? null : _logTime,
          child: const Text('Yes, log time'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: const Key('anything_else_step_no'),
          onPressed: _picking || widget.busy ? null : widget.onNo,
          child: const Text('No'),
        ),
      ],
    );
  }
}

/// One held entry: the Outcome's name, the time it took, and a way to take
/// the entry back.
class _HeldEntryRow extends StatelessWidget {
  const _HeldEntryRow({
    super.key,
    required this.outcomeId,
    required this.title,
    required this.minutes,
    required this.onRemove,
  });

  final String outcomeId;
  final String title;
  final int minutes;

  /// Takes the entry back. Null while a close is saving: the entry cannot
  /// be taken back under it.
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          formatMinutesLabel(minutes),
          key: Key('anything_else_entry_minutes_$outcomeId'),
          style: const TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
        ),
        IconButton(
          key: Key('anything_else_remove_$outcomeId'),
          tooltip: 'Remove',
          onPressed: onRemove,
          icon: const Icon(Icons.close, size: 18),
        ),
      ],
    );
  }
}
