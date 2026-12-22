/// S5–S9 of the guided clarify flow: when, where and how long it takes, for
/// something the user does themself.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/place_choice.dart';
import '../../models/time_choice.dart';
import '../../providers/location_source_provider.dart';
import '../../providers/places_provider.dart';
import '../../providers/time_window_provider.dart';
import '../../providers/location_permission_flow.dart';
import '../clarify_shared_widgets.dart';
import '../date_and_time_pickers.dart';
import '../place_picker_sheet.dart';
import '../time_context_sheet.dart';
import 'guided_clarify.dart' show GuidedChoiceRow;
import 'guided_clarify_dates.dart';
import 'guided_clarify_flow.dart';

Widget _heading(
  BuildContext context,
  String text, {
  String? sub,
  String? quote,
}) {
  final theme = Theme.of(context);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(text, style: theme.textTheme.titleLarge),
      if (quote != null) ...[
        const SizedBox(height: 8),
        Text('“$quote”', key: const Key('guided_quote')),
      ],
      if (sub != null) ...[
        const SizedBox(height: 4),
        Text(sub, style: theme.textTheme.bodySmall),
      ],
      const SizedBox(height: 16),
    ],
  );
}

String _shortDate(BuildContext context, DateTime date) =>
    MaterialLocalizations.of(context).formatMediumDate(date);

/// S5: "Can it be done right now?"
class GuidedRightNowQuestion extends StatelessWidget {
  const GuidedRightNowQuestion({
    super.key,
    required this.quote,
    required this.onAnswer,
  });

  final String quote;
  final ValueChanged<GuidedWhen> onAnswer;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(context, 'Can it be done right now?', quote: quote),
        GuidedChoiceRow(
          key: const Key('guided_when_now'),
          icon: Icons.bolt_outlined,
          label: 'Yes',
          highlighted: true,
          onTap: () => onAnswer(GuidedWhen.now),
        ),
        GuidedChoiceRow(
          key: const Key('guided_when_later'),
          icon: Icons.schedule,
          label: "Yes, but I'll do it later",
          onTap: () => onAnswer(GuidedWhen.later),
        ),
        GuidedChoiceRow(
          key: const Key('guided_when_time'),
          icon: Icons.hourglass_empty,
          label: 'It has to wait for a certain time',
          onTap: () => onAnswer(GuidedWhen.certainTime),
        ),
        GuidedChoiceRow(
          key: const Key('guided_when_place'),
          icon: Icons.place_outlined,
          label: 'It has to happen somewhere else',
          onTap: () => onAnswer(GuidedWhen.elsewhere),
        ),
      ],
    );
  }
}

/// S6: "Until when?"
class GuidedDeferQuestion extends StatelessWidget {
  const GuidedDeferQuestion({
    super.key,
    required this.now,
    required this.planningDay,
    required this.onDate,
    required this.onSomeday,
  });

  /// Reads the clock when the date picker opens, so the bounds are counted
  /// from the day the picker opens on and not from the day the screen was
  /// built.
  final DateTime Function() now;

  final DateTime planningDay;
  final ValueChanged<DateTime> onDate;
  final VoidCallback onSomeday;

  // SCAFFOLD(#1384): no "Later today" row on S6. Remove when #1384 lands.

  Future<void> _pickDate(BuildContext context) async {
    final now = this.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await pickFutureDay(
      context,
      now: now,
      // Tomorrow is the day a defer answers; today stays selectable.
      initialDay: DateTime(today.year, today.month, today.day + 1),
    );
    if (picked != null) onDate(picked);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          context,
          'Until when?',
          sub: 'It stays out of the way until then.',
        ),
        for (final option in deferOptions(planningDay))
          GuidedChoiceRow(
            key: Key('guided_defer_${option.label}'),
            icon: _deferIcon(option.label),
            label: option.label,
            subtitle: _shortDate(context, option.date),
            onTap: () => onDate(option.date),
          ),
        GuidedChoiceRow(
          key: const Key('guided_defer_pick'),
          icon: Icons.calendar_today_outlined,
          label: 'Pick a date',
          onTap: () => _pickDate(context),
        ),
        GuidedChoiceRow(
          key: const Key('guided_defer_someday'),
          icon: Icons.star_outline,
          iconColor: Colors.purple,
          label: 'Someday',
          onTap: onSomeday,
        ),
      ],
    );
  }
}

/// S7: "When can it be done?"
class GuidedTimeQuestion extends ConsumerWidget {
  const GuidedTimeQuestion({
    super.key,
    required this.answers,
    required this.onPicked,
    required this.onAlsoNeedsPlaceChanged,
  });

