/// The Project line of an Outcome (issue #1761): which Project it is in, the
/// way to change that, and the way to the Project's page.
///
/// Drawn by the Outcome screen and the Daily Planning sheet. A change is made
/// at once and said once, with Undo. The screen says it in a snack bar; the
/// sheet covers those, so there the line says it itself.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../database/gtd_database.dart' show Todo;
import '../providers/projects_provider.dart';
import 'project_picker_sheet.dart';

const projectChangedSnackBarKey = Key('project_changed');
const projectNotSavedSnackBarKey = Key('project_not_saved');

/// Shown when a Project write did not happen.
const projectNotSavedMessage =
    'That change was not saved. Nothing was altered.';

/// What there is to say about a change, and what can be done about it.
typedef _Notice = ({
  Key key,
  String message,
  String actionLabel,
  VoidCallback onAction,
});

class ProjectLine extends ConsumerStatefulWidget {
  const ProjectLine({
    super.key,
    required this.outcome,
    this.noticeUnderLine = false,
  });

  final Todo outcome;

  /// For a line on a sheet, which would hide a snack bar: the message and its
  /// action are drawn under the line instead. One not acted on when the line
  /// goes is handed to the snack bar of the screen behind.
  final bool noticeUnderLine;

  @override
  ConsumerState<ProjectLine> createState() => _ProjectLineState();
}

class _ProjectLineState extends ConsumerState<ProjectLine> {
  /// Where the focus returns when the picker closes.
  final _focus = FocusNode();

  /// The notice drawn under the line, and the messenger that gets it if the
  /// line goes before it is acted on.
  _Notice? _notice;
  ScaffoldMessengerState? _messenger;

  Todo get outcome => widget.outcome;

  @override
  void dispose() {
    final notice = _notice;
    final messenger = _messenger;
    if (notice != null && messenger != null) {
      // Not during the build that is removing this line.
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _showSnackBar(messenger, notice));
    }
    _focus.dispose();
    super.dispose();
  }

  /// Draws [notice] under the line. False if the line has gone.
  bool _showUnderLine(_Notice notice) {
    if (!mounted) return false;
    _messenger?.hideCurrentSnackBar();
    setState(() => _notice = notice);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // Watched only when the Outcome names a Project: one row, not the list.
    final projectId = outcome.projectId;
    final read =
        projectId == null ? null : ref.watch(projectProvider(projectId));
    // An id that names no Project reads as "No Project".
    final project = read?.value;
    // Blank, not "No Project", until the row has been read.
    final label =
        project?.name ?? (read != null && !read.hasValue ? '' : 'No Project');
    final color =
        project == null ? const Color(0xFF9CA3AF) : const Color(0xFF1F2937);

    final row = Row(
      children: [
        Expanded(
          child: InkWell(
            key: const Key('project_line'),
            focusNode: _focus,
            borderRadius: BorderRadius.circular(4),
            onTap: () =>
                unawaited(_change().pick(project?.id, project?.name)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.account_tree_outlined, size: 18, color: color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(fontSize: 14, color: color),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (project != null)
          IconButton(
            key: const Key('project_line_open'),
            tooltip: 'Open Project',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.arrow_forward, size: 18),
            onPressed: () => context.push('/projects/${project.id}'),
          ),
      ],
    );
    final notice = _notice;
    if (notice == null) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        _NoticeUnderLine(
          notice: notice,
          onAction: () {
            setState(() => _notice = null);
            notice.onAction();
          },
        ),
      ],
    );
  }

  /// Everything a change needs, read before the first `await`: the line may be
  /// gone by the time Undo or "Try again" is tapped.
  _ProjectChange _change() {
    final line = context.findRenderObject()! as RenderBox;
    _messenger = ScaffoldMessenger.maybeOf(context);
    return _ProjectChange(
      actions: ref.read(projectActionsProvider),
      messenger: _messenger,
      showUnderLine: widget.noticeUnderLine ? _showUnderLine : null,
      navigator: Navigator.of(context, rootNavigator: true),
      outcomeId: outcome.id,
      lineRect: line.localToGlobal(Offset.zero) & line.size,
      lineFocus: _focus,
    );
  }
}

class _ProjectChange {
  const _ProjectChange({
    required this.actions,
    required this.messenger,
    required this.showUnderLine,
    required this.navigator,
    required this.outcomeId,
    required this.lineRect,
    required this.lineFocus,
  });

