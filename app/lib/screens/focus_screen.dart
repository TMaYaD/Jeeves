import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../models/ritual.dart';
import '../providers/database_provider.dart';
import '../providers/focus_session_planning_provider.dart';
import '../providers/focus_session_provider.dart';
import '../providers/focus_settings_provider.dart';
import '../providers/timeboxed_limit_provider.dart';
import '../providers/shutdown_habits_provider.dart'
    show readShutdownOpenHabits;
import '../providers/sprint_timer_provider.dart'
    show sprintTimerProvider;
import '../models/day_timeline.dart';
import '../utils/uuid.dart';
import '../providers/clock_provider.dart';
import '../providers/day_timeline_provider.dart';
import '../providers/place_hours_provider.dart';
import '../providers/time_window_provider.dart';
import '../utils/sprint_hint.dart';
import '../widgets/day_timeline/day_timeline.dart';
import '../widgets/meta_chip.dart';
import '../widgets/nudge_banner.dart'
    show
        InboxTooFullHead,
        LiveFocusHead,
        NudgeEmptyState,
        RitualHead,
        nudgeSurfaceHeadProvider;
import '../widgets/added_during_the_day_tag.dart';
import '../widgets/day_timeline/plan_and_timeline_layout.dart';
import '../widgets/outcome_row.dart';
import '../widgets/timeboxed_gate.dart';

