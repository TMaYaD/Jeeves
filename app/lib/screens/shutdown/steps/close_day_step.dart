/// Final step of the shutdown ritual: moon-rise animation, Jeeves phrase, and
/// the terminal "Close Day" button. Tapping the button commits dispositions,
/// fades the screen to black, and exits the app.
///
/// When Daily Planning launched the shutdown (`shutdownThenPlanProvider` set
/// at mount), the step shows no animation and no button: it commits at once
/// and continues straight into planning. If that commit fails, the ordinary
/// step with its enabled "Close Day" button appears so the user can retry.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../database/gtd_database.dart'
    show ManualTimeLogRefused, SessionAlreadyClosed;
import '../../../providers/evening_shutdown_provider.dart';
import '../../../providers/focus_session_planning_provider.dart'
    show focusSessionPlanningProvider, shutdownThenPlanProvider;
import '../../../services/platform_helper.dart'
    if (dart.library.io) '../../../services/platform_helper_io.dart';
import '../../../widgets/ceremony/ceremony_pop_scope.dart'
    show kCeremonyExitRoute;
import '../shutdown_copy.dart';

class CloseDayStep extends ConsumerStatefulWidget {
  const CloseDayStep({super.key});

  @override
  ConsumerState<CloseDayStep> createState() => _CloseDayStepState();
}

