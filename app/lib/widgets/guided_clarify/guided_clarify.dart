/// Clarifying a Capture by answering one question at a time (design
/// `guided-clarify/v1`).
///
/// Takes the same host hooks as `ClarifyCard.forCapture`, so a host swaps one
/// for the other on the layout setting. Every answer ends in the write the card
/// would have made (see `guided_clarify_verdict.dart`); nothing is written
/// before the verdict, and the Capture's own text is never rewritten
/// (ADR-0023).
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/gtd_database.dart';
import '../../providers/auth_provider.dart';
import '../../providers/database_provider.dart';
import '../../providers/task_detail_provider.dart';
import '../../services/clarification_service.dart';
import '../clarify_retention.dart';
import '../capture_note_draft_screen.dart';
import '../clarify_shared_widgets.dart';
import '../../providers/clock_provider.dart';
import '../../providers/focus_session_planning_settings_provider.dart';
import '../process_to_handlers.dart' show ProcessAction;
import 'guided_clarify_flow.dart';
import 'guided_clarify_verdict.dart';
import 'guided_filed_screen.dart';
import 'guided_filing_question.dart';
import 'guided_clarify_dates.dart';
import 'guided_me_questions.dart';
import 'guided_outcome_questions.dart';
import 'guided_two_minute_offer.dart';
import 'guided_two_minute_timer.dart';
import 'two_minute_lines.dart';
import 'guided_someone_else_questions.dart';
import 'guided_question_back.dart';

const _kFileFailedMessage =
    "Couldn't file this Capture. It is still in your Inbox.";
const _kFinishUpFailedMessage = 'Saved, but finishing up failed.';
const _kPickerFailedMessage =
    "Couldn't open your Outcomes. The Capture is still in your Inbox.";
const _kMakeHabitFailedMessage =
    "Couldn't make a Habit. The Capture is still in your Inbox.";

/// "just now", "5 min ago", "2 h ago", "yesterday", "3 days ago".
String captureAgeLabel(DateTime createdAt, DateTime now) {
  final age = now.difference(createdAt);
  if (age.inMinutes < 1) return 'just now';
  if (age.inMinutes < 60) return '${age.inMinutes} min ago';
  if (age.inHours < 24) return '${age.inHours} h ago';
  if (age.inDays == 1) return 'yesterday';
  return '${age.inDays} days ago';
}

class GuidedClarify extends ConsumerStatefulWidget {
  const GuidedClarify({
    super.key,
    required this.captureId,
    this.onAfterRoute,
    this.onCaptureCompleted,
    this.retention,
    this.missingCta,
    this.onProcessingChanged,
    this.onMakeHabit,
    this.onHabitMade,
    this.filedDuration = filedConfirmationDuration,
    this.dayEnergy,
    this.random,
  });

  final String captureId;

  /// Called once after a landed write, with the destination reached.
  final Future<void> Function(ProcessAction action)? onAfterRoute;

  /// Called once after the Capture was added to an existing Outcome.
  final Future<void> Function()? onCaptureCompleted;

  /// Holds the question state while the user navigates away and back within a
  /// Ceremony performance. Null: leaving forgets the answers.
  final ClarifyRetention? retention;

  /// The way out when the Capture is gone from local storage.
  final Widget? missingCta;

  /// Told whether a write is in flight, so the host can hold its footer.
  final ValueChanged<bool>? onProcessingChanged;

  /// Makes a Habit of the Capture. Returns its id, or null when the user
  /// backed out.
  final Future<String?> Function({required String title, String? notes})?
  onMakeHabit;

  /// Where the host goes once the Habit exists.
  final Future<void> Function(String habitId)? onHabitMade;

  /// How long the filed screen stays; tests shorten it.
  final Duration filedDuration;

  /// The energy of the day, for the two-minute offer's eligibility.
  final String? dayEnergy;

  /// The draw the two-minute line comes from; tests seed it.
  final Random? random;

