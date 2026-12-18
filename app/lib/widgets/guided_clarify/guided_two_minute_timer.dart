/// S11: the two-minute timer.
///
/// The step the clock is for, the clock itself, and the two ways out: Stop
/// files the Capture for later, Done files it as Already done.
library;

import 'package:flutter/material.dart';

/// S11: the step, the clock, and the two ways out.
class GuidedTwoMinuteTimer extends StatelessWidget {
  const GuidedTwoMinuteTimer({
    super.key,
    required this.step,
    required this.onStop,
    required this.onDone,
  });

  /// The step the two minutes are for.
  final String step;

  /// S11 "Stop": the Capture is filed for later.
  final VoidCallback onStop;

  /// S11 "Done": the Capture is filed as Already done.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '“$step”',
          key: const Key('guided_two_minute_step'),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              flex: 1,
              child: _StopButton(onStop: onStop),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: FilledButton(
                key: const Key('guided_two_minute_done'),
                onPressed: onDone,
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

  final VoidCallback onStop;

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