class FocusScreen extends ConsumerWidget {
  const FocusScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncTasks = ref.watch(activeSessionTasksProvider);
    final activeSession = ref.watch(activeSessionProvider).asData?.value;
    final currentTaskId = activeSession?.currentTaskId;
    // Which Plan members the user has already answered for this session
    // (issue #693). Absent from the map == not Settled, and the map is empty
    // until the first emission lands — so nothing is ever struck off
    // speculatively. Completion is *not* left waiting on it: the row keeps
    // striking off on `doneAt` alone (see [_focusOutcomeRow]), which is what it did
    // before #693 and what AC4 preserves.
    final settlements = ref.watch(activeSessionSettlementsProvider).value ??
        const <String, SessionSettlement>{};
    // The session's Review surface (Plan plus anything engaged off-Plan). Null
    // until the stream first emits: an unknown surface must never read as an
    // empty one, or the first frame would offer "End Session" past an
    // unfinished Outcome (#885).
    final reviewSurface = ref.watch(activeSessionReviewSurfaceProvider).value;
    final addedDuringTheDayIds =
        ref.watch(activeSessionAddedDuringExecutionTaskIdsProvider).value ??
            const <String>{};
    // Which Outcomes are Timeboxed (issue #923). The mark rides the estimate
    // on the row; absent from the map == not Timeboxed, and the map is empty
    // until the first emission lands, so no row shows a mark speculatively.
    final timeboxedIds = ref.watch(currentTimeboxedProvider).value ??
        const <String, bool>{};

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: asyncTasks.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (err, _) => Center(child: Text('Error: $err')),
                data: (tasks) {
                  final sprintMinutes =
                      ref.watch(focusSettingsProvider).sprintDurationMinutes;
                  final withDue = tasks.where((t) => t.dueDate != null).toList()
                    ..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
                  final noDue = tasks.where((t) => t.dueDate == null).toList();
                  final sortedTasks = [...withDue, ...noDue];

                  // Planning-done derives from persistent session data: an
                  // open FocusSession exists (ADR-0020). This survives process
                  // death, so the "closed / carried over after idle" misreport
                  // (issue #460) becomes unreproducible.
                  final planningDone = activeSession != null;
                  // The "Begin Evening Shutdown" entry is shown once the user
                  // is in an open focus session (its Plan may be empty).
                  // Derived from the shared provider so the shutdown callout
                  // and the title bar's Re-plan action can't drift (#499).
                  final showShutdownEntry =
                      ref.watch(hasOpenSessionProvider);
                  // Tasks carried over ('rollover') from the last closed
                  // session — only while no session is open.
                  final carriedOver = planningDone
                      ? const <Todo>[]
                      : (ref
                              .watch(lastClosedSessionRolloverTasksProvider)
                              .value ??
                          const <Todo>[]);
                  // The nudge that holds the Today's Tasks empty state: a live
                  // Focus, Inbox too full, the Weekly Review or Daily Planning,
                  // while no open session carries tasks. Evening Shutdown and
                  // no head keep the existing content.
                  final surfaceHead = ref.watch(nudgeSurfaceHeadProvider);
                  final nudgeHead = sortedTasks.isEmpty &&
                          (surfaceHead is LiveFocusHead ||
                              surfaceHead is InboxTooFullHead ||
                              (surfaceHead is RitualHead &&
                                  surfaceHead.ritual !=
                                      RitualId.eveningShutdown))
                      ? surfaceHead
                      : null;
                  // A live Focus with no row to resume it from — its Outcome is
                  // off the listed Plan, or its row is done or Settled and so
                  // offers no Start — gets its nudge above the rows instead.
                  final unresumableFocusHead = surfaceHead is LiveFocusHead &&
                          sortedTasks.isNotEmpty &&
                          !sortedTasks.any((t) =>
                              t.id == surfaceHead.outcomeId &&
                              t.doneAt == null &&
                              settlements[t.id] == null)
                      ? surfaceHead
                      : null;
                  // A column, not a lazy list: it is short and finite, and the
                  // timeline's height must never leave the Plan's rows or the
                  // shutdown entry unbuilt below the fold.
                  return SingleChildScrollView(
                      physics: const ClampingScrollPhysics(),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          PlanAndTimelineLayout(
                            timelineHeading: "Today's Schedule",
                            timelineBuilder: (isWide) =>
                                planningDone && sortedTasks.isNotEmpty
                                    ? _NowTimeline(
                                        session: activeSession,
                                        // Plan order, not the due-date order of
                                        // the rows: Autoflow places in Plan
                                        // position order.
                                        tasks: tasks,
                                        pixelsPerMinute: isWide
                                            ? dayTimelineWidePixelsPerMinute
                                            : dayTimelinePhonePixelsPerMinute,
                                      )
                                    : Text(
                                        'Nothing is planned for today yet.',
                                        style: TextStyle(
                                            fontSize: 14,
                                            color: Colors.grey[400]),
                                      ),
                            // Re-plan lives in the shared title bar's
                            // page-action slot now (AppShell, #499), not in a
                            // bespoke ⋮ here.
                            planHeading: "Today's Tasks",
                            planChildren: [
                              if (unresumableFocusHead != null)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 16),
                                  child:
                                      NudgeEmptyState(head: unresumableFocusHead),
                                ),
                              if (planningDone && sortedTasks.isNotEmpty)
                                ...sortedTasks.map(
                                  (t) => _focusOutcomeRow(
                                    context,
                                    sprintMinutes: sprintMinutes,
                                    todo: t,
                                    currentTaskId: currentTaskId,
                                    settlement: settlements[t.id],
                                    addedDuringTheDay:
                                        addedDuringTheDayIds.contains(t.id),
                                    timeboxed: timeboxedIds[t.id] ?? false,
                                  ),
                                )
                              else if (sortedTasks.isEmpty && nudgeHead != null)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 16),
                                  child: NudgeEmptyState(head: nudgeHead),
                                )
                              else if (sortedTasks.isEmpty)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 16),
                                  child: Text(
                                    planningDone
                                        ? 'All tasks cleared — have a great day!'
                                        : 'No tasks selected — plan your day to add some!',
                                    style: TextStyle(
                                        fontSize: 14, color: Colors.grey[400]),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 48),
                          // showShutdownEntry now comes from an opaque provider
                          // bool, so it no longer promotes [activeSession] to
                          // non-null here the way the old `planningDone && …`
                          // local derivation did. The explicit null-check
                          // restores promotion for [_beginShutdown] (which
                          // needs a non-null FocusSession); a transient null
                          // (AsyncLoading during re-subscription, when the
                          // provider's retained `.value` still reads true)
                          // harmlessly falls through to the Plan-the-Day CTA.
                          if (showShutdownEntry && activeSession != null)
                            _PrimaryCallout(
                              kind: focusCalloutKindFor(reviewSurface, settlements),
                              onTap: () => _beginShutdown(
                                  context, ref, reviewSurface, activeSession),
                            )
                          else if (nudgeHead == null)
                            FilledButton(
                              onPressed: () => _replanDay(context, ref),
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFFEFF6FF),
                                foregroundColor: const Color(0xFF2563EB),
                                minimumSize: const Size.fromHeight(52),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              child: const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.wb_sunny_outlined, size: 18),
                                  SizedBox(width: 8),
                                  Text(
                                    'Plan the Day',
                                    style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.bold),
                                  ),
                                ],
                              ),
                            ),
                          // Tasks carried over ('rollover' disposition) from
                          // the last closed session. "Last session", not
                          // "yesterday": sessions are calendar-independent and
                          // may span days (issue #460; CONTEXT.md § Engagement).
                          if (!planningDone && carriedOver.isNotEmpty) ...[
                            const SizedBox(height: 24),
                            const _SectionLabel(
                                'CARRIED OVER FROM LAST SESSION'),
                            const SizedBox(height: 8),
                            ...carriedOver
                                .map((t) => OutcomeRow(
                                  title: t.title,
                                  priority: t.priority,
                                  muted: true,
                                  timeEstimateMinutes: t.timeEstimate,
                                  leading: const Icon(Icons.update_outlined,
                                    size: 14, color: Color(0xFFD1D5DB)),
                                )),
                          ],
                          const SizedBox(height: 32),
                        ],
                      ),
                    );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _replanDay(BuildContext context, WidgetRef ref) {
    // Entering the planning ceremony is a plain navigation. The reset of a
    // completed performance now happens on the sequenced Shutdown → Planning
    // path (see close_day_step.dart): Re-plan is only offered while a session
    // is open, so it lands on the blocked-start interstitial and passes
    // through Evening Shutdown first. A direct "Plan the Day" with no session
    // resumes the in-memory draft as today (issue #180 behaviour preserved).
    context.go('/focus-session-planning');
  }

  /// Either ends the session cleanly (every Outcome on the Review surface done) or routes the user into
  /// the evening-shutdown ritual where they assign dispositions to unfinished
  /// tasks. The session is only closed by [closeSession] / the ritual itself.
  ///
  /// The all-done test stays keyed on Completion alone, deliberately. A day
  /// where everything Settled to a non-done verdict must still go through
  /// Evening Shutdown: `closeSession` is not a Disposition commit point, so
  /// closing there would silently drop every implicit `rollover` — and it would
  /// skip the grouped summary on exactly the days that summary exists for. The
  /// rule the two branches encode: `closeSession` is for a day with nothing to
  /// dispose; `/shutdown` is for a day with anything.
  Future<void> _beginShutdown(
    BuildContext context,
    WidgetRef ref,
    List<Todo>? reviewSurface,
    FocusSession session,
  ) async {
    // Not loaded == something may be outstanding: go through the wizard.
    final allDone =
        reviewSurface != null && reviewSurface.every((t) => t.doneAt != null);
    if (allDone) {
      final db = ref.read(databaseProvider);
      // Habits still open for the day being closed keep the session open: the
      // habit step is asked first, alone, and it closes the session after.
      final openHabits =
          await readShutdownOpenHabits(db, ref.read(clockProvider)());
      if (!context.mounted) return;
      if (openHabits.isNotEmpty) {
        context.go('/shutdown?habitsOnly=1');
        return;
      }
      // The list on screen may belong to an earlier moment (a new session
      // paired with the empty list from before it opened), so the close
      // re-reads this session's Review surface and refuses if anything is
      // unfinished.
      final closed = await db.focusSessionDao
          .closeSessionIfNothingToDispose(sessionId: session.id);
      if (!context.mounted) return;
      context.go(closed ? '/inbox' : '/shutdown');
    } else {
      context.go('/shutdown');
    }
  }
}

