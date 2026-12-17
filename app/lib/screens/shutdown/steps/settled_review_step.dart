library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/evening_shutdown_provider.dart';
import '../../../widgets/added_during_the_day_tag.dart';
import '../../../widgets/meta_chip.dart';
import '../../../widgets/outcome_row.dart';

/// Step 0 of the shutdown ritual: the day's **Settled** Outcomes, grouped by
/// how each settled.
///
/// Everything the user resolved during the day appears here — achieved work and
/// work they answered for some other way ("more work later", "waiting on
/// someone", "defer") — so the disposition step that follows only has to ask
/// about what is genuinely still open (#694).
///
/// Actual time spent is derived from `time_logs` via
/// [loggedMinutesByOutcomeProvider] — no Outcome row carries a total. The map is
/// read once for the whole step and serves both the per-card chip and the
/// summary bar's fold, so the two can never disagree.
class SettledReviewStep extends ConsumerWidget {
  const SettledReviewStep({super.key});

  /// The heading each group renders under.
  static String _labelFor(SessionSettlement bucket, int count) =>
      switch (bucket) {
        SessionSettlement.done => 'COMPLETED TODAY ($count)',
        SessionSettlement.next => 'MORE WORK LATER ($count)',
        SessionSettlement.waitingFor => 'WAITING ON SOMEONE ($count)',
        SessionSettlement.someday => 'DEFERRED TO SOMEDAY ($count)',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncGroups = ref.watch(sessionSettlementGroupsProvider);
    // Absent while the first emission is in flight, and absent per Outcome that
    // has no stints: an unresolved total reads as 0, which is what the chips
    // suppress on.
    final loggedMinutes =
        ref.watch(loggedMinutesByOutcomeProvider).value ?? const {};
    final addedDuringTheDayIds =
        ref.watch(performanceAddedDuringExecutionTaskIdsProvider).value ??
            const <String>{};

    // `.value` rather than `.asData`: the ritual re-reads its session when
    // the performance names it, and the re-read must not blank the step the
    // user is already looking at. The last groups are kept until the new
    // ones arrive.
    final groups = asyncGroups.value;

    if (asyncGroups.hasError && groups == null) {
      return const _SummaryUnavailable();
    }

    if (groups == null) {
      return const Center(child: CircularProgressIndicator());
    }

    if (groups.isEmpty) {
      return const _EmptySettled();
    }

    // The `next` group splits in three: work that carries over to the next
    // session, work that stays on Next but is left out of the next plan
    // because its time does not open on that day, and work the user
    // dispositioned themselves. The rule is the one Close Day applies, so the
    // summary and the Disposition cannot disagree.
    //
    // Only a day with a `next` group waits for the rule: without one there is
    // nothing to split, and the step must not wait on an answer it does not
    // need.
    final nextGroup = groups[SessionSettlement.next];
    final notOpenIds = <String>{};
    if (nextGroup != null) {
      final notOpen = ref.watch(rolloverTimeNotOpenOutcomeIdsProvider);
      // The carry-over note is never shown on a guess: while the rule is still
      // loading the step waits, and a failure says so rather than claiming
      // the work carries over.
      if (notOpen.isLoading) {
        return const Center(child: CircularProgressIndicator());
      }
      if (notOpen.hasError) {
        return const _SummaryUnavailable();
      }
      notOpenIds.addAll(notOpen.requireValue);
    }
    // What the user tapped in the ritual, and which of those taps were a
    // "more work later" verdict rather than a Disposition: the first wins over
    // the rule, the second is subject to it.
    final dispositions =
        ref.watch(eveningShutdownProvider.select((s) => s.dispositions));
    final moreWorkVerdictOutcomeIds = ref.watch(
        eveningShutdownProvider.select((s) => s.moreWorkVerdictOutcomeIds));

    final sections = <_Section>[];
    for (final bucket in sessionSettlementRenderOrder) {
      final items = groups[bucket];
      if (items == null || items.isEmpty) continue;
      if (bucket != SessionSettlement.next) {
        sections.add(_Section(bucket: bucket, items: items));
        continue;
      }
      final split = splitMoreWorkOutcomes(
        items,
        notOpenOutcomeIds: notOpenIds,
        dispositions: dispositions,
        moreWorkVerdictOutcomeIds: moreWorkVerdictOutcomeIds,
      );
      if (split.later.isNotEmpty) {
        sections.add(_Section(bucket: bucket, items: split.later));
      }
      if (split.whenItOpens.isNotEmpty) {
        sections.add(
          _Section(
            bucket: bucket,
            items: split.whenItOpens,
            heading: 'MORE WORK WHEN ITS TIME OPENS',
            note: 'These stay on Next and are left out of your next plan.',
            icon: Icons.event_repeat_outlined,
          ),
        );
      }
      // A Disposition the user tapped is theirs: it is not the time rule that
      // kept this Outcome out of the next plan, so it does not sit under the
      // heading that says so.
      if (split.notCarriedOver.isNotEmpty) {
        sections.add(
          _Section(
            bucket: bucket,
            items: split.notCarriedOver,
            heading: 'NOT CARRIED OVER',
            note: 'You chose where these go, so they are not carried over to '
                'your next session.',
            icon: Icons.remove_circle_outlined,
          ),
        );
      }
    }

    // Estimate / actual / accuracy fold over the **completed** group only:
    // an accuracy figure across work that is not finished means nothing.
    final completed = groups[SessionSettlement.done] ?? const <Todo>[];
    final settledCount =
        groups.values.fold<int>(0, (sum, items) => sum + items.length);
    final totalEstimated =
        completed.fold<int>(0, (sum, t) => sum + (t.timeEstimate ?? 0));
    final totalActual = completed.fold<int>(
        0, (sum, t) => sum + (loggedMinutes[t.id] ?? 0));

    return Column(
      children: [
        _SummaryBar(
          settledCount: settledCount,
          completedCount: completed.length,
          totalEstimated: totalEstimated,
          totalActual: totalActual,
        ),
        const Divider(height: 1, color: Color(0xFFF3F4F6)),
        Expanded(
          child: ScrollConfiguration(
            behavior:
                ScrollConfiguration.of(context).copyWith(overscroll: false),
            child: ListView(
              physics: const ClampingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                for (final section in sections) ...[
                  _SectionLabel(section.label(section.items.length)),
                  // The one group with a downstream consequence says so on
                  // screen — that is what makes its Disposition *implicit*
                  // rather than silent.
                  if (section.note != null ||
                      (section.bucket == SessionSettlement.next &&
                          section.heading == null)) ...[
                    const SizedBox(height: 4),
                    _GroupNote(section.note ??
                        'These carry over to your next session.'),
                  ],
                  const SizedBox(height: 8),
                  ...section.items.map((t) => _settledOutcomeRow(
                        todo: t,
                        settlement: section.bucket,
                        icon: section.icon,
                        loggedMinutes: loggedMinutes[t.id] ?? 0,
                        addedDuringTheDay: addedDuringTheDayIds.contains(t.id),
                      )),
                  const SizedBox(height: 20),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One heading's worth of the day's Settled Outcomes.
///
/// The `next` bucket can render as three headings — the work that carries
/// over, the work that is left out until its time opens, and the work the
/// user dispositioned themselves — so a section carries its own heading, note
/// and icon when it is not the plain one.
class _Section {
  const _Section({
    required this.bucket,
    required this.items,
    this.heading,
    this.note,
    this.icon,
  });

  final SessionSettlement bucket;
  final List<Todo> items;

  /// Overrides the heading the bucket would otherwise get.
  final String? heading;

  /// The line under the heading, when the heading needs one.
  final String? note;

  /// Overrides the icon the rows would otherwise carry.
  final IconData? icon;

  String label(int count) => heading == null
      ? SettledReviewStep._labelFor(bucket, count)
      : '$heading ($count)';
}

/// The step's own failure state: the day's summary could not be read.
class _SummaryUnavailable extends StatelessWidget {
  const _SummaryUnavailable();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: Colors.red[300]),
            const SizedBox(height: 16),
            const Text(
              "Could not load today's summary",
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptySettled extends StatelessWidget {
  const _EmptySettled();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_outline,
                size: 56, color: Colors.grey[300]),
            const SizedBox(height: 16),
            Text(
              'Nothing resolved yet today',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: Colors.grey[500],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Tasks you finish or answer for during the day will appear here.',
              style: TextStyle(fontSize: 13, color: Colors.grey[400]),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _GroupNote extends StatelessWidget {
  const _GroupNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
    );
  }
}

class _SummaryBar extends StatelessWidget {
  const _SummaryBar({
    required this.settledCount,
    required this.completedCount,
    required this.totalEstimated,
    required this.totalActual,
  });

  /// Everything the user resolved today, across every group.
  final int settledCount;

  /// The Completion subset — the only one the time fold is meaningful over.
  final int completedCount;
  final int totalEstimated;
  final int totalActual;

  @override
  Widget build(BuildContext context) {
    final accuracy = totalEstimated > 0
        ? (totalActual / totalEstimated * 100).round()
        : null;

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          // "Settled", not "Resolved": the step-1 card already spends
          // "resolution" on Disposition, and CONTEXT.md § Disposition lists
          // Resolution under _Avoid_.
          _StatChip(
            label: 'Settled',
            value: '$settledCount',
            color: const Color(0xFF1E3A5F),
          ),
          _StatChip(
            label: 'Done',
            value: '$completedCount',
            color: const Color(0xFF16A34A),
          ),
          _StatChip(
            label: 'Estimated',
            value: totalEstimated == 0 ? '—' : formatMinutesLabel(totalEstimated),
            color: const Color(0xFF2563EB),
          ),
          _StatChip(
            label: 'Actual',
            value: totalActual == 0 ? '—' : formatMinutesLabel(totalActual),
            color: const Color(0xFF7C3AED),
          ),
          if (accuracy != null)
            _StatChip(
              label: 'Accuracy',
              value: '$accuracy%',
              color: _accuracyColor(accuracy),
            ),
        ],
      ),
    );
  }

  Color _accuracyColor(int accuracy) {
    if (accuracy >= 80 && accuracy <= 120) return const Color(0xFF16A34A);
    if (accuracy >= 60 && accuracy <= 140) return const Color(0xFFF59E0B);
    return const Color(0xFFDC2626);
  }
}

class _StatChip extends StatelessWidget {
  const _StatChip(
      {required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.8,
            color: Color(0xFF9CA3AF),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );
  }
}

Widget _settledOutcomeRow({
  required Todo todo,
  required SessionSettlement settlement,
  required int loggedMinutes,
  IconData? icon,
  bool addedDuringTheDay = false,
}) {
  final estimated = todo.timeEstimate;
  final actual = loggedMinutes;
  final isDone = settlement == SessionSettlement.done;
  final rowIcon = icon ??
      switch (settlement) {
        SessionSettlement.done => Icons.check_circle,
        SessionSettlement.next => Icons.east_rounded,
        SessionSettlement.waitingFor => Icons.hourglass_empty_rounded,
        SessionSettlement.someday => Icons.star_border,
      };
  return OutcomeRow(
    title: todo.title,
    priority: todo.priority,
    framed: true,
    backgroundColor: isDone ? const Color(0xFFF0FDF4) : Colors.white,
    borderColor: isDone ? const Color(0xFFD1FAE5) : const Color(0xFFE5E7EB),
    leading: Icon(
      rowIcon,
      size: 20,
      color: isDone ? const Color(0xFF16A34A) : const Color(0xFF6B7280),
    ),
    meta: estimated != null || actual > 0 || addedDuringTheDay
        ? Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (estimated != null || actual > 0)
                _TimeComparison(estimated: estimated, actual: actual),
              if (addedDuringTheDay) const AddedDuringTheDayTag(),
            ],
          )
        : null,
  );
}

class _TimeComparison extends StatelessWidget {
  const _TimeComparison({required this.estimated, required this.actual});

  final int? estimated;
  final int actual;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 12,
      children: [
        if (estimated != null)
          MetaChip(
            icon: Icons.timer_outlined,
            label: 'Est ${formatMinutesLabel(estimated!)}',
            color: const Color(0xFF2563EB),
          ),
        if (actual > 0)
          MetaChip(
            icon: Icons.history_toggle_off_outlined,
            label: 'Actual ${formatMinutesLabel(actual)}',
            color: _actualColor(estimated, actual),
          ),
      ],
    );
  }

  Color _actualColor(int? estimated, int actual) {
    if (estimated == null || estimated == 0) return const Color(0xFF7C3AED);
    final ratio = actual / estimated;
    if (ratio <= 1.2) return const Color(0xFF16A34A);
    if (ratio <= 1.5) return const Color(0xFFF59E0B);
    return const Color(0xFFDC2626);
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.2,
        color: Color(0xFF9CA3AF),
      ),
    );
  }
}
