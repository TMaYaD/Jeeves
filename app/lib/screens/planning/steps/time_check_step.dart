library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/calendar_day.dart';
import '../../../models/day_timeline.dart';
import '../../../providers/calendar_timeline_provider.dart';
import '../../../providers/clock_provider.dart';
import '../../../providers/focus_session_planning_provider.dart';
import '../../../providers/shutdown_settings_provider.dart';
import '../../../services/calendar/calendar_types.dart';
import 'calendar_offer_row.dart';

class TimeCheckStep extends ConsumerStatefulWidget {
  const TimeCheckStep({super.key});

  @override
  ConsumerState<TimeCheckStep> createState() => _TimeCheckStepState();
}

class _TimeCheckStepState extends ConsumerState<TimeCheckStep> {
  late TextEditingController _hoursCtrl;
  late TextEditingController _minutesCtrl;

  @override
  void initState() {
    super.initState();
    final available = ref.read(focusSessionPlanningProvider).availableMinutes;
    _hoursCtrl = TextEditingController(text: (available ~/ 60).toString());
    _minutesCtrl = TextEditingController(text: (available % 60).toString());
    // A day timeline may still hold the last answer. Asked after the frame: a
    // provider cannot be invalidated while widgets are building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.invalidate(calendarAvailableProvider);
    });
    ref.read(calendarTimelineProvider.notifier).refresh();
  }

  @override
  void dispose() {
    _hoursCtrl.dispose();
    _minutesCtrl.dispose();
    super.dispose();
  }

  /// Shows a pre-fill that arrives after the step mounted, unless the fields
  /// already encode [available] (the user's own keystroke produced it).
  void _syncControllers(int available) {
    final shown = (int.tryParse(_hoursCtrl.text) ?? 0) * 60 +
        (int.tryParse(_minutesCtrl.text) ?? 0);
    if (shown == available) return;
    _hoursCtrl.text = (available ~/ 60).toString();
    _minutesCtrl.text = (available % 60).toString();
  }

  void _onTimeChanged() {
    final h = int.tryParse(_hoursCtrl.text) ?? 0;
    final m = int.tryParse(_minutesCtrl.text) ?? 0;
    final totalMinutes = h * 60 + m;
    final notifier = ref.read(focusSessionPlanningProvider.notifier);
    if (totalMinutes == 0) {
      // Keep the intermediate entry: a pending pre-fill must not overwrite it.
      notifier.markAvailableTimeEdited();
      return;
    }
    notifier.setAvailableTime(totalMinutes.clamp(1, 1440));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(
      focusSessionPlanningProvider.select((s) => s.availableMinutes),
      (_, available) => _syncControllers(available),
    );
    final calendar = ref.watch(calendarTimelineProvider);
    final flowOrigin = roundUpToFiveMinutes(ref.read(clockProvider)());
    final dayEnd = calendar.status == CalendarTimelineStatus.ready
        ? calendarDayEnd(
            flowOrigin: flowOrigin,
            shutdownTime: ref.watch(shutdownSettingsProvider).shutdownTime)
        : null;
    final derivedMinutes = dayEnd == null
        ? null
        : freeMinutesBetween(flowOrigin, dayEnd,
            busyIntervalsWithin(calendar.events, flowOrigin, dayEnd));
    if (derivedMinutes != null) {
      // The Plan's capacity reads the planning draft's available time, so the
      // figure derived from the calendar is the draft's too.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final notifier = ref.read(focusSessionPlanningProvider.notifier);
        if (ref.read(focusSessionPlanningProvider).availableMinutes !=
            derivedMinutes) {
          notifier.setAvailableTime(derivedMinutes.clamp(1, 1440));
        }
      });
    }
    return ListView(
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 32),
      children: [
        const Text(
          "Today's Agenda",
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1A1A2E),
          ),
        ),
        const SizedBox(height: 16),
        _agenda(calendar, flowOrigin, dayEnd),
        const SizedBox(height: 36),
        const Divider(height: 1, color: Color(0xFFF3F4F6)),
        const SizedBox(height: 36),
        if (derivedMinutes != null)
          _derivedAvailableTime(derivedMinutes, dayEnd!)
        else
          ..._typedAvailableTime(),
      ],
    );
  }

  String _clock(DateTime time) => MaterialLocalizations.of(context)
      .formatTimeOfDay(TimeOfDay.fromDateTime(time));

  Widget _agenda(
      CalendarTimelineState calendar, DateTime flowOrigin, DateTime? dayEnd) {
    final events = dayEnd == null
        ? const <CalendarEvent>[]
        : timedEventsWithin(calendar.events, flowOrigin, dayEnd);
    final showCalendarOffer =
        calendar.status == CalendarTimelineStatus.notConnected &&
            ref.watch(calendarOfferProvider).asData?.value == true;
    final message = showCalendarOffer
        ? null
        : switch (calendar.status) {
      CalendarTimelineStatus.notConnected =>
        ref.watch(calendarAvailableProvider).asData?.value == true
            ? 'No calendar connected. You can show it in Settings, or tell me '
                'below how much time you have.'
            : 'No calendar connected. Tell me below how much time you have.',
      CalendarTimelineStatus.loading => 'Reading your calendar…',
      CalendarTimelineStatus.permissionRefused =>
        'Jeeves was not allowed to read your calendar. You can allow it in '
            "your phone's settings.",
      CalendarTimelineStatus.unavailable =>
        'Your calendar could not be read just now.',
      CalendarTimelineStatus.ready => dayEnd == null
          ? 'The day is already over by your Evening Shutdown time, so tell '
              'me below how much time you have.'
          : events.isEmpty
              ? 'Nothing in your calendar for the rest of the day.'
              : null,
    };
    final canRetry =
        calendar.status == CalendarTimelineStatus.permissionRefused ||
            calendar.status == CalendarTimelineStatus.unavailable;
    return Container(
      key: const Key('time_check_agenda'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.grey[50],
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.grey[200]!),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final event in events)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                '${_clock(event.start)} – ${_clock(event.end)}  '
                '${event.title.isEmpty ? 'Busy' : event.title}',
                style: const TextStyle(fontSize: 14),
              ),
            ),
          if (showCalendarOffer) const CalendarOfferRow(),
          if (message != null)
            Text(message, style: const TextStyle(color: Colors.grey)),
          if (canRetry)
            TextButton(
              key: const Key('time_check_calendar_try_again'),
              onPressed: () =>
                  ref.read(calendarTimelineProvider.notifier).refresh(),
              child: const Text('Try again'),
            ),
        ],
      ),
    );
  }

  Widget _derivedAvailableTime(int minutes, DateTime dayEnd) {
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Time you have today',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1A1A2E),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'From your calendar, up to ${_clock(dayEnd)}. We\'ll warn you if '
          'your plan exceeds this.',
          style: TextStyle(fontSize: 13, color: Colors.grey[500]),
        ),
        const SizedBox(height: 16),
        Text(
          hours == 0
              ? '${rest}m available today'
              : '${hours}h ${rest}m available today',
          key: const Key('time_check_derived_available_time'),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  List<Widget> _typedAvailableTime() => [
        const Text(
          'How much time do you have today?',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1A1A2E),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'We\'ll warn you if your plan exceeds this.',
          style: TextStyle(fontSize: 13, color: Colors.grey[500]),
        ),
        const SizedBox(height: 16),
        _TimeInputRow(
          hoursCtrl: _hoursCtrl,
          minutesCtrl: _minutesCtrl,
          onChanged: _onTimeChanged,
        ),
      ];
}

class _TimeInputRow extends StatelessWidget {
  const _TimeInputRow({
    required this.hoursCtrl,
    required this.minutesCtrl,
    required this.onChanged,
  });

  final TextEditingController hoursCtrl;
  final TextEditingController minutesCtrl;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final inputDeco = InputDecoration(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(4)),
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      isDense: true,
    );

    return Row(
      children: [
        SizedBox(
          width: 72,
          child: TextField(
            controller: hoursCtrl,
            decoration: inputDeco.copyWith(suffixText: 'h'),
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              _MaxValueFormatter(23),
            ],
            onChanged: (_) => onChanged(),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 72,
          child: TextField(
            controller: minutesCtrl,
            decoration: inputDeco.copyWith(suffixText: 'm'),
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              _MaxValueFormatter(59),
            ],
            onChanged: (_) => onChanged(),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          'available today',
          style: TextStyle(fontSize: 14, color: Colors.grey[500]),
        ),
      ],
    );
  }
}

class _MaxValueFormatter extends TextInputFormatter {
  const _MaxValueFormatter(this.max);
  final int max;

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue old, TextEditingValue current) {
    if (current.text.isEmpty) return current;
    final value = int.tryParse(current.text);
    if (value == null || value > max) return old;
    return current;
  }
}
