/// Standalone clarify screen for a single Inbox Capture.
///
/// Opened when the user taps an inbox row outside of a planning session. It is
/// a **host**, not a second implementation: the body is [ClarifyCard], the
/// same widget every ceremony clarify surface renders, so the fields, the
/// draft assembly, the live-subject reconciliation and the routing writes
/// cannot drift from those surfaces. What this screen owns is the chrome the
/// card deliberately has none of — the app bar and the platform-back guard.
///
/// Two things distinguish it from the ceremony surfaces, both expressed as
/// arguments rather than as different code:
///
/// - [ClarifyTagSection.draftInputOnly] — no tag pickers, and the Capture's
///   hints read once as draft input for the new Outcome.
/// - No retention store. This screen's only exits, the app-bar arrow and
///   platform back, are both deliberate leaves; there is no in-flow navigation
///   to protect, so an in-progress draft is not carried anywhere.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/clarify_layout.dart';
import '../../providers/clarify_layout_provider.dart';
import '../../providers/habit_actions_provider.dart';
import '../habits/habit_routes.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/capture/capture_action.dart';
import '../../widgets/clarify_card.dart';
import '../../widgets/guided_clarify/guided_clarify.dart';
import '../../widgets/guided_clarify/guided_question_back.dart';

/// The standalone clarify screen for one Inbox Capture, opened from an Inbox
/// row.
///
/// The Inbox's own flow — one Capture at a time, over a snapshot — lives in
/// [ClarifyInboxFlowScreen] and uses the shared clarify step.
class InboxClarifyScreen extends ConsumerStatefulWidget {
  const InboxClarifyScreen({
    super.key,
    required this.captureId,
  });

  final String captureId;

  @override
  ConsumerState<InboxClarifyScreen> createState() => _InboxClarifyScreenState();
}

class _InboxClarifyScreenState extends ConsumerState<InboxClarifyScreen> {
  /// Mirrors [ClarifyCard]'s in-flight state, so every affordance that leaves
  /// this screen — the app-bar back button, platform back, the pinned capture
  /// action — shuts alongside the action bar's own buttons.
  ///
  /// Popping mid-write is not merely cosmetic: the routing verdict lands
  /// against a screen the user has already left, so the tap that started it
  /// gives no feedback and a failure has nowhere to report.
  bool _routing = false;

  /// The layout on screen. A synced change waits until the write ends, so the
  /// view that owns it is not replaced mid-write.
  ClarifyLayout? _layoutInUse;

  /// After a verdict: leave.
  ///
  /// The verdict is committed and nothing here writes the Capture
  /// (ADR-0023), so leaving is the whole of the post-verdict work.
  Future<void> _afterVerdict() async {
    if (!mounted) return;
    context.pop();
  }

  /// Makes a Habit from the Capture and returns its id.
  ///
  /// The exit is a separate hook ([_afterHabitMade]) because the card has to
  /// drop this Capture's retained draft before the host leaves.
  Future<String?> _makeHabit({required String title, String? notes}) async {
    return ref.read(habitActionsProvider).makeFromCapture(
          captureId: widget.captureId,
          title: title,
          notes: notes,
        );
  }

  /// Replaces this screen with the new Habit's detail, so one Back from the
  /// Habit lands on the Inbox. Making a Habit ends the clarify: the Capture is
  /// clarified, and the Habit is where the user is.
  Future<void> _afterHabitMade(String habitId) async {
    if (!mounted) return;
    openHabitDetail(context, habitId, justCreated: true, replace: true);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Platform back is the one escape no widget owns, so it needs the guard
      // here rather than an `enabled:` flag. `canPop` is held at false and the
      // decision is taken when the back arrives: a `canPop` that only turns
      // false on the next rebuild leaves one frame in which a back landing
      // right after the tap that started a write still pops the screen.
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || _routing) return;
        // With the guided flow mounted, back means the previous question.
        if (ref.read(guidedQuestionBackProvider).tryGoBack()) return;
        Navigator.of(context).pop(result);
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        // The back arrow is gated while a route transition is in flight via
        // leadingEnabled — platform back has its own guard in the PopScope.
        appBar: AppTitleBar(
          title: 'Clarify',
          leadingEnabled: !_routing,
          // Same reason as the PopScope above: `leadingEnabled` is read at
          // build, so the arrow's own handler is what refuses a tap that
          // arrives before the rebuild that greys it out.
          onLeadingPressed: () {
            if (_routing) return;
            if (ref.read(guidedQuestionBackProvider).tryGoBack()) return;
            Navigator.of(context).pop();
          },
          // Suppress capture while a route is in flight, alongside the back
          // arrow. Belt-and-braces: the sheet mounts on the root navigator so
          // the pop below can no longer strand a user on top of it, but a
          // Capture opened mid-route is still an interaction this guarded
          // window should not offer.
          pinnedAction: _routing ? null : captureAction(context),
        ),
        body: Consumer(
          builder: (context, ref, _) {
            final missingCta = TextButton(
              onPressed: () => context.pop(),
              child: const Text('Back to Inbox'),
            );
            final watchedLayout = ref.watch(clarifyLayoutProvider);
            if (!_routing || _layoutInUse == null) _layoutInUse = watchedLayout;
            if (_layoutInUse == ClarifyLayout.guided) {
              return GuidedClarify(
                captureId: widget.captureId,
                missingCta: missingCta,
                onProcessingChanged: (busy) {
                  if (mounted) setState(() => _routing = busy);
                },
                onMakeHabit: _makeHabit,
                onHabitMade: _afterHabitMade,
                onAfterRoute: (_) => _afterVerdict(),
                onCaptureCompleted: _afterVerdict,
              );
            }
            return ClarifyCard.forCapture(
              captureId: widget.captureId,
              // No pickers here: the hints are consumed once as draft input for
              // the Outcome, and this screen renders no chips for a live stream to
              // keep in step.
              tagSection: ClarifyTagSection.draftInputOnly,
              // This screen is its own route, so the app-bar back arrow is the
              // only other exit — and it is not an affordance the missing state
              // points at. Name the destination instead: pop lands on the Inbox.
              missingCta: TextButton(
                onPressed: () => context.pop(),
                child: const Text('Back to Inbox'),
              ),
              onProcessingChanged: (busy) {
                if (mounted) setState(() => _routing = busy);
              },
              // The verdict is committed and nothing here writes the Capture
              // (ADR-0023), so leaving is the whole of the post-verdict work.
              // Both hooks are wired: the 1-1 routing verdict and the n-m
              // completing one.
              onMakeHabit: _makeHabit,
              onHabitMade: _afterHabitMade,
              onAfterRoute: (_) => _afterVerdict(),
              onCaptureCompleted: _afterVerdict,
            );
          },
        ),
      ),
    );
  }
}
