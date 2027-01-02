import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../providers/gtd_lists_provider.dart';
import '../../providers/tags_provider.dart';
import '../common/gtd_list_screen.dart';

/// A Folder's page: every active Outcome tagged with the Folder, whatever
/// its Intent (issue #703). Reached from the drawer's FOLDERS section.
///
/// When the Folder is merged away or deleted — here or on another device —
/// the page leaves for Next Actions rather than render an empty list under a
/// blank title.
class FolderScreen extends ConsumerWidget {
  const FolderScreen({super.key, required this.folderTagId});

  final String folderTagId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final folders = ref.watch(folderTagsProvider).asData?.value;
    if (folders != null && !folders.any((t) => t.id == folderTagId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) context.go('/next-actions');
      });
    }
    return GtdListScreen(
      provider: folderOutcomesProvider(folderTagId),
      emptyIcon: Icons.folder_outlined,
      emptyTitle: 'No Outcomes in this folder',
      emptySubtitle: 'Assign an Outcome to this folder to see it here.',
      // The Outcomes of a Project stand together under its name (#1342).
      groupByProject: true,
    );
  }
}