  @override
  ConsumerState<GuidedClarify> createState() => _GuidedClarifyState();
}

class _GuidedClarifyState extends ConsumerState<GuidedClarify> {
  late GuidedClarifyState _state;
  late final GuidedQuestionBack _back;
  bool _busy = false;
  bool _missing = false;

  /// Whether the host's footer is hidden right now.
  ///
  /// The footer follows the screen, not the question: it is hidden while the
  /// timer is on show, and it comes back with the recovery screen, whichever
  /// question the flow was on when the Capture went away.
  bool _footerHidden = false;

  /// An S2 → S3 lookup is in flight.
  bool _opening = false;

  /// Counts every move between questions. A lookup started on one question
  /// is obsolete once this changes, even if the user returns to that
  /// question with the same stack shape.
  int _navigationEpoch = 0;

  /// Outcomes this Capture already claims, read when S3 opens.
  Set<String>? _linkedOutcomeIds;

  /// Set once a verdict landed, so dispose does not stash a spent state.
  bool _finished = false;

  /// The line index for this sitting, when no retention holds it.
  int? _localLineIndex;

  /// The draw the two-minute line comes from.
  late final Random _random = widget.random ?? Random();

  @override
  void initState() {
    super.initState();
    _state = _restoreState();
    _footerHidden = _state.current == GuidedQuestion.twoMinuteTimer;
    _back = ref.read(guidedQuestionBackProvider);
    _back.attach(this, _goBack);
    _syncHostFooterAfterBuild();
    if (_state.current == GuidedQuestion.existingOutcome) {
      // Remounted on S3: the Outcomes already claimed are not retained.
      unawaited(_loadLinkedOutcomes());
    }
  }

  /// The state to open with: the retained one when there is one, else a
  /// fresh flow.
  ///
  /// A retained offer is asked again whether it still applies: the day's
  /// energy can have changed since the offer was made, and the offer is made
  /// only when the energy fits the day. An offer that no longer fits becomes
  /// "Anything to add?", so Back returns to the estimates rather than to an
  /// offer that should not be there.
  GuidedClarifyState _restoreState() {
    final retained = widget.retention?.readGuided(widget.captureId);
    if (retained == null) return const GuidedClarifyState();
    if (retained.current != GuidedQuestion.twoMinuteOffer) return retained;
    if (twoMinuteOfferApplies(
      retained.answers,
      dayEnergy: widget.dayEnergy,
    )) {
      return retained;
    }
    return GuidedClarifyState(
      answers: retained.answers,
      visited: [
        ...retained.visited.sublist(0, retained.visited.length - 1),
        GuidedQuestion.anythingToAdd,
      ],
      twoMinuteStartedAtUtc: retained.twoMinuteStartedAtUtc,
    );
  }

  @override
  void dispose() {
    // A flow disposed mid-timer leaves the host's footer visible again.
    if (_back.isOwner(this)) _back.clearHostFooterHidden();
    _back.detach(this);
    if (!_finished) {
      widget.retention?.stashGuided(widget.captureId, _state);
    }
    super.dispose();
  }

  bool _goBack() {
    // A write in flight keeps this State mounted until its host hook runs, so
    // a host's own Back (which would move the Capture cursor) must not run.
    // This holds on the first question too, whose stack has nothing to pop.
    if (_busy) return true;
    if (!_state.canGoBack) return false;
    _navigationEpoch++;
    _apply(_state.back());
    return true;
  }

  /// The host is told even after this State is gone: its Back and exit
  /// guards would otherwise stay engaged for ever.
  void _setBusy(bool busy) {
    _busy = busy;
    widget.onProcessingChanged?.call(busy);
    if (mounted) setState(() {});
  }

