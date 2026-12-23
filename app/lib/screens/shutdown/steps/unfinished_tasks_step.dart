library;

import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../database/gtd_database.dart';
import '../../../services/clarification_service.dart';
import '../../../models/time_choice.dart';
import '../../../models/time_context.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/database_provider.dart';
import '../../../providers/evening_shutdown_provider.dart';
import '../../../providers/place_hours_provider.dart';
import '../../../providers/focus_session_planning_provider.dart';
import '../../../widgets/defer_chooser_sheet.dart';
import '../../../widgets/logged_time_field.dart';
import '../../../widgets/process_to_handlers.dart';
import '../../../widgets/reclarify_prompt_sheet.dart';
import '../../../widgets/sublist_chooser_sheet.dart';
import '../../../widgets/time_context_sheet.dart';
import '../../../widgets/added_during_the_day_tag.dart';
import '../../../widgets/meta_chip.dart';
import '../../../widgets/outcome_review_card.dart';
import '../../../providers/task_detail_provider.dart';

/// Step 1 of the shutdown ritual: resolve each **unhandled** task one at a
/// time.
///
/// Uses a fixed snapshot loaded at step start, navigated by an integer index.
/// The snapshot holds only Outcomes with no resolution yet — anything the user
/// already Settled during the session was answered for then, and appears in the
/// summary rather than here (#694). For every remaining task, the user must
/// choose Done (which floats the session's verdict sheet) or one of three
/// dispositions:
/// - Done → records the current Action done, then the verdict sheet; the verdict
///   is written at once and the task leaves this list.
/// - Roll Over (to Tomorrow) → preselects the task in the next plan. Reads
///   "Roll Over to Tomorrow" for an ordinary shutdown, and plain "Roll Over"
///   when Daily Planning launched this shutdown ([shutdownThenPlanProvider]),
///   because the next plan is then minutes away, not tomorrow's.
///   When the Outcome's time does not open on that day — its time window, or
///   the hours of the named Place it is at — the Roll Over choice says so
///   ([rolloverTimeNotOpenOutcomeIdsProvider]); the rollover is unchanged.
/// - Return to Next → clears the daily selection; task reappears in
///   tomorrow's planning session.
/// - Defer → opens the chooser: to a Time context on the Outcome's current
///   Action, or to Someday/Maybe. With no current Action, only Someday/Maybe
///   is on offer.
///
/// The **Time spent** field at the top of the card takes the minutes the user
/// worked by hand, and every Disposition takes it. Done writes them at once,
/// on the Action it completes. The other three hold them with the Disposition
/// until Close Day, where they are written as one closed stint on the
/// Outcome's current Action — so going back and choosing again leaves nothing
/// behind. A value over the ceiling is refused by every Disposition, as it is
/// by Done: the field keeps it and says why, rather than the minutes being
/// dropped for "no time".
///
/// The field follows the cursor: the card the cursor is on shows the minutes
/// held for it, and the step is built again with the same minutes when the
/// user comes back to it from Review.
///
/// One resolution at a time: while one is under way the other buttons are
/// disabled, so a second resolution cannot join it. A resolution also runs
/// only for the card the cursor is on: the buttons are rebuilt when the
/// cursor moves, but a tap that lands before that rebuild still reaches the
/// old card's button, and the user can move the cursor with Back while a
/// resolution is under way. A resolution that ran for a card the cursor has
/// left would advance it again and skip the card the cursor now points at,
/// which would get no Disposition at all.
///
/// Back navigation returns to the previous task and clears its in-memory
/// disposition so the user can re-choose. Disposition writes are deferred to
/// [EveningShutdownNotifier.closeDay]; a Done verdict is not provisional.
///
/// The "logged" chip is derived from `time_logs` via
/// [loggedMinutesByOutcomeProvider] — no Outcome row carries a total.
class UnfinishedTasksStep extends ConsumerStatefulWidget {
  const UnfinishedTasksStep({super.key});

  @override
  ConsumerState<UnfinishedTasksStep> createState() =>
      _UnfinishedTasksStepState();
}

class _UnfinishedTasksStepState extends ConsumerState<UnfinishedTasksStep> {
  /// Whether a resolution is already under way. Done and Defer both open a
  /// sheet, and one sheet at a time is the contract: a double tap cannot open
  /// two.
  ///
  /// While one is under way the other buttons are disabled. A resolution
  /// advances the card, so a second one joining it would advance the cursor
  /// twice and skip a card without a Disposition.
  ///
  /// The disabling is a rebuild, so a tap on another button that lands in the
  /// same frame as the one that started the resolution would still find the
  /// button enabled. Those taps check this flag, and every resolution checks
  /// that the cursor still points at the card it is for.
  bool _resolutionInFlight = false;

