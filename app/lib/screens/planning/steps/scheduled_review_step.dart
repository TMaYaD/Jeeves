library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../models/day_timeline.dart';
import '../../../providers/clock_provider.dart';
import '../../../providers/day_timeline_provider.dart';
import '../../../providers/focus_session_planning_provider.dart';
import '../../../providers/timeboxed_limit_provider.dart';
import '../../../widgets/day_timeline/day_timeline.dart';
import '../../../widgets/day_timeline/plan_and_timeline_layout.dart';
import '../../../widgets/outcome_row.dart';

class ScheduledReviewStep extends ConsumerStatefulWidget {
  const ScheduledReviewStep({super.key});

  @override
  ConsumerState<ScheduledReviewStep> createState() =>
      _ScheduledReviewStepState();
}

class _ScheduledReviewStepState extends ConsumerState<ScheduledReviewStep> {
  /// Where the day starts, fixed when the screen opens so the layout does not
  /// shift under the user as the clock moves.
  late DateTime _flowOrigin;

  /// True while Start Day is opening its session.
  ///
  /// One start at a time: a second tap while the first start is still
  /// opening would take the first start's allowance away — the second start
  /// publishes its own session id, and its own open then fails (a session is
  /// already open) and clears the allowance — and the gate would then show
  /// the session-open page for the session the first tap opened (#1302).
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    // Taken here, not at the first use below: the first use comes after the
    // two one-shot reads land, and the day must start where the screen
    // opened, not where the reads arrived.
    _flowOrigin = roundUpToFiveMinutes(ref.read(clockProvider)());
  }

  @override
  Widget build(BuildContext context) {
    final asyncSelected = ref.watch(focusSessionPlanningSelectedTasksProvider);

    return asyncSelected.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(child: Text('Error: $err')),
      data: (tasks) {
        final withDue = tasks.where((t) => t.dueDate != null).toList()
          ..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
        final noDue = tasks.where((t) => t.dueDate == null).toList();
        final sortedTasks = [...withDue, ...noDue];

        // The day scrolls; Start Day does not. The button sits below the
        // scroll area, pinned to the bottom of the step, so a Plan longer
        // than the screen cannot push it below the fold (#1300).
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              // A column, not a lazy list: it is short and finite, and the
              // timeline's height must never leave the Plan's rows unbuilt
              // below the fold.
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                child: PlanAndTimelineLayout(
                  timelineHeading: "Today's Schedule",
                  // Plan order, not the due-date order of the rows: Autoflow
                  // places in Plan position order.
                  timelineBuilder: (isWide) => tasks.isNotEmpty
                      ? _timeline(tasks, isWide)
                      : const SizedBox.shrink(),
                  planHeading: "Today's Tasks",
                  planChildren: [
                    if (sortedTasks.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          'No tasks selected — go back and select some!',
                          style:
                              TextStyle(fontSize: 14, color: Colors.grey[400]),
                          textAlign: TextAlign.center,
                        ),
                      )
                    else
                      ...sortedTasks.map((t) => OutcomeRow(
                            title: t.title,
                            priority: t.priority,
                            timeEstimateMinutes: t.timeEstimate,
                            dueDate: t.dueDate,
                            framed: true,
                            leading: const Icon(Icons.check_circle_outline,
                                size: 20, color: Color(0xFF16A34A)),
                          )),
                  ],
                ),
              ),
            ),
            _startDayButton(),
          ],
        );
      },
    );
  }

  /// Start Day, pinned below the scroll area.
  ///
  /// Outside the scroll view, so a Plan longer than the screen cannot push
  /// the button below the fold (#1300). Inside a [SafeArea], so it clears
  /// the system navigation bar: the planning screen wraps the step in a safe
  /// area of its own, which has already taken the bottom inset by the time
  /// the step sees it — this one adds nothing there, and keeps the button
  /// clear of the bar when the step is drawn on its own.
  Widget _startDayButton() {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: FilledButton(
          onPressed: () => _startDay(context, ref),
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF2563EB),
            minimumSize: const Size.fromHeight(52),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          child: const Text(
            'Start Day',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          ),
        ),
      ),
    );
  }

  Widget _timeline(List<Todo> tasks, bool isWide) {
    final planning = ref.watch(focusSessionPlanningProvider);
    final settings = ref.watch(dayTimelineSettingsProvider);
    final times = ref.watch(planningCurrentTimesProvider);
    // The one-shot read lands before the day is worked out. A layout worked
    // out without it puts an Outcome with a Time context, a time window or a
    // Place's hours at the flow origin, and its tile jumps when the read
    // lands. The Now timeline waits the same way, for the same reason
    // (see NowTimelineExtras.timeWindowsLoaded): a placement made without the
    // window is a placement the day keeps.
    //
    // The read is one snapshot of the current Actions, so the windows, the
    // Time contexts and the Place's hours always describe the same Actions:
    // a write that lands while it is read cannot leave an Outcome with a
    // time neither its old nor its new Action allows.
    //
    // A failed read is not a landed read: it says nothing about the windows,
    // and a day worked out without them is a day the app keeps. So the day is
    // worked out from reads that succeeded — an empty map is a successful
    // read — and a failed read asks the user to try again.
    if (!times.hasValue) {
      if (times.hasError) {
        return _timelineReadError();
      }
      return const SizedBox.shrink();
    }
    final snapshot = times.requireValue;
    final timeContexts = snapshot.contexts;
    final timeWindows = snapshot.windows;
    final hoursByOutcome = snapshot.placeHours;
    // The Sprints done, read from the record: the same lane the Now screen
    // draws, so the two timelines of one day read alike.
    final sprintMarks =
        ref.watch(planningSprintMarksProvider).asData?.value ?? const [];
    // Which Outcomes are Timeboxed (issue #923): their tile carries the
    // heavier bottom edge. Absent from the map == not Timeboxed, and the map
    // is empty until the first emission lands, so no tile shows the edge
    // speculatively.
    final timeboxedIds =
        ref.watch(currentTimeboxedProvider).value ?? const <String, bool>{};
    final entries = dayTimelineEntriesFor(
      tasks: tasks,
      defaultEstimateMinutes: settings.defaultEstimateMinutes,
      now: _flowOrigin,
      timeContexts: timeContexts,
      timeWindows: {
        for (final entry in timeWindows.entries) entry.key: entry.value.hours
      },
      placeHours: {
        for (final entry in hoursByOutcome.entries)
          entry.key: entry.value.hours
      },
      pinnedStarts: planning.pinnedStartByTaskId,
      timeboxedTaskIds: {
        for (final entry in timeboxedIds.entries)
          if (entry.value) entry.key
      },
    );
    return DayTimeline(
      scope: 'planning',
      entries: entries,
      flowOrigin: _flowOrigin,
      availableMinutes: planning.availableMinutes,
      chunkUnitMinutes: settings.chunkUnitMinutes,
      sprintMarks: sprintMarks,
      onSetPinnedStart: (outcomeId, startAt) async => ref
          .read(focusSessionPlanningProvider.notifier)
          .setPinnedStart(outcomeId, startAt),
      pixelsPerMinute: isWide
          ? dayTimelineWidePixelsPerMinute
          : dayTimelinePhonePixelsPerMinute,
    );
  }

  /// The reads failed, so no day is worked out: a day worked out without the
  /// windows is a day the app keeps (see [_timeline]).
  Widget _timelineReadError() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Could not load today\'s time windows, Time contexts and place '
          'hours.',
          key: const Key('planning_timeline_read_error'),
          style: TextStyle(fontSize: 14, color: Colors.grey[600]),
        ),
        TextButton(
          key: const Key('planning_timeline_read_retry'),
          onPressed: () {
            ref.invalidate(planningCurrentTimesProvider);
          },
          child: const Text('Try again'),
        ),
      ],
    );
  }

  Future<void> _startDay(BuildContext context, WidgetRef ref) async {
    // One start at a time: a second tap while the first start is still
    // opening its session would take the first start's allowance away — the
    // second start publishes its own session id, and its own open then fails
    // (a session is already open) and clears the allowance — and the gate
    // would then show the session-open page for the session the first tap
    // opened (#1302). The tap is ignored; the first start carries the day.
    if (_starting) return;
    setState(() => _starting = true);
    // Taken before the await: starting the day resets the planning step and
    // opens a session, either of which unmounts this step while startDay() is
    // still awaiting the store (#901). The router outlives it.
    final router = GoRouter.of(context);
    final notifier = ref.read(focusSessionPlanningProvider.notifier);
    try {
      await notifier.startDay();
    } catch (e) {
      debugPrint('Failed to start day: $e');
      // The day did not start: the button is live again, so the user can try
      // once more.
      if (mounted) setState(() => _starting = false);
      return;
    }
    router.go('/focus');
  }
}
