/// Weekly Review wizard — outer container screen (Issue #54).
///
/// Composes four list-driven [WizardStep]s against the shared [Wizard]
/// widget (Inbox, Waiting For, Next, Someday/Maybe). The final
/// "Review Complete" summary screen is rendered outside the wizard — it
/// is a post-ritual confirmation, not a step the user walks through.
/// Wizard chrome — header, segmented progress — is owned by [Wizard] per
/// issue #322; each step owns its own footer widget through
/// [WizardStep.footer].
///
/// There is no separate brain-dump step — capture happens through the
/// inbox throughout the week, not as a wizard ceremony.
///
/// The footer follows DPR's contract: Skip (secondary) while the
/// step's per-item cursor still points at a real item (`!nav.isComplete`),
/// swapping to Next step (primary, in the Weekly Review accent) only once
/// the cursor has advanced past the last item and the step body shows its
/// completion placeholder. "Skip" is anchored in the current item
/// ("dismiss this one"); "Next step" appears only after all items are
/// processed. On Process Inbox, which is Daily Planning's Clarify Inbox,
/// Skip instead sets the rest of the snapshot aside and the walk ends.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/ceremony_item_cost.dart';
import '../../models/clarify_tally.dart';
import '../../models/ritual.dart';
import '../../providers/ceremony_in_progress_provider.dart';
import '../../providers/ceremony_item_costs_provider.dart';
import '../../providers/focus_settings_provider.dart';
import '../../providers/periodic_review_provider.dart';
import '../../providers/periodic_review_ranker.dart';
import '../../providers/periodic_review_settings_provider.dart';
import '../../widgets/meta_chip.dart' show formatMinutesLabel;
import '../../widgets/clarify_shared_widgets.dart';
import '../../utils/snapshot_nav.dart' show SnapshotNav;
import '../../widgets/ceremony/ceremony_pop_scope.dart';
import '../../widgets/guided_clarify/guided_host_footer.dart';
import '../../widgets/guided_clarify/guided_question_back.dart';
import '../../widgets/ceremony/intro_step.dart';
import '../../widgets/ceremony/wizard.dart';
import 'steps/bypassed_step.dart';
import 'steps/next_step.dart';
import 'steps/someday_maybe_step.dart';
import 'steps/summary_step.dart';
import 'steps/waiting_for_step.dart';
import 'steps/zero_inbox_step.dart';

class PeriodicReviewScreen extends ConsumerStatefulWidget {
  const PeriodicReviewScreen({super.key});

  @override
  ConsumerState<PeriodicReviewScreen> createState() =>
      _PeriodicReviewScreenState();
}

