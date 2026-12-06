import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/calendar_timeline_provider.dart';

/// Offers access to the device calendar from the Time Check while the calendar
/// switch is off. A refusal changes the row to an ask-again affordance; the
/// switch stays off either way.
class CalendarOfferRow extends ConsumerStatefulWidget {
  const CalendarOfferRow({super.key});

  @override
  ConsumerState<CalendarOfferRow> createState() => _CalendarOfferRowState();
}

class _CalendarOfferRowState extends ConsumerState<CalendarOfferRow> {
  bool _asking = false;
  bool _refused = false;

  Future<void> _ask() async {
    setState(() => _asking = true);
    try {
      final allowed = await ref
          .read(calendarTimelineProvider.notifier)
          .switchOnIfAllowed();
      if (!mounted) return;
      if (allowed) {
        ref.invalidate(calendarSwitchProvider);
      } else {
        setState(() => _refused = true);
      }
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  Future<void> _dismiss() async {
    await ref.read(calendarOfferProvider.notifier).dismiss();
  }

  @override
  Widget build(BuildContext context) {
    final offer = ref.watch(calendarOfferProvider);
    if (offer.asData?.value != true) return const SizedBox.shrink();

    return Column(
      key: const Key('time_check_calendar_offer'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(
            Icons.calendar_today_outlined,
            color: Color(0xFFB45309),
          ),
          title: Text(
            _refused
                ? 'Jeeves was not allowed to read your calendar.'
                : 'Jeeves can read your calendar to work out the time you '
                      'have today.',
            style: const TextStyle(fontSize: 13, color: Color(0xFF374151)),
          ),
          subtitle: Text(
            _refused
                ? "If no prompt appears, allow the calendar for Jeeves in your "
                      "phone's settings."
                : 'Read-only, on this device only. Events are never saved or '
                      'synced.',
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: 8,
            overflowAlignment: OverflowBarAlignment.end,
            children: [
              TextButton(
                key: Key(
                  _refused
                      ? 'time_check_calendar_ask_again'
                      : 'time_check_calendar_grant',
                ),
                onPressed: _asking ? null : _ask,
                child: Text(_refused ? 'Ask again' : 'Grant'),
              ),
              TextButton(
                key: const Key('time_check_calendar_dont_ask'),
                onPressed: _asking ? null : _dismiss,
                child: const Text("Don't ask again"),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
