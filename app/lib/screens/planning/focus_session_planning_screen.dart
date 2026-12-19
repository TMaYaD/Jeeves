/// Focus session planning ritual — outer container screen (Issue #82).
///
/// Renders a full-screen, drawer-free wizard: a duration-estimate intro
/// (step 0, #486) followed by five user-driven steps (Inbox → Review →
/// Energy → Time → Plan Summary). The intro is a real first step excluded
/// from the progress count via [Wizard.leadingNonProgressSteps], so the bar
/// still reads "N of 5". Once the user starts the day the screen swaps the
/// wizard for the standalone "Today's Schedule" completion view —
/// completion screens live outside the wizard
/// because they are post-ritual confirmations, not steps the user walks
/// through. Wizard chrome — header and segmented progress bar — is owned
/// by the shared [Wizard] widget per issue #322; each [WizardStep] owns
/// its own footer widget through [WizardStep.footer].
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/ceremony_item_cost.dart';
import '../../models/clarify_tally.dart';
import '../../models/ritual.dart';
import '../../providers/ceremony_in_progress_provider.dart';
import '../../providers/ceremony_item_costs_provider.dart';
import '../../providers/focus_session_planning_provider.dart';
import '../../providers/outcome_filter_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/ceremony/ceremony_pop_scope.dart';
import '../../widgets/guided_clarify/guided_host_footer.dart';
import '../../widgets/guided_clarify/guided_question_back.dart';
import '../../widgets/ceremony/intro_step.dart';
import '../../widgets/ceremony/wizard.dart';
import '../common/filter_sidebar.dart';
import '../common/tag_cloud.dart';
import 'steps/energy_check_step.dart';
import 'steps/inbox_clarification_step.dart';
import 'steps/plan_summary_step.dart';
import 'steps/scheduled_review_step.dart';
import 'steps/task_review_step.dart';
import 'steps/time_check_step.dart';

class FocusSessionPlanningScreen extends ConsumerStatefulWidget {
  const FocusSessionPlanningScreen({super.key});

  @override
  ConsumerState<FocusSessionPlanningScreen> createState() =>
      _FocusSessionPlanningScreenState();
}