// ---------------------------------------------------------------------------
// Task row
// ---------------------------------------------------------------------------

Widget _focusOutcomeRow(
  BuildContext context, {
  required Todo todo,
  required String? currentTaskId,
  required SessionSettlement? settlement,
  required int sprintMinutes,
  bool addedDuringTheDay = false,
  bool timeboxed = false,
}) {
  final estimate = todo.timeEstimate;
  final isDone = todo.doneAt != null;
  final isSettled = settlement != null;
  // The Sprint count is a hint: it says roughly how many Sprints the work may
  // take, and it never sets a target.
  final sprintHint = sprintHintLabel(
    timeEstimateMinutes: estimate,
    sprintDurationMinutes: sprintMinutes,
  );
  // Completion alone owns the filled glyph; every Settlement strikes the title
  // and removes Start because the Outcome is handled for this session.
  return OutcomeRow(
    title: todo.title,
    priority: todo.priority,
    struck: isDone || isSettled,
    onTap: () => context.push('/task/${todo.id}'),
    meta: estimate == null && todo.dueDate == null && !addedDuringTheDay
        ? null
        : Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (estimate != null)
                Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutcomeMetaLine(
                        timeEstimateMinutes: estimate, timeboxed: timeboxed),
                    if (sprintHint != null)
                      Text(
                        '· $sprintHint',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF9CA3AF),
                        ),
                      ),
                  ],
                ),
              if (todo.dueDate != null) OutcomeMetaLine(dueDate: todo.dueDate),
              if (addedDuringTheDay) const AddedDuringTheDayTag(),
            ],
          ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isDone)
          const Icon(Icons.check_circle, color: Color(0xFF2667B7), size: 20)
        else if (isSettled)
          const Icon(
            Icons.check_circle_outline,
            color: Color(0xFF9CA3AF),
            size: 20,
          )
        else
          _StartButton(todoId: todo.id, isResume: currentTaskId == todo.id),
        const SizedBox(width: 4),
        const Icon(Icons.chevron_right, color: Color(0xFF9CA3AF)),
      ],
    ),
  );
}

