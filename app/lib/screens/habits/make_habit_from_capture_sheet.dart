/// The "Make it a Habit" bottom sheet for an Inbox Capture (#1065).
///
/// The wizards — Daily Planning, the Weekly Review's Zero Inbox and the Inbox
/// wizard — open this sheet over themselves, so the wizard stays where it is
/// while the user sets the Habit up. The standalone Inbox clarify screen does
/// not use it: that flow still writes the Habit and opens its detail (#999).
///
/// The sheet pops the new Habit's id on confirm, and `null` on Cancel, a
/// barrier tap, system back, or when the Capture has been clarified or deleted
/// elsewhere. `null` means nothing was written.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/daos/habit_dao.dart';
import '../../database/gtd_database.dart' show Habit;
import '../../models/habit_commitment.dart' show habitDateFromDayKey, habitDayKey;
import '../../providers/auth_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/database_provider.dart';
import '../../providers/habits_provider.dart';
import '../../services/clarification_service.dart' show CaptureNotFoundError;
import '../../services/habit_from_capture.dart';
import 'habit_sheets.dart';

/// Opens the sheet and returns the new Habit's id, or null when nothing was
/// written.
Future<String?> showMakeHabitFromCaptureSheet(
  BuildContext context, {
  required String captureId,
  required String title,
  String? notes,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    // A drag closes the modal with a direct pop that `PopScope` does not
    // stop. With the drag on, a drag that ends during the write would leave
    // the sheet with `null` although the Habit was written, and the wizard
    // would not advance. Cancel, a barrier tap and system back still work.
    enableDrag: false,
    backgroundColor: Theme.of(context).colorScheme.surface,
    builder: (_) => MakeHabitFromCaptureSheet(
      captureId: captureId,
      title: title,
      notes: notes,
    ),
  );
}

/// The body of the "Make it a Habit" sheet.
///
/// The Area and the Labels are not offered here: they come from the Capture's
/// hints, exactly as they do for a Habit made from the standalone Inbox
/// screen. Place, Energy and Time estimate stay on the Habit's detail, unset.
class MakeHabitFromCaptureSheet extends ConsumerStatefulWidget {
  const MakeHabitFromCaptureSheet({
    super.key,
    required this.captureId,
    required this.title,
    this.notes,
  });

  /// The Capture to make the Habit from, and to clarify on confirm.
  final String captureId;

  /// The Capture's title as the card's live draft holds it.
  final String title;

  /// The Capture's notes as the card's live draft holds them.
  final String? notes;

  @override
  ConsumerState<MakeHabitFromCaptureSheet> createState() =>
      _MakeHabitFromCaptureSheetState();
}

