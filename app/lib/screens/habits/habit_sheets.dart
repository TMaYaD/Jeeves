/// The Habit field sheets: Check-in kind, Repeat, Anchor and Pause. Each edits
/// a local copy; Done returns the choice, Cancel and dismissing return null,
/// and nothing is written here.
library;

import 'package:flutter/material.dart';

import '../../database/daos/habit_dao.dart';
import '../../database/gtd_database.dart' show Habit;
import '../../models/habit_commitment.dart';
import 'habit_copy.dart';

/// The [HabitCommitmentDraft] that says what [commitment] says.
HabitCommitmentDraft habitDraftOf(HabitCommitment commitment) =>
    HabitCommitmentDraft(
      repeatKind: commitment.repeatKind,
      chosenWeekdays: commitment.chosenWeekdays,
      timesPerPeriod: commitment.timesPerPeriod,
      intervalDays: commitment.intervalDays,
      preferredDays: commitment.preferredDays,
      unitLabel: commitment.unitLabel,
      dailyTargetAmount: commitment.dailyTargetAmount,
      startsOn: commitment.startsOn,
    );

/// A short description of a commitment's repeat rule.
String habitRepeatSummary(HabitCommitmentDraft c) {
  switch (c.repeatKind) {
    case HabitRepeatKind.everyDay:
      return 'Every day';
    case HabitRepeatKind.chosenWeekdays:
      return (c.chosenWeekdays ?? const []).map(_weekdayName).join(', ');
    case HabitRepeatKind.timesPerWeek:
      return '${c.timesPerPeriod} times a week${_startSuffix(c)}';
    case HabitRepeatKind.timesPerMonth:
      return '${c.timesPerPeriod} times a month${_startSuffix(c)}';
    case HabitRepeatKind.everyNDays:
      return 'Every ${c.intervalDays} days${_startSuffix(c)}';
  }
}

/// What a start date adds to a rule's summary: the day it counts from, the
/// days its week runs, or the day of the month its months begin on.
String _startSuffix(HabitCommitmentDraft c) {
  final startsOn = c.startsOn;
  if (startsOn == null) return '';
  final day = habitDateFromDayKey(startsOn);
  if (day == null) return '';
  switch (c.repeatKind) {
    case HabitRepeatKind.everyNDays:
      return ', from ${habitTodayDateText(day)}';
    case HabitRepeatKind.timesPerWeek:
      // The week runs from the start date's weekday to the day before it.
      final last = day.weekday == DateTime.monday
          ? DateTime.sunday
          : day.weekday - 1;
      return ', ${_weekdayName(day.weekday)} to ${_weekdayName(last)}';
    case HabitRepeatKind.timesPerMonth:
      return ', from the ${_ordinal(day.day)}';
    case HabitRepeatKind.everyDay:
    case HabitRepeatKind.chosenWeekdays:
      return '';
  }
}

/// "1st", "2nd", "3rd", "4th".
String _ordinal(int n) {
  if (n >= 11 && n <= 13) return '${n}th';
  switch (n % 10) {
    case 1:
      return '${n}st';
    case 2:
      return '${n}nd';
    case 3:
      return '${n}rd';
    default:
      return '${n}th';
  }
}

/// A short description of a commitment's Check-in kind.
String habitCheckInSummary(HabitCommitmentDraft c) =>
    c.dailyTargetAmount == null
    ? 'Done or not'
    : '${_amount(c.dailyTargetAmount!)} ${c.unitLabel}';

String _amount(double value) =>
    value == value.roundToDouble() ? value.round().toString() : '$value';

/// What the sheets say about when the rule being edited applies.
///
/// [today] is the day the note is read on. [hasRule] says whether the
/// Habit has a rule: without one there are no earlier days to keep.
/// [ruleInForce] says whether a rule governs today: then that rule keeps
/// governing until the rule being edited begins; when none does, nothing
/// is due before that day.
class HabitApplyScope {
  const HabitApplyScope({
    required this.today,
    required this.hasRule,
    required this.ruleInForce,
  });

