/// A Habit's detail, edited where it sits. One widget serves the phone route
/// and the wide layout's right pane.
///
/// A new Habit is a draft held in memory. Nothing is written until it has a
/// title; then it is written once, in one transaction.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/daos/habit_dao.dart';
import '../../database/daos/place_dao.dart' show NamedPlaceWithUse;
import '../../database/gtd_database.dart' show Habit, Tag;
import '../../models/habit_commitment.dart';
import '../../providers/clock_provider.dart';
import '../../providers/habit_actions_provider.dart';
import '../../providers/habit_progress_provider.dart';
import '../../providers/habits_provider.dart';
import '../../providers/location_source_provider.dart';
import '../../providers/place_gate_provider.dart';
import '../../providers/places_provider.dart';
import '../../utils/failed_save_message.dart';
import '../../widgets/apply_place_choice.dart';
import '../../widgets/outcome_attribute_editors.dart';
import '../../widgets/place_picker_sheet.dart';
import '../../widgets/place_pin_sheet.dart' show PinChoice;
import '../../widgets/project_picker.dart';
import 'habit_anchor_candidates.dart';
import 'habit_copy.dart';
import 'habit_flash_banner.dart';
import 'habit_routes.dart';
import 'habit_row.dart';
import 'habit_sheets.dart';
import 'widgets/habit_history_strip.dart';
import 'widgets/habit_stats_block.dart';

/// Banners already shown this session, so one shows once. Memory only.
final Set<String> _seenFlashKeys = {};

/// Labels chosen on a draft before the Habit exists.
final draftHabitLabelsProvider =
    NotifierProvider.autoDispose<_DraftLabels, List<Tag>>(_DraftLabels.new);

class _DraftLabels extends Notifier<List<Tag>> {
  @override
  List<Tag> build() => const [];
  void add(Tag tag) {
    if (state.every((t) => t.id != tag.id)) state = [...state, tag];
  }

  void remove(Tag tag) => state = [
    for (final t in state)
      if (t.id != tag.id) t,
  ];
}

/// Everything a draft holds before it is written.
class _Draft {
  String title = '';
  String? notes;
  String? energyLevel;
  int? estimateMinutes;
  HabitCommitmentDraft commitment = defaultNewHabitCommitment;
  HabitAnchorChoice anchor = const HabitAnchorChoice(HabitAnchorKind.none);
  Tag? area;

  /// The Place the new Habit will carry: the id of a named Place, or a
  /// one-time pin to write with the Habit.
  ///
  /// Only one of the two is ever set: a Habit carries at most one Place.
  String? placeId;
  PinChoice? pin;
}

/// The Habit's detail. [habitId] null is a new draft.
class HabitDetailPane extends ConsumerStatefulWidget {
  const HabitDetailPane({
    super.key,
    required this.habitId,
    this.showNewBanner = false,
    this.embedded = false,
  });

  final String? habitId;
  final bool showNewBanner;

  /// True in the wide layout, where the pane has no app bar of its own.
  final bool embedded;

  @override
  ConsumerState<HabitDetailPane> createState() => _HabitDetailPaneState();
}

class _HabitDetailPaneState extends ConsumerState<HabitDetailPane> {
  final _draft = _Draft();
  final _titleController = TextEditingController();
  final _notesController = TextEditingController();
  final _titleFocus = FocusNode();
  final _notesFocus = FocusNode();
  HabitFlash? _flash;
  String _flashFacts = '';
  bool _titleSeeded = false;
  bool _draftWritten = false;
  // True once the user has left the draft. Leaving is one attempt to write it:
  // a later one could store the Habit after the user was told it was not.
  bool _draftLeft = false;
  // True while the draft is being created: its editors are locked so an edit
  // cannot land after the snapshot and be lost.
  bool _creating = false;
  bool _disposing = false;
  // True while a Pause, Resume, Archive or Restore is being written. A second
  // tap would be refused by the store and reported as a failure.
  bool _stateWriteRunning = false;
  // The last title and notes known to be stored; teardown flushes a field only
  // when it differs, so an untouched field cannot overwrite a newer stored one.
  // Updated when a write is issued (not when it lands), so a later edit back to
  // an earlier value still differs and is flushed. Writes per field are chained
  // so the last one issued is the last one stored.
  String _savedTitle = '';
  String _savedNotes = '';
  Future<void> _titleWrites = Future<void>.value();
  Future<void> _notesWrites = Future<void>.value();
  List<Tag> _draftLabels = const [];
  late final HabitActions _habitActions;
  // Outlives the pane: a write can fail after the user has left it.
  late ScaffoldMessengerState _messenger;
  // The failure messages showing or queued, so one failure that was written
  // twice (submit and focus loss, or focus loss and teardown) is told once.
  final Set<String> _openFailureMessages = {};

