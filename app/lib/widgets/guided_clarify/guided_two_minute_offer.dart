/// S10: the two-minute offer.
///
/// Jeeves offers the two minutes: the line is drawn once for the sitting, the
/// step it is for is named, and there are two ways out — the clock, or
/// "Not now", which files the Capture for later.
library;

import 'package:flutter/material.dart';

/// S10: the drawn line, the step, and the two ways out.
class GuidedTwoMinuteOffer extends StatelessWidget {
  const GuidedTwoMinuteOffer({
    super.key,
    required this.line,
    required this.step,
    required this.onStartTimer,
    required this.onNotNow,
  });

  /// The line drawn for this sitting.
  final String line;

  /// The step the two minutes are for: the next action, else the Outcome.
  final String step;

  /// S10 "Start the timer".
  final VoidCallback onStartTimer;

  /// S10 "Not now": S14, where the Capture is filed for later.
  final VoidCallback onNotNow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          line,
          key: const Key('guided_two_minute_line'),
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(
          'Two minutes on the clock for “$step”.',
          key: const Key('guided_two_minute_step'),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 24),
        FilledButton(
          key: const Key('guided_two_minute_start'),
          onPressed: onStartTimer,
          child: const Text('Start the timer'),
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          key: const Key('guided_two_minute_not_now'),
          onPressed: onNotNow,
          icon: const Icon(Icons.schedule),
          label: const Text('Not now'),
        ),
      ],
    );
  }
}
