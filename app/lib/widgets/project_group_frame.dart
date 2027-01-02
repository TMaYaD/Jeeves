import 'package:flutter/material.dart';

/// The key of the line a [ProjectGroupFrame] draws beside its row.
const projectGroupLineKey = Key('project_group_line');

/// The key of the rule a [ProjectGroupFrame] draws above its row.
const projectGroupRuleKey = Key('project_group_rule');

/// What a list draws around one row when it keeps the Outcomes of a Project
/// together (issue #1342).
///
/// Both parts belong to the row rather than to the list, so a list that
/// addresses its rows by index — Places, whose sections are drawn upside down
/// — counts the same rows as before.
///
/// The line is drawn in the row's own left margin, beside the row's content.
/// The Project's mark stands with the title, inside the title's column, so
/// the two never meet. A row that paints an opaque background would hide the
/// line; every list that groups by Project draws flat rows.
class ProjectGroupFrame extends StatelessWidget {
  const ProjectGroupFrame({
    super.key,
    required this.child,
    this.isInProject = false,
    this.isFirstOfProject = false,
    this.isLastOfProject = false,
    this.showsRule = false,
  });

  /// The row, drawn exactly as the list drew it before.
  final Widget child;

  /// Whether the row is one of a Project's rows in this list.
  final bool isInProject;

  /// Whether the row is the first of its Project's rows in this list.
  final bool isFirstOfProject;

  /// Whether the row is the last of its Project's rows in this list.
  final bool isLastOfProject;

  /// Whether the rule that parts the Projects from the Outcomes with no
  /// Project stands above this row.
  final bool showsRule;

  @override
  Widget build(BuildContext context) {
    // A Project of one row has nothing to tie together, and a row in no
    // Project has nothing to tie it to.
    final showsLine = isInProject && !(isFirstOfProject && isLastOfProject);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showsRule)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: SizedBox(
              height: 1,
              width: double.infinity,
              child: ColoredBox(
                key: projectGroupRuleKey,
                color: Color(0xFFE5E7EB),
              ),
            ),
          ),
        Stack(
          children: [
            if (showsLine)
              Positioned(
                left: 6,
                top: isFirstOfProject ? 14 : 0,
                bottom: isLastOfProject ? 14 : 0,
                width: 2,
                // The line runs through the row's own area, so it must not
                // take the tap that opens the Outcome.
                child: IgnorePointer(
                  child: ColoredBox(
                    key: projectGroupLineKey,
                    color: const Color(0xFFA9B2C0),
                  ),
                ),
              ),
            child,
          ],
        ),
      ],
    );
  }
}
