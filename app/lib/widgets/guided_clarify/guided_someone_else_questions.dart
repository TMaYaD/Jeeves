/// S13 of the guided clarify flow: who it is waiting on, and when to follow up.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/gtd_database.dart' show Tag;
import '../../providers/database_provider.dart';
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

  @override
  void initState() {
    super.initState();
    _loadHints();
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
  }

  void _setSelected(List<String> ids) {
    _selected = ids;
    _seeded = true;
    widget.onDraftChanged?.call(
      widget.answers.copyWith(personTagIds: _selected, peopleSeeded: true),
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
          onPressed: _selected.isEmpty || _adding
              ? null
              : () => widget.onContinue(
                  widget.answers.copyWith(
                    personTagIds: _selected,
                    peopleSeeded: true,
                  ),
                ),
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
