/// What a Project's page says when two devices made a loop while apart (issue
/// #1334): which link is ignored, until "Very good" removes it.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/projects_provider.dart';
import 'project_line.dart'
    show projectNotSavedMessage, projectNotSavedSnackBarKey;
import 'starts_after_picker.dart' show sayStartsAfter;

/// Jeeves's opening lines for the card.
const ignoredLinkPool = [
  'Your devices disagreed, sir.',
  'Two of your devices were at odds, sir.',
  'There were two opinions on what needs what, sir.',
];

class IgnoredLinkCard extends ConsumerStatefulWidget {
  const IgnoredLinkCard({super.key, required this.ignored});

  final IgnoredLink ignored;

  @override
  ConsumerState<IgnoredLinkCard> createState() => _IgnoredLinkCardState();
}

class _IgnoredLinkCardState extends ConsumerState<IgnoredLinkCard> {
  /// Picked once, so the line does not change under the user's eyes.
  final String _opening =
      ignoredLinkPool[Random().nextInt(ignoredLinkPool.length)];

  @override
  Widget build(BuildContext context) {
    final ignored = widget.ignored;
    return Card(
      key: const Key('ignored_link_card'),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_opening,
                style: const TextStyle(
                    fontWeight: FontWeight.w700, color: Color(0xFF1A1A2E))),
            const SizedBox(height: 4),
            Text(
              'I have ignored the newer one: “${ignored.outcomeTitle} starts '
              'after ${ignored.startsAfterTitle}”.',
              style: const TextStyle(color: Color(0xFF6B7280)),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => unawaited(_dismiss(
                  ref.read(startsAfterActionsProvider),
                  ScaffoldMessenger.maybeOf(context),
                  ignored.link,
                )),
                child: const Text('Very good'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Removes the ignored link on every device, so it cannot come back.
  static Future<void> _dismiss(
    StartsAfterActions actions,
    ScaffoldMessengerState? messenger,
    StartsAfterLink link,
  ) async {
    try {
      await actions
          .change(link.outcomeId, remove: [link.startsAfterOutcomeId]);
    } catch (error, stackTrace) {
      debugPrint('Starts after dismissal failed: $error\n$stackTrace');
      sayStartsAfter(
        messenger,
        key: projectNotSavedSnackBarKey,
        message: projectNotSavedMessage,
        actionLabel: 'Try again',
        onAction: () => unawaited(_dismiss(actions, messenger, link)),
      );
    }
  }
}
