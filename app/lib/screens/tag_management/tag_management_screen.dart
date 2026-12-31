import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/gtd_database.dart' show Tag, folderTagType;
import '../../providers/sublist_review_provider.dart';
import '../../providers/synced_preferences_provider.dart';
import '../../providers/tags_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/capture/capture_action.dart';
import '../common/tag_management_sheet.dart';

/// The kinds of entry the user can manage from Settings. Each maps to a
/// `tags.type` value: Labels are `context` rows, Projects `project`, People
/// `person`, Sublists `sublist`.
enum TagManagementKind {
  tags(
    type: 'context',
    routePath: '/manage/tags',
    title: 'Labels',
    emptyText: 'No labels yet.',
  ),
  projects(
    type: folderTagType,
    routePath: '/manage/projects',
    title: 'Folders',
    emptyText: 'No folders yet.',
  ),
  people(
    type: 'person',
    routePath: '/manage/people',
    title: 'People',
    emptyText: 'No people yet.',
  ),
  sublists(
    type: 'sublist',
    routePath: '/manage/sublists',
    title: 'Sublists',
    emptyText: 'No Sublists yet.',
  );

  const TagManagementKind({
    required this.type,
    required this.routePath,
    required this.title,
    required this.emptyText,
  });

  final String type;
  final String routePath;
  final String title;
  final String emptyText;
}

/// A list of every entry of one [TagManagementKind], each with its active
/// Outcome count. Tapping a row opens [TagManagementSheet] — rename, merge into
/// another entry of the same kind, or delete.
///
/// The Sublists are the one kind the user can put in order: their list is a
/// reorderable one, and a drag writes the order the nav draws them in.
class TagManagementScreen extends ConsumerWidget {
  const TagManagementScreen({super.key, required this.kind});

  final TagManagementKind kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (kind == TagManagementKind.sublists) {
      return _SublistManagementScreen(kind: kind);
    }
    final entries = ref.watch(tagsWithCountByTypeProvider(kind.type));
    return Scaffold(
      appBar: AppTitleBar(
        title: kind.title,
        pinnedAction: captureAction(context),
      ),
      backgroundColor: Colors.white,
      body: entries.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, s) => Center(child: Text('Could not load ${kind.title.toLowerCase()}')),
        data: (rows) {
          if (rows.isEmpty) {
            return Center(
              child: Text(
                kind.emptyText,
                key: const Key('tag_management_empty'),
                style: const TextStyle(color: Color(0xFF9CA3AF)),
              ),
            );
          }
          return ListView.builder(
            itemCount: rows.length,
            itemBuilder: (_, i) {
              final row = rows[i];
              return ListTile(
                key: Key('tag_management_row_${row.tag.id}'),
                title: Text(
                  row.tag.name,
                  style: const TextStyle(
                      fontWeight: FontWeight.w500, color: Color(0xFF374151)),
                ),
                trailing: Text(
                  '${row.count}',
                  style: const TextStyle(color: Color(0xFF9CA3AF)),
                ),
                onTap: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  shape: const RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.vertical(top: Radius.circular(16)),
                  ),
                  builder: (_) => TagManagementSheet(tag: row.tag),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// The Sublists the user made, in the order they put them in.
///
/// The list is reorderable, and a drag writes that order: the nav draws the
/// Sublists in it, and the Someday/Maybe chooser offers them in it.
class _SublistManagementScreen extends ConsumerWidget {
  const _SublistManagementScreen({required this.kind});

  final TagManagementKind kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sublists = ref.watch(tagsByTypeProvider(kind.type));
    // The count of each Sublist's active Outcomes, counted off the links and
    // not off a list: a Sublist's row says how many Outcomes hold it, so an
    // Outcome promoted to Next still counts, and the sidebar's filters cannot
    // hide one from the number.
    final counts = ref.watch(tagsWithCountByTypeProvider(kind.type));
    // How often each Sublist is reviewed in the Weekly Review. A Sublist
    // nobody has said otherwise is reviewed in every review.
    final preferences =
        ref.watch(syncedPreferencesProvider).value ?? const SyncedPreferences({});
    return Scaffold(
      appBar: AppTitleBar(
        title: kind.title,
        pinnedAction: captureAction(context),
      ),
      backgroundColor: Colors.white,
      body: sublists.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, s) =>
            Center(child: Text('Could not load ${kind.title.toLowerCase()}')),
        data: (_) {
          final ordered = ref.watch(orderedSublistsProvider);
          final countById = {
            for (final row in counts.value ?? const <TagWithCount>[])
              row.tag.id: row.count,
          };
          if (ordered.isEmpty) {
            return Center(
              child: Text(
                kind.emptyText,
                key: const Key('tag_management_empty'),
                style: const TextStyle(color: Color(0xFF9CA3AF)),
              ),
            );
          }
          return ReorderableListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: ordered.length,
            // onReorderItem already accounts for the removed item, so no
            // manual `newIndex -= 1` adjustment (unlike the deprecated
            // onReorder).
            onReorderItem: (oldIndex, newIndex) =>
                _reorder(context, ref, ordered, oldIndex, newIndex),
            itemBuilder: (context, index) {
              final sublist = ordered[index];
              return _SublistManagementRow(
                key: ValueKey('sublist_management_${sublist.id}'),
                sublist: sublist,
                count: countById[sublist.id] ?? 0,
                frequencyLabel: sublistReviewFrequencyLabel(
                  sublistReviewEveryWeeks(preferences, sublist.id),
                ),
                index: index,
                onTap: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(16),
                    ),
                  ),
                  builder: (_) => TagManagementSheet(tag: sublist),
                ),
              );
            },
          );
        },
      ),
    );
  }

  /// Writes the order the user dragged into the synced preference.
  ///
  /// A save that fails leaves the order as it was, and says so: the drag is
  /// not lost without a word.
  Future<void> _reorder(
    BuildContext context,
    WidgetRef ref,
    List<Tag> ordered,
    int oldIndex,
    int newIndex,
  ) async {
    final reordered = [...ordered];
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, moved);
    try {
      await ref
          .read(tagNotifierProvider)
          .setSublistOrder(reordered.map((sublist) => sublist.id).toList());
    } catch (error) {
      debugPrint(
          'TagManagementScreen: the Sublist order was not saved: $error');
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The Sublist order was not saved.')),
      );
    }
  }
}

/// One Sublist row: its name, how often it is reviewed, how many Outcomes
/// hold it, and the handle that drags it into another place in the order.
class _SublistManagementRow extends StatelessWidget {
  const _SublistManagementRow({
    super.key,
    required this.sublist,
    required this.count,
    required this.frequencyLabel,
    required this.index,
    required this.onTap,
  });

  final Tag sublist;

  /// The Outcomes holding this Sublist, counted off the links.
  final int count;

  /// How often the Sublist is reviewed, in the words the app uses.
  final String frequencyLabel;

  final int index;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: Key('tag_management_row_${sublist.id}'),
      title: Text(
        sublist.name,
        style: const TextStyle(
          fontWeight: FontWeight.w500,
          color: Color(0xFF374151),
        ),
      ),
      subtitle: Text(
        frequencyLabel,
        style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$count',
            style: const TextStyle(color: Color(0xFF9CA3AF)),
          ),
          ReorderableDragStartListener(
            key: Key('sublist_drag_${sublist.id}'),
            index: index,
            child: const Padding(
              padding: EdgeInsets.only(left: 12),
              child: Icon(Icons.drag_handle, color: Color(0xFF9CA3AF)),
            ),
          ),
        ],
      ),
      onTap: onTap,
    );
  }
}