  final DateTime today;
  final bool hasRule;
  final bool ruleInForce;

  /// The note for a rule of [kind] that counts from [startsOn].
  ///
  /// Null when there is nothing to say: a Habit without a rule has no
  /// earlier days to keep. A rule that waits for its start date says so
  /// instead of the period it applies from.
  String? note(HabitRepeatKind kind, String? startsOn) {
    final waiting = habitPendingStartNote(
      startsOn: startsOn,
      today: today,
      ruleInForce: ruleInForce,
    );
    if (waiting != null) return waiting;
    if (!hasRule) return null;
    final period = switch (kind) {
      HabitRepeatKind.timesPerWeek => 'this week',
      HabitRepeatKind.timesPerMonth => 'this month',
      _ => 'today',
    };
    return 'Applies from $period; earlier days keep their commitment.';
  }
}

/// The note that says a rule waits for its start date.
///
/// Null when the rule does not wait: it begins today or earlier.
///
/// A rule governs today: it keeps governing until the waiting rule
/// begins. No rule governs today: nothing is due until the waiting rule
/// begins, and there is no current rule to stay.
String? habitPendingStartNote({
  required String? startsOn,
  required DateTime today,
  required bool ruleInForce,
}) {
  if (startsOn == null) return null;
  final start = habitDateFromDayKey(startsOn);
  if (start == null || !start.isAfter(today)) return null;
  if (ruleInForce) {
    return 'Applies from ${habitTodayDateText(start)}; until then the '
        'current rule stays.';
  }
  return 'Nothing is due before ${habitTodayDateText(start)}.';
}

const _weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
String _weekdayName(int isoDay) => _weekdayNames[isoDay - 1];

Future<T?> _showSheet<T>(BuildContext context, WidgetBuilder builder) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          24 + MediaQuery.viewInsetsOf(ctx).bottom,
        ),
        child: SingleChildScrollView(child: builder(ctx)),
      ),
    );

class _DoneRow extends StatelessWidget {
  const _DoneRow({required this.onDone});
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.end,
    children: [
      TextButton(
        key: const Key('habit_sheet_cancel'),
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const Key('habit_sheet_done'),
        onPressed: onDone,
        child: const Text('Done'),
      ),
    ],
  );
}

class _AppliesNote extends StatelessWidget {
  const _AppliesNote(this.text, {this.noteKey});
  final String? text;
  final Key? noteKey;

  @override
  Widget build(BuildContext context) => text == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            text!,
            key: noteKey,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        );
}

// --- Check-in kind ----------------------------------------------------------

/// Opens the Check-in kind sheet. Returns [current] with its target changed.
Future<HabitCommitmentDraft?> showCheckInKindSheet(
  BuildContext context,
  HabitCommitmentDraft current, {
  HabitApplyScope? apply,
}) => _showSheet(
  context,
  (_) => _CheckInKindSheet(current: current, apply: apply),
);

class _CheckInKindSheet extends StatefulWidget {
  const _CheckInKindSheet({required this.current, this.apply});
  final HabitCommitmentDraft current;
  final HabitApplyScope? apply;

  @override
  State<_CheckInKindSheet> createState() => _CheckInKindSheetState();
}

class _CheckInKindSheetState extends State<_CheckInKindSheet> {
  late bool _measurable = widget.current.dailyTargetAmount != null;
  late final _unit = TextEditingController(text: widget.current.unitLabel);
  late final _target = TextEditingController(
    text: widget.current.dailyTargetAmount == null
        ? ''
        : _amount(widget.current.dailyTargetAmount!),
  );

  @override
  void dispose() {
    _unit.dispose();
    _target.dispose();
    super.dispose();
  }

  double? get _targetValue => double.tryParse(_target.text.trim());

  bool get _valid =>
      !_measurable || (_unit.text.trim().isNotEmpty &&
          _targetValue != null &&
          _targetValue!.isFinite &&
          _targetValue! > 0);

