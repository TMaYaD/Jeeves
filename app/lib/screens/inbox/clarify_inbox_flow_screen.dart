/// The Inbox's one-step Clarify flow (#1166).
///
/// Opened by the Inbox too full Banner, by the Now screen's nudge button and
/// by the Inbox's own Clarify action (#1232) at any Inbox size: one Capture at
/// a time, oldest first, on the **shared** [ClarifyStep] — the same step Daily
/// Planning and the Weekly Review walk their Inboxes with. The user sees a
/// progress bar, a count of the Captures clarified, and a Skip that sets the
/// rest aside; Done returns to where the flow was opened.
///
/// Not a Ceremony: no intro, no ceremony state, no completion stamp. It is a
/// single step over a snapshot, and the state lives here because each opening
/// is a new sitting with a new snapshot.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/clarify_tally.dart';
import '../../providers/inbox_provider.dart';
import '../../utils/snapshot_nav.dart';
import '../../widgets/ceremony/ceremony_pop_scope.dart';
import '../../widgets/guided_clarify/guided_host_footer.dart';
import '../../widgets/guided_clarify/guided_question_back.dart';
import '../../widgets/ceremony/clarify_step.dart';
import '../../widgets/ceremony/wizard.dart';
import '../../widgets/clarify_retention.dart';
import '../../widgets/process_to_handlers.dart';
import '../periodic_review/steps/_review_card.dart' show ReviewLoadError;

/// The Inbox clarify flow's own colour — ink, the untinted guardrail
/// (DESIGN.md § Guardrails).
const Color _ink = Color(0xFF1A1A2E);

/// Clarify the Inbox, one Capture at a time, on the shared clarify step.
class ClarifyInboxFlowScreen extends ConsumerStatefulWidget {
  const ClarifyInboxFlowScreen({super.key});

  /// Where this flow lives in the router — outside the app shell, beside
  /// `/inbox/:id/clarify`: a sitting over the Inbox rather than a place in
  /// the app.
  static const routePath = '/inbox/clarify';

  @override
  ConsumerState<ClarifyInboxFlowScreen> createState() =>
      _ClarifyInboxFlowScreenState();
}