  /// Marks a resolution as under way and rebuilds, so the other buttons are
  /// disabled while it runs. Returns false when one is already under way.
  bool _beginResolution() {
    if (_resolutionInFlight) return false;
    setState(() => _resolutionInFlight = true);
    return true;
  }

  /// Marks the resolution as finished and rebuilds, so the buttons come back.
  void _endResolution() {
    if (!mounted) return;
    setState(() => _resolutionInFlight = false);
  }

  /// Whether the cursor still points at [todo].
  ///
  /// A resolution advances the card, so it may only run for the card the
  /// cursor is on. The buttons are rebuilt when the cursor moves, but a tap
  /// that lands before that rebuild still reaches the old card's button; and
  /// the user can move the cursor with Back while a resolution is under way.
  /// Either way, a resolution that ran for a card the cursor has left would
  /// advance it again and skip the card the cursor now points at, which would
  /// get no Disposition at all.
  bool _isCurrentOutcome(Todo todo) =>
      ref.read(eveningShutdownProvider).unfinishedNav.current?.id == todo.id;

  /// The minutes the user typed by hand for the Outcome on screen.
  ///
  /// The step owns the controller, so the field can follow the cursor: a
  /// minute typed for one Outcome is never carried to the next, and the one
  /// held with a Disposition comes back when the user goes back to it.
  final TextEditingController _loggedTimeController = TextEditingController();

  /// The card's words for a stint that could not be written.
  static const _notSavedReason =
      'The time could not be saved, so this Outcome was not marked done.';

  /// The card's words for minutes that are already on the Outcome.
  static const _alreadyLoggedReason =
      'This Outcome already has time logged for this session, so no more '
      'time was logged.';

  /// Why the last Done refused the minutes, in the card's own words.
  ///
  /// The reason outlives the tap that produced it. A SnackBar would dismiss
  /// itself, and the verdict sheet covers it, so a reason the user has to
  /// read is said on the card, beside the minutes it is about. It goes when
  /// the minutes change, when the Outcome changes, and when a Done goes
  /// through.
  String? _loggedTimeRefusal;

  @override
  void dispose() {
    _loggedTimeController.dispose();
    super.dispose();
  }

  /// Empties the hand-typed minutes.
  ///
  /// The field belongs to the Outcome on screen, so it is emptied when the
  /// cursor moves to another one and when a Done has taken the minutes.
  void _clearLoggedTime() {
    if (_loggedTimeController.text.isEmpty) return;
    _loggedTimeController.clear();
  }

  /// Whether the field holds a value over the ceiling.
  ///
  /// Such a value is not "no time": the field says the time is too long, and
  /// the minutes would be lost without a word if a Disposition took them for
  /// none. Every Disposition refuses it while it stands — Done writes its
  /// minutes at once, the other three hold them until Close Day — and the
  /// field keeps the value and its reason either way.
  bool get _loggedTimeTooLong =>
      LoggedTimeField.isOverCeiling(_loggedTimeController);

  /// Rebuilds when the field's value changes, so the Done button knows
  /// whether the field holds a value it has to refuse.
  ///
  /// A new value is a new attempt, so the reason for the last refusal goes
  /// with it: it was about the minutes as they were.
  void _onLoggedTimeChanged() {
    if (!mounted) return;
    setState(() {
      _loggedTimeRefusal = null;
    });
  }

  /// Says why the last Done refused the minutes, or forgets the reason.
  void _setRefusalReason(String? reason) {
    if (!mounted) return;
    if (_loggedTimeRefusal == reason) return;
    setState(() => _loggedTimeRefusal = reason);
  }

  /// Shows the minutes held for [outcomeId].
  ///
  /// A duration typed with a Disposition is held until Close Day, so it comes
  /// back with the card when the user goes back to it — and it can be changed
  /// there. An Outcome with nothing held shows an empty field.
  void _showHeldLoggedTime(String? outcomeId) {
    final held = outcomeId == null
        ? null
        : ref
            .read(eveningShutdownProvider)
            .heldLoggedMinutesByOutcomeId[outcomeId];
    final text = held == null ? '' : '$held';
    if (_loggedTimeController.text == text) return;
    _loggedTimeController.text = text;
  }