  void _done() {
    final c = widget.current;
    Navigator.of(context).pop(
      HabitCommitmentDraft(
        repeatKind: c.repeatKind,
        chosenWeekdays: c.chosenWeekdays,
        timesPerPeriod: c.timesPerPeriod,
        intervalDays: c.intervalDays,
        preferredDays: c.preferredDays,
        unitLabel: _measurable ? _unit.text.trim() : null,
        dailyTargetAmount: _measurable ? _targetValue : null,
        startsOn: c.startsOn,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Check-in', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(
              value: false,
              label: Text('Done or not', key: Key('checkin_kind_binary')),
            ),
            ButtonSegment(
              value: true,
              label: Text('Measured', key: Key('checkin_kind_measurable')),
            ),
          ],
          selected: {_measurable},
          onSelectionChanged: (s) => setState(() => _measurable = s.first),
        ),
        if (_measurable) ...[
          const SizedBox(height: 12),
          TextField(
            key: const Key('checkin_unit'),
            controller: _unit,
            decoration: const InputDecoration(
              labelText: 'Unit (pages, glasses)',
            ),
            onChanged: (_) => setState(() {}),
          ),
          TextField(
            key: const Key('checkin_target'),
            controller: _target,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Target'),
            onChanged: (_) => setState(() {}),
          ),
        ],
        const SizedBox(height: 12),
        _AppliesNote(
          widget.apply?.note(
            widget.current.repeatKind,
            widget.current.startsOn,
          ),
          noteKey: const Key('habit_sheet_checkin_note'),
        ),
        _DoneRow(onDone: _valid ? _done : null),
      ],
    );
  }
}

// --- Repeat -----------------------------------------------------------------

/// Opens the Repeat sheet. Returns [current] with its repeat rule changed.
Future<HabitCommitmentDraft?> showRepeatSheet(
  BuildContext context,
  HabitCommitmentDraft current, {
  required HabitApplyScope apply,
}) => _showSheet(
  context,
  (_) => _RepeatSheet(current: current, apply: apply),
);

const _repeatLabels = {
  HabitRepeatKind.everyDay: 'Every day',
  HabitRepeatKind.chosenWeekdays: 'Chosen weekdays',
  HabitRepeatKind.timesPerWeek: 'Times a week',
  HabitRepeatKind.timesPerMonth: 'Times a month',
  HabitRepeatKind.everyNDays: 'Every N days',
};

class _RepeatSheet extends StatefulWidget {
  const _RepeatSheet({required this.current, required this.apply});
  final HabitCommitmentDraft current;
  final HabitApplyScope apply;

  @override
  State<_RepeatSheet> createState() => _RepeatSheetState();
}

class _RepeatSheetState extends State<_RepeatSheet> {
  late HabitRepeatKind _kind = widget.current.repeatKind;
  late final Set<int> _weekdays = {...?widget.current.chosenWeekdays};
  late final Set<int> _preferredWeekdays = {
    if (widget.current.repeatKind == HabitRepeatKind.timesPerWeek)
      ...?widget.current.preferredDays,
  };
  late final _count = TextEditingController(
    text: (widget.current.timesPerPeriod ?? widget.current.intervalDays ?? '')
        .toString(),
  );
  late final _dates = TextEditingController(
    text: widget.current.repeatKind == HabitRepeatKind.timesPerMonth
        ? (widget.current.preferredDays ?? const []).join(', ')
        : '',
  );
  late String? _startsOn = widget.current.startsOn;

  @override
  void dispose() {
    _count.dispose();
    _dates.dispose();
    super.dispose();
  }

  bool get _needsCount =>
      _kind == HabitRepeatKind.timesPerWeek ||
      _kind == HabitRepeatKind.timesPerMonth ||
      _kind == HabitRepeatKind.everyNDays;

  /// Whether the rule can carry a start date: the kinds whose due days or
  /// periods a chosen day can move.
  bool get _canCarryStartDate =>
      _kind == HabitRepeatKind.everyNDays ||
      _kind == HabitRepeatKind.timesPerWeek ||
      _kind == HabitRepeatKind.timesPerMonth;

