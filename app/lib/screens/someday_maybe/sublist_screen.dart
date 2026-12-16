import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/daos/tag_dao.dart' show sublistTagType;
import '../../providers/gtd_lists_provider.dart';
import '../../providers/tags_provider.dart';
import '../../widgets/outcome_multi_select.dart';
import '../common/gtd_list_screen.dart';

/// A Sublist's page: the Someday/Maybe Outcomes filed under that Sublist.
///
/// Reached from the drawer's Sublist rows, under Someday/Maybe. The list
/// answers the sidebar's filters exactly as Someday/Maybe does, and an
/// Outcome moves in and out of it without ever leaving Someday/Maybe.
///
/// When the Sublist is deleted or folded away — here or on another device —
/// the page leaves for the default Someday/Maybe list rather than render an
/// empty list under a blank title, asking the user to file Outcomes into a
/// Sublist that is gone. The Outcomes themselves are not lost: a Sublist that
/// goes leaves its Outcomes in the default list.
class SublistScreen extends ConsumerWidget {
  const SublistScreen({super.key, required this.sublistTagId});

  /// The id of the Sublist's Tag.
  final String sublistTagId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The Sublists the user made: a Sublist that is not among them has gone,
    // here or on another device. The list is empty while it is still loading,
    // and a page that has not loaded yet is not a page for a gone Sublist.
    final sublists =
        ref.watch(tagsByTypeProvider(sublistTagType)).asData?.value;
    if (sublists != null &&
        !sublists.any((sublist) => sublist.id == sublistTagId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) context.go('/someday-maybe');
      });
    }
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
