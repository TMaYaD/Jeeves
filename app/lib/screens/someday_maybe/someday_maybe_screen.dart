import 'package:flutter/material.dart';

import '../../providers/gtd_lists_provider.dart';
import '../../widgets/outcome_multi_select.dart';
import '../common/gtd_list_screen.dart';

class SomedayMaybeScreen extends StatelessWidget {
  const SomedayMaybeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return GtdListScreen(
      provider: somedayMaybeProvider,
      emptyIcon: Icons.bedtime_outlined,
      emptyTitle: 'Nothing in Someday/Maybe',
      emptySubtitle: 'Park ideas you might revisit later here.',
      // A Sublist is where an Outcome waits, so the list that holds them
      // offers to file them under one.
      selectionActions: (ids) => [SublistBulkAction(selectedIds: ids)],
    );
  }
}
