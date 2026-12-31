import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/daos/tag_dao.dart' show sublistTagType;
import '../../database/gtd_database.dart' show Tag, folderTagType;
import '../../providers/tags_provider.dart';
import '../tag_management/sublist_review_frequency_dialog.dart';

/// The user-facing noun for a tag row of [type]: `context` rows are "labels",
/// `project` rows "folders", `person` rows "people" (singular "person") and
/// `sublist` rows "sublists".
String tagKindNoun(String type) => switch (type) {
      folderTagType => 'folder',
      'person' => 'person',
      'sublist' => 'sublist',
      _ => 'label',
    };

/// A bottom sheet with rename, recolour (labels only), merge and delete
/// actions for a [tag] — which may be a label, a folder or a person.
class TagManagementSheet extends ConsumerWidget {
  const TagManagementSheet({super.key, required this.tag});

  final Tag tag;

  static const List<String> _kColors = [
    '#EF4444', '#F97316', '#F59E0B', '#EAB308',
    '#84CC16', '#10B981', '#14B8A6', '#3B82F6',
    '#6366F1', '#8B5CF6', '#EC4899', '#78716C',
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
        // A Label's sheet has five action rows, which is more than a short
        // landscape phone shows. The scroll view keeps the last one — Delete
        // — reachable.
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Handle
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFD1D5DB),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                tag.name,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              const SizedBox(height: 20),
              _ActionTile(
                icon: Icons.edit_outlined,
                label: 'Rename',
                onTap: () {
                  final container = ProviderScope.containerOf(context);
                  Navigator.pop(context);
                  _showRenameDialog(context, container);
                },
              ),
              if (tag.type == 'context')
                _ActionTile(
                  icon: Icons.palette_outlined,
                  label: 'Recolour',
                  onTap: () {
                    final container = ProviderScope.containerOf(context);
                    Navigator.pop(context);
                    _showRecolourDialog(context, container);
                  },
                ),
              if (tag.type == 'context')
                _ActionTile(
                  key: const Key('tag_bulk_add'),
                  icon: Icons.playlist_add,
                  label: 'Bulk add Outcomes',
                  onTap: () {
                    // The router is read before the sheet is popped: the sheet's
                    // own context is gone once it closes.
                    final router = GoRouter.of(context);
                    Navigator.pop(context);
                    router.push('/bulk-add/${tag.id}');
                  },
                ),
              // A Sublist can be reviewed less often than every week, or never.
              // No other kind of tag is reviewed, so no other sheet has this.
              if (tag.type == sublistTagType)
                _ActionTile(
                  key: const Key('tag_review_frequency'),
                  icon: Icons.schedule_outlined,
                  label: 'Review',
                  onTap: () {
                    Navigator.pop(context);
                    showDialog<void>(
                      context: context,
                      builder: (ctx) =>
                          SublistReviewFrequencyDialog(tag: tag),
                    );
                  },
                ),
              _ActionTile(
                icon: Icons.merge_outlined,
                label: 'Merge into…',
                onTap: () {
                  Navigator.pop(context);
                  _showMergeSheet(context, ref);
                },
              ),
              _ActionTile(
                icon: tag.type == 'person'
                    ? Icons.person_remove_outlined
                    : Icons.delete_outline,
                label: tag.type == 'person' ? 'Remove' : 'Delete',
                onTap: () {
                  final container = ProviderScope.containerOf(context);
                  Navigator.pop(context);
                  if (tag.type == 'person') {
                    _showRemoveDialog(context, container);
                  } else {
                    _showDeleteDialog(context, container);
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showRenameDialog(BuildContext context, ProviderContainer container) {
    final noun = tagKindNoun(tag.type);
    final controller = TextEditingController(text: tag.name);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Rename $noun'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
          textCapitalization: TextCapitalization.words,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final newName = controller.text.trim();
              if (newName.isEmpty) return;
              try {
                // The write itself reports a namesake (check and write share
                // one transaction), so a collision that appeared after the
                // list was last read still reaches the user as a question.
                final taken = await container
                    .read(tagNotifierProvider)
                    .renameUnlessTaken(tag.id, newName);
                if (taken != null) {
                  if (!ctx.mounted) return;
                  final confirm = await showDialog<bool>(
                    context: ctx,
                    builder: (confirmCtx) => AlertDialog(
                      title: const Text('Name already in use'),
                      content: Text(
                        'There is already a $noun named "${taken.name}". '
                        'Merge "${tag.name}" into it? This cannot be undone.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(confirmCtx, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(confirmCtx, true),
                          child: const Text('Merge'),
                        ),
                      ],
                    ),
                  );
                  if (confirm != true) return;
                  await container.read(tagNotifierProvider).merge(tag.id, taken.id);
                }
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (_) {
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text('Could not rename $noun')),
                );
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  /// The Remove dialog for a Person (#1184).
  ///
  /// Removing a Person ends the open waits on them but keeps their record: the
  /// done and trashed Outcomes still name them, and adding the name again
  /// brings them back.
  void _showRemoveDialog(BuildContext context, ProviderContainer container) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove person'),
        content: Text(
          'Remove "${tag.name}"? Outcomes waiting on them stop waiting. '
          'Done and trashed outcomes keep their name. '
          'Add "${tag.name}" again to bring them back.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              try {
                await container.read(tagNotifierProvider).remove(tag.id);
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (_) {
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Could not remove person')),
                );
              }
            },
            child: const Text('Remove'),
          ),
        ],
      ),
    );
  }

  void _showDeleteDialog(BuildContext context, ProviderContainer container) {
    final noun = tagKindNoun(tag.type);
    final consequence = switch (tag.type) {
      folderTagType => 'Its outcomes stay, without a folder.',
      'sublist' => 'Its Outcomes move back to Someday/Maybe.',
      _ => 'It is removed from every item that carries it; the items stay.',
    };
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete $noun'),
        content: Text(
          'Delete "${tag.name}"? $consequence This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              try {
                await container.read(tagNotifierProvider).delete(tag.id);
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (_) {
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text('Could not delete $noun')),
                );
              }
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  void _showRecolourDialog(BuildContext context, ProviderContainer container) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose colour'),
        content: SizedBox(
          width: 240,
          child: GridView.builder(
            shrinkWrap: true,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 6,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: _kColors.length + 1, // +1 for "none"
            itemBuilder: (_, i) {
              if (i == _kColors.length) {
                // "Clear colour" swatch
                return Semantics(
                  button: true,
                  label: 'Clear label colour',
                  child: GestureDetector(
                    onTap: () async {
                      try {
                        await container
                            .read(tagNotifierProvider)
                            .updateColor(tag.id, null);
                        if (ctx.mounted) Navigator.pop(ctx);
                      } catch (_) {
                        if (!ctx.mounted) return;
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          const SnackBar(
                            content: Text('Could not update label colour'),
                          ),
                        );
                      }
                    },
                    child: Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: const Color(0xFFD1D5DB)),
                      ),
                      child: const Icon(Icons.block,
                          size: 16, color: Color(0xFF9CA3AF)),
                    ),
                  ),
                );
              }
              final hex = _kColors[i];
              final color = _hexToColor(hex);
              final isCurrent = tag.color == hex;
              return Semantics(
                button: true,
                label: 'Set label colour $hex',
                selected: isCurrent,
                child: GestureDetector(
                  onTap: () async {
                    try {
                      await container
                          .read(tagNotifierProvider)
                          .updateColor(tag.id, hex);
                      if (ctx.mounted) Navigator.pop(ctx);
                    } catch (_) {
                      if (!ctx.mounted) return;
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(
                          content: Text('Could not update label colour'),
                        ),
                      );
                    }
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: isCurrent
                          ? Border.all(
                              color: const Color(0xFF1A1A2E), width: 2)
                          : null,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  void _showMergeSheet(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _MergeTargetSheet(source: tag),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile(
      {super.key, required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: const Color(0xFF6B7280)),
      title: Text(label,
          style: const TextStyle(fontSize: 15, color: Color(0xFF374151))),
      onTap: onTap,
    );
  }
}

class _MergeTargetSheet extends ConsumerWidget {
  const _MergeTargetSheet({required this.source});

  final Tag source;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final noun = tagKindNoun(source.type);
    final tagsAsync = ref.watch(tagsWithCountByTypeProvider(source.type));

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFD1D5DB),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Merge into…',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1A1A2E),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Everything linked to "${source.name}" moves to the '
              '$noun you pick.',
              style:
                  const TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
            ),
            const SizedBox(height: 12),
            tagsAsync.when(
              loading: () =>
                  const Center(child: CircularProgressIndicator()),
              error: (e, s) =>
                  Text('Could not load ${noun == 'person' ? 'people' : '${noun}s'}'),
              data: (allTags) {
                final targets = allTags
                    .map((e) => e.tag)
                    .where((t) => t.id != source.id)
                    .toList();
                if (targets.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      noun == 'person'
                          ? 'No other people to merge into.'
                          : 'No other ${noun}s to merge into.',
                      style: const TextStyle(color: Color(0xFF9CA3AF)),
                    ),
                  );
                }
                return ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 300),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: targets.length,
                    itemBuilder: (_, i) {
                      final target = targets[i];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.label_outlined,
                            color: Color(0xFF6B7280)),
                        title: Text(target.name,
                            style: const TextStyle(
                                fontSize: 15, color: Color(0xFF374151))),
                        onTap: () async {
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Confirm merge'),
                              content: Text(
                                'Merge "${source.name}" into "${target.name}"? '
                                'This cannot be undone.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(ctx, false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () =>
                                      Navigator.pop(ctx, true),
                                  child: const Text('Merge'),
                                ),
                              ],
                            ),
                          );
                          if (confirm != true) return;
                          try {
                            await ref
                                .read(tagNotifierProvider)
                                .merge(source.id, target.id);
                            if (context.mounted) Navigator.pop(context);
                          } catch (_) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('Merge failed')),
                            );
                          }
                        },
                      );
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

Color _hexToColor(String hex) {
  final clean = hex.replaceFirst('#', '');
  return Color(int.parse('FF$clean', radix: 16));
}
