/// The suggested Outcome title under the Outcome field (issue #1433).
///
/// The row asks the phone's built-in model once per Capture text and shows
/// what comes back. It holds nothing but the suggestion: the field's text
/// belongs to the host, and only the host says whether **Use** set it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../providers/outcome_suggestion_provider.dart';

class OutcomeSuggestionRow extends ConsumerStatefulWidget {
  const OutcomeSuggestionRow({
    super.key,
    required this.capture,
    required this.draftUntouched,
    required this.onUse,
    this.enabled = true,
  });

  final Capture capture;

  /// Whether the Outcome field still holds what it held when the suggestion
  /// was accepted.
  final bool draftUntouched;

  /// Puts the suggestion in the Outcome field, and says whether it did.
  final bool Function(String text) onUse;

  final bool enabled;

  @override
  ConsumerState<OutcomeSuggestionRow> createState() =>
      _OutcomeSuggestionRowState();
}

class _OutcomeSuggestionRowState extends ConsumerState<OutcomeSuggestionRow> {
  late OutcomeSuggestionKey _key = _keyOf(widget.capture);

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(OutcomeSuggestionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.capture;
    final now = widget.capture;
    if (before.id != now.id ||
        before.title != now.title ||
        before.notes != now.notes) {
      _key = _keyOf(now);
      _ask();
    }
  }

  OutcomeSuggestionKey _keyOf(Capture capture) => (
    captureId: capture.id,
    title: capture.title,
    notes: capture.notes,
  );

  /// Riverpod refuses a provider change during a build, so the request waits
  /// for the frame to finish.
  void _ask() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref
          .read(outcomeSuggestionProvider(_key).notifier)
          .start(draftUntouched: widget.draftUntouched);
    });
  }

  void _use(String text) {
    if (widget.onUse(text)) {
      ref.read(outcomeSuggestionProvider(_key).notifier).accept();
    }
  }

  void _dismiss() =>
      ref.read(outcomeSuggestionProvider(_key).notifier).dismiss();

  @override
  Widget build(BuildContext context) {
    final suggestion = ref.watch(outcomeSuggestionProvider(_key));
    switch (suggestion.phase) {
      case OutcomeSuggestionPhase.none:
      case OutcomeSuggestionPhase.accepted:
      case OutcomeSuggestionPhase.dismissed:
        return const SizedBox.shrink();
      case OutcomeSuggestionPhase.thinking:
        return _frame(
          context,
          child: Text(
            'Suggesting an Outcome…',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        );
      case OutcomeSuggestionPhase.offered:
        return _frame(context, child: _offered(context, suggestion.text!));
    }
  }

  /// A tinted frame, unlike a text field, so the suggestion never reads as
  /// something the user typed.
  Widget _frame(BuildContext context, {required Widget child}) => Container(
    key: const Key('outcome_suggestion'),
    constraints: BoxConstraints(minHeight: _reservedHeight(context)),
    alignment: Alignment.centerLeft,
    margin: const EdgeInsets.only(top: 8),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(8),
    ),
    child: child,
  );

  /// The height the frame holds in every phase: its own padding, the label and
  /// two lines of the suggestion, which is what the usual answer takes beside
  /// the buttons on a phone.
  ///
  /// A minimum of one line was not enough: a suggestion that wraps made the
  /// frame taller on arrival and moved the fields below it. An answer longer
  /// than this, or a label that wraps at a large text size, still grows the
  /// frame — the suggestion is never cut short to hold a height.
  double _reservedHeight(BuildContext context) {
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    double lineHeight(TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: 'Ag', style: style),
        textScaler: scaler,
        textDirection: direction,
      )..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    return 16 +
        lineHeight(theme.textTheme.labelMedium) +
        2 * lineHeight(theme.textTheme.bodyMedium);
  }

  Widget _offered(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(Icons.auto_awesome, size: 20, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Suggested Outcome', style: theme.textTheme.labelMedium),
              Text(text, style: theme.textTheme.bodyMedium),
            ],
          ),
        ),
        TextButton(
          key: const Key('outcome_suggestion_use'),
          onPressed: widget.enabled ? () => _use(text) : null,
          child: const Text('Use'),
        ),
        IconButton(
          key: const Key('outcome_suggestion_dismiss'),
          tooltip: 'Dismiss suggestion',
          onPressed: widget.enabled ? _dismiss : null,
          icon: const Icon(Icons.close),
        ),
      ],
    );
  }
}