class _StartButton extends ConsumerWidget {
  const _StartButton({required this.todoId, required this.isResume});

  final String todoId;
  final bool isResume;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FilledButton(
      onPressed: () async {
        // If the sprint timer is already running for this task (e.g. we are
        // mid-break or in overtime), just navigate back to the active screen
        // rather than resetting the session.
        final sprint = ref.read(sprintTimerProvider);
        if (sprint.isActive && sprint.activeTaskId == todoId) {
          // After a restart the Sprint survives but the in-memory Focus does
          // not: resume it from the open stint (the one the timer names), or
          // Focus Mode would leave at once, as it does with no Focus.
          if (ref.read(focusModeProvider).activeTodoId == null) {
            await ref.read(focusModeProvider.notifier).resumeFromActiveLog();
          }
          if (context.mounted) context.push('/focus/active');
          return;
        }
        // If the in-memory focus state already tracks this task, just navigate.
        if (ref.read(focusModeProvider).activeTodoId == todoId) {
          if (context.mounted) context.push('/focus/active');
          return;
        }

        if (isResume) {
          // After a restart the in-memory focus state is cleared, but the DB
          // session still has current_task_id set. Re-attach to the open time
          // log rather than opening a new one.
          final db = ref.read(databaseProvider);
          final log = await db.timeLogDao.watchActiveLog().first;
          if (log != null && log.taskId == todoId) {
            ref
                .read(focusModeProvider.notifier)
                .resumeFrom(todoId, DateTime.parse(log.startedAt));
            if (context.mounted) context.push('/focus/active');
            return;
          }
        }

        // A Sprint that would start past a Timeboxed limit goes past the gate
        // first, before the engagement opens a TimeLog (issue #923).
        if (!context.mounted) return;
        final verdict = await guardSprintPastLimit(
          context,
          ref,
          outcomeId: todoId,
          start: () async {
            await ref.read(focusModeProvider.notifier).startFocus(todoId);
            if (context.mounted) {
              context.push('/focus/active');
            }
          },
        );
        // A verdict means the approach was stopped at its limit: the Sprint
        // never started, and the session carries on from here (issue #49).
        if (verdict == null) return;
        if (!context.mounted) return;
        await showApproachStoppedLanding(
          context,
          ref,
          outcomeId: todoId,
          verdict: verdict,
        );
      },
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0xFF2667B7),
        minimumSize: const Size(72, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle:
            const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      child: Text(isResume ? 'Resume' : 'Start'),
    );
  }
}

// ---------------------------------------------------------------------------
// Section label + carried-over read-only row
// ---------------------------------------------------------------------------

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.2,
        color: Color(0xFF9CA3AF),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Primary call-to-action footer