  final GuidedClarifyAnswers answers;
  final ValueChanged<ActionTimeDraft> onPicked;
  final ValueChanged<bool> onAlsoNeedsPlaceChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final windows = ref.watch(timeWindowsProvider).asData?.value ?? const [];
    final time = answers.time;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(context, 'When can it be done?'),
        for (final window in windows)
          GuidedChoiceRow(
            key: Key('guided_window_${window.id}'),
            icon: Icons.access_time,
            label: window.name,
            highlighted: time is TimeWindowDraft && time.windowId == window.id,
            onTap: () => onPicked(TimeWindowDraft(window.id)),
          ),
        GuidedChoiceRow(
          key: const Key('guided_time_other'),
          icon: Icons.calendar_today_outlined,
          label: 'From a date, or other hours',
          onTap: () async {
            final choice = await showTimeContextSheet(
              context,
              current: time is OneTimeDraft ? time.value : null,
              offerClear: false,
            );
            if (choice is ActionTimeDraft) onPicked(choice);
          },
        ),
        if (!answers.placeAnswered)
          _AlsoNeedsLink(
            key: const Key('guided_also_needs_place'),
            label: 'It also needs a place',
            checked: answers.alsoNeedsPlace,
            onChanged: onAlsoNeedsPlaceChanged,
          ),
      ],
    );
  }
}

/// S8: "Where does it have to happen?"
class GuidedPlaceQuestion extends ConsumerWidget {
  const GuidedPlaceQuestion({
    super.key,
    required this.answers,
    required this.onPicked,
    required this.onAlsoNeedsTimeChanged,
  });

  final GuidedClarifyAnswers answers;
  final ValueChanged<ActionPlaceDraft> onPicked;
  final ValueChanged<bool> onAlsoNeedsTimeChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final places =
        ref.watch(namedPlacesWithUseCountProvider).asData?.value ?? const [];
    final place = answers.place;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(context, 'Where does it have to happen?'),
        for (final named in places)
          GuidedChoiceRow(
            key: Key('guided_place_${named.id}'),
            icon: Icons.place_outlined,
            label: named.name,
            highlighted: place is NamedPlaceDraft && place.placeId == named.id,
            onTap: () => onPicked(NamedPlaceDraft(named.id, named.name)),
          ),
        GuidedChoiceRow(
          key: const Key('guided_place_new'),
          icon: Icons.add_location_alt_outlined,
          label: 'Somewhere new',
          onTap: () async {
            final choice = await showPlacePickerSheet(context, canClear: false);
            if (!context.mounted) return;
            switch (choice) {
              case NamedPlaceDraft():
                onPicked(choice);
              case PinDraft():
                onPicked(choice);
                // A pin is a Place, so it may need the location.
                await askForLocationAfterFirstSave(
                  context,
                  ref.read(locationSourceProvider),
                );
              case _:
                break;
            }
          },
        ),
        if (!answers.timeAnswered)
          _AlsoNeedsLink(
            key: const Key('guided_also_needs_time'),
            label: 'It also needs a time',
            checked: answers.alsoNeedsTime,
            onChanged: onAlsoNeedsTimeChanged,
          ),
      ],
    );
  }
}

class _AlsoNeedsLink extends StatelessWidget {
  const _AlsoNeedsLink({
    super.key,
    required this.label,
    required this.checked,
    required this.onChanged,
  });

  final String label;
  final bool checked;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => onChanged(!checked),
        icon: Icon(checked ? Icons.check_box : Icons.check_box_outline_blank),
        label: Text(label),
      ),
    );
  }
}

IconData _deferIcon(String label) => switch (label) {
  'Tomorrow' => Icons.wb_sunny_outlined,
  'This weekend' => Icons.weekend_outlined,
  _ => Icons.calendar_month_outlined,
};

/// S9: "How long will this take, and how much energy will it need?"
class GuidedEstimatesQuestion extends StatefulWidget {
  const GuidedEstimatesQuestion({
    super.key,
    required this.quote,
    required this.answers,
    required this.onContinue,
    this.onDraftChanged,
  });

  final String quote;
  final GuidedClarifyAnswers answers;
  final ValueChanged<GuidedClarifyAnswers> onContinue;

  /// Called with every selection, so Back and Skip keep it.
  final ValueChanged<GuidedClarifyAnswers>? onDraftChanged;

  @override
  State<GuidedEstimatesQuestion> createState() =>
      _GuidedEstimatesQuestionState();
}

class _GuidedEstimatesQuestionState extends State<GuidedEstimatesQuestion> {
  late int? _minutes = widget.answers.estimateMinutes;
  late String? _energy = widget.answers.energyLevel;

  void _publishDraft() => widget.onDraftChanged?.call(
    widget.answers.copyWith(estimateMinutes: _minutes, energyLevel: _energy),
  );

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          context,
          'How long will this take, and how much energy will it need?',
          quote: widget.quote,
        ),
        const ClarifyFieldLabel('TIME IT WILL TAKE'),
        const SizedBox(height: 8),
        ClarifyEstimatePicker(
          key: const Key('guided_estimate_picker'),
          selectedMinutes: _minutes,
          onSelect: (minutes) {
            setState(() => _minutes = minutes);
            _publishDraft();
          },
        ),
        const SizedBox(height: 16),
        const ClarifyFieldLabel('ENERGY IT NEEDS'),
        const SizedBox(height: 8),
        ClarifyEnergyPicker(
          key: const Key('guided_energy_picker'),
          selected: _energy,
          onSelect: (level) {
            setState(() => _energy = level);
            _publishDraft();
          },
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          key: const Key('guided_continue'),
          icon: const Icon(Icons.arrow_forward),
          onPressed: () => widget.onContinue(
            widget.answers.copyWith(
              estimateMinutes: _minutes,
              energyLevel: _energy,
            ),
          ),
          label: const Text('Continue'),
        ),
      ],
    );
  }
}
