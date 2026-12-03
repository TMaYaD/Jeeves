import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/estimate.dart';
import '../../providers/outcome_filter_provider.dart';
import '../../widgets/meta_chip.dart';
import 'tag_cloud.dart';

/// The right-side filter sidebar (`Scaffold.endDrawer`), opened from the
/// title bar's pinned filter slot.
///
/// It holds the **Energy** and **Time estimate** sections, the Label cloud —
/// the same widget the navigation drawer used to carry — and the sidebar's
/// own **Clear all** control. The drawer now only navigates; filtering is
/// reachable from the screen being filtered.
class FilterSidebar extends ConsumerWidget {
  const FilterSidebar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filterActive = ref.watch(outcomeFilterActiveProvider);
    final energyLevels = ref.watch(energyFilterProvider);
    final ceilingMinutes = ref.watch(timeEstimateCeilingMinutesProvider);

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
            // Energy and Time estimate come first: chips of fixed height, so a
            // long Label cloud can never push them out of reach.
            const _SectionHeading(
              icon: Icons.bolt_outlined,
              label: 'Energy',
              color: _energyColor,
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final level in energyFilterLevels)
                    _OptionChip(
                      chipKey: Key('energy_filter_$level'),
                      label: energyLevelLabel(level),
                      color: _energyColor,
                      selected: energyLevels.contains(level),
                      onSelected: () => ref
                          .read(energyFilterProvider.notifier)
                          .toggle(level),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const _SectionHeading(
              icon: Icons.timer_outlined,
              label: 'Time estimate',
              color: _timeEstimateColor,
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final minutes in kEstimateOptionsMinutes)
                    _OptionChip(
                      chipKey: Key('time_estimate_filter_$minutes'),
                      label: '≤ ${formatMinutesLabel(minutes)}',
                      color: _timeEstimateColor,
                      selected: ceilingMinutes == minutes,
                      onSelected: () => ref
                          .read(timeEstimateCeilingMinutesProvider.notifier)
                          .toggle(minutes),
                    ),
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

const _energyColor = Color(0xFF7C3AED);
const _timeEstimateColor = Color(0xFF2563EB);

/// A section heading: an icon in the section's colour, then the label.
class _SectionHeading extends StatelessWidget {
  const _SectionHeading({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.2,
              color: Color(0xFF9CA3AF),
            ),
          ),
        ],
      ),
    );
  }
}

/// One option in a sidebar section: a chip in the section's colour, selected
/// while the option is part of the filter.
class _OptionChip extends StatelessWidget {
  const _OptionChip({
    required this.chipKey,
    required this.label,
    required this.color,
    required this.selected,
    required this.onSelected,
  });

  final Key chipKey;
  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    return FilterChip(
      key: chipKey,
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.bold : FontWeight.w500,
          color: selected ? color : const Color(0xFF374151),
        ),
      ),
      selected: selected,
      // The chip is coloured when it is on; the checkmark would say so twice,
      // and FilterChip still gives a screen reader the selected state.
      showCheckmark: false,
      onSelected: (_) => onSelected(),
      backgroundColor: Colors.white,
      selectedColor: color.withValues(alpha: 0.15),
      side: BorderSide(
        color: selected ? color : const Color(0xFFE5E7EB),
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}
