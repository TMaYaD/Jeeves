/// S13 of the guided clarify flow: who it is waiting on, and when to follow up.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/gtd_database.dart' show Tag;
import '../../providers/database_provider.dart';
import '../../providers/tags_provider.dart';
import '../date_and_time_pickers.dart';
import '../person_tag_picker.dart';
import 'guided_clarify.dart' show GuidedChoiceRow;
import 'guided_clarify_dates.dart';
import 'guided_clarify_flow.dart';

/// "Who?": the people it waits on, several allowed.
///
/// Starts from the people the Capture was tagged with, read from storage as
/// the Waiting For picker does — a removed Person's hint is gone, so nobody
/// the app has forgotten is preselected (#1184). The hints are offered once.
///
/// Keeps the choice to People who still exist: a Person can go while the
/// question is open — sync deletes them, merges them away or folds them as a
/// duplicate — and filing then refuses a choice nobody can untick here,
/// because the picker no longer lists them.
class GuidedPeopleQuestion extends ConsumerStatefulWidget {
  const GuidedPeopleQuestion({
    super.key,
    required this.captureId,
    required this.answers,
    required this.onContinue,
    this.onDraftChanged,
  });

  final String captureId;
  final GuidedClarifyAnswers answers;
  final ValueChanged<GuidedClarifyAnswers> onContinue;

  /// Called with every change to the selection, so Back and Skip keep it.
  final ValueChanged<GuidedClarifyAnswers>? onDraftChanged;

  @override
  ConsumerState<GuidedPeopleQuestion> createState() =>
      _GuidedPeopleQuestionState();
}

class _GuidedPeopleQuestionState extends ConsumerState<GuidedPeopleQuestion> {
  late List<String> _selected = [...widget.answers.personTagIds];
  // The parent's flag lags one frame behind a pick; this one does not.
  late bool _seeded = widget.answers.peopleSeeded;
  List<Tag> _hintedPeople = const [];
  bool _adding = false;
  // Bumped with every check, so a read a later check has superseded cannot
  // drop a Person chosen since.
  int _existenceCheck = 0;
  // Set when the user answers: no check started after that may edit the
  // question, whose answer the parent already holds.
  bool _answered = false;

  @override
  void initState() {
    super.initState();
    _loadHints();
    _checkExistingPeople();
    // Every change to the Person rows moves this list — a deletion, a merge
    // or a fold — so it is the signal to look again. What the list holds says
    // nothing about the choice: a removed Person leaves it and keeps their
    // row, so the rows are read by id rather than read off the list.
    ref.listenManual(personTagsProvider, (_, _) => _checkExistingPeople());
  }

  /// Drops a chosen Person whose row is gone: when the question opens on a
  /// draft that names one, and when one goes while it is showing.
  ///
  /// Filing refuses an id that is no longer a Person's row, and a Person who
  /// is gone is no longer listed, so a choice holding one can neither be
  /// filed nor unticked here.
  ///
  /// Nothing starts once the user has answered: the question is on its way
  /// out, and its answer is already the parent's.
  Future<void> _checkExistingPeople() async {
    if (_answered) return;
    final check = ++_existenceCheck;
    final checked = _selected.toSet();
    if (checked.isEmpty) return;
    final List<Tag> rows;
    try {
      rows = await ref.read(databaseProvider).tagDao.getTagsByIds(checked);
    } catch (_) {
      // A read that fails leaves the choice alone: filing still refuses a
      // Person who is gone, and Back offers this question again.
      return;
    }
    if (!mounted || check != _existenceCheck) return;
    final existing = {
      for (final tag in rows)
        if (tag.type == 'person') tag.id,
    };
    // Ids picked since the read started are not judged by it.
    final kept = [
      for (final id in _selected)
        if (!checked.contains(id) || existing.contains(id)) id,
    ];
    if (kept.length == _selected.length) return;
    setState(() => _selected = kept);
    // Back and Skip keep the draft, so a dropped id must not come back with
    // it and fail the filing again. The flag goes with this question's own
    // copy: a parent copy one frame old would re-tick the hints on the way
    // back, over a Person the user unticked.
    widget.onDraftChanged?.call(
      widget.answers.copyWith(personTagIds: kept, peopleSeeded: _seeded),
    );
  }

