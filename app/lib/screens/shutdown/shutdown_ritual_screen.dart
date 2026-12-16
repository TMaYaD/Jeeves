/// Evening shutdown ritual — outer container screen (Issue #83).
///
/// Steps 0–1 are composed against the shared [Wizard] widget, and so is the
/// "anything else" question and the habit step, which take the place of Close
/// Day while the closing day has open Habits; Close Day
/// is rendered standalone — full-screen moon-rise animation
/// that commits dispositions, fades out, and exits the app. The wizard
/// chrome is owned by [Wizard] per issue #322; each [WizardStep] owns its
/// own footer widget through [WizardStep.footer].
///
/// Step 1 → Step 2 advances automatically once the user resolves the last
/// unfinished task; the screen latches onto [CloseDayStep] once reached so
/// `closeDay()` resetting `currentStep` mid fade-out cannot expose the
/// Review step underneath.
///
/// A day with nothing left to resolve takes the **all-done** ritual instead:
/// the question and the habit step alone, with no Review, no Resolve
/// Unfinished and no Close Day screen. The question is asked on that day too:
/// a day can be worked off the Plan entirely.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/gtd_database.dart'
    show ManualTimeLogRefused, SessionAlreadyClosed;
import '../../models/ritual.dart';
import '../../providers/ceremony_in_progress_provider.dart';
import '../../providers/evening_shutdown_provider.dart';
import '../../providers/focus_session_planning_provider.dart';
import '../../providers/habit_progress_provider.dart';
import '../../providers/shutdown_habits_provider.dart';
import '../../widgets/ceremony/ceremony_pop_scope.dart';
import '../../widgets/ceremony/wizard.dart';
import '../habits/habit_copy.dart';
import 'shutdown_copy.dart';
import 'steps/anything_else_step.dart';
import 'steps/close_day_step.dart';
import 'steps/habit_check_in_step.dart';
import 'steps/settled_review_step.dart';
import 'steps/unfinished_tasks_step.dart';

class ShutdownRitualScreen extends ConsumerStatefulWidget {
  const ShutdownRitualScreen({super.key, this.allDone = false});

  /// Every Outcome on the Review surface is done: there is nothing left to
  /// resolve and nothing to dispose of, so the ritual is the "anything else"
  /// question and the habit step alone, and it closes the session when the
  /// user is done. It has no Review, no Resolve Unfinished and no Close Day
  /// screen.
  final bool allDone;

  @override
  ConsumerState<ShutdownRitualScreen> createState() =>
      _ShutdownRitualScreenState();
}

class _ShutdownRitualScreenState extends ConsumerState<ShutdownRitualScreen> {
  late final CeremonyInProgressNotifier _ceremonyNotifier;
  late final ShutdownThenPlanNotifier _thenPlanNotifier;
  // True when Daily Planning launched this performance. Only then does
  // dispose() clear the intent, so it can never clobber a fresh set(true)
  // made for a later performance.
  late final bool _launchedByDailyPlanning;
  int? _resolveInitialTotal;
  bool _showCloseDay = false;

  /// The open Habits, latched the first time the habit step is reached so a
  /// row stays in place after its Check-in. Null until then.
  List<ShutdownOpenHabit>? _latchedHabits;

  static const _ceremonyId = 'shutdown';
  static const _accent = Color(0xFF1E3A5F);
  static const _stepTitles = ['Review Your Day', 'Resolve Unfinished'];

  /// The title of the "anything else" page. The question itself is the
  /// step's body.
  static const _anythingElseTitle = 'Anything else';

