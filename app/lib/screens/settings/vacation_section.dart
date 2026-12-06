/// The VACATION section of Settings: set a Vacation, change or cancel it
/// before it starts, and end it early while it runs.
///
/// Plain wording, not Jeeves's voice (DESIGN.md § Voice, "Neutral UI"): the
/// section states what Jeeves will do, never what it feels about it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vacation.dart';
import '../../providers/clock_provider.dart';
import '../../providers/vacation_provider.dart';

/// The section header's style, the same as every other Settings section.
const _headerStyle = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.bold,
  letterSpacing: 1.2,
  color: Color(0xFF9CA3AF),
);

const _titleStyle = TextStyle(
  fontWeight: FontWeight.w500,
  color: Color(0xFF374151),
);

const _subtitleStyle = TextStyle(fontSize: 12, color: Color(0xFF9CA3AF));

/// How far ahead a Vacation's first day may be.
const _kVacationHorizonDays = 365;

class VacationSection extends ConsumerWidget {
  const VacationSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final silences = ref.watch(vacationSilencesProvider);
    final current = ref.watch(currentVacationProvider);
    final onVacation = ref.watch(onVacationProvider);
    // While preferences load the tile is disabled: the state is not known yet,
    // and a tap would act on a guess.
    final known = silences != null;

    final String title;
    final String subtitle;
    final VoidCallback? onTap;
    if (current == null) {
      title = 'Set a Vacation';
      subtitle = 'Jeeves stays quiet until it ends.';
      onTap = known ? () => _pickDays(context, ref, null) : null;
    } else if (onVacation == true) {
      title = 'On Vacation';
      subtitle = 'Quiet until ${_instant(context, current.end)}.';
      onTap = known ? () => _ask(context, ref, current, running: true) : null;
    } else {
      title = 'Vacation';
      subtitle = 'Quiet from ${_instant(context, current.start)} to '
          '${_instant(context, current.end)}.';
      onTap = known ? () => _ask(context, ref, current, running: false) : null;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Text('VACATION', style: _headerStyle),
        ),
        ListTile(
          key: const Key('vacation_tile'),
          leading: const Icon(Icons.beach_access_outlined,
              color: Color(0xFF9CA3AF)),
          title: Text(title, style: _titleStyle),
          subtitle: Text(subtitle, style: _subtitleStyle),
          onTap: onTap,
        ),
      ],
    );
  }

  /// "Thu, Dec 24, 08:00" in the user's locale.
  String _instant(BuildContext context, DateTime instant) {
    final localizations = MaterialLocalizations.of(context);
    final local = instant.toLocal();
    return '${localizations.formatMediumDate(local)}, '
        '${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
  }

  /// The two ways out of a Vacation that is set: change or cancel it before it
  /// starts, end it now or keep it while it runs.
  Future<void> _ask(
    BuildContext context,
    WidgetRef ref,
    VacationSilence silence, {
    required bool running,
  }) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(running ? 'On Vacation' : 'Vacation'),
        content: Text(running
            ? 'Quiet until ${_instant(dialogContext, silence.end)}.'
            : 'Quiet from ${_instant(dialogContext, silence.start)} to '
                '${_instant(dialogContext, silence.end)}.'),
        actions: [
          TextButton(
            key: const Key('vacation_dialog_keep'),
            onPressed: () => Navigator.of(dialogContext).pop('keep'),
            child: Text(running ? 'Keep it' : 'Change the days'),
          ),
          TextButton(
            key: const Key('vacation_dialog_end'),
            onPressed: () => Navigator.of(dialogContext).pop('end'),
            child: Text(running ? 'End it now' : 'Cancel the Vacation'),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'keep') {
      if (running) return;
      await _pickDays(context, ref, silence);
      return;
    }
    // One method decides by the clock, so a dialog left open across the start
    // ends the Vacation instead of deleting it.
    await ref.read(vacationActionsProvider).cancelOrEnd(silence.vacation);
  }

  /// Picks the first and last day away.
  Future<void> _pickDays(
    BuildContext context,
    WidgetRef ref,
    VacationSilence? current,
  ) async {
    final now = ref.read(clockProvider)();
    final today = DateTime(now.year, now.month, now.day);
    final lastDate =
        DateTime(today.year, today.month, today.day + _kVacationHorizonDays);

    // The picker asserts on a range outside [firstDate, lastDate], so a stored
    // Vacation that has drifted outside it opens on the nearest day it allows.
    DateTime clamp(DateTime day) {
      final local = DateTime(day.year, day.month, day.day);
      if (local.isBefore(today)) return today;
      if (local.isAfter(lastDate)) return lastDate;
      return local;
    }

    final initial = current == null
        ? null
        : DateTimeRange(
            start: clamp(current.vacation.firstDay),
            end: clamp(current.vacation.lastDay),
          );
    final picked = await showDateRangePicker(
      context: context,
      firstDate: today,
      lastDate: lastDate,
      helpText: 'First and last day away',
      initialDateRange: initial,
    );
    if (picked == null) return;
    final firstDay =
        DateTime.utc(picked.start.year, picked.start.month, picked.start.day);
    final lastDay =
        DateTime.utc(picked.end.year, picked.end.month, picked.end.day);
    final actions = ref.read(vacationActionsProvider);
    if (current == null) {
      await actions.setVacation(firstDay, lastDay);
      return;
    }
    final result = await actions.changeDays(current.vacation, firstDay, lastDay);
    if (result == VacationDaysChangeResult.changed || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result == VacationDaysChangeResult.cancelled
            ? 'This Vacation was cancelled.'
            : 'Your Vacation has already started.'),
      ),
    );
  }
}