  Future<void> _loadHints() async {
    final List<Tag> hints;
    try {
      hints = await ref
          .read(databaseProvider)
          .captureDao
          .tagHintsForCapture(widget.captureId);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final people = [
      for (final tag in hints)
        if (tag.type == 'person') tag,
    ];
    setState(() {
      _hintedPeople = people;
      if (!_seeded) {
        _selected = [
          ..._selected,
          for (final tag in people)
            if (!_selected.contains(tag.id)) tag.id,
        ];
      }
    });
    // The hinted ids joined the choice, so they are checked with it.
    _checkExistingPeople();
  }

  void _setSelected(List<String> ids) {
    _selected = ids;
    _seeded = true;
    _checkExistingPeople();
    widget.onDraftChanged?.call(
      widget.answers.copyWith(personTagIds: _selected, peopleSeeded: true),
    );
  }

  /// Hands the answer on, and stops any check from editing the question
  /// being left — one still in flight, or one that starts before the next
  /// frame has replaced the question.
  ///
  /// A read that lands after Continue belongs to a question the user has
  /// already answered: dropping a Person from it would empty the choice the
  /// draft carries into filing, and route the Outcome to Waiting For on
  /// nobody. Filing refuses a Person who is gone, and Back offers this
  /// question again with the choice still on show.
  void _continue() {
    _answered = true;
    _existenceCheck++;
    widget.onContinue(
      widget.answers.copyWith(
        personTagIds: _selected,
        peopleSeeded: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Who?', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        PersonSelectionBody(
          selected: _selected.toSet(),
          assignedPersonTags: _hintedPeople,
          searchHint: 'Search or add a person',
          onAddingChanged: (adding) => setState(() => _adding = adding),
          onChanged: (next) => setState(() {
            // Keep the order picked; new ids go last.
            _setSelected([
              for (final id in _selected)
                if (next.contains(id)) id,
              for (final id in next)
                if (!_selected.contains(id)) id,
            ]);
          }),
          // A created Person joins the live selection, not a stale copy.
          onPersonAdded: (id) => setState(() {
            if (!_selected.contains(id)) _setSelected([..._selected, id]);
          }),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          key: const Key('guided_continue'),
          icon: const Icon(Icons.arrow_forward),
          onPressed: _selected.isEmpty || _adding ? null : _continue,
          label: const Text('Continue'),
        ),
      ],
    );
  }
}

/// "When do you want to follow up?"
class GuidedFollowUpQuestion extends StatelessWidget {
  const GuidedFollowUpQuestion({
    super.key,
    required this.quote,
    required this.now,
    required this.planningDay,
    required this.onAnswer,
  });

  final String quote;

  /// Reads the clock when the date picker opens, so the bounds are counted
  /// from the day the picker opens on and not from the day the screen was
  /// built.
  final DateTime Function() now;

  final DateTime planningDay;

  /// A date, or null for "Don't remind me".
  final ValueChanged<DateTime?> onAnswer;

  Future<void> _pickDate(BuildContext context) async {
    final now = this.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await pickFutureDay(
      context,
      now: now,
      // Tomorrow is the day a follow-up answers; today stays selectable.
      initialDay: DateTime(today.year, today.month, today.day + 1),
    );
    if (picked != null) onAnswer(picked);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final loc = MaterialLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'When do you want to follow up?',
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text(
          '“$quote” comes back to you then.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        for (final option in followUpOptions(planningDay))
          GuidedChoiceRow(
            key: Key('guided_follow_up_${option.label}'),
            icon: Icons.notifications_none,
            label: option.label,
            subtitle: loc.formatMediumDate(option.date),
            onTap: () => onAnswer(option.date),
          ),
        GuidedChoiceRow(
          key: const Key('guided_follow_up_pick'),
          icon: Icons.calendar_today_outlined,
          label: 'Pick a date',
          onTap: () => _pickDate(context),
        ),
        GuidedChoiceRow(
          key: const Key('guided_follow_up_none'),
          icon: Icons.notifications_off_outlined,
          label: "Don't remind me",
          onTap: () => onAnswer(null),
        ),
      ],
    );
  }
}