  /// What the tile says: the day the rule counts from, or what it counts
  /// from when no day was chosen.
  String get _startsOnText {
    final startsOn = _startsOn;
    if (startsOn == null) {
      return switch (_kind) {
        HabitRepeatKind.everyNDays => 'Today',
        HabitRepeatKind.timesPerWeek => 'Weeks run Monday to Sunday',
        HabitRepeatKind.timesPerMonth => 'Months run from the 1st',
        HabitRepeatKind.everyDay => '',
        HabitRepeatKind.chosenWeekdays => '',
      };
    }
    final day = habitDateFromDayKey(startsOn);
    return day == null ? '' : habitTodayDateText(day);
  }

  /// Picks the day the rule counts from.
  ///
  /// The picker offers today and the five years after it. A start date from
  /// before today is kept as it is: it came from an earlier change, and the
  /// rule still counts from it.
  Future<void> _pickStartDate() async {
    final today = widget.apply.today;
    final first = DateTime(today.year, today.month, today.day);
    final last = DateTime(today.year + 5, today.month, today.day);
    final chosen = _startsOn == null ? null : habitDateFromDayKey(_startsOn!);
    final initial = chosen == null
        ? first
        : chosen.isBefore(first)
            ? first
            : (chosen.isAfter(last) ? last : chosen);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (picked != null) setState(() => _startsOn = habitDayKey(picked));
  }

  int? get _countValue => int.tryParse(_count.text.trim());

  /// The preferred dates of a monthly Habit: null when the field is invalid.
  List<int>? get _parsedDates {
    final text = _dates.text.trim();
    if (text.isEmpty) return const [];
    final parts = text.split(RegExp(r'\s*,\s*'));
    final dates = <int>[];
    for (final part in parts) {
      final d = int.tryParse(part);
      if (d == null || d < 1 || d > 31) return null;
      dates.add(d);
    }
    return dates;
  }

  bool get _valid {
    if (_kind == HabitRepeatKind.chosenWeekdays && _weekdays.isEmpty) {
      return false;
    }
    if (_needsCount && (_countValue ?? 0) < 1) return false;
    if (_kind == HabitRepeatKind.timesPerMonth && _parsedDates == null) {
      return false;
    }
    return true;
  }

  void _done() {
    final c = widget.current;
    List<int>? sorted(Iterable<int> days) =>
        days.isEmpty ? null : (days.toList()..sort());
    Navigator.of(context).pop(
      HabitCommitmentDraft(
        repeatKind: _kind,
        chosenWeekdays: _kind == HabitRepeatKind.chosenWeekdays
            ? sorted(_weekdays)
            : null,
        timesPerPeriod:
            _kind == HabitRepeatKind.timesPerWeek ||
                _kind == HabitRepeatKind.timesPerMonth
            ? _countValue
            : null,
        intervalDays: _kind == HabitRepeatKind.everyNDays ? _countValue : null,
        preferredDays: switch (_kind) {
          HabitRepeatKind.timesPerWeek => sorted(_preferredWeekdays),
          HabitRepeatKind.timesPerMonth => sorted(_parsedDates ?? const []),
          _ => null,
        },
        unitLabel: c.unitLabel,
        dailyTargetAmount: c.dailyTargetAmount,
        startsOn: _canCarryStartDate ? _startsOn : null,
      ),
    );
  }

  Widget _weekdayChips(Set<int> selected) => Wrap(
    spacing: 6,
    children: [
      for (var day = 1; day <= 7; day++)
        FilterChip(
          key: Key('weekday_$day'),
          label: Text(_weekdayName(day)),
          selected: selected.contains(day),
          onSelected: (on) =>
              setState(() => on ? selected.add(day) : selected.remove(day)),
        ),
    ],
  );

