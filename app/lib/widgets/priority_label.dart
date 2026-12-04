import 'package:flutter/material.dart';

import '../models/outcome_priority.dart';

/// The ink the Priority label's word is drawn in.
///
/// Dark enough on all three fills to clear WCAG AA (4.5:1) for body text.
const Color priorityInkColor = Color(0xFF1A1A2E);

/// The fill behind a Priority label's word.
///
/// The three fills come from the logo palette. None of them is red or amber,
/// which DESIGN.md reserves for other meanings.
Color priorityFillColor(OutcomePriority priority) => switch (priority) {
      OutcomePriority.high => const Color(0xFFFDBA74),
      OutcomePriority.medium => const Color(0xFFFDE68A),
      OutcomePriority.low => const Color(0xFF60A5FA),
    };

/// A small label carrying the Priority's word on that level's colour.
///
/// The label is read-only: no icon, no gesture. Energy uses the same three
/// words, so the label says which of the two it is.
class PriorityLabel extends StatelessWidget {
  const PriorityLabel({super.key, required this.priority});

  final OutcomePriority priority;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Priority: ${priority.label}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: priorityFillColor(priority),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          priority.label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: priorityInkColor,
          ),
        ),
      ),
    );
  }
}
