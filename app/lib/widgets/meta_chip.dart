import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'timeboxed_glyph.dart';

/// User-facing label for an energy level. Falls back to the raw value so an
/// unknown level from a newer client renders as itself rather than vanishing.
String energyLevelLabel(String level) => switch (level) {
  'low' => 'Low',
  'medium' => 'Medium',
  'high' => 'High',
  _ => level,
};

/// User-facing label for a duration in minutes: `45m`, `2h`, `1h 30m`.
String formatMinutesLabel(int minutes) {
  final hours = minutes ~/ 60;
  final remainder = minutes % 60;
  if (hours == 0) return '${remainder}m';
  if (remainder == 0) return '${hours}h';
  return '${hours}h ${remainder}m';
}

/// The due date's local calendar day, in the shared display format.
String formatDueDateLabel(DateTime dueDate) =>
    DateFormat('MMM d, y').format(dueDate.toLocal());

/// Read-only Outcome attributes in energy, estimate, logged, due order.
/// Omit an attribute by leaving its value null; zero is a present duration.
///
/// [placeName] is the name of the Place the Outcome's current Action is at.
/// It comes last, and only where the surface asks for it: the Next list
/// shows it (issue #55), every other surface leaves it out.
class OutcomeMetaLine extends StatelessWidget {
  const OutcomeMetaLine({
    super.key,
    this.energyLevel,
    this.timeEstimateMinutes,
    this.timeLoggedMinutes,
    this.dueDate,
    this.placeName,
    this.muted = false,
    this.timeboxed = false,
  });

  final String? energyLevel;
  final int? timeEstimateMinutes;
  final int? timeLoggedMinutes;
  final DateTime? dueDate;

  /// The name of the Place the Outcome is at, when the surface shows it.
  final String? placeName;
  final bool muted;

  /// Whether the estimate is a limit rather than a guess (issue #923). The
  /// mark rides the estimate chip, so it is only ever seen where the
  /// estimate is.
  final bool timeboxed;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      if (energyLevel != null)
        MetaChip(
          icon: Icons.bolt_outlined,
          label: energyLevelLabel(energyLevel!),
          color: muted ? const Color(0xFFBDBDBD) : const Color(0xFF7C3AED),
        ),
      if (timeEstimateMinutes != null)
        MetaChip(
          icon: Icons.timer_outlined,
          label: formatMinutesLabel(timeEstimateMinutes!),
          color: muted ? const Color(0xFFBDBDBD) : const Color(0xFF2563EB),
          trailing: timeboxed
              ? TimeboxedGlyph(color: muted ? const Color(0xFFBDBDBD) : null)
              : null,
        ),
      if (timeLoggedMinutes != null)
        MetaChip(
          icon: Icons.history_toggle_off_outlined,
          label: formatMinutesLabel(timeLoggedMinutes!),
          color: muted ? const Color(0xFFBDBDBD) : const Color(0xFF16A34A),
        ),
      if (dueDate != null)
        MetaChip(
          icon: Icons.event_outlined,
          label: formatDueDateLabel(dueDate!),
          color: muted ? const Color(0xFFBDBDBD) : const Color(0xFFDC2626),
        ),
      if (placeName != null)
        MetaChip(
          icon: Icons.place_outlined,
          label: placeName!,
          color: muted ? const Color(0xFFBDBDBD) : const Color(0xFF6B7280),
        ),
    ],
  );
}

/// The "from HH:MM" mark on an Outcome whose time opens later in the day
/// being planned.
///
/// One chip for every surface that offers such an Outcome — Up Next and
/// "Add to Today's Plan" — so the mark cannot differ between them.
class OpensLaterChip extends StatelessWidget {
  const OpensLaterChip({super.key, required this.opensAt});

  /// The instant the Outcome's time opens.
  final DateTime opensAt;

  @override
  Widget build(BuildContext context) => MetaChip(
    icon: Icons.schedule,
    label: 'from ${_formatClockTime(opensAt)}',
    color: const Color(0xFF6B7280),
  );
}

/// The clock of an instant on the wall, zero-padded and 24-hour: `09:05`.
///
/// The instant already carries the clock to show: the phone's for an Action's
/// own time, and the Place's for a Place's hours. Converting it to the local
/// clock would move a Place's opening time to another hour.
String _formatClockTime(DateTime time) {
  final hour = time.hour.toString().padLeft(2, '0');
  final minute = time.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

/// A small read-only attribute chip: an icon, a label, and a tinted background
/// in the attribute's colour.
///
/// **Read-only by construction.** It contains no [GestureDetector], [InkWell],
/// [IconButton] or [TextField], so a chip can never become an accidental tap
/// target. Surfaces that want the chip to be tappable put the gesture on an
/// *ancestor* covering the whole row, which is what keeps the affordance
/// obvious — the row is the target, not the chip.
///
/// Used by the Outcome peek sheet's attribute strip and the Plan section's
/// planned rows.
class MetaChip extends StatelessWidget {
  const MetaChip({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final Color color;

  /// A mark after the label — the Timeboxed glyph on the estimate chip.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        // Chips sit at 4px on the canonical 2/4/6 scale (DESIGN.md §Roundedness).
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          // The label takes the width the chip has left. A row hands its
          // non-flex children unbounded width, so a long label — a Place name
          // the user wrote — would push the chip past the row it sits in.
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: color,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 4),
            trailing!,
          ],
        ],
      ),
    );
  }
}
