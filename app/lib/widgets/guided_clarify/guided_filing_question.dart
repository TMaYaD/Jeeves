/// S14 of the guided clarify flow: "Anything to add?", the last question
/// before the Capture is filed.
///
/// Every row is optional. Nothing is written here: Folder and Labels are held
/// in memory until the Capture is filed, so leaving S14 leaves no tag hint
/// changed.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/gtd_database.dart' show Tag;
import '../../models/outcome_priority.dart';
import '../../models/sublist_choice.dart';
import '../../providers/database_provider.dart';
import '../../providers/tags_provider.dart';
import '../clarify_shared_widgets.dart';
import '../context_tag_picker.dart';
import '../project_picker.dart';
import '../sublist_chooser_sheet.dart';
import 'guided_clarify_flow.dart';

class GuidedFilingQuestion extends ConsumerStatefulWidget {
  const GuidedFilingQuestion({
    super.key,
    required this.captureId,
    required this.answers,
    required this.toSomeday,
    required this.onChanged,
    required this.onFile,
    this.busy = false,
  });

  final String captureId;
  final GuidedClarifyAnswers answers;

  /// Whether the Outcome is going to Someday/Maybe, where a Sublist may be
  /// chosen.
  final bool toSomeday;

  /// The answers changed; the host keeps them so Back finds them again.
  final ValueChanged<GuidedClarifyAnswers> onChanged;

  /// "File it", with the answers as they stand.
  final ValueChanged<GuidedClarifyAnswers> onFile;
  final bool busy;

  @override
  ConsumerState<GuidedFilingQuestion> createState() =>
      _GuidedFilingQuestionState();
}

class _GuidedFilingQuestionState extends ConsumerState<GuidedFilingQuestion> {
  /// Folder and Labels as tags, seeded from the Capture's non-person hints.
  List<Tag> _tags = const [];
  bool _seeded = false;
  List<Tag> _sublists = const [];

