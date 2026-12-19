/// S15: the full-screen "filed" message that follows a guided verdict.
///
/// Pushed as a route so it covers the host's own footer, which the design
/// hides here, without any change to the hosts. It closes after [duration] or
/// on a tap, whichever comes first.
library;

import 'dart:async';

import 'package:flutter/material.dart';

/// How long the filed message stays by default.
const filedConfirmationDuration = Duration(seconds: 1);

/// Shows [message] with [subtitle] and completes when the screen has closed.
Future<void> showGuidedFiledScreen(
  BuildContext context, {
  required String message,
  String subtitle = 'The next Capture follows straight away.',
  Duration duration = filedConfirmationDuration,
}) {
  return Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => _GuidedFiledScreen(
        message: message,
        subtitle: subtitle,
        duration: duration,
      ),
    ),
  );
}

class _GuidedFiledScreen extends StatefulWidget {
  const _GuidedFiledScreen({
    required this.message,
    required this.subtitle,
    required this.duration,
  });

  final String message;
  final String subtitle;
  final Duration duration;

  @override
  State<_GuidedFiledScreen> createState() => _GuidedFiledScreenState();
}

class _GuidedFiledScreenState extends State<_GuidedFiledScreen> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, _close);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _close() {
    _timer?.cancel();
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: GestureDetector(
        key: const Key('guided_filed_screen'),
        behavior: HitTestBehavior.opaque,
        onTap: _close,
        child: SizedBox.expand(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.check_circle_outline, size: 56),
              const SizedBox(height: 16),
              Text(
                widget.message,
                style: Theme.of(context).textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(widget.subtitle, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}