  /// The note that says when the rule being edited applies.
  ///
  /// It follows the draft: a day the user picks, clears or a rule they
  /// choose is named in it at once, not after Done.
  String? get _note => widget.apply.note(
    _kind,
    _canCarryStartDate ? _startsOn : null,
  );

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Repeat', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        Wrap(
          spacing: 6,
          children: [
            for (final kind in HabitRepeatKind.values)
              ChoiceChip(
                key: Key('repeat_${kind.storedValue}'),
                label: Text(_repeatLabels[kind]!),
                selected: _kind == kind,
                onSelected: (_) => setState(() => _kind = kind),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (_kind == HabitRepeatKind.chosenWeekdays) _weekdayChips(_weekdays),
        if (_needsCount)
          TextField(
            key: const Key('repeat_count'),
            controller: _count,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: _kind == HabitRepeatKind.everyNDays
                  ? 'Every how many days'
                  : 'How many times',
            ),
            onChanged: (_) => setState(() {}),
          ),
        if (_kind == HabitRepeatKind.timesPerWeek) ...[
          const SizedBox(height: 8),
          const Text('Preferred days (a hint)'),
          _weekdayChips(_preferredWeekdays),
        ],
        if (_kind == HabitRepeatKind.timesPerMonth)
          TextField(
            key: const Key('repeat_dates'),
            controller: _dates,
            decoration: const InputDecoration(
              labelText: 'Preferred dates, 1 to 31 (a hint)',
            ),
            onChanged: (_) => setState(() {}),
          ),
        if (_canCarryStartDate)
          ListTile(
            key: const Key('repeat_starts_on'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Starts on'),
            subtitle: Text(_startsOnText),
            trailing: _startsOn == null
                ? null
                : IconButton(
                    key: const Key('repeat_starts_on_clear'),
                    icon: const Icon(Icons.clear),
                    onPressed: () => setState(() => _startsOn = null),
                  ),
            onTap: _pickStartDate,
          ),
        const SizedBox(height: 12),
        _AppliesNote(_note, noteKey: const Key('habit_sheet_applies_note')),
        _DoneRow(onDone: _valid ? _done : null),
      ],
    );
  }
}

// --- Anchor -----------------------------------------------------------------

/// What the Anchor sheet returns.
class HabitAnchorChoice {
  const HabitAnchorChoice(
    this.kind, {
    this.partOfDay,
    this.clockTime,
    this.anchorHabitId,
  });
  final HabitAnchorKind kind;
  final String? partOfDay;
  final String? clockTime;
  final String? anchorHabitId;
}

/// Opens the Anchor sheet. [candidates] are the Habits that may be followed or
/// preceded without a loop.
Future<HabitAnchorChoice?> showAnchorSheet(
  BuildContext context, {
  required HabitAnchorChoice current,
  required List<Habit> candidates,
}) => _showSheet(
  context,
  (_) => _AnchorSheet(current: current, candidates: candidates),
);

class _AnchorSheet extends StatefulWidget {
  const _AnchorSheet({required this.current, required this.candidates});
  final HabitAnchorChoice current;
  final List<Habit> candidates;

  @override
  State<_AnchorSheet> createState() => _AnchorSheetState();
}

class _AnchorSheetState extends State<_AnchorSheet> {
  late HabitAnchorKind _kind = widget.current.kind;
  late String? _part = widget.current.partOfDay;
  late String? _habitId = widget.current.anchorHabitId;
  late final _time = TextEditingController(text: widget.current.clockTime);

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  bool get _isHabitKind =>
      _kind == HabitAnchorKind.afterHabit ||
      _kind == HabitAnchorKind.beforeHabit;

  bool get _valid => switch (_kind) {
    HabitAnchorKind.none => true,
    HabitAnchorKind.partOfDay => _part != null,
    HabitAnchorKind.clockTime => habitClockTimePattern.hasMatch(
      _time.text.trim(),
    ),
    _ => _habitId != null && widget.candidates.any((h) => h.id == _habitId),
  };