  bool get _isDraft => widget.habitId == null;
  String get _today => habitDayKey(ref.read(clockProvider)());

  @override
  void initState() {
    super.initState();
    _habitActions = ref.read(habitActionsProvider);
    if (!_isDraft) {
      _titleFocus.addListener(() {
        if (!_titleFocus.hasFocus) _commitTitle();
      });
      _notesFocus.addListener(() {
        if (!_notesFocus.hasFocus) _commitNotes();
      });
      if (widget.showNewBanner && _seenFlashKeys.add('new:${widget.habitId}')) {
        _flash = HabitFlash.created;
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.of(context);
  }

  @override
  void dispose() {
    _disposing = true;
    // A focused field is not committed by its focus listener on teardown, and
    // a titled draft left in the wide pane has no Back to save it: write both.
    if (_isDraft) {
      _draftLeft = true;
      unawaited(_writeDraft());
    } else if (_titleSeeded) {
      final id = widget.habitId!;
      final title = _titleController.text;
      final notes = _notesController.text;
      if (title != _savedTitle) unawaited(_queueTitleWrite(id, title));
      if (notes != _savedNotes) unawaited(_queueNotesWrite(id, notes));
    }
    _titleController.dispose();
    _notesController.dispose();
    _titleFocus.dispose();
    _notesFocus.dispose();
    super.dispose();
  }

  // --- writes ---------------------------------------------------------------

  /// Runs one write of a saved Habit's [field]. A throw is a save that did
  /// not land, and the user is told; a write dropped on purpose does not throw.
  Future<void> _saveOrReport(
    String field,
    Future<void> Function() write,
  ) async {
    try {
      await write();
    } catch (e) {
      debugPrint('HabitDetailPane: saving the $field failed: $e');
      _reportFailedSave(field);
    }
  }

  void _reportFailedSave(String field) =>
      _reportFailure(failedSaveMessage(field));

  void _reportFailure(String message) {
    if (!_messenger.mounted || !_openFailureMessages.add(message)) return;
    _messenger
        .showSnackBar(SnackBar(content: Text(message)))
        .closed
        .whenComplete(() => _openFailureMessages.remove(message));
  }

  // Each field's writes run one after another. A failed write is reported
  // here, so that a write issued by teardown is reported too, and does not
  // leave the queue tail with an error: later writes still run.
  /// Returns true when stored, false when refused (empty title), null when the
  /// write threw.
  Future<bool?> _queueTitleWrite(String id, String text) {
    bool? result;
    final write = _titleWrites.then((_) async {
      try {
        result = await _habitActions.setTitle(id, text);
      } catch (e) {
        debugPrint('HabitDetailPane: saving the title failed: $e');
        _reportFailedSave('title');
        result = null;
      }
    });
    _titleWrites = write;
    return write.then((_) => result);
  }

  Future<bool> _queueNotesWrite(String id, String text) {
    var stored = false;
    final write = _notesWrites.then((_) async {
      try {
        await _habitActions.setNotes(id, text);
        stored = true;
      } catch (e) {
        debugPrint('HabitDetailPane: saving the notes failed: $e');
        _reportFailedSave('notes');
        stored = false;
      }
    });
    _notesWrites = write;
    return write.then((_) => stored);
  }

  Future<void> _commitTitle() async {
    final text = _titleController.text;
    final previous = _savedTitle;
    _savedTitle = text;
    final result = await _queueTitleWrite(widget.habitId!, text);
    if (result == true) return;
    // Rejected or failed: the stored title is still the previous one, so the
    // field stays eligible for another save.
    if (_savedTitle == text) _savedTitle = previous;
    if (result == null) return;
    // Put the stored title back only if the field still holds the rejected
    // text; newer typing is kept.
    if (mounted && _titleController.text == text) {
      final habit = ref.read(habitByIdProvider(widget.habitId!)).value;
      if (habit != null) _titleController.text = habit.title;
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text(habitTitleEmptyMessage)));
    }
  }