  /// Where the line stood when it was tapped, for the card on a wide screen.
  final Rect lineRect;
  final FocusNode lineFocus;

  final ProjectActions actions;
  final ScaffoldMessengerState? messenger;

  /// Set for a line that draws its own notices.
  final bool Function(_Notice)? showUnderLine;

  final NavigatorState navigator;
  final String outcomeId;

  /// Opens the picker and makes the change chosen in it. [projectId] and
  /// [projectName] are the Project the Outcome is in.
  Future<void> pick(String? projectId, String? projectName) async {
    if (!navigator.mounted) return;
    final choice = await showProjectPickerSheet(
      navigator.context,
      currentProjectId: projectId,
      outcomeId: outcomeId,
      lineRect: lineRect,
      lineFocus: lineFocus,
    );
    if (choice == null) return;
    await _apply(choice, projectId, projectName);
  }

  Future<void> _apply(
    ProjectChoice choice,
    String? fromId,
    String? fromName,
  ) async {
    void retry() => unawaited(_apply(choice, fromId, fromName));
    try {
      final result = switch (choice) {
        ChosenProject() => await actions.put(outcomeId, choice.projectId),
        NewProjectName() => await actions.putInNew(outcomeId, choice.name),
        TakeOutOfProject() => await actions.takeOut(outcomeId),
      };
      switch (result) {
        case Placed(:final change):
          _sayChanged(_message(choice, change, fromName), change);
        // The Project has gone: the choice has to be made again.
        case ProjectGone():
          _sayNotSaved(() => unawaited(pick(null, null)));
        case NameRefused():
          _sayNotSaved(() => unawaited(pick(fromId, fromName)));
        // An Outcome that has gone is dropped, as the screen's other edits are.
        case OutcomeGone() || PlacementUnchanged():
          break;
      }
    } catch (error, stackTrace) {
      debugPrint('Project change failed: $error\n$stackTrace');
      _sayNotSaved(retry);
    }
  }

  static String _message(
    ProjectChoice choice,
    ProjectPlacement change,
    String? fromName,
  ) {
    final name = switch (choice) {
      ChosenProject() => choice.name,
      NewProjectName() => choice.name,
      TakeOutOfProject() => null,
    };
    if (name == null) {
      return change.cutTies
          ? 'Taken out of $fromName. Its ties there are cut.'
          : 'Taken out of $fromName.';
    }
    final moved = change.cutTies
        ? 'Moved to $name. Its ties to $fromName are cut.'
        : 'Moved to $name.';
    final said = fromName == null ? 'Put in $name.' : moved;
    return change.movedFromMaybe
        ? '$said It has left Someday/Maybe for Next.'
        : said;
  }

  void _sayChanged(String message, ProjectPlacement change) => _say(
        key: projectChangedSnackBarKey,
        message: message,
        actionLabel: 'Undo',
        onAction: () => unawaited(_undo(change)),
      );

  Future<void> _undo(ProjectPlacement change) async {
    try {
      await actions.undo(change);
    } catch (error, stackTrace) {
      debugPrint('Project undo failed: $error\n$stackTrace');
      _sayNotSaved(() => unawaited(_undo(change)));
    }
  }

  void _sayNotSaved(VoidCallback retry) => _say(
        key: projectNotSavedSnackBarKey,
        message: projectNotSavedMessage,
        actionLabel: 'Try again',
        onAction: retry,
      );

  void _say({
    required Key key,
    required String message,
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    final _Notice notice = (
      key: key,
      message: message,
      actionLabel: actionLabel,
      onAction: onAction,
    );
    if (showUnderLine?.call(notice) ?? false) return;
    final messenger = this.messenger;
    if (messenger != null) _showSnackBar(messenger, notice);
  }
}

void _showSnackBar(ScaffoldMessengerState messenger, _Notice notice) {
  if (!messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      key: notice.key,
      content: Text(notice.message),
      action: SnackBarAction(
          label: notice.actionLabel, onPressed: notice.onAction),
    ));
}

class _NoticeUnderLine extends StatelessWidget {
  const _NoticeUnderLine({required this.notice, required this.onAction});

  final _Notice notice;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Row(
        key: notice.key,
        children: [
          Expanded(
            child: Text(
              notice.message,
              style: const TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
            ),
          ),
          TextButton(onPressed: onAction, child: Text(notice.actionLabel)),
        ],
      ),
    );
  }
}