  void _done() => Navigator.of(context).pop(
    HabitAnchorChoice(
      _kind,
      partOfDay: _kind == HabitAnchorKind.partOfDay ? _part : null,
      clockTime: _kind == HabitAnchorKind.clockTime ? _time.text.trim() : null,
      anchorHabitId: _isHabitKind ? _habitId : null,
    ),
  );

  static const _kindLabels = {
    HabitAnchorKind.none: 'None',
    HabitAnchorKind.partOfDay: 'Part of the day',
    HabitAnchorKind.clockTime: 'Clock time',
    HabitAnchorKind.afterHabit: 'After a Habit',
    HabitAnchorKind.beforeHabit: 'Before a Habit',
  };

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Anchor', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        Wrap(
          spacing: 6,
          children: [
            for (final kind in HabitAnchorKind.values)
              ChoiceChip(
                key: Key('anchor_${kind.storedValue}'),
                label: Text(_kindLabels[kind]!),
                selected: _kind == kind,
                onSelected: (_) => setState(() => _kind = kind),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (_kind == HabitAnchorKind.partOfDay)
          Wrap(
            spacing: 6,
            children: [
              for (final part in habitPartsOfDay.toList()..sort())
                ChoiceChip(
                  key: Key('anchor_part_$part'),
                  label: Text(part),
                  selected: _part == part,
                  onSelected: (_) => setState(() => _part = part),
                ),
            ],
          ),
        if (_kind == HabitAnchorKind.clockTime)
          TextField(
            key: const Key('anchor_clock_time_field'),
            controller: _time,
            decoration: const InputDecoration(labelText: 'Time, HH:MM'),
            onChanged: (_) => setState(() {}),
          ),
        if (_isHabitKind)
          if (widget.candidates.isEmpty)
            const Text('No other active Habit can be followed.')
          else
            Column(
              children: [
                for (final habit in widget.candidates)
                  ListTile(
                    key: Key('anchor_candidate_${habit.id}'),
                    dense: true,
                    title: Text(habit.title),
                    selected: _habitId == habit.id,
                    trailing: _habitId == habit.id
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => setState(() => _habitId = habit.id),
                  ),
              ],
            ),
        const SizedBox(height: 12),
        _DoneRow(onDone: _valid ? _done : null),
      ],
    );
  }
}

// --- Pause ------------------------------------------------------------------

/// What the Pause sheet returns: the day the Habit is active again, or null
/// for a pause with no end.
class HabitPauseChoice {
  const HabitPauseChoice(this.resumesOn);
  final String? resumesOn;
}

/// Opens the Pause sheet. The optional end date is "Resumes on", from
/// tomorrow on.
Future<HabitPauseChoice?> showPauseSheet(
  BuildContext context, {
  required DateTime today,
}) => _showSheet(context, (_) => _PauseSheet(today: today));

class _PauseSheet extends StatefulWidget {
  const _PauseSheet({required this.today});
  final DateTime today;

  @override
  State<_PauseSheet> createState() => _PauseSheetState();
}

class _PauseSheetState extends State<_PauseSheet> {
  DateTime? _resumesOn;

  @override
  Widget build(BuildContext context) {
    final tomorrow = DateTime(
      widget.today.year,
      widget.today.month,
      widget.today.day + 1,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Pause', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        ListTile(
          key: const Key('pause_resumes_on'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Resumes on'),
          subtitle: Text(
            _resumesOn == null ? 'No end date' : habitDayKey(_resumesOn!),
          ),
          trailing: _resumesOn == null
              ? null
              : IconButton(
                  key: const Key('pause_clear_date'),
                  icon: const Icon(Icons.clear),
                  onPressed: () => setState(() => _resumesOn = null),
                ),
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _resumesOn ?? tomorrow,
              firstDate: tomorrow,
              lastDate: DateTime(tomorrow.year + 5),
            );
            if (picked != null) setState(() => _resumesOn = picked);
          },
        ),
        _DoneRow(
          onDone: () => Navigator.of(context).pop(
            HabitPauseChoice(
              _resumesOn == null ? null : habitDayKey(_resumesOn!),
            ),
          ),
        ),
      ],
    );
  }
}