class _ClarifyInboxFlowScreenState
    extends ConsumerState<ClarifyInboxFlowScreen> {
  /// The Inbox snapshot this sitting walks, oldest first.
  ///
  /// Loaded once, when the flow opens: a Capture captured during the sitting
  /// waits for the next one, exactly as in the wizards.
  SnapshotNav<String> _nav = const SnapshotNav<String>();

  /// In-session routing history: cursor index → the destination last applied
  /// there. Restores the "previously selected" affordance when the user goes
  /// Back onto a Capture they already routed.
  final Map<int, RoutingKind> _routings = {};

  /// The clarified / skipped count of the snapshot, read from the database.
  ///
  /// Held in State rather than built per frame: the query is a live watch,
  /// and a new subscription per build would restart it.
  Stream<ClarifyTally>? _tallyStream;

  /// True while a snapshot read is pending.
  bool _loadInFlight = false;

  /// The snapshot read failed, and this is why.
  String? _loadError;

  /// True while a write is in flight on the current Capture.
  ///
  /// Leaving mid-write would strand the write's outcome on a screen the user
  /// has already left, so the exits shut until it settles.
  bool _writeInFlight = false;

  /// Where an in-progress clarify draft is held across this flow's own
  /// navigation.
  ///
  /// Its own store, not the app-wide one: a sitting here must not carry a
  /// Daily Planning's drafts, and must not clear them either.
  final ClarifyRetention _retention = ClarifyRetention();

  /// The tally stream before the snapshot has loaded — nothing to report yet.
  ///
  /// Its own instance per flow, so a second flow never meets a stream
  /// another one already listened to.
  final Stream<ClarifyTally> _noTally = Stream<ClarifyTally>.empty();

  // ---------------------------------------------------------------------------
  // Loading
  // ---------------------------------------------------------------------------

  /// Reads the Inbox snapshot and starts counting it.
  ///
  /// The oldest Capture first, as the wizards' snapshots are: the user works
  /// through the Inbox in the order it filled up.
  ///
  /// One read at a time, and never over a sitting that has begun: a second
  /// call (Retry tapped while the first read is pending, or the step's own
  /// first-frame kick) would otherwise replace the snapshot and tally under
  /// the user's hands.
  Future<void> _loadSnapshot() async {
    if (_loadInFlight || _nav.isLoaded) return;
    _loadInFlight = true;
    final loadSnapshot = ref.read(inboxSnapshotLoaderProvider);
    final tallyOf = ref.read(inboxSnapshotTallyProvider);
    try {
      final ids = await loadSnapshot();
      if (!mounted || _nav.isLoaded) return;
      setState(() {
        _nav = _nav.withItems(ids);
        _tallyStream = tallyOf(ids);
        _loadError = null;
      });
    } catch (e) {
      if (!mounted || _nav.isLoaded) return;
      setState(() => _loadError = e.toString());
    } finally {
      _loadInFlight = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Verdicts
  // ---------------------------------------------------------------------------

  /// A routing verdict landed: record it and move on to the next Capture.
  ///
  /// A verdict with no destination (Keep) records nothing and moves on
  /// nothing — the Capture stays where it was.
  Future<void> _onAfterRoute(ProcessAction action) async {
    final kind = action.toRoutingKind();
    if (kind == null) return;
    if (!mounted) return;
    setState(() {
      _routings[_nav.index] = kind;
      _nav = _nav.next();
    });
  }

  /// The n-m verdict landed: the Capture is done, so move on. No routing to
  /// record — the n-m verdict picks no destination.
  ///
  /// The same advance is what Continue does when the Capture on screen has
  /// been deleted during the sitting.
  Future<void> _advance() async {
    if (!mounted) return;
    setState(() => _nav = _nav.next());
  }

  void _onProcessingChanged(bool busy) {
    if (!mounted) return;
    setState(() => _writeInFlight = busy);
  }

  // ---------------------------------------------------------------------------
  // Navigation
  // ---------------------------------------------------------------------------

  /// Back: the previous Capture if there is one, otherwise out of the flow.
  ///
  /// From the end of a skipped walk this returns to the Capture the user
  /// skipped from, with its draft intact.
  void _back() {
    if (_writeInFlight) return;
    // With the guided flow mounted, Back means the previous question first.
    if (ref.read(guidedQuestionBackProvider).tryGoBack()) return;
    if (_nav.canGoBack) {
      setState(() => _nav = _nav.previous());
      return;
    }
    _leave();
  }

  /// Skip: set the rest of the snapshot aside.
  ///
  /// The Captures that were not reached keep their place in the Inbox and
  /// come back at the next sitting.
  void _skipRest() {
    if (_writeInFlight) return;
    setState(() => _nav = _nav.skipRest());
  }

  /// Done: back to where the flow was opened from.
  void _leave() {
    if (_writeInFlight) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/inbox');
    }
  }

  // ---------------------------------------------------------------------------
  // View
  // ---------------------------------------------------------------------------

  /// The step's narration under the bar: the count of Captures clarified
  /// against the snapshot, and the sitting's account once it is over.
  String _subtitle(ClarifyTally? tally) {
    if (!_nav.isLoaded || tally == null) return 'Loading inbox…';
    return clarifyTallySubtitle(
      tally,
      snapshotLength: _nav.length,
      onLastPage: _nav.isComplete,
    );
  }

  /// How full the bar is.
  ///
  /// The count of Captures clarified, not the cursor's place in the snapshot:
  /// Skip moves the cursor to the end, so a cursor-driven bar would read full
  /// after a Skip, which is exactly what the user needs to be able to see.
  double _activeFraction(ClarifyTally? tally) {
    if (!_nav.isLoaded || _nav.length == 0) return 0.0;
    if (tally == null || tally.unavailable) return 0.0;
    return (tally.clarifiedCount / _nav.length).clamp(0.0, 1.0);
  }

  Widget _body(ClarifyTally? tally) {
    if (_loadError != null) {
      return ReviewLoadError(
        title: "Couldn't load the inbox",
        message: _loadError!,
        onRetry: _loadSnapshot,
      );
    }
    return ClarifyStep(
      nav: _nav,
      routings: _routings,
      tally: tally,
      retention: _retention,
      onLoad: _loadSnapshot,
      onAfterRoute: _onAfterRoute,
      onAdvance: _advance,
      onProcessingChanged: _onProcessingChanged,
    );
  }

  @override
  Widget build(BuildContext context) {
    return CeremonyPopScope(
      // Back is one callback for the footer's button and the platform's back
      // gesture: the previous Capture if there is one, otherwise out.
      onBack: _back,
      child: StreamBuilder<ClarifyTally>(
        stream: _tallyStream ?? _noTally,
        builder: (context, snapshot) {
          final tally = snapshot.data;
          return Wizard(
            ceremonyLabel: 'Inbox',
            ceremonyIcon: Icons.inbox_outlined,
            accentColor: _ink,
            currentStep: 0,
            // One step, one segment: the bar counts Captures, not steps.
            progressSegmentCount: 1,
            steps: [
              WizardStep(
                title: 'Clarify Inbox',
                subtitle: _subtitle(tally),
                activeFraction: _activeFraction(tally),
                body: _body(tally),
                footer: GuidedHostFooter(
                  child: ListItemFooter(
                    ceremonyId: 'inbox_clarify',
                    accentColor: _ink,
                    nextLabel: 'Done',
                    onBack: _back,
                    onSkip: _skipRest,
                    // Done is disabled until the snapshot has loaded.
                    onNext: _nav.isLoaded ? _leave : null,
                    hasMoreItems: _nav.isLoaded && !_nav.isComplete,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