class _MakeHabitFromCaptureSheetState
    extends ConsumerState<MakeHabitFromCaptureSheet> {
  late final _title = TextEditingController(text: widget.title);
  late final _notes = TextEditingController(text: widget.notes ?? '');

  HabitCommitmentDraft _commitment = defaultNewHabitCommitment;
  HabitAnchorChoice _anchor = const HabitAnchorChoice(HabitAnchorKind.none);

  /// True from the moment confirm is accepted until the sheet pops, so a
  /// second tap cannot start a second write and a dismiss cannot land on top
  /// of a write that is already running.
  bool _committing = false;

  /// The inline failure line, or null while there is nothing to report.
  ///
  /// Inline rather than a SnackBar: a SnackBar would sit under the modal
  /// route, where the user cannot see it.
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    super.dispose();
  }

  bool get _titleIsBlank => _title.text.trim().isEmpty;

  Future<void> _confirm() async {
    if (_committing || _titleIsBlank) return;
    setState(() {
      _committing = true;
      _error = null;
    });
    final now = ref.read(clockProvider)();
    try {
      final habitId = await makeHabitFromCapture(
        ref.read(databaseProvider),
        captureId: widget.captureId,
        title: _title.text.trim(),
        notes: _notes.text,
        userId: ref.read(currentUserIdProvider),
        today: habitDayKey(now),
        now: now,
        commitment: _commitment,
        anchorKind: _anchor.kind,
        anchorPartOfDay: _anchor.partOfDay,
        anchorClockTime: _anchor.clockTime,
        anchorHabitId: _anchor.anchorHabitId,
      );
      if (!mounted) return;
      Navigator.of(context).pop(habitId);
    } on CaptureNotFoundError {
      // The Capture was clarified or deleted elsewhere: there is nothing left
      // to make a Habit from, so the sheet leaves as a cancel would.
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _committing = false;
        _error = "Couldn't make it a Habit. Please try again.";
      });
    }
  }

  /// Leaves the sheet without writing anything.
  ///
  /// The live state is read here, not only in the button's `onPressed`: the
  /// button may still hold the callback of the build before the confirm
  /// started, and that callback must not pop the sheet while the write runs.
  void _cancel() {
    if (_committing) return;
    Navigator.of(context).pop();
  }

  Future<void> _editCheckIn() async {
    final next = await showCheckInKindSheet(context, _commitment);
    if (next != null && mounted) setState(() => _commitment = next);
  }

  Future<void> _editRepeat() async {
    final now = ref.read(clockProvider)();
    final next = await showRepeatSheet(
      context,
      _commitment,
      // A Habit made from a Capture has no rule yet: nothing governs the
      // days before the day it starts on.
      apply: HabitApplyScope(
        today: habitDateFromDayKey(habitDayKey(now))!,
        hasRule: false,
        ruleInForce: false,
      ),
    );
    if (next != null && mounted) setState(() => _commitment = next);
  }

  Future<void> _editAnchor(List<Habit> candidates) async {
    final next = await showAnchorSheet(
      context,
      current: _anchor,
      candidates: candidates,
    );
    if (next != null && mounted) setState(() => _anchor = next);
  }

  /// The Anchor row's text, matching the Habit detail pane's wording.
  String _anchorText(List<Habit> candidates) {
    final anchor = _anchor;
    switch (anchor.kind) {
      case HabitAnchorKind.none:
        return 'None';
      case HabitAnchorKind.partOfDay:
        return anchor.partOfDay ?? 'None';
      case HabitAnchorKind.clockTime:
        return 'At ${anchor.clockTime}';
      case HabitAnchorKind.afterHabit:
      case HabitAnchorKind.beforeHabit:
        final target = candidates
            .where((h) => h.id == anchor.anchorHabitId)
            .firstOrNull;
        final verb =
            anchor.kind == HabitAnchorKind.afterHabit ? 'After' : 'Before';
        return '$verb ${target?.title ?? 'another Habit'}';
    }
  }

  @override
  Widget build(BuildContext context) {
    // A new Habit has no anchors yet, so no loop is possible: every active
    // Habit may be followed or preceded.
    final rows = ref.watch(habitListProvider).value ?? const [];
    final candidates = [
      for (final row in rows)
        if (row.state == HabitState.active) row.habit,
    ];
    return PopScope(
      // A barrier tap or system back must not leave in the middle of a write.
      canPop: !_committing,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Make it a Habit',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('make_habit_title'),
                controller: _title,
                inputFormatters: [LengthLimitingTextInputFormatter(500)],
                decoration: const InputDecoration(labelText: 'Title'),
                onChanged: (_) => setState(() {}),
              ),
              TextField(
                key: const Key('make_habit_notes'),
                controller: _notes,
                minLines: 1,
                maxLines: 6,
                decoration: const InputDecoration(labelText: 'Notes'),
              ),
              const SizedBox(height: 12),
              _SheetRow(
                rowKey: const Key('make_habit_row_checkin'),
                label: 'Check-in',
                value: habitCheckInSummary(_commitment),
                onTap: _committing ? null : _editCheckIn,
              ),
              _SheetRow(
                rowKey: const Key('make_habit_row_repeat'),
                label: 'Repeat',
                value: habitRepeatSummary(_commitment),
                onTap: _committing ? null : _editRepeat,
              ),
              _SheetRow(
                rowKey: const Key('make_habit_row_anchor'),
                label: 'Anchor',
                value: _anchorText(candidates),
                onTap: _committing ? null : () => _editAnchor(candidates),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    key: const Key('make_habit_error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    key: const Key('make_habit_cancel'),
                    onPressed: _committing ? null : _cancel,
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    key: const Key('make_habit_confirm'),
                    onPressed: _committing || _titleIsBlank ? null : _confirm,
                    child: const Text('Make it a Habit'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.rowKey,
    required this.label,
    required this.value,
    required this.onTap,
  });

  final Key rowKey;
  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    key: rowKey,
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    trailing: Text(value),
    onTap: onTap,
  );
}
