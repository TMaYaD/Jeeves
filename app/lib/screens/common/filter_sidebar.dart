import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/tag_filter_provider.dart';
import 'tag_cloud.dart';

/// The right-side filter sidebar (`Scaffold.endDrawer`), opened from the
/// title bar's pinned filter slot.
///
/// It holds the Label cloud — the same widget the navigation drawer used to
/// carry — and the sidebar's own **Clear all** control. The drawer now only
/// navigates; filtering is reachable from the screen being filtered.
class FilterSidebar extends ConsumerWidget {
  const FilterSidebar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedIds = ref.watch(tagFilterProvider);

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
                  if (selectedIds.isNotEmpty)
                    TextButton(
                      key: const Key('filter_sidebar_clear_all'),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: ref.read(tagFilterProvider.notifier).clear,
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
