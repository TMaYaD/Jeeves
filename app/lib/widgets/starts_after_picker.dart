/// The list that says what an Outcome starts after (issue #1334), and the
/// change it makes: written at once on Save and said once, with Undo.
library;

import 'dart:async';

import 'package:flutter/material.dart' hide Intent;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart' show Todo;
import '../models/intent.dart';
import '../providers/projects_provider.dart';
import 'anchored_picker.dart';
import 'line_notice.dart';
import 'project_line.dart'
    show projectNotSavedMessage, projectNotSavedSnackBarKey;

const startsAfterChangedSnackBarKey = Key('starts_after_changed');

const _ink = Color(0xFF1A1A2E);
const _muted = Color(0xFF6B7280);

/// "a", "a and b", "a, b and c".
String joinTitles(List<String> titles) => titles.length < 2
    ? titles.join()
    : '${titles.sublist(0, titles.length - 1).join(', ')} and ${titles.last}';

/// Shows [message] with one action: by [showUnderLine] for a line that draws its
/// own notices, and in a snack bar otherwise, or once that line has gone.
void sayStartsAfter(
  ScaffoldMessengerState? messenger, {
  required Key key,
  required String message,
  required String actionLabel,
  required VoidCallback onAction,
  bool Function(LineNotice)? showUnderLine,
}) {
  final LineNotice notice = (
    key: key,
    message: message,
    actionLabel: actionLabel,
    onAction: onAction,
  );
  if (showUnderLine?.call(notice) ?? false) return;
  if (messenger != null) showNoticeSnackBar(messenger, notice);
}

/// Writes one change of what [outcomeId] starts after, then says [message] with
/// Undo. [choosing] is run again when the write is refused: the choice has to
/// be made again.
Future<void> applyStartsAfter({
  required StartsAfterActions actions,
  required ScaffoldMessengerState? messenger,
  required String outcomeId,
  required String message,
  List<String> add = const [],
  List<String> remove = const [],
  VoidCallback? choosing,
  bool Function(LineNotice)? showUnderLine,
}) async {
  void notSaved(VoidCallback retry) => sayStartsAfter(
        messenger,
        key: projectNotSavedSnackBarKey,
        message: projectNotSavedMessage,
        actionLabel: 'Try again',
        onAction: retry,
        showUnderLine: showUnderLine,
      );
  Future<void> apply() => applyStartsAfter(
        actions: actions,
        messenger: messenger,
        outcomeId: outcomeId,
        message: message,
        add: add,
        remove: remove,
        choosing: choosing,
        showUnderLine: showUnderLine,
      );
  Future<void> undo(StartsAfterChange change) async {
    try {
      await actions.undo(change);
    } catch (error, stackTrace) {
      debugPrint('Starts after undo failed: $error\n$stackTrace');
      notSaved(() => unawaited(undo(change)));
    }
  }

  try {
    final result = await actions.change(outcomeId, add: add, remove: remove);
    switch (result) {
      case LinksChanged(:final change):
        if (change.isEmpty) return;
        sayStartsAfter(
          messenger,
          key: startsAfterChangedSnackBarKey,
          message: message,
          actionLabel: 'Undo',
          onAction: () => unawaited(undo(change)),
          showUnderLine: showUnderLine,
        );
      case LinksRefused():
        notSaved(choosing ?? () => unawaited(apply()));
    }
  } catch (error, stackTrace) {
    debugPrint('Starts after change failed: $error\n$stackTrace');
    notSaved(() => unawaited(apply()));
  }
}

/// What the user changed in the list.
typedef _Choice = ({List<String> add, List<String> remove, String message});

