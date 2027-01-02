/// The empty Projects tab (issue #1333): there is no Project at all, and how
/// one comes about.
///
/// One line from Jeeves's pool, one sentence on when a Project begins, and
/// the ways one begins that exist today — words, not buttons, because the
/// making happens on the Outcome's screen and not here.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// Jeeves's lines when there is no Project at all — drawn once.
const projectsEmptyPool = <String>[
  'No Projects at present, sir.',
  'Nothing on so grand a scale, sir.',
  'Every Outcome stands alone, sir.',
];

/// The ways a Project begins: the glyph, what to do, and where it is done.
///
/// Add a way here only in the story that makes it work.
const projectBeginnings = <(IconData, String, String)>[
  (
    Icons.account_tree_outlined,
    'Tap “No Project” and name one',
    'On any Outcome',
  ),
  (
    Icons.check_box_outlined,
    'Select a few Outcomes, then Project',
    'In any list, with a long press',
  ),
];

final _random = Random();

class ProjectsEmptyState extends StatefulWidget {
  const ProjectsEmptyState({super.key});

  static const surfaceKey = Key('projects_empty');

  /// The Project glyph above Jeeves's line.
  static const glyphKey = Key('projects_empty_glyph');

  @override
  State<ProjectsEmptyState> createState() => _ProjectsEmptyStateState();
}

class _ProjectsEmptyStateState extends State<ProjectsEmptyState> {
  /// The line, picked once: a line that changed its wording on every rebuild
  /// would read as if Jeeves kept changing his mind.
  late final String _line =
      projectsEmptyPool[_random.nextInt(projectsEmptyPool.length)];

  static const _ink = Color(0xFF1A1A2E);
  static const _inkMuted = Color(0xFF6B7280);
  static const _iconTone = Color(0xFFD1D5DB);

  @override
  Widget build(BuildContext context) {
    const padding = EdgeInsets.symmetric(horizontal: 24, vertical: 24);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Fills the height when there is room, and scrolls when there is not.
        final minHeight = constraints.hasBoundedHeight
            ? constraints.maxHeight - padding.vertical
            : 0.0;
        return SingleChildScrollView(
          key: ProjectsEmptyState.surfaceKey,
          padding: padding,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            // The height of the content when it is taller than the tab, so
            // that the room above the ways can be measured out.
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The glyph, Jeeves's line and the sentence sit in the
                  // middle of the room the ways leave, as the screen draws
                  // them.
                  Expanded(
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.account_tree_outlined,
                              key: ProjectsEmptyState.glyphKey,
                              size: 48,
                              color: _iconTone),
                          const SizedBox(height: 12),
                          Text(
                            _line,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: _ink,
                              height: 1.3,
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'One begins when an Outcome needs a next step.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: _inkMuted,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // The ways and the button are at the foot of the tab.
                  Padding(
                    padding: const EdgeInsets.only(top: 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'How to begin one',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: _ink,
                          ),
                        ),
                        const SizedBox(height: 12),
                        for (final (glyph, way, where) in projectBeginnings)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Icon(glyph,
                                      size: 18,
                                      color: const Color(0xFF6B7280)),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        way,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          color: Color(0xFF1F2937),
                                        ),
                                      ),
                                      Text(
                                        where,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          color: _inkMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        OutlinedButton(
                          key: const Key('projects_empty_go_to_next'),
                          onPressed: () => context.go('/next'),
                          child: const Text('Go to Next'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
