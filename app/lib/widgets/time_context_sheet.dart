/// The "Time context" chip and its editor sheet (issue #238): when can the
/// Outcome's current Action be done — from a date, in a weekly window, in one
/// of the user's named time windows, or a combination of the first two.
///
/// Shared by the Task Detail screen and the Daily Planning Outcome peek.
library;

import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart' show TimeWindow;
import '../models/action_place_and_time_window.dart';
import '../models/time_choice.dart';
import '../models/time_context.dart';
import '../models/time_window_hours.dart';
import '../providers/clock_provider.dart';
import '../providers/place_hours_provider.dart';
import '../providers/task_detail_provider.dart';
import '../providers/time_window_provider.dart';
import '../utils/failed_save_message.dart';
import 'date_and_time_pickers.dart';
import 'meta_chip.dart';
import 'time_window_editor_sheet.dart';

/// The chip that shows a time (issue #1506).
///
/// One view for every surface that shows a time: the Outcome's Time context
/// chip and the clarify card's draft chip draw through this, so the two
/// cannot disagree about what a time reads as.
///
/// What it says, in the order the times are ranked:
/// - the named window's name;
/// - the Time context's own description;
/// - the hours a Place gives, and the Place they come from;
/// - "Unreadable" for a stored Time context the app cannot read;
/// - a quiet "Time context" when there is no time at all.
class TimeContextChipView extends StatelessWidget {
  const TimeContextChipView({
    super.key,
    this.windowName,
    this.timeContext,
    this.hasUnreadableTime = false,
    this.placeHours,
    required this.onTap,
  });

  /// The name of the named time window the Action or the draft carries.
  final String? windowName;

  /// The one-time Time context, already read.
  final TimeContext? timeContext;

  /// Whether a stored Time context is there but cannot be read.
  final bool hasUnreadableTime;

  /// The hours a named Place gives, and the Place they come from.
  final ({String placeName, TimeWindowHours hours})? placeHours;

  /// What the tap does: the sheet, or the choice the draft is holding.
  final VoidCallback onTap;

  /// Whether there is a time to show: the chip is teal when there is one and
  /// grey when there is none.
  bool get isSet =>
      windowName != null ||
      timeContext != null ||
      hasUnreadableTime ||
      placeHours != null;

  @override
  Widget build(BuildContext context) {
    final hours = placeHours;
    final label = windowName ??
        timeContext?.describe() ??
        (hours != null
            ? '${hours.hours.describe()} · from ${hours.placeName}'
            : (hasUnreadableTime ? 'Unreadable' : 'Time context'));
    return InkWell(
      borderRadius: BorderRadius.circular(4),
      onTap: onTap,
      child: MetaChip(
        icon: Icons.event_repeat_outlined,
        label: label,
        color: isSet ? const Color(0xFF0F766E) : const Color(0xFF9CA3AF),
      ),
    );
  }
}

/// Chip showing the current Action's time — a named window's name, a Time
/// context's description, or a quiet "Time context". Renders nothing for an
/// Actionless Outcome. A stored value the app cannot parse shows as
/// "Unreadable" so the sheet's Clear stays reachable.
class TimeContextChip extends ConsumerWidget {
  const TimeContextChip({super.key, required this.outcomeId});

  final String outcomeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final action = ref.watch(currentActionProvider(outcomeId)).asData?.value;
    if (action == null) return const SizedBox.shrink();
    final windows = ref.watch(currentTimeWindowsProvider).asData?.value ??
        const <String, ActionTimeWindow>{};
    final window = windows[outcomeId];
    final raw = action.timeContext;
    final parsed = TimeContext.tryParse(raw);
    final hasContext = raw != null && raw.trim().isNotEmpty;
    final placeHours = ref.watch(currentPlaceHoursProvider);
    final candidatePlaceHours = placeHours[outcomeId];
    final actionPlaceHours =
        candidatePlaceHours?.actionId == action.id ? candidatePlaceHours : null;