// ---------------------------------------------------------------------------

/// Which primary call-to-action the Now screen's footer offers.
///
/// [wrapUp] and [beginShutdown] both route to `/shutdown`; they differ only in
/// emphasis, because the label has to keep telling the truth about where the
/// tap goes. A filled "End Session" on a tap that opens a wizard would be copy
/// that lies.
@visibleForTesting
enum FocusCalloutKind { beginShutdown, wrapUp, endSession }

/// The footer's kind for [reviewSurface] (the session's Plan plus every Outcome
/// engaged off-Plan; null while not yet loaded) given [settlements].
///
/// * an unloaded surface → [FocusCalloutKind.beginShutdown]: unknown is never
///   treated as empty;
/// * every Outcome's Completion recorded → [FocusCalloutKind.endSession], the one
///   state `closeSession` may be reached from (see [FocusScreen._beginShutdown]);
/// * every task **Settled**, not all done → [FocusCalloutKind.wrapUp]: the user
///   is finished for the day, and the emphasis says so, but the tap still opens
///   Evening Shutdown so the day's Dispositions get committed;
/// * anything outstanding → [FocusCalloutKind.beginShutdown].
@visibleForTesting
FocusCalloutKind focusCalloutKindFor(
  List<Todo>? reviewSurface,
  Map<String, SessionSettlement> settlements,
) {
  if (reviewSurface == null) return FocusCalloutKind.beginShutdown;
  if (reviewSurface.every((t) => t.doneAt != null)) {
    return FocusCalloutKind.endSession;
  }
  if (reviewSurface.every((t) => settlements.containsKey(t.id))) {
    return FocusCalloutKind.wrapUp;
  }
  return FocusCalloutKind.beginShutdown;
}

class _PrimaryCallout extends StatelessWidget {
  const _PrimaryCallout({required this.kind, required this.onTap});

  final FocusCalloutKind kind;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (kind == FocusCalloutKind.endSession) {
      return FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          backgroundColor: const Color(0xFF1E3A5F),
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12)),
        ),
        child: const Text(
          'End Session',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
      );
    }
    const label = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.nightlight_outlined, size: 18),
        SizedBox(width: 8),
        Text(
          'Begin Evening Shutdown',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
      ],
    );
    // Everything on the Plan is Settled: the emphasis carries "you're finished
    // for the day" while the label keeps naming the destination.
    if (kind == FocusCalloutKind.wrapUp) {
      return FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          backgroundColor: const Color(0xFF1E3A5F),
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(52),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: label,
      );
    }
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: const Color(0xFF1E3A5F),
        backgroundColor: Colors.white,
        side: const BorderSide(color: Color(0xFF1E3A5F), width: 1.5),
        minimumSize: const Size.fromHeight(52),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: label,
    );
  }
}

/// The day timeline on the Now screen: the open session's Plan at its suggested
/// times, with the times the user set. Starts from the session's own start.
class _NowTimeline extends ConsumerWidget {
  const _NowTimeline({
    required this.session,
    required this.tasks,
    required this.pixelsPerMinute,
  });

  final FocusSession session;
  final List<Todo> tasks;

