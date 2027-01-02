/// What the app says after a change of Project (issues #1761 and #1775): the
/// line, the selection bar and "Add Outcomes" say it the same way.
library;

import 'package:flutter/material.dart';

const projectChangedSnackBarKey = Key('project_changed');
const projectNotSavedSnackBarKey = Key('project_not_saved');

/// Shown when a Project write did not happen.
const projectNotSavedMessage =
    'That change was not saved. Nothing was altered.';

/// Says a change that was made, with Undo. With [onOpen] it also offers to go
/// to the Project.
void sayProjectChanged(
  ScaffoldMessengerState? messenger,
  String message, {
  required VoidCallback onUndo,
  VoidCallback? onOpen,
}) =>
    showProjectSnackBar(
      messenger,
      key: projectChangedSnackBarKey,
      message: message,
      actionLabel: 'Undo',
      onAction: onUndo,
      onOpen: onOpen,
    );

void sayProjectNotSaved(
  ScaffoldMessengerState? messenger,
  VoidCallback retry,
) =>
    showProjectSnackBar(
      messenger,
      key: projectNotSavedSnackBarKey,
      message: projectNotSavedMessage,
      actionLabel: 'Try again',
      onAction: retry,
    );

/// What putting several Outcomes in the Project [name] did: [count] are in it
/// now, and [fromMaybe] of them left Someday/Maybe.
String outcomesPutMessage(int count, String name, {int fromMaybe = 0}) {
  final said = '${_outcomes(count)} in $name';
  if (fromMaybe == 0) return said;
  final have = fromMaybe == 1 ? 'has' : 'have';
  return '$said. $fromMaybe of them $have left Someday/Maybe for Next.';
}

/// What taking several Outcomes out did. [name] is the one Project they left,
/// or null when they left several.
String outcomesTakenOutMessage(int count, String? name) =>
    '${_outcomes(count)} taken out of ${name ?? 'their Projects'}';

String _outcomes(int count) => count == 1 ? '1 Outcome' : '$count Outcomes';

/// A snack bar about a change of Project, for a caller with its own words.
void showProjectSnackBar(
  ScaffoldMessengerState? messenger, {
  required Key key,
  required String message,
  required String actionLabel,
  required VoidCallback onAction,
  VoidCallback? onOpen,
}) {
  if (messenger == null || !messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      key: key,
      // "Open" stands with the words and wraps under them on a narrow screen,
      // so it and the action both stay in view.
      content: onOpen == null
          ? Text(message)
          : Builder(
              builder: (context) {
                final theme = Theme.of(context);
                return Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(message),
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: theme.snackBarTheme.actionTextColor ??
                            theme.colorScheme.inversePrimary,
                      ),
                      onPressed: () {
                        messenger.hideCurrentSnackBar();
                        onOpen();
                      },
                      child: const Text('Open'),
                    ),
                  ],
                );
              },
            ),
      action: SnackBarAction(label: actionLabel, onPressed: onAction),
    ));
}
