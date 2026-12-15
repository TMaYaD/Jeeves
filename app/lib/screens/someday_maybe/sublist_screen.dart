import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/gtd_lists_provider.dart';
import '../../widgets/outcome_multi_select.dart';
import '../common/gtd_list_screen.dart';

/// A Sublist's page: the Someday/Maybe Outcomes filed under that Sublist.
///
/// Reached from the drawer's Sublist rows, under Someday/Maybe. The list
/// answers the sidebar's filters exactly as Someday/Maybe does, and an
/// Outcome moves in and out of it without ever leaving Someday/Maybe.
class SublistScreen extends ConsumerWidget {
  const SublistScreen({super.key, required this.sublistTagId});

  /// The id of the Sublist's Tag.
  final String sublistTagId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return GtdListScreen(
      provider: sublistOutcomesProvider(sublistTagId),
      emptyIcon: Icons.bookmark_outlined,
      emptyTitle: 'Nothing in this Sublist',
      emptySubtitle: 'File an Outcome under this Sublist to see it here.',
      // The Outcomes here are already filed, so the action offers the way
      // back to the default Someday/Maybe list as much as the way in.
      selectionActions: (ids) => [SublistBulkAction(selectedIds: ids)],
    );
  }
}
