import 'dart:async';

// The Drift `Action` row type (issue #475) collides with Material's
// `Action<Intent>` widget class; this file uses no Material `Action`, so hide
// it and keep the domain type.
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../models/outcome_priority.dart';
import '../models/timeboxed.dart';
import '../providers/clock_provider.dart';
import '../providers/task_detail_provider.dart';
import 'meta_chip.dart';
import 'outcome_attribute_editors.dart';
import 'place_chip.dart';
import 'priority_label.dart';
import 'time_context_sheet.dart';
import 'timeboxed_glyph.dart';

/// Editable Outcome metadata in Priority, energy, estimate, logged time, due
/// order. Unset editable values retain their prompts; optional logged time is
/// read-only.
class OutcomeAttributeStrip extends StatelessWidget {
  const OutcomeAttributeStrip({
    super.key,
    this.energyLevel,
    this.timeEstimateMinutes,
    this.timeLoggedMinutes,
    this.dueDate,
    this.timeContextChip,
    this.placeChip,
    this.timeboxed = false,
    this.priority,
    required this.onPriorityTap,
    required this.onEnergyTap,
    required this.onEstimateTap,
    required this.onDueTap,
    required this.onClearDue,
    this.keyPrefix = 'outcome_attribute',
  });

  final String? energyLevel;
  final int? timeEstimateMinutes;
  final AsyncValue<int>? timeLoggedMinutes;
  final DateTime? dueDate;

  /// Whether the estimate is a limit rather than a guess (issue #923). The
  /// mark rides the estimate tag, so it is only ever seen where the
  /// estimate is.
  final bool timeboxed;

  /// The Time context chip, shown between logged time and due date when given.
  final Widget? timeContextChip;

  /// The Place chip, shown beside the Time context chip when given (issue #55).
  final Widget? placeChip;

  /// The Outcome's stored Priority rank, or null when it has none. The chip
  /// shows the level's own label when it is set, and a prompt when it is not.
  final int? priority;

  final VoidCallback onPriorityTap;
  final VoidCallback onEnergyTap;
  final VoidCallback onEstimateTap;
  final VoidCallback onDueTap;
  final VoidCallback onClearDue;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final priorityLevel = OutcomePriority.fromStoredRank(priority);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _TapChip(
          key: Key('${keyPrefix}_priority'),
          onTap: onPriorityTap,
          child: priorityLevel != null
              ? PriorityLabel(priority: priorityLevel)
              : const MetaChip(
                  icon: Icons.label_important_outline,
                  label: 'Priority',
                  color: Color(0xFF9CA3AF),
                ),
        ),
        _TapChip(
          key: Key('${keyPrefix}_energy'),
          onTap: onEnergyTap,
          child: MetaChip(
            icon: Icons.bolt_outlined,
            label: energyLevel != null
                ? energyLevelLabel(energyLevel!)
                : 'Energy',
            color: energyLevel != null
                ? const Color(0xFF7C3AED)
                : const Color(0xFF9CA3AF),
          ),
        ),
        _TapChip(
          key: Key('${keyPrefix}_time'),
          onTap: onEstimateTap,
          child: MetaChip(
            icon: Icons.timer_outlined,
            label: timeEstimateMinutes != null
                ? formatMinutesLabel(timeEstimateMinutes!)
                : 'Set',
            color: timeEstimateMinutes != null
                ? const Color(0xFF2563EB)
                : const Color(0xFF9CA3AF),
            trailing: timeboxed ? const TimeboxedGlyph() : null,
          ),
        ),
        if (timeLoggedMinutes != null)
          _TimeLoggedChip(value: timeLoggedMinutes!),
        ?timeContextChip,
        ?placeChip,
        _TapChip(
          key: Key('${keyPrefix}_due'),
          onTap: onDueTap,
          child: MetaChip(
            icon: Icons.event_outlined,
            label: dueDate != null ? formatDueDateLabel(dueDate!) : 'Due',
            color: dueDate != null
                ? const Color(0xFFDC2626)
                : const Color(0xFF9CA3AF),
          ),
        ),
        if (dueDate != null)
          InkResponse(
            key: Key('${keyPrefix}_due_clear'),
            onTap: onClearDue,
            radius: 16,
            child: const Tooltip(
              message: 'Clear date',
              child: Padding(
                padding: EdgeInsets.all(4),
                child: Icon(Icons.close, size: 16, color: Color(0xFF9CA3AF)),
              ),
            ),
          ),
      ],
    );
  }
}

class _TapChip extends StatelessWidget {
  const _TapChip({super.key, required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: child,
    );
  }
}