  void _report(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// Moves to [next], keeping [answers].
  void advance(GuidedClarifyAnswers answers, GuidedQuestion next) {
    _navigationEpoch++;
    _apply(_state.answer(answers, next: next));
  }

  /// Moves to [next], and tells the host whether its footer is hidden.
  void _apply(GuidedClarifyState next) {
    setState(() => _state = next);
    _footerHidden = next.current == GuidedQuestion.twoMinuteTimer;
    _syncHostFooter();
  }

  /// The host's footer is hidden while the timer is on screen.
  void _syncHostFooter() {
    if (!_back.isOwner(this)) return;
    _back.setHostFooterHidden(_footerHidden);
  }

  /// Tells the host about its footer after the current build.
  ///
  /// A flow that mounts tells the host whether its footer is hidden, and the
  /// host's footer is a sibling of the flow: a notification during the build
  /// would ask the footer's own widget to rebuild while the tree is being
  /// built, which Flutter refuses. The value waits for the microtask queue,
  /// which runs once the frame is done, and it is read again there, so a flow
  /// that has moved on still tells the host where it really is. A flow that
  /// is no longer the mounted one says nothing: a newer flow owns the footer
  /// now.
  void _syncHostFooterAfterBuild() {
    scheduleMicrotask(() {
      if (!mounted || !_back.isOwner(this)) return;
      _back.setHostFooterHidden(_footerHidden);
    });
  }

  /// Files [verdict], shows [filedMessage] and then calls the host's hook.
  ///
  /// [buildVerdict] runs under the same processing guard as the write, so a
  /// second tap cannot start while it reads.
  Future<void> _write(
    Future<GuidedWriteVerdict> Function() buildVerdict, {
    required String filedMessage,
    required ProcessAction action,
  }) async {
    if (_busy) return;
    _setBusy(true);
    var committed = false;
    try {
      final verdict = await buildVerdict();
      if (!mounted) return;
      final landed = await commitGuidedVerdict(
        ref.read(clarificationServiceProvider),
        userId: ref.read(currentUserIdProvider),
        captureId: widget.captureId,
        verdict: verdict,
      );
      // A spent draft goes even when the layout swap disposed this State.
      if (landed) {
        committed = true;
        _finished = true;
        widget.retention?.discard(widget.captureId);
      }
      if (!mounted) return;
      if (!landed) {
        setState(() => _missing = true);
        return;
      }
      await showGuidedFiledScreen(
        context,
        message: filedMessage,
        duration: widget.filedDuration,
      );
      await widget.onAfterRoute?.call(action);
    } catch (_) {
      // Once the write landed the Capture is no longer in the Inbox.
      _report(committed ? _kFinishUpFailedMessage : _kFileFailedMessage);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _discard() => _write(
    () async => const DiscardCapture(),
    filedMessage: 'Capture discarded',
    action: ProcessAction.trash,
  );

  Future<void> _alreadyDone(Capture capture) async {
    await _write(
      () async => alreadyDoneVerdict(
        capture,
        await ref
            .read(databaseProvider)
            .captureDao
            .tagHintsForCapture(capture.id),
      ),
      filedMessage: 'Filed as Already done',
      action: ProcessAction.done,
    );
  }

  Future<void> _makeHabit(Capture capture) async {
    final makeHabit = widget.onMakeHabit;
    if (_busy || makeHabit == null) return;
    _setBusy(true);
    try {
      final habitId = await makeHabit(
        title: capture.title,
        notes: capture.notes,
      );
      // The user backed out: nothing was written.
      if (habitId == null) return;
      _finished = true;
      widget.retention?.discard(widget.captureId);
      if (!mounted) return;
      await showGuidedFiledScreen(
        context,
        message: 'Made a Habit',
        duration: widget.filedDuration,
      );
      await widget.onHabitMade?.call(habitId);
    } catch (_) {
      _report(_kMakeHabitFailedMessage);
    } finally {
      _setBusy(false);
    }
  }

  /// Reads the Outcomes the Capture already claims. False, with a report,
  /// when the read failed and the picker must not open.
  Future<bool> _loadLinkedOutcomes() async {
    try {
      final linked =
          (await ref
                  .read(databaseProvider)
                  .captureDao
                  .outcomeIdsForCapture(widget.captureId))
              .toSet();
      if (mounted) setState(() => _linkedOutcomeIds = linked);
      return true;
    } catch (_) {
      _report(_kPickerFailedMessage);
      return false;
    }
  }

  /// S2 → S3: reads the Outcomes the Capture already claims, then asks.
  Future<void> _openExistingOutcome(GuidedClarifyAnswers answers) async {
    if (_opening) return;
    _updateAnswers(answers);
    final askedAtEpoch = _navigationEpoch;
    _opening = true;
    try {
      final loaded = await _loadLinkedOutcomes();
      // Back, or a verdict, during the read makes the result obsolete.
      if (!loaded || !mounted || _navigationEpoch != askedAtEpoch) return;
      _navigationEpoch++;
      setState(() {
        _state = _state.answer(
          _state.answers,
          next: GuidedQuestion.existingOutcome,
        );
      });
    } finally {
      _opening = false;
    }
  }

  /// S3: the user picked [outcome]. Its notes review is the verdict: only a
  /// saved draft completes the clarification; every other exit leaves the
  /// Capture in the Inbox and stays on S3.
  Future<void> _addToExisting(Capture capture, Todo outcome) async {
    if (_busy) return;
    _setBusy(true);
    try {
      final saved = await openCaptureNoteDraft(
        context,
        captureId: capture.id,
        outcomeId: outcome.id,
        captureTitle: capture.title,
        captureNotes: _state.answers.notes ?? capture.notes,
        completesClarification: true,
      );
      if (!saved) return;
      _finished = true;
      widget.retention?.discard(widget.captureId);
      if (!mounted) return;
      await showGuidedFiledScreen(
        context,
        message: 'Added to the Outcome',
        duration: widget.filedDuration,
      );
      await widget.onCaptureCompleted?.call();
    } catch (_) {
      _report(_finished ? _kFinishUpFailedMessage : _kFileFailedMessage);
    } finally {
      _setBusy(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final capture = ref.watch(captureProvider(widget.captureId));
    return capture.when(
      loading: () => _screen(
        const Center(child: CircularProgressIndicator()),
        timerOnScreen: _state.current == GuidedQuestion.twoMinuteTimer,
      ),
      error: (_, _) => _screen(
        ClarifySubjectMissing(cta: widget.missingCta),
        timerOnScreen: false,
      ),
      data: (row) {
        if (row == null || _missing) {
          return _screen(
            ClarifySubjectMissing(cta: widget.missingCta),
            timerOnScreen: false,
          );
        }
        return _screen(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CaptureCard(
                capture: row,
                state: _state,
                now: ref.watch(clockProvider)(),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: _question(row),
                ),
              ),
            ],
          ),
          timerOnScreen: _state.current == GuidedQuestion.twoMinuteTimer,
        );
      },
    );
  }

  /// Builds the screen, and tells the host about its footer after the frame.
  ///
  /// The footer's visibility follows the screen, not the question: the
  /// recovery screen brings the footer back, whichever question the flow was
  /// on when the Capture went away. The host is told after the frame,
  /// because its footer is a sibling of this flow.
  Widget _screen(Widget child, {required bool timerOnScreen}) {
    _footerHidden = timerOnScreen;
    _syncHostFooterAfterBuild();
    return child;
  }
  Widget _question(Capture capture) {
    switch (_state.current) {
      case GuidedQuestion.somethingToDo:
        return _SomethingToDo(
          busy: _busy,
          canMakeHabit: widget.onMakeHabit != null,
          onYes: () => advance(_state.answers, GuidedQuestion.outcome),
          onHabit: () => unawaited(_makeHabit(capture)),
          onDone: () => unawaited(_alreadyDone(capture)),
          onDiscard: () => unawaited(_discard()),
        );
      case GuidedQuestion.outcome:
        return GuidedOutcomeQuestion(
          capture: capture,
          answers: _state.answers,
          onContinue: (answers) => advance(answers, GuidedQuestion.who),
          onAlreadyHaveThisOne: _openExistingOutcome,
          onDraftChanged: _updateAnswers,
        );
      case GuidedQuestion.existingOutcome:
        final linked = _linkedOutcomeIds;
        if (linked == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return GuidedExistingOutcomeQuestion(
          excludedOutcomeIds: linked,
          onPicked: (outcome) => unawaited(_addToExisting(capture, outcome)),
        );
      case GuidedQuestion.who:
        final answers = _state.answers;
        return GuidedWhoQuestion(
          quote: answers.nextAction.isNotEmpty
              ? answers.nextAction
              : answers.outcome,
          onAnswer: (who) => advance(
            _withWho(answers, who),
            who == GuidedWho.me
                ? GuidedQuestion.rightNow
                : GuidedQuestion.people,
          ),
        );
      case GuidedQuestion.rightNow:
        return GuidedRightNowQuestion(quote: _quote, onAnswer: _answerRightNow);
      case GuidedQuestion.deferUntil:
        return GuidedDeferQuestion(
          now: ref.read(clockProvider),
          planningDay: _planningDay(),
          onDate: (date) => advance(
            _state.answers.copyWith(deferDate: date, someday: false),
            GuidedQuestion.estimates,
          ),
          onSomeday: () => advance(
            _state.answers.copyWith(deferDate: null, someday: true),
            GuidedQuestion.anythingToAdd,
          ),
        );
      case GuidedQuestion.time:
        return GuidedTimeQuestion(
          answers: _state.answers,
          onAlsoNeedsPlaceChanged: (on) =>
              _updateAnswers(_state.answers.copyWith(alsoNeedsPlace: on)),
          onPicked: (time) =>
              _advanceFromTimeOrPlace(_state.answers.copyWith(time: time)),
        );
      case GuidedQuestion.place:
        return GuidedPlaceQuestion(
          answers: _state.answers,
          onAlsoNeedsTimeChanged: (on) =>
              _updateAnswers(_state.answers.copyWith(alsoNeedsTime: on)),
          onPicked: (place) =>
              _advanceFromTimeOrPlace(_state.answers.copyWith(place: place)),
        );
      case GuidedQuestion.estimates:
        return GuidedEstimatesQuestion(
          quote: _quote,
          answers: _state.answers,
          onContinue: (answers) => advance(
            answers,
            GuidedClarifyState.afterEstimates(
              answers,
              dayEnergy: widget.dayEnergy,
            ),
          ),
          onDraftChanged: _updateAnswers,
        );
      case GuidedQuestion.people:
        return GuidedPeopleQuestion(
          captureId: widget.captureId,
          answers: _state.answers,
          onContinue: (answers) => advance(answers, GuidedQuestion.followUp),
          onDraftChanged: _updateAnswers,
        );
      case GuidedQuestion.followUp:
        return GuidedFollowUpQuestion(
          quote: _quote,
          now: ref.read(clockProvider),
          planningDay: _planningDay(),
          onAnswer: (date) => advance(
            _state.answers.copyWith(followUpDate: date, followUpAnswered: true),
            GuidedQuestion.anythingToAdd,
          ),
        );
      case GuidedQuestion.anythingToAdd:
        return GuidedFilingQuestion(
          captureId: widget.captureId,
          answers: _state.answers,
          toSomeday: _state.destination == ProcessAction.someday,
          busy: _busy,
          onChanged: _updateAnswers,
          onFile: (answers) => unawaited(_fileIt(capture, answers)),
        );
      case GuidedQuestion.twoMinuteOffer:
        return GuidedTwoMinuteOffer(
          line: kTwoMinuteOfferLines[_twoMinuteLineIndex()],
          step: _quote,
          onStartTimer: _startTwoMinuteTimer,
          onNotNow: () => advance(_state.answers, GuidedQuestion.anythingToAdd),
        );
      case GuidedQuestion.twoMinuteTimer:
        final startedAt = _state.twoMinuteStartedAtUtc;
        if (startedAt == null) {
          // No clock to read: the offer is the only thing that can be shown.
          return const SizedBox.shrink();
        }
        return GuidedTwoMinuteTimer(
          step: _quote,
          startedAtUtc: startedAt,
          timeUpLine: kTwoMinuteTimeUpLines[_twoMinuteLineIndex()],
          busy: _busy,
          onStop: _stopTwoMinuteTimer,
          onDone: () => unawaited(_fileTwoMinuteDone(capture)),
        );
    }
  }

  /// The index of the line this sitting speaks with.
  ///
  /// The retention holds it, so every Capture in the ceremony gets the same
  /// line; without one it is drawn once for this screen.
  int _twoMinuteLineIndex() {
    final retention = widget.retention;
    return retention != null
        ? retention.twoMinuteLineIndex(_random)
        : (_localLineIndex ??= drawTwoMinuteLineIndex(_random));
  }

  /// S10 "Start the timer": the clock, from this instant.
  void _startTwoMinuteTimer() {
    _apply(_state.startTwoMinuteTimer(ref.read(clockProvider)().toUtc()));
  }

  /// S11 "Stop": the timer is dropped and the Capture is filed for later.
  void _stopTwoMinuteTimer() {
    // A write is in flight: the flow is on its way out, and a Stop now would
    // move it on behind the filed screen.
    if (_busy) return;
    _apply(_state.stopTwoMinuteTimer());
  }

  /// S11 "Done": the Capture, filed as Already done.
  Future<void> _fileTwoMinuteDone(Capture capture) async {
    await _write(
      () async => twoMinuteDoneVerdict(
        _state,
        capture,
        await ref
            .read(databaseProvider)
            .captureDao
            .tagHintsForCapture(capture.id),
      ),
      filedMessage: 'Filed as Already done',
      action: ProcessAction.done,
    );
  }

  /// S14 "File it": the one write, then the filed message and the host's hook.
  Future<void> _fileIt(Capture capture, GuidedClarifyAnswers answers) async {
    if (_busy) return;
    final state = GuidedClarifyState(answers: answers, visited: _state.visited);
    final destination = state.destination;
    await _write(
      () async => fileOutcomeVerdict(
        state,
        capture,
        await ref
            .read(databaseProvider)
            .captureDao
            .tagHintsForCapture(capture.id),
      ),
      filedMessage: switch (destination) {
        ProcessAction.someday => 'Filed to Someday',
        ProcessAction.waitingFor => 'Filed to Waiting For',
        _ => 'Filed to Next Action',
      },
      action: destination,
    );
  }

  DateTime _planningDay() => planningDayOf(
    ref.read(clockProvider)(),
    ref.read(focusSessionPlanningSettingsProvider).planningTime,
  );

  /// What the step is: the next action, else the outcome.
  String get _quote => _state.answers.nextAction.isNotEmpty
      ? _state.answers.nextAction
      : _state.answers.outcome;

  /// Replaces the answers without leaving the question.
  void _updateAnswers(GuidedClarifyAnswers answers) {
    _apply(_state.withAnswers(answers));
  }

  /// S4: a different Who clears what the other branch collected, so a stale
  /// Someday or follow-up cannot steer the destination.
  GuidedClarifyAnswers _withWho(GuidedClarifyAnswers answers, GuidedWho who) {
    if (answers.who == who) return answers;
    return answers.copyWith(
      who: who,
      when: null,
      deferDate: null,
      someday: false,
      time: null,
      place: null,
      alsoNeedsPlace: false,
      alsoNeedsTime: false,
      estimateMinutes: null,
      energyLevel: null,
      personTagIds: const [],
      peopleSeeded: false,
      followUpDate: null,
      followUpAnswered: false,
    );
  }

  /// S5: a different choice clears what the old branch collected.
  void _answerRightNow(GuidedWhen when) {
    var answers = _state.answers;
    if (answers.when != when) {
      answers = answers.copyWith(
        when: when,
        deferDate: null,
        someday: false,
        time: null,
        place: null,
        alsoNeedsPlace: false,
        alsoNeedsTime: false,
      );
    }
    advance(answers, GuidedClarifyState.afterRightNow(when));
  }

  /// S7/S8: after a pick, the other question when its link was used and it is
  /// still open, else S9.
  void _advanceFromTimeOrPlace(GuidedClarifyAnswers answers) {
    final next = GuidedClarifyState(
      answers: answers,
      visited: _state.visited,
    ).afterTimeOrPlace;
    advance(answers, next);
  }
}

/// F2: the card under the header. The Capture's raw words until "Who does
/// it?", then the Outcome.
class _CaptureCard extends StatelessWidget {
  const _CaptureCard({
    required this.capture,
    required this.state,
    required this.now,
  });

  final Capture capture;
  final GuidedClarifyState state;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final onCapture = state.visited.every(
      (q) =>
          q == GuidedQuestion.somethingToDo ||
          q == GuidedQuestion.outcome ||
          q == GuidedQuestion.existingOutcome,
    );
    final outcome = state.answers.outcome.trim();
    final eyebrow = onCapture || outcome.isEmpty
        ? 'Capture · ${captureAgeLabel(capture.createdAt, now)}'
        : 'Outcome';
    final title = onCapture || outcome.isEmpty ? capture.title : outcome;
    final theme = Theme.of(context);
    return Card(
      key: const Key('guided_clarify_card'),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(eyebrow, style: theme.textTheme.labelSmall),
            const SizedBox(height: 4),
            Text(title, style: theme.textTheme.titleMedium),
          ],
        ),
      ),
    );
  }
}

