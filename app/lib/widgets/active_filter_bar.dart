/// Shared active-filter strip shown below screen headers when a sidebar
/// filter is active.  Displays each selected Label as a dismissible [TagText],
/// the selected energy levels as one dismissible chip, the time-estimate
/// ceiling as another, and a "Clear all" link; renders nothing when no filter
/// is set.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/outcome_filter_provider.dart';
import '../providers/tag_filter_provider.dart';
import '../providers/tags_provider.dart';
import 'meta_chip.dart';
import 'tag_list.dart';

class ActiveFilterBar extends ConsumerWidget {
  const ActiveFilterBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedIds = ref.watch(tagFilterProvider);
    final selectedLevels = ref.watch(energyFilterProvider);
    final ceilingMinutes = ref.watch(timeEstimateCeilingMinutesProvider);
    if (!ref.watch(outcomeFilterActiveProvider)) {
      return const SizedBox.shrink();
    }

    final notifier = ref.read(tagFilterProvider.notifier);
    final allTags = ref.watch(contextTagsProvider).asData?.value ?? [];
    final selectedTags =
        allTags.where((t) => selectedIds.contains(t.id)).toList();

    return Container(
      // The strip fills the width, so its chips start at the left edge under
      // the title instead of being centred by the page's Column.
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFFF3F4F6))),
      ),
      child: TagList(
        tags: selectedTags,
        onDismiss: (tag) => notifier.toggle(tag.id),
        // One chip for the whole energy filter, however many levels it holds:
        // the levels are one filter, and dismissing it clears them all. The
        // time-estimate ceiling is one more chip, cleared on its own.
        leading: [
          if (selectedLevels.isNotEmpty)
            _FilterChip(
              chipKey: const Key('active_filter_energy'),
              icon: Icons.bolt_outlined,
              label: energyFilterLevels
                  .where(selectedLevels.contains)
                  .map(energyLevelLabel)
                  .join(', '),
              color: const Color(0xFF7C3AED),
              semanticsLabel: 'Clear energy filter',
              onDismiss: ref.read(energyFilterProvider.notifier).clear,
            ),
          if (ceilingMinutes != null)
            _FilterChip(
              chipKey: const Key('active_filter_time_estimate'),
              icon: Icons.timer_outlined,
              label: '≤ ${formatMinutesLabel(ceilingMinutes)}',
              color: const Color(0xFF2563EB),
              semanticsLabel: 'Clear time estimate filter',
              onDismiss:
                  ref.read(timeEstimateCeilingMinutesProvider.notifier).clear,
            ),
        ],
        trailing: GestureDetector(
          key: const Key('active_filter_clear_all'),
          onTap: () => clearOutcomeFilters(ref),
          child: const Text(
            'Clear all',
            style: TextStyle(
              fontSize: 11,
              color: Color(0xFF9CA3AF),
              decoration: TextDecoration.underline,
              decorationColor: Color(0xFF9CA3AF),
            ),
          ),
        ),
      ),
    );
  }
}

/// One filter's chip in the strip: what it selects, and a × that clears it.
class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.chipKey,
    required this.icon,
    required this.label,
    required this.color,
    required this.semanticsLabel,
    required this.onDismiss,
  });

  final Key chipKey;
  final IconData icon;
  final String label;
  final Color color;
  final String semanticsLabel;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticsLabel,
      child: GestureDetector(
        key: chipKey,
        onTap: onDismiss,
        child: MetaChip(
          icon: icon,
          label: label,
          color: color,
          trailing: Icon(Icons.close, size: 12, color: color),
        ),
      ),
    );
  }
}