class _CloseDayStepState extends ConsumerState<CloseDayStep>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _slideY;
  late final Animation<double> _fade;
  bool _showButton = false;
  bool _fadingOut = false;
  bool _closing = false;

  /// What Close Day could not save, shown until the user ends the day.
  String? _warning;

  /// Why the last close wrote nothing, shown until the user tries again.
  ///
  /// The Close Day screen stands outside the wizard, so it has no Scaffold
  /// and a SnackBar would never reach the user. The refusal is told in the
  /// screen itself, above the control that answers it.
  String? _refusal;

  /// Whether the last close wrote no review at all.
  ///
  /// The session the ritual was for is gone, or a different session is open:
  /// there is nothing to end the day with, so the button offers to go back to
  /// Review instead, where the choices are made again.
  bool _reviewNotSaved = false;

  /// Whether the session this ritual is for has ended.
  ///
  /// It was closed on another device, or closed by a sync that arrived while
  /// the ritual was open here. No review can be written to it and no retry
  /// can write one, so the button stops offering a close and offers the way
  /// out instead.
  bool _sessionClosed = false;

  /// Decided once at mount: the flag is cleared mid-flight by [_onCloseDay],
  /// so it must not be watched.
  late bool _skipAnimation;

  /// Whether Daily Planning launched this shutdown. Unlike [_skipAnimation]
  /// it never changes, so a failed commit cannot turn later retries into
  /// ordinary exceptions.
  late final bool _enteredFromPlanning;

  static const _phrases = [
    'Another day superbly managed, sir. Pleasant dreams.',
    'Capital effort today, sir. I shall stand down for the evening.',
    'The books are balanced and all tasks accounted for, sir. Good night.',
    'Rest well, sir. Tomorrow\'s battles shall wait until morning.',
    'Everything is in order, sir. I shall dim the lights.',
    'A productive day by any measure, sir. Sleep well.',
  ];

  late final String _phrase;

  @override
  void initState() {
    super.initState();
    _phrase = _phrases[Random().nextInt(_phrases.length)];
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
    _slideY = Tween<double>(begin: 64, end: 0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOut),
    );
    _fade = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeIn),
    );
    _enteredFromPlanning = ref.read(shutdownThenPlanProvider);
    _skipAnimation = _enteredFromPlanning;
    if (_skipAnimation) {
      // closeDay() mutates provider state, which Riverpod forbids in initState.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onCloseDay();
      });
      return;
    }
    _controller.forward().then((_) {
      if (mounted) setState(() => _showButton = true);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onCloseDay() async {
    if (_closing) return;
    if (_sessionClosed) {
      // The session this ritual is for has ended, so there is nothing left to
      // write and no attempt that could write it. The way out is the way the
      // day would have ended: into the planning the shutdown was launched
      // from, and to Now otherwise.
      await _leaveCeremony(thenPlan: ref.read(shutdownThenPlanProvider));
      return;
    }
    if (_reviewNotSaved) {
      // The review was not written, so the ritual asks again: the user makes
      // the choices afresh, and the duration they typed goes with the new
      // choice.
      ref.read(eveningShutdownProvider.notifier).goToStep(kShutdownReviewStep);
      return;
    }
    // Read the sequenced-entry intent before closeDay resets ceremony state.
    final thenPlan = ref.read(shutdownThenPlanProvider);
    // A warning from an earlier close means the review was saved, but not
    // whole: there is nothing left to write, so this tap ends the day
    // instead of closing it again.
    if (_warning == null) {
      setState(() => _closing = true);
      CloseDayResult result;
      try {
        result = await ref.read(eveningShutdownProvider.notifier).closeDay();
      } on ManualTimeLogRefused {
        // The minutes the user stated have nowhere to go: the Outcome has no
        // Action to hold them. The close rolled back, so the session is still
        // open and the entries are still held — the user can fix the Outcome
        // and close the day again.
        if (!mounted) return;
        _restoreRetryControls();
        setState(() => _refusal = shutdownOffPlanTimeRefusedText);
        return;
      } on SessionAlreadyClosed {
        // The session this ritual is for has ended — closed elsewhere, or
        // closed by a sync that arrived while the ritual was open. The close
        // rolled back with it, so the answers and the stated minutes are
        // still held.
        //
        // No retry can write to a closed session, so the button stops
        // offering one and offers the way out instead.
        if (!mounted) return;
        _restoreRetryControls();
        setState(() {
          _sessionClosed = true;
          _refusal = shutdownSessionAlreadyClosedText;
        });
        return;
      } catch (_) {
        if (!mounted) return;
        _restoreRetryControls();
        if (!_enteredFromPlanning) rethrow;
        // Sequenced path failed: the ordinary step is showing, with its
        // control, so the user can retry. The flag stays set, so a retry still
        // ends in planning.
        return;
      }
      if (!mounted) return;
      final warning = _warningFor(result);
      if (warning != null) {
        // The review is saved, but not whole: the day ends on the next tap,
        // and until then the warning stands.
        if (_enteredFromPlanning) {
          // Sequenced path: the ordinary step appears, so there is a control
          // to acknowledge the warning with.
          _controller.value = 1;
        }
        setState(() {
          if (_enteredFromPlanning) {
            _skipAnimation = false;
            _showButton = true;
          }
          _refusal = null;
          _warning = warning;
          // A review that was not written at all is not a day that can end:
          // the button offers to go back to Review and make the choices
          // again.
          _reviewNotSaved = result.sessionMissing || result.sessionChanged;
          _closing = false;
        });
        return;
      }
    }
    if (!mounted) return;
    if (thenPlan) {
      // Sequenced Shutdown → Daily Planning (ADR-0020, ruling 4): route into
      // planning with a fresh performance instead of exiting the app.
      ref.read(shutdownThenPlanProvider.notifier).set(false);
      // The shutdown is already committed and the intent consumed, so a
      // failed preload must not strand the user here (#874). Route into
      // planning regardless: the planning screen's mount re-runs the
      // idempotent rollover preload, so nothing is lost.
      try {
        await ref.read(focusSessionPlanningProvider.notifier).reEnterPlanning();
      } catch (error, stackTrace) {
        debugPrint('Planning preload failed after Close Day: $error\n$stackTrace');
      }
      if (!mounted) return;
      context.go('/focus-session-planning');
      return;
    }
    setState(() => _fadingOut = true);
  }

  /// Puts the Close Day control back in front of the user after a refusal.
  ///
  /// A refusal leaves the ritual where it is: the session is still open and
  /// the entries the user stated are still held, so the user has to be able
  /// to try again.
  ///
  /// On the sequenced path the step shows no button at all — the commit runs
  /// by itself — so a refusal has to bring the ordinary step back, with its
  /// button, or the user would be left on a blank screen with no way forward.
  /// The intent to continue into planning is untouched: a retry still ends in
  /// planning.
  void _restoreRetryControls() {
    if (!_enteredFromPlanning) {
      // The ordinary step is already showing, with its button.
      setState(() => _closing = false);
      return;
    }
    _controller.value = 1;
    setState(() {
      _skipAnimation = false;
      _closing = false;
      _showButton = true;
    });
  }

  /// What the screen has to say about the last close.
  ///
  /// The refusal comes first: it is why the close wrote nothing, and the
  /// control below it answers it.
  String? get _message => _refusal ?? _warning;

  /// What Close Day could not save, in the user's words.
  ///
  /// Null when the review landed whole: there is nothing to say.
  String? _warningFor(CloseDayResult result) {
    final lines = <String>{};
    if (result.sessionMissing) {
      lines.add(
        'The session this ritual was for is gone, so the review was not '
        'saved.',
      );
    }
    if (result.sessionChanged) {
      lines.add(
        'This session changed while you were reviewing, so the review was not '
        'saved. Review it again.',
      );
    }
    for (final name in result.unsavedDurations.values) {
      final subject = name.isEmpty ? 'an Outcome' : "'$name'";
      lines.add('The time for $subject was not saved.');
    }
    if (lines.isEmpty) return null;
    return lines.join('\n');
  }

  /// Leaves the ceremony.
  ///
  /// The day was not recorded — no review was written — so nothing is
  /// committed here: the user is taken out of the ceremony and nothing else.
  ///
  /// Into the planning the shutdown was launched from when there is one: the
  /// day's planning is still owed, and the shutdown was only the step before
  /// it. To Now otherwise.
  Future<void> _leaveCeremony({required bool thenPlan}) async {
    if (thenPlan) {
      ref.read(shutdownThenPlanProvider.notifier).set(false);
      try {
        await ref.read(focusSessionPlanningProvider.notifier).reEnterPlanning();
      } catch (error, stackTrace) {
        debugPrint('Planning preload failed after Close Day: $error\n$stackTrace');
      }
      if (!mounted) return;
      context.go('/focus-session-planning');
      return;
    }
    context.go(kCeremonyExitRoute);
  }

  @override
  Widget build(BuildContext context) {
    if (_skipAnimation) {
      return const Material(color: Colors.white, child: SizedBox.expand());
    }
    return Material(
      color: const Color(0xFF0D1B2A),
      child: AnimatedOpacity(
        opacity: _fadingOut ? 0.0 : 1.0,
        duration: const Duration(milliseconds: 700),
        curve: Curves.easeIn,
        onEnd: () {
          if (!_fadingOut || !mounted) return;
          closeApp();
        },
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(40, 0, 40, 32),
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (context, _) {
                        return Opacity(
                          opacity: _fade.value,
                          child: Transform.translate(
                            offset: Offset(0, _slideY.value),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.nightlight_round,
                                  size: 88,
                                  color: Color(0xFFE2C97E),
                                ),
                                const SizedBox(height: 36),
                                Text(
                                  _phrase,
                                  style: const TextStyle(
                                    fontSize: 20,
                                    color: Colors.white,
                                    fontWeight: FontWeight.w300,
                                    fontStyle: FontStyle.italic,
                                    height: 1.6,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                // Render the button continuously so the moon doesn't shift
                // when it appears; fade in via opacity instead of swapping.
                if (_message != null) ...[
                  // One line per Outcome whose time was not saved, so the
                  // warning grows with the number of them. It is capped and
                  // scrolls within the space above the button: the button
                  // stays on screen, and the day can always be finished.
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * 0.25,
                    ),
                    child: SingleChildScrollView(
                      child: Text(
                        _message!,
                        style: const TextStyle(
                          fontSize: 14,
                          color: Color(0xFFE2C97E),
                          fontWeight: FontWeight.w300,
                          height: 1.5,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                SizedBox(
                  width: double.infinity,
                  child: AnimatedOpacity(
                    opacity: _showButton ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 600),
                    curve: Curves.easeOut,
                    child: IgnorePointer(
                      ignoring: !_showButton,
                      child: FilledButton.icon(
                        onPressed: _closing ? null : _onCloseDay,
                        icon: Icon(
                          _sessionClosed
                              ? Icons.logout
                              : _reviewNotSaved
                                  ? Icons.replay
                                  : Icons.nightlight_round,
                          size: 20,
                        ),
                        label: Text(
                          _sessionClosed
                              ? 'Go to Now'
                              : _reviewNotSaved
                                  ? 'Review again'
                                  : 'Close Day',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFE2C97E),
                          foregroundColor: const Color(0xFF0D1B2A),
                          disabledBackgroundColor:
                              const Color(0xFFE2C97E).withAlpha(120),
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
