/// The one table every routing-destination picker reads.
///
/// Next Action, Waiting For, Someday, Done and Trash are the destinations a
/// user routes an Outcome to. Wherever the user picks one — the
/// clarify/review routing bar, the bulk status sheet, task detail's status
/// menu — it must look the same: one name, one glyph, one colour. Before
/// this table existed the same destination carried three names and three
/// glyphs, and one picker carried no colour at all.
///
/// The values here are the canonical set: the routing bar's, which is what
/// CONTEXT.md and DESIGN.md name the destinations. "Someday" is the
/// *destination*; "Someday/Maybe" stays the *List's* name (the drawer, the
/// list header, the Sublist chooser's default row).
///
/// The switch is exhaustive on purpose: a new [RoutingKind] cannot compile
/// without a style, so a new destination cannot ship nameless.
library;

import 'package:flutter/material.dart';

import '../models/routing_kind.dart';

/// How one routing destination looks: its name, its glyph and its colour.
@immutable
class RoutingDestinationStyle {
  const RoutingDestinationStyle({
    required this.label,
    required this.icon,
    required this.color,
  });

  /// The name the user reads — the destination's canonical name.
  final String label;

  /// The glyph the user sees beside the name.
  final IconData icon;

  /// The colour the glyph and the name carry.
  final Color color;
}

/// The canonical look of each [RoutingKind].
extension RoutingKindDestinationStyle on RoutingKind {
  RoutingDestinationStyle get destinationStyle => switch (this) {
        RoutingKind.nextAction => const RoutingDestinationStyle(
            label: 'Next Action',
            icon: Icons.check_circle_outline,
            color: Color(0xFF2563EB),
          ),
        RoutingKind.waitingFor => const RoutingDestinationStyle(
            label: 'Waiting For',
            icon: Icons.person_outlined,
            color: Color(0xFF7C3AED),
          ),
        RoutingKind.maybe => const RoutingDestinationStyle(
            label: 'Someday',
            icon: Icons.star_border,
            color: Color(0xFF6B7280),
          ),
        RoutingKind.done => const RoutingDestinationStyle(
            label: 'Done',
            icon: Icons.task_alt_outlined,
            color: Color(0xFF16A34A),
          ),
        RoutingKind.trash => const RoutingDestinationStyle(
            label: 'Trash',
            icon: Icons.delete_outline,
            color: Color(0xFFDC2626),
          ),
      };
}

/// Said by a single-item picker whose move was refused because the Outcome was
/// completed without the picker showing it.
const kOutcomeAlreadyDoneMessage = 'This Outcome is already done, so it was '
    'not moved. To reopen it, use Restore.';

