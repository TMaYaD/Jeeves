import 'package:flutter/material.dart';

/// The tri-state Select all / Deselect all control of a picker's header row.
///
/// The box shows how many of the rows on show are ticked: unchecked when
/// none is, a dash when some are, a tick when all are. A tap ticks every
/// visible row, or unticks them all once every one of them is ticked.
///
/// The control acts on the visible rows only. The screen decides which rows
/// are visible and keeps any ticks on the rows it hides.
class SelectAllCheckbox extends StatelessWidget {
  const SelectAllCheckbox({
    super.key,
    required this.visibleIds,
    required this.selectedIds,
    required this.onSelectAll,
    required this.onDeselectAll,
  });

  /// The ids of the rows on show, in the order they are shown.
  final Set<String> visibleIds;

  /// The ids of the ticked rows, whether they are on show or not.
  final Set<String> selectedIds;

  /// Ticks every visible row. A null callback disables the control.
  final VoidCallback? onSelectAll;

  /// Unticks every visible row. A null callback disables the control.
  final VoidCallback? onDeselectAll;

  /// How many of the rows on show are ticked.
  int get visibleSelectedCount =>
      visibleIds.where(selectedIds.contains).length;

  /// Whether every row on show is ticked.
  bool get allVisibleSelected =>
      visibleIds.isNotEmpty && visibleSelectedCount == visibleIds.length;

  /// The state of the box: unchecked, the dash, or ticked.
  bool? get value {
    if (visibleSelectedCount == 0) return false;
    return allVisibleSelected ? true : null;
  }

  /// What a tap does: untick the visible rows when all of them are ticked,
  /// tick them otherwise. Null when the control is disabled.
  VoidCallback? get action {
    if (visibleIds.isEmpty) return null;
    return allVisibleSelected ? onDeselectAll : onSelectAll;
  }

  /// The label the control carries, matching what a tap does.
  String get label => allVisibleSelected ? 'Deselect all' : 'Select all';

  @override
  Widget build(BuildContext context) {
    final onTap = action;
    return MergeSemantics(
      child: InkWell(
        onTap: onTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Checkbox(
              tristate: true,
              value: value,
              // The state above decides what a tap does, so the value the box
              // hands back is ignored.
              onChanged: onTap == null ? null : (_) => onTap(),
            ),
            Text(
              label,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
