import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/outcome_filter_provider.dart';
import '../../widgets/meta_chip.dart';
import 'tag_cloud.dart';

/// The right-side filter sidebar (`Scaffold.endDrawer`), opened from the
/// title bar's pinned filter slot.
///
/// It holds the **Energy** section, the Label cloud — the same widget the
/// navigation drawer used to carry — and the sidebar's own **Clear all**
/// control. The drawer now only navigates; filtering is reachable from the
/// screen being filtered.
class FilterSidebar extends ConsumerWidget {
  const FilterSidebar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filterActive = ref.watch(outcomeFilterActiveProvider);

    return Drawer(
      key: const Key('filter_sidebar'),
      backgroundColor: Colors.white,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 16),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: [
                  const Text(
                    'Filter',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  const Spacer(),
                  // Only while something is selected — the same condition the
                  // old "Clear filters" button had.
                  if (filterActive)
                    TextButton(
                      key: const Key('filter_sidebar_clear_all'),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => clearOutcomeFilters(ref),
                      child: const Text(
                        'Clear all',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF6B7280),
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            // Energy comes first: three chips of fixed height, so a long Label
            // cloud can never push them out of reach.
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: [
                  Icon(Icons.bolt_outlined, size: 14, color: Color(0xFF7C3AED)),
                  SizedBox(width: 6),
                  Text(
                    'Energy',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.2,
                      color: Color(0xFF9CA3AF),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final level in energyFilterLevels)
                    _EnergyFilterChip(level: level),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                'Labels',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.2,
                  color: Color(0xFF9CA3AF),
                ),
              ),
            ),
            const SizedBox(height: 8),
            // The cloud carries its own 24dp horizontal padding, so the chips
            // line up under the heading above.
            const TagCloud(),
          ],
        ),
      ),
    );
  }
}

/// One energy level in the sidebar: a chip that is selected while the level
/// is part of the filter.
class _EnergyFilterChip extends ConsumerWidget {
  const _EnergyFilterChip({required this.level});

  final String level;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(energyFilterProvider).contains(level);
    const purple = Color(0xFF7C3AED);

    return FilterChip(
      key: Key('energy_filter_$level'),
      label: Text(
        energyLevelLabel(level),
        style: TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.bold : FontWeight.w500,
          color: selected ? purple : const Color(0xFF374151),
        ),
      ),
      selected: selected,
      // The chip is purple when it is on; the checkmark would say so twice,
      // and FilterChip still gives a screen reader the selected state.
      showCheckmark: false,
      onSelected: (_) => ref.read(energyFilterProvider.notifier).toggle(level),
      backgroundColor: Colors.white,
      selectedColor: purple.withValues(alpha: 0.15),
      side: BorderSide(
        color: selected ? purple : const Color(0xFFE5E7EB),
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}
