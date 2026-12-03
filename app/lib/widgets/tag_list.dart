/// Collection renderer for tags — the only permitted way to display a list
/// of tags in the app.  Every tag is rendered exclusively via [TagText].
library;

import 'package:flutter/material.dart';

import '../database/gtd_database.dart';
import 'tag_text.dart';

/// Renders [tags] as a [Wrap] of [TagText] widgets.
///
/// All interaction (tap, long-press, dismiss) is forwarded to the tag-level
/// callbacks so call-sites never construct chip widgets directly.
class TagList extends StatelessWidget {
  const TagList({
    super.key,
    required this.tags,
    this.selectedIds = const {},
    this.counts,
    this.fontSizes,
    this.onTap,
    this.onLongPress,
    this.onDismiss,
    this.leading = const [],
    this.trailing,
    this.spacing = 6,
    this.runSpacing = 4,
  });

  final List<Tag> tags;

  /// IDs of tags to render as a badge.
  final Set<String> selectedIds;

  /// Optional per-tag count displayed as ` (n)` suffix when > 0.
  final Map<String, int>? counts;

  /// Optional per-tag font size in sp, keyed by tag id; unlisted tags use
  /// [TagText]'s default.
  final Map<String, double>? fontSizes;

  final void Function(Tag tag)? onTap;
  final void Function(Tag tag)? onLongPress;

  /// When provided, each tag renders a × dismiss button.
  final void Function(Tag tag)? onDismiss;

  /// Widgets placed before all tag items (e.g. the energy and time-estimate
  /// filters' own chips).
  final List<Widget> leading;

  /// Optional widget appended after all tag items (e.g. an add button).
  final Widget? trailing;

  final double spacing;
  final double runSpacing;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: spacing,
      runSpacing: runSpacing,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ...leading,
        for (final tag in tags)
          TagText(
            key: Key('tag_chip_${tag.id}'),
            tag: tag,
            selected: selectedIds.contains(tag.id),
            trailingCount: counts?[tag.id],
            fontSize: fontSizes?[tag.id] ?? 13,
            onTap: onTap != null ? () => onTap!(tag) : null,
            onLongPress: onLongPress != null ? () => onLongPress!(tag) : null,
            onDismiss: onDismiss != null ? () => onDismiss!(tag) : null,
          ),
        ?trailing,
      ],
    );
  }
}