/// The time-logged chip. Renders a subtle placeholder while the one-shot read
/// resolves; `0` shows as "no time logged yet".
class _TimeLoggedChip extends StatelessWidget {
  const _TimeLoggedChip({required this.value});

  final AsyncValue<int> value;

  @override
  Widget build(BuildContext context) {
    const color = Color(0xFF16A34A);
    final label = value.when(
      data: (minutes) =>
          minutes <= 0 ? 'No time logged yet' : formatMinutesLabel(minutes),
      loading: () => '…',
      error: (_, _) => '—',
    );
    return MetaChip(
      icon: Icons.history_toggle_off_outlined,
      label: label,
      color: color,
    );
  }
}

/// The attribute strip bound to a stored Outcome: it reads the Outcome's
/// current Action, opens the shared editors and writes through
/// [TaskDetailNotifier].
///
/// Task detail and Peek both build this, so the two surfaces cannot drift
/// apart (issue #1524). [OutcomeAttributeStrip] stays presentational for the
/// surfaces with no stored Outcome to bind to — a draft, say.
class BoundOutcomeAttributeStrip extends ConsumerWidget {
  const BoundOutcomeAttributeStrip({
    super.key,
    required this.outcome,
    required this.keyPrefix,
    this.timeLoggedMinutes,
  });

  /// The row the caller already holds. Peek passes its first-frame row until
  /// the stream resolves, so the strip never flashes empty prompts.
  final Todo outcome;

  /// 'outcome_attribute' on Task detail, 'outcome_peek' on Peek; keeps the
  /// test keys of the surface that builds the strip.
  final String keyPrefix;

  /// Shown only when given. Peek passes its time-logged read; Task detail
  /// passes none.
  final AsyncValue<int>? timeLoggedMinutes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The Timeboxed switch lives on the Action, not the Outcome (issue #923),
    // so the mark on the estimate tag is read from the current Action.
    final action = ref.watch(currentActionProvider(outcome.id)).value;
    // The limit is the Action's own estimate — that is what the limit is
    // derived from — so the mark follows the Action, not the Outcome's
    // mirror.
    final timeboxed = isTimeboxedAction(
      timeboxed: action?.timeboxed,
      timeEstimate: action?.timeEstimate,
    );

    return OutcomeAttributeStrip(
      energyLevel: outcome.energyLevel,
      priority: outcome.priority,
      timeEstimateMinutes: outcome.timeEstimate,
      timeboxed: timeboxed,
      dueDate: outcome.dueDate,
      timeLoggedMinutes: timeLoggedMinutes,
      timeContextChip: TimeContextChip(outcomeId: outcome.id),
      placeChip: PlaceChip(outcomeId: outcome.id),
      keyPrefix: keyPrefix,
      onPriorityTap: () {
        // Captured now so the open sheet keeps writing to the Outcome it
        // displays.
        final notifier = ref.read(taskDetailNotifierProvider(outcome.id));
        showOutcomePrioritySheet(
          context,
          onSelect: (level) => notifier.updatePriority(level).ignore(),
          current: OutcomePriority.fromStoredRank(outcome.priority),
        );
      },
      onEnergyTap: () {
        // Captured now so the open sheet keeps writing to the Outcome it
        // displays.
        final notifier = ref.read(taskDetailNotifierProvider(outcome.id));
        showOutcomeEnergyLevelSheet(
          context,
          onSet: (level) => notifier.setEnergyLevel(level).ignore(),
          onClear: () => notifier.clearEnergyLevel().ignore(),
          current: outcome.energyLevel,
        );
      },
      onEstimateTap: () {
        // Captured now so the open sheet keeps writing to the Outcome it
        // displays.
        final notifier = ref.read(taskDetailNotifierProvider(outcome.id));
        showOutcomeTimeEstimateSheet(
          context,
          notifier,
          current: outcome.timeEstimate,
          actionText: action?.actionText ?? outcome.title,
          actionId: action?.id,
          // The switch reads as the limit does: on only when there is an
          // estimate to limit.
          timeboxed: timeboxed,
        );
      },
      onDueTap: () async {
        // The notifier is read before the picker opens: the sheet it opens
        // must keep writing to the Outcome it displays.
        final notifier = ref.read(taskDetailNotifierProvider(outcome.id));
        final picked = await pickOutcomeDueDate(
          context,
          outcome.dueDate,
          now: ref.read(clockProvider)(),
        );
        if (picked != null) {
          unawaited(notifier.setDueDate(picked));
        }
      },
      onClearDue: () {
        final notifier = ref.read(taskDetailNotifierProvider(outcome.id));
        unawaited(notifier.clearDueDate());
      },
    );
  }
}