    final isSet = window != null || hasContext || actionPlaceHours != null;
    return TimeContextChipView(
      key: const Key('time_context_chip'),
      windowName: window?.name,
      timeContext: parsed,
      hasUnreadableTime: hasContext && parsed == null,
      placeHours: actionPlaceHours == null
          ? null
          : (
              placeName: actionPlaceHours.placeName,
              hours: actionPlaceHours.hours.hours,
            ),
      onTap: () async {
        // The sheet writes nothing; the choice is applied to the Action the
        // chip was showing when it was tapped.
        final notifier = ref.read(taskDetailNotifierProvider(outcomeId));
        final actionId = action.id;
        // The messenger is taken before the sheet opens: after the await the
        // chip may be gone, and the messenger is the part that has to outlive
        // it.
        final messenger = ScaffoldMessenger.of(context);
        final choice = await showTimeContextSheet(
          context,
          current: parsed,
          selectedWindowId: window?.id,
          canClear: isSet,
        );
        switch (choice) {
          case null:
            break;
          case TimeWindowDraft(:final windowId):
            await _writeTime(
              messenger,
              () => notifier.setTimeWindow(windowId, actionId: actionId),
            );
          case OneTimeDraft(:final value):
            await _writeTime(
              messenger,
              () => notifier.setTimeContext(value, actionId: actionId),
            );
          case ClearTimeChoice():
            await _writeTime(
              messenger,
              () => notifier.clearTime(actionId: actionId),
            );
        }
      },
    );
  }

  /// Runs one write of the time and reports a write that did not land.
  ///
  /// A choice for an Action that is no longer the current one is dropped by
  /// the guard in [TaskDetailNotifier] without an error, so it stays silent:
  /// there is nothing left to save. A write that throws is a save that did
  /// not land, and the user is told — the sheet has already closed by then,
  /// so nothing else would say so.
  Future<void> _writeTime(
    ScaffoldMessengerState messenger,
    Future<void> Function() write,
  ) async {
    try {
      await write();
    } catch (e) {
      debugPrint('TimeContextChip: saving the Time context failed: $e');
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(failedSaveMessage('Time context'))),
      );
    }
  }
}

/// Opens the time sheet and returns what the user chose; null when it was
/// dismissed. Writes nothing. [canClear] shows "Clear time context".
///
/// [offerClear] is the outer gate: a caller that is only *setting* a time —
/// the Defer flow (#1234) — has no clear to offer, so the button is hidden
/// even when a current value is passed in.
Future<TimeChoice?> showTimeContextSheet(
  BuildContext context, {
  TimeContext? current,
  String? selectedWindowId,
  bool canClear = false,
  bool offerClear = true,
}) {
  return showModalBottomSheet<TimeChoice>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    builder: (ctx) => _TimeContextSheet(
      current: current,
      selectedWindowId: selectedWindowId,
      canClear: offerClear &&
          (canClear || current != null || selectedWindowId != null),
    ),
  );
}

/// Which kind of time the sheet is offering.
enum _TimeKind { window, oneTime }

class _TimeContextSheet extends ConsumerStatefulWidget {
  const _TimeContextSheet({
    required this.current,
    required this.selectedWindowId,
    required this.canClear,
  });

  final TimeContext? current;

  /// The named window already chosen, if any.
  final String? selectedWindowId;
  final bool canClear;

  @override
  ConsumerState<_TimeContextSheet> createState() => _TimeContextSheetState();
}

class _TimeContextSheetState extends ConsumerState<_TimeContextSheet> {
  static const _dayLabels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  late _TimeKind _choice;
  DateTime? _fromDate;
  final Set<int> _days = {};
  int? _startMinute;
  int? _endMinute;

  @override
  void initState() {
    super.initState();
    final c = widget.current;
    if (c != null) {
      _fromDate = c.fromDate;
      _days.addAll(c.days ?? const {});
      _startMinute = c.startMinute;
      _endMinute = c.endMinute;
    }
    // A named window leads: the user chose it last, and the one-time controls
    // are still there behind the other choice.
    _choice =
        widget.selectedWindowId != null ? _TimeKind.window : _TimeKind.oneTime;
  }

  TimeContext? get _value => TimeContext.create(
        fromDate: _fromDate,
        days: _days.isEmpty ? null : _days,
        startMinute: _startMinute,
        endMinute: _endMinute,
      );

  String _clock(int? minuteOfDay) => minuteOfDay == null
      ? '—'
      : '${(minuteOfDay ~/ 60).toString().padLeft(2, '0')}:'
          '${(minuteOfDay % 60).toString().padLeft(2, '0')}';

  Future<void> _pickFrom() async {
    final picked = await pickFutureDay(
      context,
      now: ref.read(clockProvider)(),
      initialDay: _fromDate,
    );
    if (picked != null) setState(() => _fromDate = picked);
  }