  /// The pixels one minute of the day takes: the day is drawn at a larger
  /// scale in the wide layout, where it has the room.
  final double pixelsPerMinute;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final extras = ref.watch(nowTimelineExtrasProvider);
    // Wait for the Time contexts, the named windows and the Place's hours:
    // laid out without them, an Outcome with a Time context, a windowed
    // Outcome or one at a Place with hours would start before its time opens
    // and stay there once started.
    if (!extras.timeContextsLoaded ||
        !extras.timeWindowsLoaded ||
        !extras.placeHoursLoaded) {
      // A failed read says nothing about the Time contexts, the windows or
      // the Place's hours: an empty map would lay an Outcome out before its
      // time opens, and the day keeps that placement. So a failed read works
      // no day out and asks the user to try again, the same way the planning
      // screen does.
      if (extras.timeContextsReadFailed ||
          extras.timeWindowsReadFailed ||
          extras.placeHoursReadFailed) {
        return _NowTimelineReadError(
          timeContextsReadFailed: extras.timeContextsReadFailed,
          timeWindowsReadFailed: extras.timeWindowsReadFailed,
          placeHoursReadFailed: extras.placeHoursReadFailed,
        );
      }
      // A read that is only pending is not a failure: nothing is shown until
      // it lands.
      return const SizedBox.shrink();
    }
    // Which Outcomes are Timeboxed (issue #923): their tile carries the
    // heavier bottom edge. Absent from the map == not Timeboxed, and the map
    // is empty until the first emission lands, so no tile shows the edge
    // speculatively.
    final timeboxedIds =
        ref.watch(currentTimeboxedProvider).value ?? const <String, bool>{};
    final flowOrigin =
        roundUpToFiveMinutes(DateTime.parse(session.startedAt).toLocal());
    final entries = dayTimelineEntriesFor(
      tasks: tasks,
      defaultEstimateMinutes: extras.settings.defaultEstimateMinutes,
      now: ref.read(clockProvider)(),
      timeContexts: extras.timeContexts,
      timeWindows: {
        for (final entry in extras.timeWindows.entries)
          entry.key: entry.value.hours
      },
      placeHours: {
        for (final entry in extras.placeHours.entries)
          entry.key: entry.value.hours
      },
      pinnedStarts: extras.pinnedStarts,
      engagedTaskIds: extras.engagedTaskIds,
      contextTags: extras.contextTags,
      batchState: extras.batchState,
      runningTaskId: session.currentTaskId,
      timeboxedTaskIds: {
        for (final entry in timeboxedIds.entries)
          if (entry.value) entry.key
      },
    );
    return DayTimeline(
      scope: session.id,
      entries: entries,
      flowOrigin: flowOrigin,
      availableMinutes: extras.availableMinutes,
      chunkUnitMinutes: extras.settings.chunkUnitMinutes,
      sprintMarks: extras.sprintMarks,
      carriedOnSprints: ref.watch(carriedOnSprintsProvider),
      onAcceptBatch: (startByOutcomeId) => ref
          .read(databaseProvider)
          .focusSessionDao
          .acceptBatch(
            sessionId: session.id,
            batchId: uuid.v4(),
            startByTaskId: startByOutcomeId,
          ),
      onDeclineBatch: (outcomeIds) => ref
          .read(databaseProvider)
          .focusSessionDao
          .declineBatchSuggestion(
            sessionId: session.id,
            taskIds: outcomeIds,
            declinedAt: ref.read(clockProvider)(),
          ),
      onSetPinnedStart: (outcomeId, startAt) => ref
          .read(databaseProvider)
          .focusSessionDao
          .setPinnedStart(
            sessionId: session.id,
            taskId: outcomeId,
            pinnedStartAt: startAt,
          ),
      pixelsPerMinute: pixelsPerMinute,
    );
  }
}

/// The Now timeline could not read the Time contexts, the time windows or the
/// Place's hours, so no day is worked out: the user is told and offered a
/// retry.
///
/// The look copies the planning screen's error and retry
/// (`planning_timeline_read_error`).
class _NowTimelineReadError extends ConsumerWidget {
  const _NowTimelineReadError({
    required this.timeContextsReadFailed,
    required this.timeWindowsReadFailed,
    required this.placeHoursReadFailed,
  });

  /// The Time contexts read failed, so Try again reads them again.
  final bool timeContextsReadFailed;

  /// The windows read failed, so Try again reads them again.
  final bool timeWindowsReadFailed;

  /// The Place's hours read failed, so Try again reads them again.
  final bool placeHoursReadFailed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Could not load today\'s time windows, Time contexts and place hours.',
          key: const Key('now_timeline_read_error'),
          style: TextStyle(fontSize: 14, color: Colors.grey[600]),
        ),
        TextButton(
          key: const Key('now_timeline_read_retry'),
          onPressed: () {
            // Only the source that failed is read again: a source that
            // succeeded keeps its answer.
            if (timeContextsReadFailed) {
              ref.invalidate(currentTimeContextsProvider);
            }
            if (timeWindowsReadFailed) {
              ref.invalidate(currentTimeWindowsProvider);
            }
            if (placeHoursReadFailed) {
              ref.invalidate(placeHoursProvider);
            }
          },
          child: const Text('Try again'),
        ),
      ],
    );
  }
}