/// Opens the list for [outcomeId] of [projectId] and makes the change chosen in
/// it: a bottom sheet, or on a wide screen a card beside [lineRect].
Future<void> chooseStartsAfter(
  BuildContext context,
  WidgetRef ref, {
  required String projectId,
  required String outcomeId,
  Rect? lineRect,
  FocusNode? lineFocus,
  bool Function(LineNotice)? showUnderLine,
}) {
  // Read before the first `await`: the caller may be gone by the time Undo or
  // "Try again" is tapped.
  final actions = ref.read(startsAfterActionsProvider);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final navigator = Navigator.of(context, rootNavigator: true);

  Future<void> pick() async {
    if (!navigator.mounted) return;
    final choice = await showPickerBesideLine<_Choice>(
      navigator.context,
      lineRect: lineRect,
      lineFocus: lineFocus,
      builder: (_) =>
          _StartsAfterPicker(projectId: projectId, outcomeId: outcomeId),
    );
    if (choice == null) return;
    await applyStartsAfter(
      actions: actions,
      messenger: messenger,
      outcomeId: outcomeId,
      message: choice.message,
      add: choice.add,
      remove: choice.remove,
      choosing: () => unawaited(pick()),
      showUnderLine: showUnderLine,
    );
  }

  return pick();
}

class _StartsAfterPicker extends ConsumerStatefulWidget {
  const _StartsAfterPicker({required this.projectId, required this.outcomeId});

  final String projectId;
  final String outcomeId;

  @override
  ConsumerState<_StartsAfterPicker> createState() => _StartsAfterPickerState();
}

class _StartsAfterPickerState extends ConsumerState<_StartsAfterPicker> {
  /// What the list showed as ticked when it opened. Save writes only what
  /// differs from this, so a link that arrives meanwhile is left alone.
  Set<String>? _shown;

  /// What is ticked now.
  final Set<String> _ticked = {};

  @override
  Widget build(BuildContext context) {
    final order = ref.watch(projectOrderProvider(widget.projectId)).value;
    final project = ref.watch(projectProvider(widget.projectId)).value;
    final outcome = order?.member(widget.outcomeId);
    if (order == null || project == null || outcome == null) {
      return const SizedBox(height: 120);
    }
    final offered = order.offeredFor(widget.outcomeId);
    if (_shown == null) {
      final linked = order.order.startsAfter(widget.outcomeId).toSet();
      _shown = {
        for (final other in offered)
          if (linked.contains(other.id)) other.id,
      };
      _ticked.addAll(_shown!);
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
          child: Text(
            'Starts after',
            style: TextStyle(
                fontSize: 20, fontWeight: FontWeight.w700, color: _ink),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Text(
            offered.isEmpty
                ? 'Every other Outcome in ${project.name} already comes after '
                    '${outcome.title}.'
                : 'What must finish before ${outcome.title}',
            style: const TextStyle(color: _muted),
          ),
        ),
        if (offered.isNotEmpty)
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final other in offered)
                  CheckboxListTile(
                    key: Key('starts_after_option_${other.id}'),
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _ticked.contains(other.id),
                    title: Text(other.title,
                        style: const TextStyle(color: _ink)),
                    subtitle: Text(_standing(order, other),
                        style: const TextStyle(color: _muted)),
                    onChanged: (ticked) => setState(() => ticked!
                        ? _ticked.add(other.id)
                        : _ticked.remove(other.id)),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: offered.isEmpty
              ? OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Close'),
                )
              : Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        key: const Key('starts_after_save'),
                        onPressed: () => _save(outcome, offered),
                        child: const Text('Save'),
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  void _save(Todo outcome, List<Todo> offered) {
    final after = [
      for (final other in offered)
        if (_ticked.contains(other.id)) other.title,
    ];
    Navigator.of(context).pop<_Choice>((
      add: _ticked.difference(_shown!).toList(),
      remove: _shown!.difference(_ticked).toList(),
      message: '${outcome.title} starts after '
          '${after.isEmpty ? 'nothing' : joinTitles(after)}',
    ));
  }

  /// The line under an offered Outcome: where it stands.
  String _standing(ProjectOrder order, Todo outcome) {
    final earlier = order.openEarlier(outcome.id);
    if (earlier.isNotEmpty) {
      return 'Starts after ${joinTitles([for (final o in earlier) o.title])}';
    }
    final persons = order.personNames[outcome.id];
    if (persons != null) return 'Waiting for ${persons.join(', ')}';
    return outcome.intent == Intent.maybe.value ? 'Someday/Maybe' : 'On Next';
  }
}
