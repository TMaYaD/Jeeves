library;

import 'package:flutter/material.dart';

/// Width, in logical pixels, from which the Plan rows and the day timeline sit
/// side by side. Below it they stack, timeline first.
const double planTimelineWideBreakpointWidth = 840;

/// The width, in logical pixels, of the Plan's pane when the two sit side by
/// side. The Plan's rows are built for a 360 dp phone, so they keep that
/// width and the timeline takes the rest.
const double planTimelinePlanPaneWidth = 360;

/// The Plan rows and the day timeline, each under its own heading.
///
/// Stacked on a narrow screen (timeline, divider, Plan rows); two panes on a
/// wide one (Plan rows left, timeline right). There is no third panel. Meant
/// to sit inside a scroll view: it never expands vertically.
///
/// The timeline is built by [timelineBuilder], which is told whether the
/// layout is the wide one: the day is drawn at a different scale in the two
/// panes.
class PlanAndTimelineLayout extends StatelessWidget {
  const PlanAndTimelineLayout({
    super.key,
    required this.timelineHeading,
    required this.timelineBuilder,
    required this.planHeading,
    required this.planChildren,
  });

  final String timelineHeading;

  /// Builds the timeline for the layout it is drawn in: the wide one gives
  /// the day more room, and the day is drawn at a larger scale there.
  final Widget Function(bool isWide) timelineBuilder;

  final String planHeading;
  final List<Widget> planChildren;

  static const _headingStyle = TextStyle(
    fontSize: 18,
    fontWeight: FontWeight.w700,
    color: Color(0xFF1A1A2E),
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= planTimelineWideBreakpointWidth;
        final timelinePane = <Widget>[
          Text(timelineHeading, style: _headingStyle),
          const SizedBox(height: 16),
          timelineBuilder(isWide),
        ];
        final planPane = <Widget>[
          Text(planHeading, style: _headingStyle),
          const SizedBox(height: 16),
          ...planChildren,
        ];
        if (isWide) {
          return Row(
            key: const ValueKey('plan-timeline-two-panes'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: planTimelinePlanPaneWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: planPane,
                ),
              ),
              const SizedBox(width: 32),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: timelinePane,
                ),
              ),
            ],
          );
        }
        return Column(
          key: const ValueKey('plan-timeline-stacked'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...timelinePane,
            const SizedBox(height: 36),
            const Divider(height: 1, color: Color(0xFFF3F4F6)),
            const SizedBox(height: 36),
            ...planPane,
          ],
        );
      },
    );
  }
}
