/// S11 and S12: the two-minute timer, the extra minute and the time up.
///
/// The clock is read from the wall, never from counted ticks: a phone that
/// slept or was backgrounded reads the right time when it comes back, because
/// every reading is computed from the instant the timer started.
///
/// The clock records nothing. There is no TimeLog and no Sprint: this is a
/// clock for one Capture, and it is gone when the Capture is filed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/clock_provider.dart';
import 'two_minute_clock.dart';
import 'two_minute_ring.dart';

/// The two-minute clock, with the two ways out.
class GuidedTwoMinuteTimer extends ConsumerStatefulWidget {
  const GuidedTwoMinuteTimer({
    super.key,
    required this.step,
    required this.startedAtUtc,
    required this.timeUpLine,
    required this.onStop,
    required this.onDone,
    this.busy = false,
  });

  /// The step the two minutes are for.
  final String step;

  /// The instant the clock started.
  final DateTime startedAtUtc;

  /// The line the time up draws.
  final String timeUpLine;

  /// S11 "Stop": the Capture is filed for later.
  final VoidCallback onStop;

  /// S11 "Done": the Capture is filed as Already done.
  final VoidCallback onDone;

  /// Whether a write is in flight. The buttons wait for it: a Stop tap
  /// during the write would move the flow on behind the filed screen.
  final bool busy;

  @override
  ConsumerState<GuidedTwoMinuteTimer> createState() =>
      _GuidedTwoMinuteTimerState();
}

class _GuidedTwoMinuteTimerState extends ConsumerState<GuidedTwoMinuteTimer>
    with WidgetsBindingObserver {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A phone that was away reads the right time the moment it is back.
    if (state == AppLifecycleState.resumed) _tick();
  }

  /// The clock's reading, now.
  TwoMinuteClockReading get _reading => TwoMinuteClockReading.at(
    widget.startedAtUtc,
    ref.read(clockProvider)().toUtc(),
  );

  /// Redraws, and stops the clock once it is up.
  void _tick() {
    if (!mounted) return;
    setState(() {});
    if (_reading.phase == TwoMinutePhase.timeUp) _ticker?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final reading = _reading;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (reading.phase == TwoMinutePhase.extraMinute)
          Text(
            'Two minutes are up. One more to finish.',
            key: const Key('guided_two_minute_extra'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          )
        else
          Text(
            '“${widget.step}”',
            key: const Key('guided_two_minute_step'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        const SizedBox(height: 24),
        Center(child: TwoMinuteRing(reading: reading, size: 240)),
        if (reading.phase == TwoMinutePhase.timeUp) ...[
          const SizedBox(height: 16),
          Semantics(
            liveRegion: true,
            child: Text(
              widget.timeUpLine,
              key: const Key('guided_two_minute_time_up'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ),
        ],
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              flex: 1,
              child: _StopButton(
                onStop: widget.busy ? null : widget.onStop,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: FilledButton(
                key: const Key('guided_two_minute_done'),
                onPressed: widget.busy ? null : widget.onDone,
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// The red-outlined stop, in the canvas's shape: an icon, named for the
/// screen reader.
class _StopButton extends StatelessWidget {
  const _StopButton({required this.onStop});

  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Stop the timer',
      child: OutlinedButton(
        key: const Key('guided_two_minute_stop'),
        onPressed: onStop,
        style: OutlinedButton.styleFrom(
          foregroundColor: const Color(0xFFDC2626),
          side: const BorderSide(color: Color(0xFFDC2626)),
        ),
        child: const Icon(Icons.stop, color: Color(0xFFDC2626)),
      ),
    );
  }
}