  Future<void> _pickTime({required bool isStart}) async {
    final minuteOfDay = isStart ? _startMinute : _endMinute;
    // An end of 24:00 (end of day) is valid for the value but not for
    // TimeOfDay, whose hour is 0–23: show 23:59 in the picker.
    final initialMinute =
        (minuteOfDay ?? (isStart ? 9 * 60 : 17 * 60)).clamp(0, 24 * 60 - 1);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: initialMinute ~/ 60,
        minute: initialMinute % 60,
      ),
    );
    if (picked == null) return;
    setState(() {
      final picked24 = picked.hour * 60 + picked.minute;
      if (isStart) {
        _startMinute = picked24;
        _endMinute ??= (picked24 + 60).clamp(0, 24 * 60).toInt();
      } else {
        _endMinute = picked24;
        _startMinute ??= (picked24 - 60).clamp(0, 24 * 60).toInt();
      }
      // A time window needs weekdays: default to every day.
      if (_days.isEmpty) _days.addAll(const [1, 2, 3, 4, 5, 6, 7]);
    });
  }

  void _save() {
    final value = _value;
    if (value == null) return;
    Navigator.pop<TimeChoice>(context, OneTimeDraft(value));
  }

  /// Clears every kind of time: the named window and the one-time Time
  /// context. Whoever applies the choice clears both in one write.
  void _clear() => Navigator.pop<TimeChoice>(context, const ClearTimeChoice());

  /// Chooses the named window and closes the sheet. A window and a one-time
  /// Time context are exclusive: applying it clears the other.
  void _chooseWindow(String windowId) =>
      Navigator.pop<TimeChoice>(context, TimeWindowDraft(windowId));

  /// Makes a new window in the editor, then chooses it.
  Future<void> _newWindow() async {
    final id = await showTimeWindowEditorSheet(context);
    if (id == null || !mounted) return;
    Navigator.pop<TimeChoice>(context, TimeWindowDraft(id));
  }

  @override
  Widget build(BuildContext context) {
    final hasWindow = _startMinute != null;
    final windows = ref.watch(timeWindowsProvider).asData?.value ??
        const <TimeWindow>[];
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
          left: 24,
          right: 24,
          top: 24,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Time context',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              const Text(
                'When this action can be done. Until then the outcome is '
                'hidden from Next and Up Next.',
                style: TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
              ),
              const SizedBox(height: 16),
              SegmentedButton<_TimeKind>(
                key: const Key('time_context_choice'),
                segments: const [
                  ButtonSegment(
                    value: _TimeKind.window,
                    label: Text('Time window',
                        key: Key('time_context_choice_window')),
                  ),
                  ButtonSegment(
                    value: _TimeKind.oneTime,
                    label: Text('One-time',
                        key: Key('time_context_choice_one_time')),
                  ),
                ],
                selected: {_choice},
                onSelectionChanged: (selection) =>
                    setState(() => _choice = selection.first),
              ),
              const SizedBox(height: 12),
              if (_choice == _TimeKind.window) ...[
                if (windows.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'No time windows yet.',
                      style: TextStyle(fontSize: 13, color: Color(0xFF9CA3AF)),
                    ),
                  ),
                for (final window in windows)
                  ListTile(
                    key: Key('time_context_window_${window.id}'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(window.name),
                    subtitle: Text(
                      TimeWindowHours.tryParse(window.hours)?.describe() ??
                          'Unreadable hours',
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF9CA3AF)),
                    ),
                    trailing: widget.selectedWindowId == window.id
                        ? const Icon(Icons.check, size: 18)
                        : null,
                    onTap: () => _chooseWindow(window.id),
                  ),
                ListTile(
                  key: const Key('time_context_new_window'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('New window…'),
                  onTap: _newWindow,
                ),
              ] else ...[
                ListTile(
                  key: const Key('time_context_from'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('From'),
                  subtitle: Text(_fromDate == null
                      ? 'Any date'
                      : TimeContext.create(fromDate: _fromDate)!
                          .describe()
                          .replaceFirst('From ', '')),
                  trailing: _fromDate == null
                      ? null
                      : IconButton(
                          key: const Key('time_context_from_clear'),
                          tooltip: 'Clear date',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => setState(() => _fromDate = null),
                        ),
                  onTap: _pickFrom,
                ),
                const Text('Days', style: TextStyle(fontWeight: FontWeight.w500)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (var i = 0; i < 7; i++)
                      FilterChip(
                        key: Key('time_context_day_${i + 1}'),
                        label: Text(_dayLabels[i]),
                        selected: _days.contains(i + 1),
                        onSelected: (on) => setState(() {
                          if (on) {
                            _days.add(i + 1);
                          } else {
                            _days.remove(i + 1);
                            // No days left means no weekly window at all.
                            if (_days.isEmpty) {
                              _startMinute = null;
                              _endMinute = null;
                            }
                          }
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text('Between',
                    style: TextStyle(fontWeight: FontWeight.w500)),
                Row(
                  children: [
                    TextButton(
                      key: const Key('time_context_start'),
                      onPressed: () => _pickTime(isStart: true),
                      child: Text(_clock(_startMinute)),
                    ),
                    const Text('and'),
                    TextButton(
                      key: const Key('time_context_end'),
                      onPressed: () => _pickTime(isStart: false),
                      child: Text(_clock(_endMinute)),
                    ),
                    if (hasWindow)
                      IconButton(
                        key: const Key('time_context_window_clear'),
                        tooltip: 'All day',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() {
                          _startMinute = null;
                          _endMinute = null;
                        }),
                      ),
                  ],
                ),
                if (hasWindow && _value == null)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 4),
                    child: Text('The end must be after the start.',
                        style: TextStyle(fontSize: 12, color: Color(0xFFB91C1C))),
                  ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  if (widget.canClear)
                    TextButton(
                      key: const Key('time_context_clear'),
                      onPressed: _clear,
                      child: const Text('Clear time context'),
                    ),
                  const Spacer(),
                  if (_choice == _TimeKind.oneTime)
                    FilledButton(
                      key: const Key('time_context_save'),
                      onPressed: _value == null ? null : _save,
                      child: const Text('Save'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