  Future<void> _commitNotes() async {
    final text = _notesController.text;
    final previous = _savedNotes;
    _savedNotes = text;
    final stored = await _queueNotesWrite(widget.habitId!, text);
    if (!stored && _savedNotes == text) _savedNotes = previous;
  }

  /// Writes the draft once, in one transaction. Returns the new Habit's id,
  /// or null when the title is empty, the draft was already written, or the
  /// write failed and was reported.
  Future<String?> _writeDraft() async {
    final title = _titleController.text.trim();
    if (title.isEmpty || _draftWritten) return null;
    _draftWritten = true;
    final anchor = _draft.anchor;
    if (mounted && !_disposing) {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _creating = true);
    }
    try {
      return await _habitActions.createFromDraft(
        HabitDraftValues(
          title: title,
          notes: _notesController.text,
          energyLevel: _draft.energyLevel,
          estimateMinutes: _draft.estimateMinutes,
          commitment: _draft.commitment,
          anchorKind: anchor.kind,
          anchorPartOfDay: anchor.partOfDay,
          anchorClockTime: anchor.clockTime,
          anchorHabitId: anchor.anchorHabitId,
          areaTagId: _draft.area?.id,
          labelTagIds: [for (final t in _draftLabels) t.id],
          placeId: _draft.placeId,
          pin: _draft.pin,
        ),
      );
    } catch (e) {
      debugPrint('HabitDetailPane: saving the new Habit failed: $e');
      _reportFailedSave('new Habit');
      // A draft still on screen can be submitted again.
      if (!_draftLeft) _draftWritten = false;
      if (mounted && !_disposing) setState(() => _creating = false);
      return null;
    }
  }

  Future<void> _submitDraftTitle() async {
    final id = await _writeDraft();
    if (id == null || !mounted) return;
    openHabitDetail(context, id, justCreated: true, replace: true);
  }

  // --- the view ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final body = IgnorePointer(
      ignoring: _creating,
      child: _isDraft ? _buildDraft(context) : _buildExisting(context),
    );
    if (widget.embedded) return body;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && _isDraft) {
          _draftLeft = true;
          unawaited(_writeDraft());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: () => context.pop()),
          title: Text(_isDraft ? 'New Habit' : 'Habit'),
          actions: [
            if (!_isDraft) HabitFocusAppBarButton(habitId: widget.habitId!),
          ],
        ),
        body: body,
      ),
    );
  }

  Widget _buildDraft(BuildContext context) {
    final labels = ref.watch(draftHabitLabelsProvider);
    _draftLabels = labels;
    // The named Places, so the Place row of a draft can say which Place the
    // user chose.
    final namedPlaces =
        ref.watch(namedPlacesWithUseCountProvider).value ?? const [];
    // A new Habit has no anchors yet, so no loop is possible: every active
    // Habit may be followed or preceded.
    final rows = ref.watch(habitListProvider).value ?? const [];
    final today = habitDateFromDayKey(_today)!;
    return _fields(
      context,
      title: _draft.title,
      commitment: _draft.commitment,
      // A new Habit has no rule yet: there are no earlier days to keep, and
      // nothing governs the days before the day it starts on.
      apply: HabitApplyScope(
        today: today,
        hasRule: false,
        ruleInForce: false,
      ),
      pendingNote: habitPendingStartNote(
        startsOn: _draft.commitment.startsOn,
        today: today,
        ruleInForce: false,
      ),
      anchor: _draft.anchor,
      area: _draft.area,
      labels: labels,
      placeValue: _draftPlaceValue(namedPlaces),
      energy: _draft.energyLevel,
      estimate: _draft.estimateMinutes,
      state: HabitState.active,
      anchorTarget: null,
      candidates: [
        for (final row in rows)
          if (row.state == HabitState.active) row.habit,
      ],
    );
  }

  Widget _buildExisting(BuildContext context) {
    final id = widget.habitId!;
    final habit = ref.watch(habitByIdProvider(id)).value;
    final commitments = ref.watch(habitCommitmentsProvider(id)).value;
    final tags = ref.watch(habitTagsProvider(id)).value ?? const <Tag>[];
    final place = ref.watch(habitPlacesProvider).value?[id];
    final rows = ref.watch(habitListProvider).value ?? const [];
    final state = ref.watch(habitStateTodayProvider(id)) ?? HabitState.active;
    if (habit == null || commitments == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!_titleSeeded) {
      _titleSeeded = true;
      _titleController.text = habit.title;
      _notesController.text = habit.notes ?? '';
      _savedTitle = habit.title;
      _savedNotes = habit.notes ?? '';
    }
    // The rule the detail shows and edits: the one in force, unless a rule
    // is still waiting for its start date. That one is the rule the user
    // last chose, and editing it carries the start date forward.
    final shown = commitmentToEditOn(commitments, _today);
    final inForce = commitmentInForceOn(commitments, _today);
    final draft =
        shown == null ? defaultNewHabitCommitment : habitDraftOf(shown);
    final activeHabits = [
      for (final row in rows)
        if (row.state == HabitState.active) row.habit,
    ];
    final candidates = anchorCandidates(
      habit,
      [for (final r in rows) r.habit],
      {for (final h in activeHabits) h.id},
    );
    Habit? anchorTarget;
    HabitState? anchorTargetState;
    for (final row in rows) {
      if (row.habit.id == habit.anchorHabitId) {
        anchorTarget = row.habit;
        anchorTargetState = row.state;
      }
    }
    final anchorStopped =
        anchorTarget != null && anchorTargetState != HabitState.active;
    final flash = _flash ?? _derivedFlash(habit, anchorStopped, anchorTarget);
    final today = habitDateFromDayKey(_today)!;
    return _fields(
      context,
      habit: habit,
      title: habit.title,
      commitment: draft,
      apply: HabitApplyScope(
        today: today,
        hasRule: commitments.isNotEmpty,
        // A rule that governs today keeps governing until the rule that
        // waits for its start date begins.
        ruleInForce: inForce != null,
      ),
      // A rule that waits for its start date says so under the Repeat row:
      // the change is saved, and the rule in force keeps governing until
      // that day. When no rule governs today, nothing is due until then.
      pendingNote: habitPendingStartNote(
        startsOn: draft.startsOn,
        today: today,
        ruleInForce: inForce != null,
      ),
      anchor: HabitAnchorChoice(
        HabitAnchorKind.tryParse(habit.anchorKind) ?? HabitAnchorKind.none,
        partOfDay: habit.anchorPartOfDay,
        clockTime: habit.anchorClockTime,
        anchorHabitId: habit.anchorHabitId,
      ),
      area: tags.where((t) => t.type == habitAreaTagType).firstOrNull,
      labels: [
        for (final t in tags)
          if (habitLabelTagTypes.contains(t.type)) t,
      ],
      placeValue: place == null ? 'None' : placeDisplayName(place),
      energy: habit.energyLevel,
      estimate: habit.timeEstimateMinutes,
      state: state,
      anchorTarget: anchorTarget,
      anchorStopped: anchorStopped,
      candidates: candidates,
      flash: flash,
    );
  }

  /// The banner a condition calls for when the detail is first opened.
  HabitFlash? _derivedFlash(Habit habit, bool anchorStopped, Habit? target) {
    if (anchorStopped &&
        _seenFlashKeys.add('anchor:${habit.id}:${target!.id}')) {
      _flashFacts = '${target.title} is no longer active.';
      return _flash = HabitFlash.anchorStopped;
    }
    final broken = ref
        .watch(habitProgressProvider(habit.id))
        ?.brokenStreakLength;
    if (broken != null && _seenFlashKeys.add('streak:${habit.id}:$broken')) {
      _flashFacts = 'A streak of $broken ended.';
      return _flash = HabitFlash.streakBroken;
    }
    return null;
  }

  Widget _fields(
    BuildContext context, {
    Habit? habit,
    required String title,
    required HabitCommitmentDraft commitment,
    required HabitApplyScope apply,
    String? pendingNote,
    required HabitAnchorChoice anchor,
    required Tag? area,
    required List<Tag> labels,
    required String placeValue,
    required String? energy,
    required int? estimate,
    required HabitState state,
    required Habit? anchorTarget,
    bool anchorStopped = false,
    required List<Habit> candidates,
    HabitFlash? flash,
  }) {
    final theme = Theme.of(context);
    final isDraft = habit == null;
    return ListView(
      padding: const EdgeInsets.only(bottom: 48),
      children: [
        if (flash != null)
          HabitFlashBanner(
            text: habitFlashText(
              flash,
              (habit?.id.hashCode ?? 0) + flash.index,
              _flashFacts,
            ),
            onDismissed: () => setState(() {
              _flash = null;
              _flashFacts = '';
            }),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: TextField(
            key: const Key('habit_title'),
            controller: _titleController,
            focusNode: _titleFocus,
            autofocus: isDraft,
            inputFormatters: [LengthLimitingTextInputFormatter(500)],
            textInputAction: TextInputAction.done,
            style: theme.textTheme.headlineSmall,
            decoration: const InputDecoration(
              hintText: 'Name the Habit',
              border: InputBorder.none,
            ),
            onChanged: isDraft ? (v) => _draft.title = v : null,
            onSubmitted: (_) => isDraft ? _submitDraftTitle() : _commitTitle(),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            key: const Key('habit_notes'),
            controller: _notesController,
            focusNode: _notesFocus,
            minLines: 1,
            maxLines: 6,
            decoration: const InputDecoration(
              hintText: 'Notes',
              border: InputBorder.none,
            ),
          ),
        ),
        if (habit != null)
          HabitTodayCard(
            habit: habit,
            today: habitDateFromDayKey(_today)!,
          ),
        if (habit != null) ..._history(habit.id),
        const Divider(),
        _FieldRow(
          rowKey: const Key('habit_row_checkin'),
          label: 'Check-in',
          value: habitCheckInSummary(commitment),
          onTap: () async {
            final next = await showCheckInKindSheet(
              context,
              commitment,
              apply: apply,
            );
            if (next != null) {
              await _setCommitment(habit, next, field: 'Check-in kind');
            }
          },
        ),
        _FieldRow(
          rowKey: const Key('habit_row_repeat'),
          label: 'Repeat',
          value: habitRepeatSummary(commitment),
          onTap: () async {
            final next = await showRepeatSheet(
              context,
              commitment,
              apply: apply,
            );
            if (next != null) {
              await _setCommitment(habit, next, field: 'repeat rule');
            }
          },
        ),
        if (pendingNote != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              pendingNote,
              key: const Key('habit_row_repeat_note'),
              style: theme.textTheme.bodySmall,
            ),
          ),
        _FieldRow(
          rowKey: const Key('habit_row_anchor'),
          label: 'Anchor',
          value: _anchorText(anchor, anchorTarget),
          onTap: () => _editAnchor(habit, anchor, candidates),
        ),
        if (anchorStopped)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${anchorTarget!.title} is paused or archived.',
                    key: const Key('habit_anchor_stopped_note'),
                  ),
                ),
                TextButton(
                  key: const Key('habit_choose_new_anchor'),
                  onPressed: () => _editAnchor(habit, anchor, candidates),
                  child: const Text('Choose a new anchor'),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: ProjectPickerWidget(
            key: const Key('habit_area_picker'),
            tagType: 'area',
            currentTag: area,
            onAssign: (tag) => _setArea(habit, tag),
            onClear: () => _setArea(habit, null),
            onCreateFailed: () => _reportFailedSave('Area'),
          ),
        ),
        _FieldRow(
          rowKey: const Key('habit_row_labels'),
          label: 'Labels',
          value: labels.isEmpty ? 'None' : labels.map((t) => t.name).join(', '),
          onTap: () => _editLabels(habit),
        ),
        _FieldRow(
          rowKey: const Key('habit_row_place'),
          label: 'Place',
          value: placeValue,
          onTap: () => _editPlace(habit),
        ),
        _FieldRow(
          rowKey: const Key('habit_row_energy'),
          label: 'Energy',
          value: energy ?? 'Not set',
          onTap: () => showOutcomeEnergyLevelSheet(
            context,
            current: energy,
            onSet: (v) => _setEnergy(habit, v),
            onClear: () => _setEnergy(habit, null),
          ),
        ),
        _FieldRow(
          rowKey: const Key('habit_row_estimate'),
          label: 'Time estimate',
          value: estimate == null ? 'Not set' : '$estimate min',
          onTap: () => showOutcomeTimeEstimateSheet(
            context,
            null,
            current: estimate,
            showTimeboxedSwitch: false,
            onSaveEstimate: (minutes) => _setEstimate(habit, minutes),
          ),
        ),
        if (!isDraft) ..._actions(context, habit, state),
      ],
    );
  }

  /// The stats block, the five-month strip and the rate tiles.
  List<Widget> _history(String habitId) {
    final progress = ref.watch(habitProgressProvider(habitId));
    if (progress == null) return const [];
    return [
      const SizedBox(height: 8),
      HabitStatsBlock(progress: progress),
      HabitHistoryStrip(habitId: habitId),
      HabitRateTiles(progress: progress),
      const SizedBox(height: 8),
    ];
  }

  String _anchorText(HabitAnchorChoice anchor, Habit? target) {
    switch (anchor.kind) {
      case HabitAnchorKind.none:
        return 'None';
      case HabitAnchorKind.partOfDay:
        return anchor.partOfDay ?? 'None';
      case HabitAnchorKind.clockTime:
        return 'At ${anchor.clockTime}';
      case HabitAnchorKind.afterHabit:
        return 'After ${target?.title ?? 'another Habit'}';
      case HabitAnchorKind.beforeHabit:
        return 'Before ${target?.title ?? 'another Habit'}';
    }
  }

  Future<void> _setCommitment(
    Habit? habit,
    HabitCommitmentDraft next, {
    required String field,
  }) async {
    if (habit == null) {
      setState(() => _draft.commitment = next);
      return;
    }
    await _saveOrReport(
      field,
      () => _habitActions.setCommitment(habit.id, next),
    );
  }

  Future<void> _editAnchor(
    Habit? habit,
    HabitAnchorChoice current,
    List<Habit> candidates,
  ) async {
    final next = await showAnchorSheet(
      context,
      current: current,
      candidates: candidates,
    );
    if (next == null) return;
    if (habit == null) {
      setState(() => _draft.anchor = next);
      return;
    }
    await _saveOrReport(
      'Anchor',
      () => _habitActions.setAnchor(
        habit.id,
        kind: next.kind,
        partOfDay: next.partOfDay,
        clockTime: next.clockTime,
        anchorHabitId: next.anchorHabitId,
      ),
    );
  }

  Future<void> _setArea(Habit? habit, Tag? tag) async {
    if (habit == null) {
      if (!mounted) return;
      setState(() => _draft.area = tag);
      return;
    }
    await _saveOrReport(
      'Area',
      () => _habitActions.setArea(habit.id, tag?.id),
    );
  }

  void _editLabels(Habit? habit) {
    if (habit == null) {
      showLabelEditorSheet(
        context,
        cloudOnly: true,
        watchAssignedTags: (ref) => ref.watch(draftHabitLabelsProvider),
        onAssign: (ref, tag) =>
            ref.read(draftHabitLabelsProvider.notifier).add(tag),
        onRemove: (ref, tag) =>
            ref.read(draftHabitLabelsProvider.notifier).remove(tag),
        onCreateFailed: (ref) => _reportFailedLabels(ref.context),
      );
      return;
    }
    showLabelEditorSheet(
      context,
      cloudOnly: true,
      watchAssignedTags: (ref) => [
        for (final t
            in ref.watch(habitTagsProvider(habit.id)).value ?? const <Tag>[])
          if (habitLabelTagTypes.contains(t.type)) t,
      ],
      onAssign: (ref, tag) => _saveLabelOrReport(
        ref.context,
        () => _habitActions.assignLabel(habit.id, tag.id),
      ),
      onRemove: (ref, tag) => _saveLabelOrReport(
        ref.context,
        () => _habitActions.unassignLabel(habit.id, tag.id),
      ),
      onCreateFailed: (ref) => _reportFailedLabels(ref.context),
    );
  }

  /// Runs one Label write of a saved Habit, chosen in the sheet at
  /// [sheetContext].
  Future<void> _saveLabelOrReport(
    BuildContext sheetContext,
    Future<void> Function() write,
  ) async {
    try {
      await write();
    } catch (e) {
      debugPrint('HabitDetailPane: saving the Labels failed: $e');
      _reportFailedLabels(sheetContext.mounted ? sheetContext : null);
    }
  }

  /// Closes the Label sheet, and a colour picker opened over it, since either
  /// would hide the message, then reports. Nothing is popped once the sheet is
  /// closing, so a second failure cannot pop the pane itself. [sheetContext]
  /// is null once the sheet is gone.
  void _reportFailedLabels(BuildContext? sheetContext) {
    if (sheetContext != null && sheetContext.mounted) {
      final sheet = ModalRoute.of(sheetContext);
      if (sheet != null && sheet.isActive) {
        Navigator.of(sheetContext)
          ..popUntil((route) => route == sheet)
          ..pop();
      }
    }
    _reportFailedSave('Labels');
  }

  /// Opens the picker for the Habit's Place (issue #1075).
  ///
  /// A new Habit holds the choice until it is written: the pin it takes is
  /// written with the Habit, so backing out of the draft leaves no pin row
  /// behind.
  ///
  /// A saved Habit's choice is applied by [applyPlaceChoice], the helper the
  /// Outcome's Place chip uses too: a write that does not land is reported,
  /// and a pin that did not land asks for no location.
  Future<void> _editPlace(Habit? habit) async {
    final canClear = habit == null
        ? (_draft.placeId != null || _draft.pin != null)
        : ref.read(habitPlacesProvider).value?[habit.id] != null;
    // The messenger is taken before the picker opens: after the await the
    // pane may be gone, and the messenger is the part that has to outlive it.
    final messenger = ScaffoldMessenger.of(context);
    final choice = await showPlacePickerSheet(
      context,
      canClear: canClear,
      pinSubtitle: 'For this Habit alone',
      ownerName: 'Habit',
    );
    if (choice == null || !mounted) return;
    final locationSource = ref.read(locationSourceProvider);
    if (habit == null) {
      // A draft writes nothing yet, so its choice always lands: the draft
      // holds it until the Habit is written.
      await applyPlaceChoice(
        context: context,
        messenger: messenger,
        locationSource: locationSource,
        choice: choice,
        setNamedPlace: (placeId) async {
          setState(() {
            _draft.placeId = placeId;
            _draft.pin = null;
          });
          return true;
        },
        setPin: (area, name) async {
          setState(() {
            _draft.pin = (area: area, name: name);
            _draft.placeId = null;
          });
          return true;
        },
        clearPlace: () async {
          setState(() {
            _draft.placeId = null;
            _draft.pin = null;
          });
          return true;
        },
      );
      return;
    }
    await applyPlaceChoice(
      context: context,
      messenger: messenger,
      locationSource: locationSource,
      choice: choice,
      setNamedPlace: (placeId) => _habitActions.setNamedPlace(habit.id, placeId),
      setPin: (area, name) => _habitActions.setPin(habit.id, area, name: name),
      clearPlace: () => _habitActions.clearPlace(habit.id),
    );
  }

  /// What the Place row reads for a new Habit: the chosen Place's name, or
  /// "None".
  String _draftPlaceValue(List<NamedPlaceWithUse> namedPlaces) {
    final pin = _draft.pin;
    if (pin != null) {
      return placeDisplayName(
        (id: '', area: pin.area, name: pin.name, isPin: true),
      );
    }
    final placeId = _draft.placeId;
    if (placeId == null) return 'None';
    for (final place in namedPlaces) {
      if (place.id == placeId) return place.name;
    }
    return 'None';
  }

  Future<void> _setEnergy(Habit? habit, String? level) async {
    if (habit == null) {
      setState(() => _draft.energyLevel = level);
      return;
    }
    await _saveOrReport(
      'energy level',
      () => _habitActions.setEnergy(habit.id, level),
    );
  }

  Future<void> _setEstimate(Habit? habit, int? minutes) async {
    if (habit == null) {
      setState(() => _draft.estimateMinutes = minutes);
      return;
    }
    await _saveOrReport(
      'time estimate',
      () => _habitActions.setEstimate(habit.id, minutes),
    );
  }

  // --- pause / archive --------------------------------------------------------

  List<Widget> _actions(BuildContext context, Habit habit, HabitState state) {
    Future<void> run(
      String action,
      Future<void> Function() write,
      HabitFlash? flash,
      String facts,
    ) async {
      if (_stateWriteRunning) return;
      _stateWriteRunning = true;
      try {
        await write();
      } catch (e) {
        debugPrint('HabitDetailPane: could not $action: $e');
        _reportFailure(failedActionMessage(action));
        return;
      } finally {
        _stateWriteRunning = false;
      }
      if (!mounted) return;
      setState(() {
        _flash = flash;
        _flashFacts = facts;
      });
    }

    return [
      const Divider(),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Wrap(
          spacing: 8,
          children: [
            if (state == HabitState.active)
              OutlinedButton(
                key: const Key('habit_pause'),
                onPressed: () async {
                  // Before the sheet: a choice made in it would otherwise be
                  // written after the write now running.
                  if (_stateWriteRunning) return;
                  final choice = await showPauseSheet(
                    context,
                    today: habitDateFromDayKey(_today)!,
                  );
                  if (choice == null) return;
                  await run(
                    'pause the Habit',
                    () => _habitActions.pause(habit.id, resumesOn: choice.resumesOn),
                    HabitFlash.paused,
                    choice.resumesOn == null
                        ? 'Until you resume it.'
                        : 'Resumes on ${choice.resumesOn}.',
                  );
                },
                child: const Text('Pause'),
              ),
            if (state == HabitState.paused)
              OutlinedButton(
                key: const Key('habit_resume'),
                onPressed: () => run(
                  'resume the Habit',
                  () => _habitActions.resume(habit.id),
                  null,
                  '',
                ),
                child: const Text('Resume'),
              ),
            if (state != HabitState.archived)
              OutlinedButton(
                key: const Key('habit_archive'),
                onPressed: () => run(
                  'archive the Habit',
                  () => _habitActions.archive(habit.id),
                  HabitFlash.archived,
                  'Its Check-ins are kept. Restore it any time.',
                ),
                child: const Text('Archive'),
              ),
            if (state == HabitState.archived)
              OutlinedButton(
                key: const Key('habit_restore'),
                onPressed: () => run(
                  'restore the Habit',
                  () => _habitActions.restore(habit.id),
                  null,
                  '',
                ),
                child: const Text('Restore'),
              ),
          ],
        ),
      ),
    ];
  }
}

class _FieldRow extends StatelessWidget {
  const _FieldRow({
    required this.rowKey,
    required this.label,
    required this.value,
    required this.onTap,
  });

  final Key rowKey;
  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    key: rowKey,
    title: Text(label),
    trailing: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.5,
      ),
      child: Text(
        value,
        style: Theme.of(context).textTheme.bodyMedium,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.end,
      ),
    ),
    onTap: onTap,
  );
}

/// The detail as its own route on a phone.
class HabitDetailScreen extends StatelessWidget {
  const HabitDetailScreen({
    super.key,
    required this.habitId,
    this.justCreated = false,
  });

  final String? habitId;
  final bool justCreated;

  @override
  Widget build(BuildContext context) =>
      HabitDetailPane(habitId: habitId, showNewBanner: justCreated);
}