class _FocusSessionPlanningScreenState
    extends ConsumerState<FocusSessionPlanningScreen> {
  late final CeremonyInProgressNotifier _ceremonyNotifier;
  late final FocusSessionPlanningNotifier _planningNotifier;
  late final AppLifecycleListener _lifecycleListener;

  /// The wizard's Scaffold. It owns the filter sidebar the last step opens,
  /// so closing that sidebar on system back goes through its state.
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  static const _ceremonyId = 'planning';

  /// The intro title uses a neutral UI register (not Jeeves speak) — the
  /// Jeeves-speak sentence lives in the step body.
  static const _stepTitles = [
    'Before we begin',
    'Clarify Inbox',
    'Review Tasks',
    'Energy Check',
    'Time Check',
    'Build Today\'s Plan',
  ];

  /// Bertie-speak proceed label for the intro, drawn once per mount so it
  /// stays stable across rebuilds (DESIGN.md § Voice).
  final String _introCtaLabel = introCtaLabel();

  static const _accent = Color(0xFF2563EB);

  /// The intro is excluded from the progress count, so the bar renders 5
  /// segments across the five working steps. The completion screen sits one
  /// past the last working step (0 = intro, 1–5 = working, 6 = completion).
  static const int _kProgressSegmentCount = 5;
  static const int _kCompletionStepIndex = 6;

  @override
  void initState() {
    super.initState();
    // Capture the notifier now so dispose() can call exit() without
    // touching `ref` after the widget has been unmounted (Riverpod
    // forbids ref access in dispose).
    _ceremonyNotifier = ref.read(ceremonyInProgressProvider.notifier);
    _planningNotifier = ref.read(focusSessionPlanningProvider.notifier);
    // The sitting clock runs only while the performance is on screen. The
    // app going to the background is leaving it; a system dialog over the
    // app is not, so `onInactive` is left alone.
    _lifecycleListener = AppLifecycleListener(
      onHide: _planningNotifier.onAppHidden,
      onShow: _planningNotifier.onAppShown,
    );
    // A performance's state outlives the screen: coming back to one
    // restarts the clock.
    _planningNotifier.onPlanningScreenMounted();
    // hold the Nudge while this Ceremony performance is in progress.
    // Defer `enter()` to the post-frame callback — Riverpod 3.x forbids
    // notifier mutation during the build phase, which initState is part of.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ceremonyNotifier.enter(RitualId.dailyPlanning);
      // Recompute rollover pre-selection on mount (#461). Covers the
      // warm-process replan — reaching this screen next morning on an already
      // built notifier, which build()'s once-per-process microtask misses.
      // Fire-and-forget: the method is idempotent, guards against an open
      // session, and its reviewed-ids merge keeps deselected tasks out.
      final planning = ref.read(focusSessionPlanningProvider.notifier);
      planning.ensureRolloverPreload();
      // Pre-fill the Time step from the previous session's available time.
      planning.ensureAvailableTimePreload();
    });
  }

  @override
  void dispose() {
    // Leaving the screen leaves the performance: the clock stops here.
    _lifecycleListener.dispose();
    // Defer `exit()` to a microtask — unmount runs while the widget tree is
    // locked, and Riverpod forbids notifier mutation during that phase (the
    // mirror of the deferred `enter()` above). The notifier guards against
    // the container being torn down before the microtask fires.
    final notifier = _ceremonyNotifier;
    final planning = _planningNotifier;
    planning.onPlanningScreenUnmounted();
    Future.microtask(() {
      notifier.exit(RitualId.dailyPlanning);
      planning.clearStartedSession();
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Blocked-start gate (ADR-0020, ruling 4): a new session cannot open while
    // one is already open. If reached with an open session (via the Re-plan
    // menu or the planning notification), surface a blocking interstitial that
    // sequences the user through Evening Shutdown first — carrying an
    // and-then-plan intent so Close Day routes back here instead of exiting.
    final activeSession = ref.watch(activeSessionProvider).asData?.value;
    final state = ref.watch(focusSessionPlanningProvider);
    if (activeSession != null) {
      // The session this very performance just opened is not a blocker; Start
      // Day is already on its way to the Now screen.
      if (activeSession.id == state.startedSessionId) {
        return const Scaffold(body: SizedBox.shrink());
      }
      return const _SessionOpenInterstitial();
    }

    final notifier = ref.read(focusSessionPlanningProvider.notifier);
    final step = state.currentStep;

    // Completion screen lives outside the wizard — it is a post-ritual
    // confirmation, not a step the user walks through. The notifier still
    // owns currentStep so resuming mid-ritual returns to the same place.
    // The completion index sits one past the last working step; the intro
    // forces it apart from the (unchanged) progress-segment count.
    if (step >= _kCompletionStepIndex) {
      return const CeremonyPopScope(
        onBack: null,
        child: Scaffold(
          backgroundColor: Colors.white,
          body: SafeArea(child: ScheduledReviewStep()),
        ),
      );
    }

    final steps = <WizardStep>[
      _buildIntroStep(state, notifier),
      _buildInboxStep(state, notifier),
      _buildReviewStep(state, notifier),
      _buildEnergyStep(state, notifier),
      _buildTimeStep(state, notifier),
      _buildPlanSummaryStep(state, notifier),
    ];

    final stepBack = _backForStep(step, state, notifier);

    return CeremonyPopScope(
      // System back mirrors the active step's footer Back; when that is
      // unavailable (step 0, first item) it exits to the execution home.
      // An open filter sidebar takes the back first: it closes, and the
      // wizard stays on the step that opened it.
      onBack: stepBack == null
          ? null
          : () {
              if (_closeEndDrawer()) return;
              stepBack();
            },
      child: Wizard(
        scaffoldKey: _scaffoldKey,
        ceremonyLabel: 'Daily Planning',
        ceremonyIcon: Icons.wb_sunny_outlined,
        accentColor: _accent,
        currentStep: step,
        steps: steps,
        progressSegmentCount: _kProgressSegmentCount,
        leadingNonProgressSteps: 1,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Step factories
  // ---------------------------------------------------------------------------

  /// The duration-estimate intro (#486): a real first step excluded from the
  /// progress count. The estimate is the learned cost per item kind applied to
  /// the inbox Captures and the review Outcomes, plus 5 minutes flat (the flat
  /// covers the Energy/Time checks and task selection), sourced from
  /// [focusSessionPlanningIntroCountsProvider] —
  /// count-only reads that leave the inbox/review snapshot lifecycles
  /// untouched. Loading until the counts resolve; the CTA proceeds regardless.
  WizardStep _buildIntroStep(
    FocusSessionPlanningState state,
    FocusSessionPlanningNotifier notifier,
  ) {
    final counts = ref.watch(focusSessionPlanningIntroCountsProvider);
    final costs = ref.watch(ceremonyItemCostsProvider);
    final estimate = counts.when(
      data: (c) {
        final itemCount = c.inboxCount + c.reviewCount;
        return IntroEstimateReady(
          rawMinutes: ceremonyCostMinutesRoundedUp(ceremonyItemsCost(
                costs: costs,
                captureCount: c.inboxCount,
                outcomeCount: c.reviewCount,
              )) +
              5,
          itemCount: itemCount,
        );
      },
      loading: () => const IntroEstimateLoading(),
      error: (_, _) => const IntroEstimateLoading(),
    );

    return WizardStep(
      title: _stepTitles[0],
      // Explicit empty subtitle: the intro is not a numbered step, so the
      // wizard suppresses the "Step N of M" fallback here.
      subtitle: '',
      body: CeremonyIntroBody(
        accentColor: _accent,
        estimate: estimate,
        bodyPool: dprIntroBodyPool,
        lightDayPool: introLightDayPool,
      ),
      footer: WizardFooter(
        ceremonyId: _ceremonyId,
        accentColor: _accent,
        onBack: null,
        onNext: notifier.advanceStep,
        nextLabel: _introCtaLabel,
      ),
    );
  }

  VoidCallback? _backToPrevStep(
    FocusSessionPlanningState state,
    FocusSessionPlanningNotifier notifier,
  ) {
    if (state.currentStep == 0) return null;
    final previous = state.currentStep - 1;
    return () => notifier.goToStep(previous);
  }

  /// Closes the filter sidebar when it is open — the wizard's Scaffold owns
  /// it. Returns true when it closed one, so the caller leaves the step
  /// alone: system back closes the sidebar first, as on every other screen
  /// that carries one.
  bool _closeEndDrawer() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold == null || !scaffold.isEndDrawerOpen) return false;
    scaffold.closeEndDrawer();
    return true;
  }

  /// The Back callback for [stepIndex] — the same callback its footer
  /// renders. Null when Back is unavailable (step 0, first item), which
  /// [CeremonyPopScope] translates into a ceremony exit.
  VoidCallback? _backForStep(
    int stepIndex,
    FocusSessionPlanningState state,
    FocusSessionPlanningNotifier notifier,
  ) =>
      switch (stepIndex) {
        // The intro (step 0) has no Back — system back exits the ceremony.
        0 => null,
        // Clarify Inbox (step 1): retreat the item cursor first; from the
        // first item Back crosses to the intro (via _backToPrevStep).
        1 => _guidedQuestionFirst(
          state.inboxNav.canGoBack
              ? notifier.previousInboxItem
              : _backToPrevStep(state, notifier),
        ),
        // Review Tasks (step 2): at item 0 of the review snapshot Back
        // crosses to Clarify Inbox.
        2 => state.reviewNav.canGoBack
            ? notifier.reviewBack
            : _backToPrevStep(state, notifier),
        _ => _backToPrevStep(state, notifier),
      };

  /// Back on Clarify Inbox: with the guided flow mounted it means the
  /// previous question; only from the first question does it mean the
  /// previous Capture.
  VoidCallback? _guidedQuestionFirst(VoidCallback? back) {
    if (back == null) return null;
    return () {
      if (ref.read(guidedQuestionBackProvider).tryGoBack()) return;
      back();
    };
  }

  /// Header subtitle for a working step: "Step N of M[ · suffix]". The
  /// intro is excluded from the progress count, so a working step's
  /// 1-based display number *is* its PageView index — mirroring how
  /// [PeriodicReviewScreen]'s `_subtitle` derives its label from a
  /// passed-in stepIndex, this derives the number from the caller's own
  /// working-step position instead of re-typing the literal per builder.
  String _workingStepSubtitle(int stepIndex, [String? suffix]) {
    final stepLabel = 'Step $stepIndex of $_kProgressSegmentCount';
    return suffix == null ? stepLabel : '$stepLabel · $suffix';
  }

  WizardStep _buildInboxStep(
    FocusSessionPlanningState state,
    FocusSessionPlanningNotifier notifier,
  ) {
    final nav = state.inboxNav;
    final hasMore = nav.isLoaded && !nav.isComplete;
    // The same tally the step's last page reports, so the header and the page
    // can never disagree.
    final tally = ref.watch(planningInboxTallyProvider).asData?.value;

    return WizardStep(
      title: _stepTitles[1],
      body: const InboxClarificationStep(),
      activeFraction: nav.isLoaded && !nav.isEmpty
          ? (nav.index / nav.length).clamp(0.0, 1.0)
          : 0.0,
      subtitle: _inboxSubtitle(state, tally),
      // The footer steps aside while the guided two-minute timer runs.
      footer: GuidedHostFooter(
        child: ListItemFooter(
          ceremonyId: _ceremonyId,
          accentColor: _accent,
          onBack: _backForStep(1, state, notifier),
          onSkip: notifier.skipInboxItem,
          // Next step is disabled until the inbox snapshot has loaded.
          onNext: nav.isLoaded ? notifier.advanceStep : null,
          hasMoreItems: hasMore,
        ),
      ),
    );
  }

  WizardStep _buildReviewStep(
    FocusSessionPlanningState state,
    FocusSessionPlanningNotifier notifier,
  ) {
    final nav = state.reviewNav;
    final hasMore = nav.isLoaded && !nav.isComplete;
    final activeFraction =
        nav.length > 0 ? (nav.index / nav.length).clamp(0.0, 1.0) : 1.0;

    return WizardStep(
      title: _stepTitles[2],
      body: const TaskReviewStep(),
      activeFraction: activeFraction,
      subtitle:
          _workingStepSubtitle(2, '${nav.index} / ${nav.length} seen'),
      footer: ListItemFooter(
        ceremonyId: _ceremonyId,
        accentColor: _accent,
        onBack: _backForStep(2, state, notifier),
        onSkip: notifier.skipReviewItem,
        onNext: notifier.advanceStep,
        hasMoreItems: hasMore,
      ),
    );
  }

  WizardStep _buildEnergyStep(
    FocusSessionPlanningState state,
    FocusSessionPlanningNotifier notifier,
  ) {
    // Energy-based filtering of Up Next is a reactive selector on
    // `state.energyLevel` (see `nextForFocusSessionPlanningProvider`);
    // crossing into Time is a plain step advance.
    return WizardStep(
      title: _stepTitles[3],
      body: const EnergyCheckStep(),
      activeFraction: state.energyLevel != null ? 1.0 : 0.0,
      subtitle: _workingStepSubtitle(3),
      footer: WizardFooter(
        ceremonyId: _ceremonyId,
        accentColor: _accent,
        onBack: _backToPrevStep(state, notifier),
        onNext: notifier.advanceStep,
      ),
    );
  }

  WizardStep _buildTimeStep(
    FocusSessionPlanningState state,
    FocusSessionPlanningNotifier notifier,
  ) {
    return WizardStep(
      title: _stepTitles[4],
      body: const TimeCheckStep(),
      activeFraction: state.availableTimeSet ? 1.0 : 0.0,
      subtitle: _workingStepSubtitle(4),
      footer: WizardFooter(
        ceremonyId: _ceremonyId,
        accentColor: _accent,
        onBack: _backToPrevStep(state, notifier),
        onNext: notifier.advanceStep,
      ),
    );
  }

  WizardStep _buildPlanSummaryStep(
    FocusSessionPlanningState state,
    FocusSessionPlanningNotifier notifier,
  ) {
    return WizardStep(
      title: _stepTitles[5],
      body: const PlanSummaryStep(),
      subtitle: _workingStepSubtitle(5),
      // The filter sidebar narrows Up Next, the Skipped list and the plan
      // search, so the step that lists them carries the funnel that opens
      // it. The funnel reads as filled while any filter is set.
      filter:
          AppTitleBarFilter(active: ref.watch(outcomeFilterActiveProvider)),
      endDrawer: const FilterSidebar(),
      onEndDrawerChanged: (isOpen) {
        if (!isOpen) {
          // The sidebar keeps its Label cloud mounted while it is closed; the
          // bump tells the cloud to drop its find query.
          ref.read(tagCloudDrawerClosedCountProvider.notifier).recordClose();
        }
      },
      footer: WizardFooter(
        ceremonyId: _ceremonyId,
        accentColor: _accent,
        onBack: _backToPrevStep(state, notifier),
        onNext: notifier.advanceStep,
      ),
    );
  }

  /// The Clarify Inbox step's header subtitle.
  ///
  /// While the walk is on, it says how many of the snapshot's Captures are
  /// clarified; on the last page it reports the sitting — how many were
  /// clarified and how many were set aside. Both come from the same tally the
  /// step's last page shows, read from the database.
  String _inboxSubtitle(FocusSessionPlanningState state, ClarifyTally? tally) {
    final nav = state.inboxNav;
    if (!nav.isLoaded || tally == null) {
      return _workingStepSubtitle(1, 'Loading inbox…');
    }
    return _workingStepSubtitle(
      1,
      clarifyTallySubtitle(
        tally,
        snapshotLength: nav.length,
        onLastPage: nav.isComplete,
      ),
    );
  }
}

/// Blocking interstitial shown when Daily Planning is entered while a session
/// is still open (ADR-0020, ruling 4). The user must close the current session
/// before opening a new one; the primary action begins Evening Shutdown,
/// carrying an and-then-plan intent so Close Day routes back into planning.
class _SessionOpenInterstitial extends ConsumerWidget {
  const _SessionOpenInterstitial();

  static const _accent = Color(0xFF2563EB);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CeremonyPopScope(
      onBack: null,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 0, 28, 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.nightlight_outlined,
                    size: 56, color: Color(0xFF1E3A5F)),
                const SizedBox(height: 28),
                const Text(
                  'Close your current session first',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'A focus session is still open. Review and close it in '
                  'Evening Shutdown, then plan your next one — sessions never '
                  'close on their own.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.5,
                    color: Color(0xFF6B7280),
                  ),
                ),
                const SizedBox(height: 36),
                FilledButton(
                  onPressed: () {
                    // Carry the and-then-plan intent into Evening Shutdown.
                    ref.read(shutdownThenPlanProvider.notifier).set(true);
                    context.go('/shutdown');
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF1E3A5F),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text(
                    'Begin Evening Shutdown',
                    style:
                        TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () => context.go('/focus'),
                  style: TextButton.styleFrom(foregroundColor: _accent),
                  child: const Text('Not now'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
