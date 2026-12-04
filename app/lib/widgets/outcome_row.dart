import 'package:flutter/material.dart';

import '../models/outcome_priority.dart';
import 'meta_chip.dart';
import 'priority_label.dart';

/// Compact Outcome representation. Surfaces own routing and actions; the row
/// owns the layout and the gesture covering its read-only attributes.
class OutcomeRow extends StatelessWidget {
  const OutcomeRow({
    super.key,
    required this.title,
    required this.priority,
    this.leading,
    this.secondary,
    this.meta,
    this.trailing,
    this.energyLevel,
    this.timeEstimateMinutes,
    this.timeLoggedMinutes,
    this.dueDate,
    this.placeName,
    this.muted = false,
    this.struck = false,
    this.framed = false,
    this.titleStyle,
    this.backgroundColor,
    this.borderColor,
    this.onTap,
    this.onLongPress,
  });

  final String title;
  final Widget? leading;
  final Widget? secondary;
  final Widget? meta;
  final Widget? trailing;
  final String? energyLevel;
  final int? timeEstimateMinutes;
  final int? timeLoggedMinutes;
  final DateTime? dueDate;

  /// The Outcome's stored Priority rank, or null when it has none.
  ///
  /// Required so that a row cannot silently forget to show it: the number is
  /// what the row reads, and a number outside the known ranks shows no label
  /// rather than a guessed one.
  final int? priority;

  /// The name of the Place the Outcome is at, when the surface shows it.
  final String? placeName;
  final bool muted;
  final bool struck;
  final bool framed;
  final TextStyle? titleStyle;
  final Color? backgroundColor;
  final Color? borderColor;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final priorityLevel = OutcomePriority.fromStoredRank(priority);
    final hasDefaultMeta = energyLevel != null ||
        timeEstimateMinutes != null ||
        timeLoggedMinutes != null ||
        dueDate != null ||
        placeName != null;
    final hasMeta = meta != null || priorityLevel != null || hasDefaultMeta;
    final end =
        trailing ??
        (onTap == null
            ? null
            : const Icon(Icons.chevron_right, color: Color(0xFF9CA3AF)));
    final titleTextStyle =
        const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Color(0xFF1A1A2E),
            )
            .merge(titleStyle)
            .copyWith(
              color: muted || struck
                  ? const Color(0xFF9CA3AF)
                  : titleStyle?.color,
              decoration: struck
                  ? TextDecoration.lineThrough
                  : titleStyle?.decoration,
            );
    Widget content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 12)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: titleTextStyle),
                    if (secondary != null) ...[
                      const SizedBox(height: 4),
                      secondary!,
                    ],
                  ],
                ),
              ),
              if (end != null) ...[const SizedBox(width: 8), end],
            ],
          ),
          if (hasMeta) ...[
            const SizedBox(height: 4),
            // The Priority label comes first on the metadata line, so the row
            // reads "how much does this matter" before "how big is it".
            if (priorityLevel == null)
              meta ??
                  OutcomeMetaLine(
                    energyLevel: energyLevel,
                    timeEstimateMinutes: timeEstimateMinutes,
                    timeLoggedMinutes: timeLoggedMinutes,
                    dueDate: dueDate,
                    placeName: placeName,
                  )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                // The label and the chips share a vertical centre line. The
                // runs themselves stay on the row's left edge: centring them
                // would float the label over the middle of the row whenever
                // the metadata wraps onto a line of its own.
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  PriorityLabel(priority: priorityLevel),
                  if (meta != null)
                    meta!
                  else if (hasDefaultMeta)
                    OutcomeMetaLine(
                      energyLevel: energyLevel,
                      timeEstimateMinutes: timeEstimateMinutes,
                      timeLoggedMinutes: timeLoggedMinutes,
                      dueDate: dueDate,
                      placeName: placeName,
                    ),
                ],
              ),
          ],
        ],
      ),
    );
    if (onTap != null) {
      content = InkWell(onTap: onTap, onLongPress: onLongPress, child: content);
    } else if (onLongPress != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: onLongPress,
        child: content,
      );
    }
    if (!framed) {
      return Material(type: MaterialType.transparency, child: content);
    }
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: backgroundColor ?? Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: borderColor ?? const Color(0xFFE5E7EB)),
      ),
      clipBehavior: Clip.antiAlias,
      child: content,
    );
  }
}
