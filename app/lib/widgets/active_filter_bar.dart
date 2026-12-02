/// Shared active-filter strip shown below screen headers when a sidebar
/// filter is active.  Displays each selected Label as a dismissible [TagText],
/// the selected energy levels as one dismissible chip, and a "Clear all" link;
/// renders nothing when no filter is set.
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
    if (!ref.watch(outcomeFilterActiveProvider)) {
      return const SizedBox.shrink();
    }

    final notifier = ref.read(tagFilterProvider.notifier);
    final allTags = ref.watch(contextTagsProvider).asData?.value ?? [];
    final selectedTags =
        allTags.where((t) => selectedIds.contains(t.id)).toList();

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFFF3F4F6))),
      ),
      child: TagList(
        tags: selectedTags,
        onDismiss: (tag) => notifier.toggle(tag.id),
        // One chip for the whole energy filter, however many levels it holds:
        // the levels are one filter, and dismissing it clears them all.
        leading: selectedLevels.isEmpty ? null : _EnergyFilterChip(
          levels: selectedLevels,
          onDismiss: ref.read(energyFilterProvider.notifier).clear,
        ),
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

/// The strip's energy chip: the selected levels, and a × that clears them.
class _EnergyFilterChip extends StatelessWidget {
  const _EnergyFilterChip({required this.levels, required this.onDismiss});

  final Set<String> levels;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    const purple = Color(0xFF7C3AED);
    // The levels are listed lowest first, whatever order they were picked in.
    final label = energyFilterLevels
        .where(levels.contains)
        .map(energyLevelLabel)
        .join(', ');

    return Semantics(
      button: true,
      label: 'Clear energy filter',
      child: GestureDetector(
        key: const Key('active_filter_energy'),
        onTap: onDismiss,
        child: MetaChip(
          icon: Icons.bolt_outlined,
          label: label,
          color: purple,
          trailing: const Icon(Icons.close, size: 12, color: purple),
        ),
      ),
    );
  }
}