  GuidedClarifyAnswers get _answers => widget.answers;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final database = ref.read(databaseProvider);
    List<Tag> tags = const [];
    List<Tag> sublists = const [];
    var tagsRead = false;
    try {
      final ids = _answers.folderAndLabelIds;
      if (ids != null) {
        tags = await database.tagDao.getTagsByIds(ids);
      } else {
        tags = [
          for (final tag in await database.captureDao.tagHintsForCapture(
            widget.captureId,
          ))
            if (tag.type != 'person') tag,
        ];
      }
      tagsRead = true;
    } catch (_) {
      // The tag row stays disabled and the answer unset, so filing reads the
      // Capture's hints afresh instead of writing an empty selection.
    }
    try {
      if (widget.toSomeday) sublists = await readOrderedSublists(ref);
    } catch (_) {
      // The Sublist row is simply absent; the default list still works.
    }
    if (!mounted) return;
    setState(() {
      _tags = tags;
      _sublists = sublists;
      _seeded = tagsRead;
    });
    // Fixes the seed into the answers, so filing writes what is shown.
    if (tagsRead && _answers.folderAndLabelIds == null) _publishTags();
  }

  void _publishTags() => widget.onChanged(
    _answers.copyWith(folderAndLabelIds: {for (final t in _tags) t.id}),
  );

  Future<void> _pickPriority() async {
    final picked = await showModalBottomSheet<({OutcomePriority? level})>(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(24),
        child: ClarifyPriorityPicker(
          selected: _answers.priority,
          onSelect: (level) => Navigator.pop(ctx, (level: level)),
        ),
      ),
    );
    if (picked != null && mounted && !widget.busy) {
      widget.onChanged(_answers.copyWith(priority: picked.level));
    }
  }

  Future<void> _pickDueDate() async {
    final now = DateTime.now();
    final candidate = _answers.dueDate ?? now.add(const Duration(days: 1));
    final picked = await showDatePicker(
      context: context,
      initialDate: candidate.isBefore(now) ? now : candidate,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      helpText: 'Set due date',
    );
    if (picked != null && mounted && !widget.busy) {
      widget.onChanged(_answers.copyWith(dueDate: picked));
    }
  }

  Future<void> _pickFolderAndLabels() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          void update(List<Tag> next) {
            if (!mounted || !ctx.mounted) return;
            setState(() => _tags = next);
            setSheetState(() {});
          }

          final projects = _tags.where((t) => t.type == 'project').toList();
          final contexts = _tags.where((t) => t.type == 'context').toList();
          return Padding(
            padding: EdgeInsets.fromLTRB(
              24,
              24,
              24,
              24 + MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const ClarifyFieldLabel('FOLDER'),
                  const SizedBox(height: 8),
                  ProjectPickerWidget(
                    currentTag: projects.isEmpty ? null : projects.first,
                    onAssign: (t) =>
                        update([..._tags.where((x) => x.type != 'project'), t]),
                    onClear: () =>
                        update([..._tags.where((x) => x.type != 'project')]),
                  ),
                  const SizedBox(height: 20),
                  const ClarifyFieldLabel('LABELS'),
                  const SizedBox(height: 8),
                  ContextTagPickerWidget(
                    assignedTags: contexts,
                    onAssign: (t) =>
                        update([..._tags.where((x) => x.id != t.id), t]),
                    onRemove: (t) =>
                        update([..._tags.where((x) => x.id != t.id)]),
                  ),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Done'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (mounted && !widget.busy) _publishTags();
  }

  Future<void> _pickSublist() async {
    final choice = await showSublistChooser(
      context,
      sublists: _sublists,
      currentSublistId: _answers.sublist?.sublistTagId,
    );
    if (choice != null && mounted && !widget.busy) {
      widget.onChanged(_answers.copyWith(sublist: choice));
    }
  }

  String _sublistLabel(SublistChoice choice) {
    if (choice.isDefaultList) return 'Someday/Maybe';
    return _sublists
            .where((s) => s.id == choice.sublistTagId)
            .map((s) => s.name)
            .firstOrNull ??
        'Sublist';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final folderAndLabels = _tags.map((t) => t.name).join(', ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Anything to add?', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text('All optional.', style: theme.textTheme.bodySmall),
        const SizedBox(height: 16),
        _row(
          'guided_row_priority',
          'Priority',
          value: _answers.priority?.label,
          onTap: widget.busy ? null : _pickPriority,
        ),
        _row(
          'guided_row_due',
          'Due date',
          onTap: widget.busy ? null : _pickDueDate,
          // The shared DUE DATE field, as the clarify card and the New
          // Outcome form draw it: the date in the shared format, and a ×
          // that clears it.
          below: ClarifyDueDateField(
            dueDate: _answers.dueDate,
            onPick: _pickDueDate,
            onClear: () => widget.onChanged(_answers.copyWith(dueDate: null)),
            enabled: !widget.busy,
          ),
        ),
        _row(
          'guided_row_folder_labels',
          'Folder and Labels',
          value: folderAndLabels.isEmpty ? null : folderAndLabels,
          onTap: _seeded && !widget.busy ? _pickFolderAndLabels : null,
        ),
        if (widget.toSomeday && _sublists.isNotEmpty)
          _row(
            'guided_row_sublist',
            'Sublist',
            value: _answers.sublist == null
                ? null
                : _sublistLabel(_answers.sublist!),
            onTap: widget.busy ? null : _pickSublist,
          ),
        const SizedBox(height: 16),
        FilledButton.icon(
          key: const Key('guided_file_it'),
          icon: const Icon(Icons.inbox_outlined),
          onPressed: widget.busy ? null : () => widget.onFile(_answers),
          label: const Text('File it'),
        ),
      ],
    );
  }

  /// One optional row of S14.
  ///
  /// The row shows [value] at its end, or `Add` while none is set. A row
  /// that draws a control of its own passes it as [below] instead, and the
  /// control sits under the label: at a phone's width a control at the row's
  /// end leaves the label no room.
  Widget _row(
    String key,
    String label, {
    String? value,
    Widget? below,
    VoidCallback? onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          key: Key(key),
          leading: Icon(_rowIcon(label)),
          title: Text(label),
          subtitle: below,
          trailing: below == null ? Text(value ?? 'Add') : null,
          onTap: onTap,
        ),
      ),
    );
  }
}

IconData _rowIcon(String label) => switch (label) {
  'Priority' => Icons.flag_outlined,
  'Due date' => Icons.calendar_today_outlined,
  'Folder' => Icons.folder_outlined,
  'Labels' => Icons.label_outline,
  _ => Icons.list,
};