class _PeriodicReviewScreenState
    extends ConsumerState<PeriodicReviewScreen> {
  late final CeremonyInProgressNotifier _ceremonyNotifier;
  late final PeriodicReviewNotifier _reviewNotifier;
  late final AppLifecycleListener _lifecycleListener;
  /// The session length chosen on the intro, in Sprint lengths; null is
  /// Everything.
  int? _budgetSprintCount;
  bool _starting = false;
  String? _startError;

  static const _ceremonyId = 'periodic_review';
  static const _accent = Color(0xFF059669);

  /// The intro title uses a neutral UI register (not Jeeves speak) — the
  /// Jeeves-speak sentence lives in the step body.
  static const _stepTitles = [
    'Before we begin',
    'Process Inbox',
    'Decide Bypassed Outcomes',
    'Review Waiting For',
    'Review Next',
    'Review Someday/Maybe',
  ];

  /// Bertie-speak proceed label for the intro, drawn once per mount so it
  /// stays stable across rebuilds (DESIGN.md § Voice).
  final String _introCtaLabel = introCtaLabel();

  /// Four user-driven steps carry the progress bar, five when the session
  /// holds a Bypassed Outcome. Step 0 is the intro (excluded via
  /// [Wizard.leadingNonProgressSteps]); the "Review Complete" summary renders
  /// outside the wizard once `currentStep == kStepSummary`.
  static int _progressSegmentCount(PeriodicReviewState state) =>
      _hasBypassedStep(state) ? 5 : 4;

  /// The Bypassed step exists only for a session that holds a Bypassed Outcome.
  static bool _hasBypassedStep(PeriodicReviewState state) =>
      state.bypassedNav.items?.isNotEmpty ?? false;

  /// Position of [step] among the steps this session shows. Equals the step's
  /// own number when the Bypassed step is hidden, so a working step reads
  /// "Step n of 4" / "Step n of 5" with n counting only the steps shown.
  static int _position(PeriodicReviewState state, int step) =>
      !_hasBypassedStep(state) && step > PeriodicReviewNotifier.kStepBypassed
          ? step - 1
          : step;
  static const int _kSummaryStepIndex = PeriodicReviewNotifier.kStepSummary;

  @override
  void initState() {
    super.initState();
    // Capture the notifier now so dispose() can call exit() without
    // touching `ref` after the widget has been unmounted.
    _ceremonyNotifier = ref.read(ceremonyInProgressProvider.notifier);
    _reviewNotifier = ref.read(periodicReviewProvider.notifier);
    // The sitting clock runs only while the review is on screen. The app
    // going to the background is leaving it; a system dialog over the app
    // is not, so `onInactive` is left alone.
    _lifecycleListener = AppLifecycleListener(
      onHide: _reviewNotifier.onAppHidden,
      onShow: _reviewNotifier.onAppShown,
    );
    // A sitting's state outlives the screen: coming back to a sitting
    // restarts the clock.
    _reviewNotifier.onReviewScreenMounted();
    // hold the Nudge while this Ceremony performance is in progress.
    // Defer `enter()` to the post-frame callback — Riverpod 3.x forbids
    // notifier mutation during the build phase, which initState is part of.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ceremonyNotifier.enter(RitualId.weeklyReview);
    });
    // Pre-load every step's snapshot before the user can interact with
    // the wizard. Loading lazily on step entry let items routed in an
    // earlier step (e.g. inbox → maybe) leak into the matching later
    // step (Someday/Maybe), where the user already decided what to do
    // with them.
    Future.microtask(() async {
      if (!mounted) return;
      final notifier = ref.read(periodicReviewProvider.notifier);
      await notifier.loadAllSnapshots();
    });
  }

  @override
  void dispose() {
    // Leaving the screen leaves the sitting: the clock stops here.
    _lifecycleListener.dispose();
    _reviewNotifier.onReviewScreenUnmounted();
    // Defer `exit()` to a microtask — unmount runs while the widget tree is
    // locked, and Riverpod forbids notifier mutation during that phase (the
    // mirror of the deferred `enter()` above). The notifier guards against
    // the container being torn down before the microtask fires.
    final notifier = _ceremonyNotifier;
    Future.microtask(() => notifier.exit(RitualId.weeklyReview));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(periodicReviewProvider);
    final notifier = ref.read(periodicReviewProvider.notifier);
    final step = state.currentStep;
    // The same tally the step's last page reports, so the header and the
    // page can never disagree.
    final inboxTally = ref.watch(periodicReviewInboxTallyProvider).asData?.value;

    // Completion screen lives outside the wizard — it is a post-ritual
    // confirmation, not a step the user walks through.
    if (step >= _kSummaryStepIndex) {
      return const CeremonyPopScope(
        onBack: null,
        child: Scaffold(
          backgroundColor: Colors.white,
          body: SafeArea(child: SummaryStep()),
        ),
      );
    }

    final steps = <WizardStep>[
      _introStep(state, notifier),
      _listStep(
        title: _stepTitles[1],
        body: const ZeroInboxStep(),
        nav: state.inboxNav,
        verb: 'processed',
        stepIndex: PeriodicReviewNotifier.kStepInbox,
        currentStep: step,
        skip: notifier.skipInbox,
        previous: notifier.previousInbox,
        notifier: notifier,
        state: state,
        subtitle: _inboxSubtitle(state, inboxTally),
      ),
      if (_hasBypassedStep(state)) _bypassedStep(state, notifier),
      _listStep(
        title: _stepTitles[3],
        body: const WaitingForStep(),
        nav: state.waitingForNav,
        verb: 'reviewed',
        stepIndex: PeriodicReviewNotifier.kStepWaitingFor,
        currentStep: step,
        skip: notifier.advanceWaitingFor,
        previous: notifier.previousWaitingFor,
        notifier: notifier,
        state: state,
      ),
      _listStep(
        title: _stepTitles[4],
        body: const NextStep(),
        nav: state.nextNav,
        verb: 'reviewed',
        stepIndex: PeriodicReviewNotifier.kStepNext,
        currentStep: step,
        skip: notifier.advanceNext,
        previous: notifier.previousNext,
        notifier: notifier,
        state: state,
      ),
      _listStep(
        title: _stepTitles[5],
        body: const SomedayMaybeStep(),
        nav: state.somedayNav,
        verb: 'reviewed',
        stepIndex: PeriodicReviewNotifier.kStepSomeMaybe,
        currentStep: step,
        skip: notifier.advanceSomeday,
        previous: notifier.previousSomeday,
        notifier: notifier,
        state: state,
      ),
    ];

    return CeremonyPopScope(
      // System back mirrors the active step's footer Back; when that is
      // unavailable (step 0, first item) it exits to the execution home.
      onBack: _backForCurrentStep(state, notifier),
      child: Wizard(
        ceremonyLabel: 'Weekly Review',
        ceremonyIcon: Icons.refresh,
        accentColor: _accent,
        currentStep: _position(state, step),
        steps: steps,
        progressSegmentCount: _progressSegmentCount(state),
        leadingNonProgressSteps: 1,
      ),
    );
  }

  /// The duration-estimate intro (#486): a real first step excluded from the
  /// progress count. The estimate is the learned cost per item kind applied to
  /// the inbox Captures and the Outcomes, sourced from the navs the mount
  /// preloads — loading until all report `isLoaded`.
  WizardStep _introStep(
    PeriodicReviewState state,
    PeriodicReviewNotifier notifier,
  ) {
    final allLoaded = state.inboxNav.isLoaded &&
        state.bypassedNav.isLoaded &&
        state.waitingForNav.isLoaded &&
        state.nextNav.isLoaded &&
        state.somedayNav.isLoaded;
    final itemCount = state.itemCount;
    final costs = ref.watch(ceremonyItemCostsProvider);
    final itemsCost = state.itemsCostAt(costs);
    final estimate = allLoaded
        ? IntroEstimateReady(
            rawMinutes: ceremonyCostMinutesRoundedUp(itemsCost),
            itemCount: itemCount,
          )
        : const IntroEstimateLoading();

    final sprintDurationMinutes =
        ref.watch(focusSettingsProvider).sprintDurationMinutes;
    final sprintCounts = weeklyReviewBudgetSprintCounts(
      itemsCost,
      sprintDurationMinutes: sprintDurationMinutes,
      costliestItemCost: state.costliestItemCostAt(costs),
    );
    // A choice that is no longer offered falls back to Everything.
    final selectedSprintCount = sprintCounts.contains(_budgetSprintCount)
        ? _budgetSprintCount
        : null;
    final budgetMinutes = selectedSprintCount == null
        ? null
        : selectedSprintCount * sprintDurationMinutes;
    final continuing = ref.watch(periodicReviewOpenSinceProvider) != null;
    final intro = CeremonyIntroBody(
      accentColor: _accent,
      estimate: estimate,
      bodyPool: continuing ? const [
        'Let us continue where we left off, sir. I make the remainder {duration}.',
        'The rest of the estate awaits, sir — {duration}, by my reckoning.',
      ] : wrIntroBodyPool,
      lightDayPool: introLightDayPool,
    );

    return WizardStep(
      title: _stepTitles[PeriodicReviewNotifier.kStepIntro],
      // Explicit empty subtitle: the intro is not a numbered step, so the
      // wizard suppresses the "Step N of M" fallback here.
      subtitle: '',
      body: sprintCounts.isEmpty && _startError == null
          ? intro
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 24),
              children: [
                intro,
                if (allLoaded && sprintCounts.isNotEmpty && !state.sessionStarted) ...[
                  const SizedBox(height: 24),
                  const Center(child: Text('Time for this session')),
                  const SizedBox(height: 12),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final sprintCount in sprintCounts)
                          ClarifyEstimateChip(
                            label: formatMinutesLabel(
                                sprintCount * sprintDurationMinutes),
                            selected: selectedSprintCount == sprintCount,
                            onTap: () {
                              if (!_starting) {
                                setState(() => _budgetSprintCount = sprintCount);
                              }
                            },
                          ),
                        ClarifyEstimateChip(
                          label: 'Everything (${formatMinutesLabel(introDisplayMinutes(
                              ceremonyCostMinutesRoundedUp(itemsCost)))})',
                          selected: selectedSprintCount == null,
                          onTap: () {
                            if (!_starting) {
                              setState(() => _budgetSprintCount = null);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ],
                if (_startError != null)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_startError!),
                  ),
              ],
            ),
      footer: WizardFooter(
        ceremonyId: _ceremonyId,
        accentColor: _accent,
        onBack: null,
        onNext: _starting ? null : () async {
          setState(() { _starting = true; _startError = null; });
          try {
            await notifier.startSession(budgetMinutes: budgetMinutes);
          } catch (error) {
            if (mounted) setState(() => _startError = error.toString());
          } finally {
            if (mounted) setState(() => _starting = false);
          }
        },
        nextLabel: _startError == null ? _introCtaLabel : 'Retry',
      ),
    );
  }

  /// The Back callback for the active step — the same callback its footer
  /// renders (see [_listStep]). Null when Back is unavailable (step 0,
  /// first item), which [CeremonyPopScope] translates into a ceremony exit.
  VoidCallback? _backForCurrentStep(
    PeriodicReviewState state,
    PeriodicReviewNotifier notifier,
  ) {
    final step = state.currentStep;
    // The intro has no Back — system back exits the ceremony.
    if (step == PeriodicReviewNotifier.kStepIntro) return null;
    final nav = switch (step) {
      PeriodicReviewNotifier.kStepInbox => state.inboxNav,
      // Decisions are tracked by id, not by cursor: Back never re-offers one.
      PeriodicReviewNotifier.kStepBypassed => const SnapshotNav<Never>(),
      PeriodicReviewNotifier.kStepWaitingFor => state.waitingForNav,
      PeriodicReviewNotifier.kStepNext => state.nextNav,
      _ => state.somedayNav,
    };
    final VoidCallback previous = switch (step) {
      PeriodicReviewNotifier.kStepInbox => notifier.previousInbox,
      PeriodicReviewNotifier.kStepBypassed => () {},
      PeriodicReviewNotifier.kStepWaitingFor => notifier.previousWaitingFor,
      PeriodicReviewNotifier.kStepNext => notifier.previousNext,
      _ => notifier.previousSomeday,
    };
    return _backFor(
      nav: nav,
      previous: previous,
      stepIndex: step,
      currentStep: step,
      notifier: notifier,
    );
  }

  /// Back routing shared by the footers and the system-back handler:
  /// retreat the per-item cursor while past item 0; from item 0 of any
  /// working step, cross to the previous step (Process Inbox's first item
  /// crosses back to the intro). Only the intro itself has no Back.
  VoidCallback? _backFor({
    required SnapshotNav<dynamic> nav,
    required VoidCallback previous,
    required int stepIndex,
    required int currentStep,
    required PeriodicReviewNotifier notifier,
  }) {
    final VoidCallback? back;
    if (nav.canGoBack) {
      back = previous;
    } else if (stepIndex == PeriodicReviewNotifier.kStepIntro) {
      // From the first item of Process Inbox (the first working step) Back
      // crosses to the intro; only the intro itself has no Back.
      back = null;
    } else {
      back = () => unawaited(notifier.previousStep());
    }
    // Process Inbox clarifies Captures: with the guided flow mounted, Back
    // first means the previous question, then the previous Capture.
    if (stepIndex != PeriodicReviewNotifier.kStepInbox || back == null) {
      return back;
    }
    return () {
      if (ref.read(guidedQuestionBackProvider).tryGoBack()) return;
      back!();
    };
  }

  /// The Bypassed step. Its footer is Back only until every Outcome in it has a
  /// decision, then Next step: there is no Skip.
  WizardStep _bypassedStep(
    PeriodicReviewState state,
    PeriodicReviewNotifier notifier,
  ) {
    final nav = state.bypassedNav;
    final back = _backFor(
      nav: const SnapshotNav<Never>(),
      previous: () {},
      stepIndex: PeriodicReviewNotifier.kStepBypassed,
      currentStep: state.currentStep,
      notifier: notifier,
    );
    return WizardStep(
      title: _stepTitles[PeriodicReviewNotifier.kStepBypassed],
      body: const BypassedStep(),
      activeFraction: nav.isLoaded && !nav.isEmpty
          ? (state.bypassedDecidedIds.length / nav.length).clamp(0.0, 1.0)
          : 0.0,
      subtitle: _subtitle(state, nav, PeriodicReviewNotifier.kStepBypassed,
          'decided',
          consumed: state.bypassedDecidedIds.length),
      footer: state.bypassedAllDecided
          ? WizardFooter(
              ceremonyId: _ceremonyId,
              accentColor: _accent,
              onBack: back,
              onNext: () => unawaited(notifier.advanceStep()),
            )
          : BackOnlyFooter(ceremonyId: _ceremonyId, onBack: back),
    );
  }

  /// Builds a list-driven step (Inbox / Waiting For / Next /
  /// Someday-Maybe). Skip advances the per-item cursor while items
  /// remain; Next step crosses once the cursor is on the last item.
  /// Process Inbox is the exception: its Skip sets the rest of the snapshot
  /// aside and ends the walk (see [PeriodicReviewNotifier.skipInbox]).
  ///
  /// Back retreats the cursor while past item 0; from item 0 of any
  /// list-driven step it falls through to `goToStep(currentStep - 1)` —
  /// Process Inbox's first item crosses back to the intro.
  WizardStep _listStep({
    required String title,
    required Widget body,
    required SnapshotNav<dynamic> nav,
    required String verb,
    required int stepIndex,
    required int currentStep,
    required VoidCallback skip,
    required VoidCallback previous,
    required PeriodicReviewNotifier notifier,
    required PeriodicReviewState state,
    String? subtitle,
  }) {
    final hasMore = _hasMoreItems(nav);
    final activeFraction = nav.isLoaded && !nav.isEmpty
        ? (nav.index / nav.length).clamp(0.0, 1.0)
        : 0.0;

    return WizardStep(
      title: title,
      body: body,
      activeFraction: activeFraction,
      subtitle: subtitle ?? _subtitle(state, nav, stepIndex, verb),
      // The footer steps aside while the guided two-minute timer runs. Only
      // Process Inbox mounts the guided flow, so the signal is false on the
      // other list steps.
      footer: GuidedHostFooter(
        child: ListItemFooter(
          ceremonyId: _ceremonyId,
          accentColor: _accent,
          onBack: _backFor(
            nav: nav,
            previous: previous,
            stepIndex: stepIndex,
            currentStep: currentStep,
            notifier: notifier,
          ),
          onSkip: skip,
          // Next step is disabled while the snapshot is still loading;
          // notifier methods are Future-returning so the discard is
          // explicit.
          onNext: nav.isLoaded
              ? () => unawaited(notifier.advanceStep())
              : null,
          hasMoreItems: hasMore,
        ),
      ),
    );
  }

  /// Header subtitle for a list-driven step: "Step N of M · X / Y verb",
  /// or a loading / empty placeholder.
  String _subtitle(
    PeriodicReviewState state,
    SnapshotNav<dynamic> nav,
    int stepIndex,
    String verb, {
    int? consumed,
  }) {
    final stepLabel = _stepLabel(state, stepIndex);
    if (!nav.isLoaded) return '$stepLabel · Loading…';
    if (nav.isEmpty) return '$stepLabel · Nothing to review';
    final done = consumed ?? nav.index.clamp(0, nav.length);
    return '$stepLabel · $done / ${nav.length} $verb';
  }

  /// The Process Inbox header subtitle.
  ///
  /// Built from the same tally the step's last page reports, so the header
  /// and the page can never disagree: while the walk is on it says how many
  /// of the snapshot's Captures are clarified, and on the last page it
  /// reports the sitting — how many were clarified and how many were set
  /// aside. An index-based count would read "3 / 3 processed" over a page
  /// that says nothing was clarified.
  String _inboxSubtitle(PeriodicReviewState state, ClarifyTally? tally) {
    final nav = state.inboxNav;
    final stepLabel = _stepLabel(state, PeriodicReviewNotifier.kStepInbox);
    if (!nav.isLoaded || tally == null) return '$stepLabel · Loading…';
    if (nav.isEmpty) return '$stepLabel · Nothing to review';
    return '$stepLabel · ${clarifyTallySubtitle(tally,
        snapshotLength: nav.length, onLastPage: nav.isComplete)}';
  }

  /// "Step N of M" for [stepIndex].
  ///
  /// The intro is excluded from the progress count, so a working step's
  /// 1-based display number *is* its position among the steps shown:
  /// kStepInbox == 1 reads "Step 1 of 4".
  String _stepLabel(PeriodicReviewState state, int stepIndex) =>
      'Step ${_position(state, stepIndex)} of ${_progressSegmentCount(state)}';

  /// True when the cursor is still pointing at a real item — i.e. the
  /// snapshot is loaded and the cursor has not yet reached the end.
  /// Skip is shown while this is true; Next step appears only once the
  /// cursor has advanced past the last item ([nav.isComplete]) and the
  /// step body shows its completion placeholder.
  static bool _hasMoreItems<T>(SnapshotNav<T> nav) =>
      nav.isLoaded && !nav.isComplete;
}
