import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/search_query.dart';
import '../../../providers/search_provider.dart';

/// Horizontal scrolling row of filter chips for structured search parameters.
///
/// Neither the energy levels nor the time estimate are here: they belong to
/// the filter sidebar, which narrows the search on top of the term.
class SearchFilterBar extends ConsumerWidget {
  const SearchFilterBar({super.key, required this.query});

  final SearchQuery query;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          _IncludeDoneChip(query: query),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Include done toggle
// ---------------------------------------------------------------------------

class _IncludeDoneChip extends ConsumerWidget {
  const _IncludeDoneChip({required this.query});

  final SearchQuery query;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FilterChip(
      label: const Text('Include Done', style: TextStyle(fontSize: 12)),
      selected: query.includeDone,
      selectedColor: const Color(0xFFEFF6FF),
      checkmarkColor: const Color(0xFF2563EB),
      onSelected: (v) {
        ref.read(searchQueryProvider.notifier).update(
              ref.read(searchQueryProvider).copyWith(includeDone: v),
            );
      },
    );
  }
}