  @override
  void initState() {
    super.initState();
    // Capture the notifier now so dispose() can call exit() without
    // touching `ref` after the widget has been unmounted.
    _ceremonyNotifier = ref.read(ceremonyInProgressProvider.notifier);
    _thenPlanNotifier = ref.read(shutdownThenPlanProvider.notifier);
    _launchedByDailyPlanning = ref.read(shutdownThenPlanProvider);
    // hold the Nudge while this Ceremony performance is in progress.
    // Defer `enter()` to the post-frame callback — Riverpod 3.x forbids
    // notifier mutation during the build phase, which initState is part of.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ceremonyNotifier.enter(RitualId.eveningShutdown);
      // Evening Shutdown has no intro: showing its first step is the start.
      ref.read(eveningShutdownProvider.notifier).markStarted();
      if (widget.allDone) {
        // The all-done ritual always asks the question: the flag belongs to
        // the performance, and this performance asks it.
        ref.read(eveningShutdownProvider.notifier).reopenAnythingElseStep();
      }
    });
  }

  @override
  void dispose() {
    // Defer `exit()` to a microtask — unmount runs while the widget tree is
    // locked, and Riverpod forbids notifier mutation during that phase (the
    // mirror of the deferred `enter()` above). The notifier guards against
    // the container being torn down before the microtask fires.
    final notifier = _ceremonyNotifier;
    Future.microtask(() => notifier.exit(RitualId.eveningShutdown));
    // The and-then-plan intent lives for one performance: leaving without
    // finishing (Close Day already clears it) must not colour a later one.
    if (_launchedByDailyPlanning) {
      final thenPlanNotifier = _thenPlanNotifier;
      Future.microtask(thenPlanNotifier.clear);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shutdownState = ref.watch(eveningShutdownProvider);
    final notifier = ref.read(eveningShutdownProvider.notifier);
    final step = shutdownState.currentStep;

    // The habit step needs the closing day and every Habit's history. Watch
    // both from the start so they are loaded by the time the step is reached.
    final closingDayAsync = ref.watch(shutdownClosingDayProvider);
    final histories = ref.watch(habitHistoriesProvider);
    final habitsReady = histories.hasValue && closingDayAsync.hasValue;
    if (!habitsReady && (histories.hasError || closingDayAsync.hasError)) {
      return CeremonyPopScope(
        // From Review (or the all-done ritual) there is nowhere earlier to go
        // back to, so Back must exit the ceremony rather than re-enter this
        // screen.
        onBack: widget.allDone || step == kShutdownReviewStep
            ? null
            : () => notifier.goToStep(kShutdownReviewStep),
        child: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(habitShutdownLoadErrorText,
                    key: Key('shutdown_habit_load_error')),
                TextButton(
                  key: const Key('shutdown_habit_load_retry'),
                  onPressed: () {
                    ref.invalidate(habitHistoriesProvider);
                    ref.invalidate(shutdownClosingDayProvider);
                  },
                  child: const Text(habitShutdownRetryLabel),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final liveOpenHabits = ref.watch(shutdownOpenHabitsProvider);
    final closingDay = closingDayAsync.value;
    ref.watch(shutdownHabitCheckInsProvider);

    if (widget.allDone) {
      return _buildAllDone(
        habitsReady: habitsReady,
        closingDay: closingDay,
        liveOpenHabits: liveOpenHabits,
        notifier: notifier,
      );
    }

    final pastResolve = step == kShutdownCloseDayStep && !_showCloseDay;
    // The habit step is reached after the "anything else" question is
    // answered, so the open Habits are latched then: a Habit added while
    // the question is up is still asked for.
    final pastQuestion = pastResolve && shutdownState.anythingElseStepDone;
    if (pastQuestion && !shutdownState.habitsStepDone && habitsReady) {
      _latchedHabits ??= liveOpenHabits;
    }
    final habitStepPending = pastQuestion &&
        !shutdownState.habitsStepDone &&
        (_latchedHabits == null || _latchedHabits!.isNotEmpty);

    // Still finding out whether there is a habit step: show nothing yet rather
    // than flash Close Day.
    if (habitStepPending && _latchedHabits == null) {
      return CeremonyPopScope(
        onBack: () => notifier.goToStep(kShutdownReviewStep),
        child: const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }

    // Lock onto CloseDayStep once reached. closeDay() resets currentStep to 0
    // mid fade-out; without this latch the parent would rebuild and unmount
    // CloseDayStep, exposing the Review step underneath.
    //
    // Close Day comes last: the "anything else" question is asked first, and
    // the habit step after that.
    final atCloseDay = step == kShutdownCloseDayStep &&
        !habitStepPending &&
        shutdownState.anythingElseStepDone;
    if (atCloseDay && !_showCloseDay) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_showCloseDay) {
          setState(() => _showCloseDay = true);
        }
      });
    }
    // A review that was not written sends the ritual back to Review: the
    // Close Day screen is released once the step has moved off it, so the
    // choices can be made again. The latch is what the failed close would
    // otherwise leave standing, and the reason it stays standing after a
    // successful close is the fade-out underneath it.
    if (_showCloseDay &&
        shutdownState.reviewNotSaved &&
        step != kShutdownCloseDayStep) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _showCloseDay) {
          setState(() => _showCloseDay = false);
        }
      });
    }
    // Close Day is the terminal confirmation — footer Back is unavailable,
    // so system back exits to the execution home like other completion
    // screens (the ritual itself exits the app once Close Day is tapped).
    if (_showCloseDay || atCloseDay) {
      return const CeremonyPopScope(onBack: null, child: CloseDayStep());
    }

    // Latch the initial unfinished count once so the resolve progress fills
    // correctly. Auto-advance off step 1 whenever the list is empty — covers
    // both "resolved the last task" and "nothing to resolve to begin with".
    //
    // The listener belongs to the Resolve step and to nothing else: the
    // unfinished list is the Resolve step's business, and a live watch left
    // running past the step re-queries the Review surface on every write —
    // including the write that closes the session. The ritual stops watching
    // the surface once it has left the step.
    if (step == kShutdownResolveStep) {
      ref.listen<AsyncValue<List<Todo>>>(unfinishedSelectedTodayProvider,
          (prev, next) {
        final tasks = next.asData?.value;
        if (tasks == null) return;
        if (tasks.isNotEmpty && _resolveInitialTotal == null) {
          setState(() => _resolveInitialTotal = tasks.length);
        }
        if (tasks.isEmpty &&
            ref.read(eveningShutdownProvider).currentStep ==
                kShutdownResolveStep) {
          notifier.advanceStep();
        }
      });
    }

    // If we render step 1 with no unfinished tasks (e.g. user landed here
    // directly with an empty list, so the listener above never observed a
    // transition), skip past it on the next frame.
    if (step == kShutdownResolveStep &&
        (ref.watch(unfinishedSelectedTodayProvider).asData?.value.isEmpty ??
            false)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            ref.read(eveningShutdownProvider).currentStep ==
                kShutdownResolveStep) {
          notifier.advanceStep();
        }
      });
    }

    double resolveProgress = 0.0;
    if (step == kShutdownResolveStep && _resolveInitialTotal != null && _resolveInitialTotal! > 0) {
      final current =
          ref.watch(unfinishedSelectedTodayProvider).asData?.value.length;
      if (current != null) {
        final resolved = _resolveInitialTotal! - current;
        resolveProgress = (resolved / _resolveInitialTotal!).clamp(0.0, 1.0);
      }
    }

    // The habit step counts as a step only when there are open Habits.
    final habitsForStep = _latchedHabits ?? liveOpenHabits;
    final showsHabitStep = habitsReady && habitsForStep.isNotEmpty;
    final stepCount = showsHabitStep ? 4 : 3;

    // The wizard's page is not the ritual's step: the "anything else"
    // question and the habit step both stand in for Close Day, in that
    // order. Page 3 exists only while the habit step is pending, which is
    // the one case that reaches the wizard with the question answered.
    final page = step < kShutdownCloseDayStep
        ? step
        : (shutdownState.anythingElseStepDone ? 3 : 2);

    final steps = <WizardStep>[
      WizardStep(
        title: _stepTitles[0],
        body: const SettledReviewStep(),
        subtitle: 'Step 1 of $stepCount',
        footer: WizardFooter(
          ceremonyId: _ceremonyId,
          accentColor: _accent,
          onBack: _backForStep(0, shutdownState, notifier),
          onNext: notifier.advanceStep,
        ),
      ),
      WizardStep(
        title: _stepTitles[1],
        body: const UnfinishedTasksStep(),
        activeFraction: resolveProgress,
        subtitle: 'Step 2 of $stepCount',
        // Dispositions on each task drive advancement here; the footer
        // offers no forward affordance, only Back. Back retreats the
        // unfinished snapshot cursor before crossing to Step 0.
        footer: BackOnlyFooter(
          ceremonyId: _ceremonyId,
          onBack: _backForStep(1, shutdownState, notifier),
        ),
      ),
      WizardStep(
        title: _anythingElseTitle,
        body: AnythingElseStep(onNo: notifier.finishAnythingElseStep),
        subtitle: 'Step 3 of $stepCount',
        // The question has no forward affordance of its own: "No" answers
        // it, and the entries it holds are added from the body.
        footer: BackOnlyFooter(
          ceremonyId: _ceremonyId,
          onBack: _backForStep(2, shutdownState, notifier),
        ),
      ),
      if (showsHabitStep && closingDay != null)
        WizardStep(
          title: habitShutdownStepTitle,
          body: HabitCheckInStep(
            closingDay: closingDay,
            habits: habitsForStep,
          ),
          activeFraction: _habitProgress(
            habitsForStep,
            ref.watch(shutdownHabitCheckInsProvider),
          ),
          subtitle: 'Step 4 of $stepCount',
          footer: ListItemFooter(
            ceremonyId: _ceremonyId,
            accentColor: _accent,
            onBack: _backForStep(3, shutdownState, notifier),
            onSkip: notifier.finishHabitsStep,
            onNext: notifier.finishHabitsStep,
            hasMoreItems: _anyHabitUntouched(
              habitsForStep,
              ref.watch(shutdownHabitCheckInsProvider),
            ),
          ),
        ),
    ];

    return CeremonyPopScope(
      // System back mirrors the active step's footer Back; on the first
      // step (no Back) it exits to the execution home.
      onBack: _backForStep(page, shutdownState, notifier),
      child: Wizard(
        ceremonyLabel: 'Evening Shutdown',
        ceremonyIcon: Icons.nightlight_outlined,
        accentColor: _accent,
        currentStep: page,
        steps: steps,
      ),
    );
  }

  /// The all-done ritual: the "anything else" question and, when the closing
  /// day has open Habits, the habit step. Both end in the session closing.
  ///
  /// There is no Review and no Resolve Unfinished (nothing on the Review
  /// surface is unfinished) and no Close Day screen (the session closes as
  /// soon as the last step is answered).
  Widget _buildAllDone({
    required bool habitsReady,
    required String? closingDay,
    required List<ShutdownOpenHabit> liveOpenHabits,
    required EveningShutdownNotifier notifier,
  }) {
    if (habitsReady) _latchedHabits ??= liveOpenHabits;
    final habits = _latchedHabits;
    if (habits == null || closingDay == null) {
      // Still finding out whether the day has open Habits: show nothing yet
      // rather than a step that would change under the user.
      return CeremonyPopScope(
        onBack: null,
        child: const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }
    final questionDone = ref.watch(
        eveningShutdownProvider.select((s) => s.anythingElseStepDone));
    // The habit step is asked only when the closing day has open Habits.
    final showsHabitStep = habits.isNotEmpty;
    // The question comes first; the habit step follows it.
    final page = questionDone && showsHabitStep ? 1 : 0;
    final made = ref.watch(shutdownHabitCheckInsProvider);

    final steps = <WizardStep>[
      WizardStep(
        title: _anythingElseTitle,
        body: _withCloseReport(AnythingElseStep(
          onNo: () => _answerAnythingElse(notifier),
          busy: _closingAfterAllDone,
        )),
        subtitle: 'Step 1 of ${showsHabitStep ? 2 : 1}',
        // The question has no forward affordance of its own: "No" answers it,
        // and the entries it holds are added from the body.
        footer: BackOnlyFooter(
          ceremonyId: _ceremonyId,
          onBack: () => context.go(kCeremonyExitRoute),
        ),
      ),
      if (showsHabitStep)
        WizardStep(
          title: habitShutdownStepTitle,
          body: _withCloseReport(
            HabitCheckInStep(closingDay: closingDay, habits: habits),
          ),
          activeFraction: _habitProgress(habits, made),
          subtitle: 'Step 2 of 2',
          footer: ListItemFooter(
            ceremonyId: _ceremonyId,
            accentColor: _accent,
            // Back goes to the question in front of it.
            onBack: notifier.reopenAnythingElseStep,
            onSkip: () => _closeAfterAllDone(notifier, closingDay),
            onNext: () => _closeAfterAllDone(notifier, closingDay),
            hasMoreItems: _anyHabitUntouched(habits, made),
            nextLabel: habitShutdownForwardLabelHabitsOnly,
          ),
        ),
    ];

    // The question is answered and there is no habit step to ask: the session
    // closes now.
    if (questionDone && !showsHabitStep && _closePending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _closeAfterAllDone(notifier, closingDay);
      });
    }

    return CeremonyPopScope(
      // System back mirrors the footer's Back: on the habit step it goes back
      // to the question; on the question it leaves the ceremony for Now.
      onBack: page == 1 ? notifier.reopenAnythingElseStep : null,
      child: Wizard(
        ceremonyLabel: 'Evening Shutdown',
        ceremonyIcon: Icons.nightlight_outlined,
        accentColor: _accent,
        currentStep: page,
        steps: steps,
      ),
    );
  }

  bool _closingAfterAllDone = false;

  /// Whether the close still has to run for the answer the user gave.
  ///
  /// The close runs once per answer: a refusal leaves the ritual where it is,
  /// and the user answers again to try again. The answer the last performance
  /// gave is not an answer here — the all-done ritual always asks the
  /// question.
  bool _closePending = false;

  /// The line the close has to say, and the control that answers it.
  ///
  /// The close can refuse — the minutes the user stated have nowhere to go,
  /// or the session has closed elsewhere — and it can close the day without
  /// saving all of it. The line stays on the screen until the user acts on
  /// it: a SnackBar disappears on a timer, and the control that answers the
  /// refusal cannot go with it.
  String? _allDoneMessage;
  String? _allDoneActionLabel;
  VoidCallback? _allDoneAction;

  /// The user answered the question: nothing else was worked on, so the day
  /// closes — unless the day has open Habits to ask about first.
  void _answerAnythingElse(EveningShutdownNotifier notifier) {
    // This answer is the one the close belongs to.
    _closePending = true;
    notifier.finishAnythingElseStep();
  }

  /// The step body with the close's line above it.
  ///
  /// The line is part of the step, not a SnackBar: it stays until the user
  /// acts on it, and the control that answers it stays with it.
  Widget _withCloseReport(Widget body) {
    final message = _allDoneMessage;
    if (message == null) return body;
    return Column(
      children: [
        _CloseReport(
          text: message,
          actionLabel: _allDoneActionLabel,
          onAction: _allDoneAction,
        ),
        Expanded(child: body),
      ],
    );
  }

  /// Closes the session and leaves for the inbox; when something turns out to
  /// be unfinished, the full ritual starts instead.
  ///
  /// The close can refuse: the minutes the user stated have nowhere to go, or
  /// the session has closed elsewhere. The refusal is shown in the step, with
  /// the way on, and the entries stay held, so the user can fix them and
  /// close the day again.
  Future<void> _closeAfterAllDone(
      EveningShutdownNotifier notifier, String closingDay) async {
    if (_closingAfterAllDone) return;
    _closingAfterAllDone = true;
    _closePending = false;
    if (mounted) {
      setState(() {
        _allDoneMessage = null;
        _allDoneActionLabel = null;
        _allDoneAction = null;
      });
    }
    try {
      final result = await notifier.closeAfterAllDone(closingDay);
      if (!mounted) return;
      if (!result.closed) {
        // Something on the Review surface turned out to be unfinished, or the
        // session changed under the ritual: the full ritual is the way on.
        context.go('/shutdown');
        return;
      }
      final lines = shutdownUnsavedDurationLines(result.unsavedDurations);
      if (lines.isEmpty) {
        // The day is closed and nothing was left out of it.
        context.go('/inbox');
        return;
      }
      // The day closed, but the minutes the user stated did not all land: the
      // Outcomes are named before the ritual lets go of the screen.
      setState(() {
        _allDoneMessage = lines.join('\n');
        _allDoneActionLabel = 'Go to Inbox';
        _allDoneAction = () => context.go('/inbox');
      });
    } on ManualTimeLogRefused {
      // The minutes the user stated have nowhere to go, so the close rolled
      // back: the session is still open and the entries are still held. The
      // ritual stays where it is, the user is told why, and the entry can be
      // taken back and the day closed again.
      if (!mounted) return;
      setState(() {
        _allDoneMessage = shutdownOffPlanTimeRefusedText;
        _allDoneActionLabel = 'Try again';
        _allDoneAction = () => _closeAfterAllDone(notifier, closingDay);
      });
    } on SessionAlreadyClosed {
      // The session this ritual is for has ended, so the close rolled back
      // with it: the answers and the stated minutes are still held, and no
      // retry can write them — the session stays closed.
      //
      // The line carries the way out, so the user is not left on a screen
      // whose button cannot succeed.
      if (!mounted) return;
      setState(() {
        _allDoneMessage = shutdownSessionAlreadyClosedText;
        _allDoneActionLabel = 'Go to Now';
        _allDoneAction = () => context.go(kCeremonyExitRoute);
      });
    } finally {
      // The close has settled: the entries can be edited again.
      _closingAfterAllDone = false;
    }
  }

  /// The Back callback for [pageIndex] — the same callback its footer
  /// renders. Null when Back is unavailable, which [CeremonyPopScope]
  /// translates into a ceremony exit.
  VoidCallback? _backForStep(
    int pageIndex,
    EveningShutdownState shutdownState,
    EveningShutdownNotifier notifier,
  ) =>
      switch (pageIndex) {
        kShutdownReviewStep => null,
        kShutdownResolveStep => shutdownState.unfinishedNav.canGoBack
            ? notifier.previousUnfinishedTask
            : () => notifier.goToStep(kShutdownReviewStep),
        // The "anything else" question: Resolve Unfinished is empty by now
        // and would only advance again, so Back goes to Review.
        2 => () => notifier.goToStep(kShutdownReviewStep),
        // The habit step: Back goes to the question in front of it.
        _ => notifier.reopenAnythingElseStep,
      };

  static bool _anyHabitUntouched(
    List<ShutdownOpenHabit> habits,
    Map<String, List<String>> made,
  ) =>
      habits.any((open) => (made[open.habit.id] ?? const []).isEmpty);

  static double _habitProgress(
    List<ShutdownOpenHabit> habits,
    Map<String, List<String>> made,
  ) {
    if (habits.isEmpty) return 0;
    final touched =
        habits.where((o) => (made[o.habit.id] ?? const []).isNotEmpty).length;
    return touched / habits.length;
  }
}

/// The line the all-done close has to say, with the control that answers it.
///
/// The close can refuse — the minutes the user stated have nowhere to go, or
/// the session has closed elsewhere — and it can close the day without saving
/// all of it. The line stays on the screen until the user acts on it: a
/// SnackBar disappears on a timer, and the control that answers the refusal
/// cannot go with it.
class _CloseReport extends StatelessWidget {
  const _CloseReport({
    required this.text,
    this.actionLabel,
    this.onAction,
  });

  /// What the close has to say, in the user's words.
  final String text;

  /// The label of the control that answers the line. Null when there is
  /// nothing to answer.
  final String? actionLabel;

  /// What the control does. Null when there is nothing to answer.
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final label = actionLabel;
    final action = onAction;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text,
            key: const Key('shutdown_all_done_report'),
            style: const TextStyle(
              color: Color(0xFFB91C1C),
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.4,
            ),
          ),
          if (label != null && action != null) ...[
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('shutdown_all_done_report_action'),
              onPressed: action,
              child: Text(label),
            ),
          ],
        ],
      ),
    );
  }
}
