/// The Projects tab (issue #1333): every Project, by name, with the number of
/// its open and done Outcomes.
///
/// A body only: the shell owns the title bar and the menu entry. Opening a
/// Project pushes its page over the tab, so Back returns to the list.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../providers/projects_provider.dart';
import '../../widgets/state_surfaces.dart';
import 'projects_empty_state.dart';

/// What a row says under a Project's name.
///
/// A zero part is left out. With nothing open and nothing done — or with only
/// trashed Outcomes — there is nothing to count, and it says so.
String projectCountsText(int openCount, int doneCount) {
  final parts = <String>[
    if (openCount > 0) '$openCount open',
    if (doneCount > 0) '$doneCount done',
  ];
  return parts.isEmpty ? 'No Outcomes' : parts.join(' · ');
}

class ProjectsScreen extends ConsumerWidget {
  const ProjectsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final projects = ref.watch(projectsProvider);
    return SafeArea(
      // The shell's title bar owns the top of the body. The bottom belongs to
      // the system navigation bar: the last row of the list, and the button
      // at the foot of the empty tab, clear it.
      top: false,
      child: projects.when(
        loading: () => const ProjectsLoading(),
        error: (error, stackTrace) {
          // The detail is not user-facing copy: it goes to the console.
          debugPrint('The Projects read failed: $error\n$stackTrace');
          return const ErrorSurface();
        },
        data: (listed) => listed.isEmpty
            ? const ProjectsEmptyState()
            : ListView.builder(
                itemCount: listed.length,
                itemBuilder: (context, index) =>
                    ProjectRow(entry: listed[index]),
              ),
      ),
    );
  }
}

/// One Project on the tab: the Project glyph, the name, the counts and a
/// chevron. The whole row is one button.
class ProjectRow extends StatelessWidget {
  const ProjectRow({super.key, required this.entry});

  final ProjectWithCounts entry;

  @override
  Widget build(BuildContext context) {
    final project = entry.project;
    final counts = projectCountsText(entry.openCount, entry.doneCount);
    void open() {
      context.push('/projects/${project.id}');
    }

    // The whole row is one node for a screen reader: the name and the counts
    // read together as a button, and nothing inside the row adds to it.
    return Semantics(
      key: Key('project_row_${project.id}'),
      container: true,
      button: true,
      label: '${project.name}\n$counts',
      onTap: open,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: open,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                // The chevron is centred on the height of the row.
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // The name and its counts, with the Project glyph in line
                  // with the first line of the name, which may wrap.
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Icon(Icons.account_tree_outlined,
                              size: 20, color: Color(0xFF6B7280)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                project.name,
                                style: const TextStyle(
                                  fontSize: 16,
                                  color: Color(0xFF1F2937),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                counts,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: Color(0xFF6B7280),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Icon(Icons.chevron_right,
                      size: 20, color: Color(0xFF9CA3AF)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The tab while the read has not answered: four still, grey rows, read out
/// as one word. A spinner would mean the same thing with motion, and there is
/// nothing here worth animating.
class ProjectsLoading extends StatelessWidget {
  const ProjectsLoading({super.key});

  static const surfaceKey = Key('projects_loading');

  @override
  Widget build(BuildContext context) {
    return Semantics(
      key: surfaceKey,
      container: true,
      label: 'Loading',
      child: ListView(
        children: const [
          _PlaceholderRow(),
          _PlaceholderRow(),
          _PlaceholderRow(),
          _PlaceholderRow(),
        ],
      ),
    );
  }
}

class _PlaceholderRow extends StatelessWidget {
  const _PlaceholderRow();

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 64),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: const [
            _Block(width: 20, height: 20),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Block(width: 180, height: 16),
                  SizedBox(height: 8),
                  _Block(width: 96, height: 12),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Block extends StatelessWidget {
  const _Block({required this.width, required this.height});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: const Color(0xFFE5E7EB),
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}