/// One choice row of a guided question.
class GuidedChoiceRow extends StatelessWidget {
  const GuidedChoiceRow({
    super.key,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.highlighted = false,
  });

  final IconData? icon;
  final Color? iconColor;

  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: highlighted ? scheme.primaryContainer : scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          leading: icon == null ? null : Icon(icon, color: iconColor),
          title: Text(label),
          subtitle: subtitle == null ? null : Text(subtitle!),
          onTap: onTap,
          enabled: onTap != null,
        ),
      ),
    );
  }
}

/// S1: is there something to do about this?
class _SomethingToDo extends StatelessWidget {
  const _SomethingToDo({
    required this.busy,
    required this.canMakeHabit,
    required this.onYes,
    required this.onHabit,
    required this.onDone,
    required this.onDiscard,
  });

  final bool busy;
  final bool canMakeHabit;
  final VoidCallback onYes;
  final VoidCallback onHabit;
  final VoidCallback onDone;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Is there something to do about this?',
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 16),
        GuidedChoiceRow(
          key: const Key('guided_s1_something'),
          icon: Icons.bolt_outlined,
          label: 'Yes, something needs doing',
          highlighted: true,
          onTap: busy ? null : onYes,
        ),
        if (canMakeHabit)
          GuidedChoiceRow(
            key: const Key('guided_s1_habit'),
            icon: Icons.repeat,
            label: 'Yes, again and again',
            onTap: busy ? null : onHabit,
          ),
        const SizedBox(height: 8),
        Text('NOTHING TO DO', style: theme.textTheme.labelSmall),
        const SizedBox(height: 8),
        GuidedChoiceRow(
          key: const Key('guided_s1_done'),
          icon: Icons.check_circle_outline,
          iconColor: Colors.green,
          label: "It's already done",
          onTap: busy ? null : onDone,
        ),
        GuidedChoiceRow(
          key: const Key('guided_s1_discard'),
          icon: Icons.delete_outline,
          iconColor: Colors.red,
          label: "It's not worth keeping",
          onTap: busy ? null : onDiscard,
        ),
      ],
    );
  }
}