  /// The Outcome whose held minutes the field shows.
  ///
  /// The field follows the cursor: the card the cursor is on shows the
  /// minutes held for it. The step is built again when the user comes back to
  /// it from Review, and the held minutes outlive the widget, so the field is
  /// filled again when the step is built.
  String? _heldTimeShownFor;

  /// Shows the minutes held for [outcomeId], once the frame is done.
  ///
  /// The fill waits for the frame: the field's controller tells its listeners
  /// when its text changes, and a listener that rebuilds cannot run while the
  /// card is being built.
  void _showHeldTimeFor(String? outcomeId) {
    if (_heldTimeShownFor == outcomeId) return;
    _heldTimeShownFor = outcomeId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // The cursor may have moved in the meantime: the card it lands on
      // shows its own held minutes.
      if (ref.read(eveningShutdownProvider).unfinishedNav.current?.id !=
          outcomeId) {
        return;
      }
      _showHeldLoggedTime(outcomeId);
    });
  }

  /// Same two writes as the session screen's Done: complete the current Action,
  /// then float the verdict sheet. A dismissed sheet leaves the card as it was.
  ///
  /// The minutes the user typed ride the completion: they are written as one
  /// closed stint on the Action the same transaction completes, so the two
  /// cannot disagree. An empty field writes no stint at all.
  ///
  /// The duration held for the same Outcome with a Disposition goes with the
  /// write: the Done has logged the work, so Close Day must not log it again.
  ///
  /// A value over the ceiling is refused, not dropped. The field says the
  /// time is too long; taking it for "no time" would complete the Action and
  /// lose the minutes without a word, and the card cannot undo a Done.
  ///
  /// Minutes that cannot be written are refused too, and the card says which
  /// way it went. The Outcome may be gone from the store since the snapshot
  /// was taken, and then there is no Action to hold the stint: the field keeps
  /// the minutes, the card says the time was not saved, and no verdict sheet
  /// floats. A repeated Done may find the minutes already on the Outcome,
  /// written for this session by an earlier Done: the sheet floats as it does
  /// for any other Done, the field starts empty again, and the card says why
  /// no more time was logged.
  Future<void> _done(Todo todo) async {
    if (!_isCurrentOutcome(todo)) return;
    if (_loggedTimeTooLong) return;
    if (!_beginResolution()) return;
    try {
      // Read before the first await: the notifier is the same one the
      // verdict below lands on, and the write can outlive this step.
      final notifier = ref.read(eveningShutdownProvider.notifier);
      final minutes = _loggedTimeController.minutesOf();
      var alreadyLogged = false;
      try {
        await ref.read(clarificationServiceProvider).completeCurrentAction(
              todo.id,
              loggedMinutes: minutes,
            );
      } on ManualTimeLogRefused catch (refusal) {
        if (!mounted) return;
        if (!refusal.alreadyLogged) {
          // Nothing was completed: the minutes stay in the field, so the user
          // can see what was not saved, and the card says why beside them.
          //
          // The card the cursor is on owns the field and the reason: the
          // user can move the cursor while the write is under way, and a
          // reason about one card's minutes must not land on another's.
          if (_isCurrentOutcome(todo)) _setRefusalReason(_notSavedReason);
          return;
        }
        // The Outcome was completed by an earlier Done and its verdict is
        // still owed, so the sheet floats as it does for any other Done. The
        // minutes are already on the Outcome, so the field starts empty.
        alreadyLogged = true;
      }
      // The held duration for this Outcome goes with the write: a Done writes
      // its own minutes at once, so a duration held with a Disposition for the
      // same Outcome would be a second stint for the same work — Close Day
      // would log it again. It goes whether the minutes were written now or
      // were already on the Outcome, and it goes even when the step was
      // disposed while the write was under way: the hold is in the provider,
      // not in the step. A refused write keeps the hold — nothing was
      // written, so the minutes the user typed are still the ones Close Day
      // would write.
      notifier.discardHeldLoggedMinutes(todo.id);
      if (!mounted) return;
      // The field and the refusal reason belong to the card on screen, and
      // the user can move the cursor while the write is under way (Back
      // stays available). They are only touched when the cursor is still on
      // the Outcome the Done was for: emptying another card's field would
      // take the minutes it holds, and a reason about this card's minutes
      // would land on another card.
      final stillOnThisOutcome = _isCurrentOutcome(todo);
      if (stillOnThisOutcome) {
        // The minutes are written, or were already on the Outcome; either
        // way the field starts empty for the next Outcome.
        _clearLoggedTime();
        if (alreadyLogged) {
          // The card says why no more time was logged, and keeps saying it:
          // the sheet covers the card while it is up.
          _setRefusalReason(_alreadyLoggedReason);
        } else {
          // The minutes went through, so no reason is left over.
          _setRefusalReason(null);
        }
      }
      // Ritual state follows the committed write, not the sheet's result: a
      // dismissal while the write is pending resolves the sheet to null yet
      // the verdict still lands.
      await ReclarifyPromptSheet.show(
        context,
        todo,
        onVerdictCommitted: (verdict) {
          final kind = verdict.toRoutingKind();
          if (kind != null) notifier.recordVerdict(todo.id, kind);
        },
      );
    } finally {
      _endResolution();
    }
  }

  /// Defer: put the Outcome down until a time, or with no date at all
  /// (issue #1235).
  ///
  /// Every step before the last is a dialog, so backing out of any of them
  /// changes nothing: the chooser writes nothing, and the time sheet writes
  /// nothing. Only the last step holds anything, and it holds it in memory
  /// until Close Day.
  ///
  /// A value over the ceiling is refused, not dropped. The field says the
  /// time is too long; taking it for "no time" would hold the Disposition
  /// without the minutes the user typed, and the minutes would be gone
  /// without a word.
  Future<void> _defer(Todo todo) async {
    if (!_isCurrentOutcome(todo)) return;
    if (_loggedTimeTooLong) return;
    if (!_beginResolution()) return;
    try {
      // The current Action is read fresh, not taken from the watched
      // provider: that one can still be loading, and the choice depends on
      // whether there is an Action to put a time on at all.
      final Action? action;
      try {
        action =
            await ref.read(clarificationServiceProvider).getCurrentAction(todo.id);
      } on Object {
        if (!mounted) return;
        // The chooser depends on knowing whether there is an Action to put a
        // time on. Without it there is nothing to offer, so say so rather
        // than leaving the user with a button that did nothing.
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("This Outcome's Action could not be loaded."),
          ),
        );
        return;
      }
      if (!mounted) return;
      // The cursor may have moved while the lookup was in flight: the user
      // tapped Back. The choice would be for an Outcome the cursor has left,
      // and the card it would advance from is no longer this one, so the Defer
      // ends here.
      if (!_isCurrentOutcome(todo)) return;

      final choice = await showDeferChooser(
        context,
        offerTimeContext: action != null,
      );
      if (!mounted) return;
      if (choice == null) return; // dismissed — nothing changed
      final notifier = ref.read(eveningShutdownProvider.notifier);

      if (choice == DeferChoice.someday) {
        final answer = await askSublistForSomeday(
          context,
          database: ref.read(databaseProvider),
          userId: ref.read(currentUserIdProvider),
          messenger: ScaffoldMessenger.of(context),
          outcomeId: todo.id,
        );
        if (!mounted) return;
        if (answer == null) return; // nothing held — the card stays
        if (!_isCurrentOutcome(todo)) return;
        // The minutes are read here, at the commit: the dialogs above may
        // have taken time, and the field holds what the user typed for this
        // Outcome.
        notifier.deferTask(
          todo.id,
          loggedMinutes: _loggedTimeController.minutesOf(),
          sublist: answer.sublist,
        );
        return;
      }

      // The chooser only offers a Time context when the Outcome has a current
      // Action to put it on.
      final current = action!;

      // The sheet opens on the time the Outcome already holds: the one held
      // for this Outcome when it is for this Action, and else the Action's
      // own, so a time is edited rather than retyped. "Clear" is not offered:
      // the user is setting a time, not removing one.
      final held = ref.read(eveningShutdownProvider).deferredTimes[todo.id];
      final heldTime =
          held != null && held.actionId == current.id ? held.time : null;
      final existingTime = switch (heldTime) {
        OneTimeDraft(:final value) => value,
        TimeWindowDraft() => null,
        null => TimeContext.tryParse(current.timeContext),
      };
      final existingWindow = switch (heldTime) {
        OneTimeDraft() => null,
        TimeWindowDraft(:final windowId) => windowId,
        null => current.timeWindowId,
      };

      final draft = await showTimeContextSheet(
        context,
        current: existingTime,
        selectedWindowId: existingWindow,
        offerClear: false,
      );
      if (!mounted) return;
      if (draft is! ActionTimeDraft) return; // dismissed — nothing changed

      notifier.deferUntilTime(
        todo.id,
        actionId: current.id,
        time: draft,
        // Read at the commit, after the sheets: the minutes belong to the
        // Outcome the choice is made for.
        loggedMinutes: _loggedTimeController.minutesOf(),
      );
    } finally {
      _endResolution();
    }
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      ref.read(eveningShutdownProvider.notifier).loadUnfinishedSnapshot();
    });
  }

  @override
  Widget build(BuildContext context) {
    final nav = ref.watch(
      eveningShutdownProvider.select((s) => s.unfinishedNav),
    );
    // The hand-typed minutes belong to the Outcome on screen: the cursor
    // moves on, and they go with it. The card the cursor lands on shows the
    // minutes held for it, so a duration typed with a Disposition comes back
    // when the user goes back to that card.
    ref.listen(
      eveningShutdownProvider.select((s) => s.unfinishedNav),
      (previous, next) {
        if (previous?.current?.id == next.current?.id) return;
        // The reason was about the Outcome the cursor has left.
        _setRefusalReason(null);
        // The card the cursor lands on shows the minutes held for it, so a
        // duration typed with a Disposition comes back when the user goes back
        // to that card.
        _heldTimeShownFor = next.current?.id;
        _showHeldLoggedTime(next.current?.id);
      },
    );

    if (!nav.isLoaded) {
      return const Center(child: CircularProgressIndicator());
    }

    if (nav.isEmpty || nav.isComplete) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_outline, size: 56, color: Colors.grey[300]),
            const SizedBox(height: 16),
            // Not "All tasks completed": the list can be empty because
            // everything Settled to a non-done verdict, which is not the same
            // claim at all.
            Text(
              'Nothing left to resolve.',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: Colors.grey[600],
              ),
            ),
          ],
        ),
      );
    }

    final current = nav.current!;
    final notifier = ref.read(eveningShutdownProvider.notifier);
    // The card the cursor is on shows the minutes held for it. The step is
    // built again when the user comes back to it from Review, and the field
    // starts empty then, so the held minutes are shown again here.
    _showHeldTimeFor(current.id);
    final dispositions = ref.watch(
      eveningShutdownProvider.select((s) => s.dispositions),
    );
    // The times chosen with a Disposition: an Outcome deferred to a time is
    // shown as previously selected on Defer, not on Return to Next.
    final deferredTimes = ref.watch(
      eveningShutdownProvider.select((s) => s.deferredTimes),
    );
    // Derived from time_logs; absent (→ 0) while the first emission is in
    // flight and for an Outcome with no stints.
    final loggedMinutes =
        ref.watch(loggedMinutesByOutcomeProvider).value?[current.id] ?? 0;

    final addedDuringTheDay = ref
            .watch(performanceAddedDuringExecutionTaskIdsProvider)
            .value
            ?.contains(current.id) ??
        false;
    final currentAction = ref.watch(currentActionProvider(current.id)).value;
    final launchedByDailyPlanning = ref.watch(shutdownThenPlanProvider);
    // The Outcome's time does not open on the day it rolls over to: say so on
    // the choice, while the user is choosing (GitHub #1099). Rolling over is
    // unchanged.
    final rolloverTimeNotOpen = ref
        .watch(rolloverTimeNotOpenOutcomeIdsProvider)
        .value
        ?.contains(current.id) ??
        false;
    // The Place's hours are the time that governs when the store's read of
    // them names this Outcome; otherwise it is the Action's own time window.
    final governedByPlaceHours =
        ref.watch(placeHoursProvider).value?.containsKey(current.id) ?? false;
    final notOpenSubject =
        governedByPlaceHours ? 'Its place' : 'Its time window';
    return OutcomeReviewCard(
      key: ValueKey(current.id),
      todo: current,
      currentActionText: currentAction?.actionText,
      meta: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutcomeMetaLine(
            timeEstimateMinutes: current.timeEstimate,
            timeLoggedMinutes: loggedMinutes > 0 ? loggedMinutes : null,
          ),
          if (addedDuringTheDay) const AddedDuringTheDayTag(),
        ],
      ),
      actions: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The time the user worked by hand. Every Disposition takes it:
          // Done writes it at once, on the Action it completes; the others
          // hold it until Close Day, where it is written with the Disposition
          // it was typed with.
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            decoration: BoxDecoration(
              color: const Color(0xFFF9FAFB),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE5E7EB)),
            ),
            child: LoggedTimeField(
              controller: _loggedTimeController,
              enabled: !_resolutionInFlight,
              // The field's value decides whether Done can take it, so the
              // card rebuilds when the value changes.
              onChanged: (_) => _onLoggedTimeChanged(),
              // Why the last Done refused: on the card, beside the minutes it
              // is about, where it outlives the tap that produced it.
              message: _loggedTimeRefusal,
            ),
          ),
          const SizedBox(height: 10),
          _ResolutionButton(
            label: 'Done',
            subtitle: 'Finished this — say where it stands',
            icon: Icons.task_alt_outlined,
            color: const Color(0xFF16A34A),
            onTap: () => _done(current),
            // A value over the ceiling is refused: the Done button does not
            // take it, and the field keeps it and says why.
            enabled: !_resolutionInFlight && !_loggedTimeTooLong,
          ),
          const SizedBox(height: 10),
          _ResolutionButton(
            label: launchedByDailyPlanning ? 'Roll Over' : 'Roll Over to Tomorrow',
            subtitle: launchedByDailyPlanning
                ? 'Add to your next plan'
                : "Add to tomorrow's plan",
            icon: Icons.center_focus_strong_outlined,
            color: const Color(0xFF2563EB),
            note: rolloverTimeNotOpen
                ? (launchedByDailyPlanning
                    ? '$notOpenSubject does not open before Evening Shutdown'
                    : '$notOpenSubject does not open tomorrow')
                : null,
            onTap: () {
              if (_resolutionInFlight) return;
              if (_loggedTimeTooLong) return;
              if (!_isCurrentOutcome(current)) return;
              notifier.rolloverTask(
                current.id,
                loggedMinutes: _loggedTimeController.minutesOf(),
              );
            },
            // A value over the ceiling is refused: the button does not take
            // it, and the field keeps it and says why.
            enabled: !_resolutionInFlight && !_loggedTimeTooLong,
            isPreviouslySelected: dispositions[current.id] == 'rollover',
          ),
          const SizedBox(height: 10),
          _ResolutionButton(
            label: 'Return to Next',
            subtitle: 'Reappear in a future planning session',
            icon: Icons.check_circle_outline,
            color: const Color(0xFF6B7280),
            onTap: () {
              if (_resolutionInFlight) return;
              if (_loggedTimeTooLong) return;
              if (!_isCurrentOutcome(current)) return;
              notifier.returnToNext(
                current.id,
                loggedMinutes: _loggedTimeController.minutesOf(),
              );
            },
            // A value over the ceiling is refused: the button does not take
            // it, and the field keeps it and says why.
            enabled: !_resolutionInFlight && !_loggedTimeTooLong,
            isPreviouslySelected: dispositions[current.id] == 'leave' &&
                !deferredTimes.containsKey(current.id),
          ),
          const SizedBox(height: 10),
          _ResolutionButton(
            label: 'Defer',
            subtitle: 'Put it down for now',
            icon: Icons.star_border,
            color: const Color(0xFF6B7280),
            onTap: () => _defer(current),
            // A value over the ceiling is refused: the button does not take
            // it, and the field keeps it and says why.
            enabled: !_resolutionInFlight && !_loggedTimeTooLong,
            isPreviouslySelected: dispositions[current.id] == 'maybe' ||
                deferredTimes.containsKey(current.id),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Resolution button (full-width, vertical stack)
// ---------------------------------------------------------------------------

class _ResolutionButton extends StatelessWidget {
  const _ResolutionButton({
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.onTap,
    this.enabled = true,
    this.isPreviouslySelected = false,
    this.note,
  });

  final String label;
  final String subtitle;

  /// An extra line under the subtitle, with an outlined clock glyph; no colour
  /// carries its meaning.
  final String? note;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  /// Whether the button takes a tap. False while another resolution is under
  /// way: a second resolution joining the first would advance the card twice
  /// and skip a card without a Disposition.
  final bool enabled;

  /// Renders a thicker tinted border when true, signalling that the user has
  /// previously chosen this disposition for the current task. Re-tapping the
  /// same button is idempotent; tapping a different one replaces the choice.
  final bool isPreviouslySelected;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color.withAlpha(isPreviouslySelected ? 40 : 20),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isPreviouslySelected ? color : Colors.transparent,
              width: isPreviouslySelected ? 2.0 : 0.0,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color.withAlpha(40),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, size: 18, color: color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: color.withAlpha(180),
                      ),
                    ),
                    if (note != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(
                          children: [
                            const Icon(Icons.schedule_outlined,
                                size: 12, color: Color(0xFF4B5563)),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                note!,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF4B5563),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 18, color: color.withAlpha(160)),
            ],
          ),
        ),
      ),
    );
  }
}
