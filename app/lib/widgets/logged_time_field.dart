/// The optional **Time spent** field of an Outcome card (issue #1347).
///
/// Some days are worked without a Sprint or a Focus Session, so nothing
/// measures them. The field takes the minutes the user states by hand, and
/// Done writes them as one closed stint on the Action it completes.
///
/// The field is optional in the strict sense: empty and zero mean "no time
/// was logged", and the Done write leaves the Action's own log alone. A value
/// over the ceiling is not "no time": the field says the time is too long,
/// and Done refuses it until the value is fixed.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/estimate.dart';
import 'meta_chip.dart';

/// The minutes a hand-typed duration holds, or null when it holds none.
///
/// Empty and zero mean "no time was logged", and so does a value over the
/// ceiling: the field says the time is too long, and the minutes are not
/// written. A caller that would write them has to tell an over-ceiling value
/// from an empty one, or it drops what the user typed without a word;
/// [LoggedTimeField.isOverCeiling] does. The ceiling is the estimate ladder's
/// own top ([kMaxEstimateMinutes]): ten hours.
extension LoggedTimeMinutes on TextEditingController {
  /// The minutes this field holds, or null when it holds none worth writing.
  int? minutesOf() {
    final minutes = LoggedTimeField.rawMinutesOf(text);
    if (minutes <= 0) return null;
    if (minutes > kMaxEstimateMinutes) return null;
    return minutes;
  }
}

/// The optional **Time spent** field: minutes the user types by hand.
///
/// [controller] is the caller's when given, so the caller can clear the field
/// when it moves on to another Outcome. [onChanged] reports the minutes the
/// field holds — and null whenever it holds none worth writing.
///
/// The field takes digits only, and its ceiling is the estimate ladder's top:
/// ten hours. A value over it is refused in the field's own words, and is
/// never written: [isOverCeiling] tells a caller that would write it, so it
/// can refuse the value in the field's own words rather than drop the
/// minutes without a word.
///
/// [message] is a line under the field for the caller's own words about the
/// value — why a write was refused, say. It belongs to the card: a SnackBar
/// dismisses itself, and a sheet can cover it, so a reason that has to be
/// read is said where the minutes are.
class LoggedTimeField extends StatefulWidget {
  const LoggedTimeField({
    super.key,
    this.controller,
    this.onChanged,
    this.enabled = true,
    this.message,
    this.labelText = 'Time spent (optional)',
  });

  /// The controller the field writes into.
  ///
  /// The caller owns it when it passes one: the shutdown step keeps it across
  /// Outcomes and clears it when the cursor moves, so a minute typed for one
  /// Outcome is never carried to the next.
  final TextEditingController? controller;

  /// Called with the minutes the field holds, and with null when it holds
  /// none — empty, zero, or over the ceiling.
  final ValueChanged<int?>? onChanged;

  /// Whether the field takes input.
  final bool enabled;

  /// A line under the field, in the caller's words, about the value.
  ///
  /// The caller keeps it: the reason for a refused write has to outlive the
  /// tap that produced it, and the card is the only place that outlives
  /// everything.
  final String? message;

  /// The field's label.
  ///
  /// "Time spent (optional)" on an Outcome card, where the field is one
  /// choice among several and the time may be left out. A surface that asks
  /// for the time — the sheet behind "Did you work on anything else today?"
  /// — names it "Time spent", because there the time is the answer.
  final String labelText;

  /// The number a field holds, whatever it is: 0 for empty, the number
  /// itself when it is over the ceiling, and the ceiling plus one when the
  /// text is not a number of minutes an int can hold.
  ///
  /// Digits too many for an int are not "no time": they are more minutes than
  /// the ceiling allows, and the field says so. Reading them as zero would let
  /// Done complete the Action and drop what the user typed without a word.
  static int rawMinutesOf(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    return int.tryParse(trimmed) ?? (kMaxEstimateMinutes + 1);
  }

  /// Whether the field holds a value over the ceiling.
  ///
  /// Such a value is not the same as an empty field: the empty field says
  /// "no time was logged", and this one says the time is too long. A caller
  /// that would write the minutes has to tell them apart, or it drops what
  /// the user typed without a word.
  static bool isOverCeiling(TextEditingController controller) =>
      rawMinutesOf(controller.text) > kMaxEstimateMinutes;

  @override
  State<LoggedTimeField> createState() => _LoggedTimeFieldState();
}

class _LoggedTimeFieldState extends State<LoggedTimeField> {
  /// The field's controller. The caller's when it passed one, ours when it
  /// did not.
  late TextEditingController _controller;

  /// Whether the controller is ours to dispose.
  late bool _ownsController;

  @override
  void initState() {
    super.initState();
    _adoptController();
    // The field is the truth about what it holds, including a clear from
    // outside: the error line has to go when the value does.
    _controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(LoggedTimeField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    _controller.removeListener(_onControllerChanged);
    if (_ownsController) _controller.dispose();
    _adoptController();
    _controller.addListener(_onControllerChanged);
  }

  void _adoptController() {
    final given = widget.controller;
    _ownsController = given == null;
    _controller = given ?? TextEditingController();
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(() {});
    widget.onChanged?.call(_controller.minutesOf());
  }

  /// Takes a quick pick: the field shows it, and the caller hears it.
  void _pick(int minutes) {
    _controller.text = '$minutes';
    _controller.selection =
        TextSelection.collapsed(offset: _controller.text.length);
  }

  @override
  Widget build(BuildContext context) {
    final overCeiling = LoggedTimeField.isOverCeiling(_controller);
    final ceilingLabel = formatMinutesLabel(kMaxEstimateMinutes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const Key('logged_time_field'),
          controller: _controller,
          enabled: widget.enabled,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: const TextStyle(fontSize: 14, height: 1.3),
          decoration: InputDecoration(
            isDense: true,
            labelText: widget.labelText,
            hintText: 'minutes',
            suffixText: 'min',
            errorText: overCeiling ? 'That is more than $ceilingLabel.' : null,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              'Quick picks',
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF6B7280),
              ),
            ),
            const SizedBox(width: 8),
            for (final minutes in const [15, 30, 60]) ...[
              ActionChip(
                key: Key('logged_time_quick_$minutes'),
                label: Text(formatMinutesLabel(minutes)),
                labelStyle: const TextStyle(fontSize: 12),
                visualDensity: VisualDensity.compact,
                onPressed: widget.enabled ? () => _pick(minutes) : null,
              ),
              const SizedBox(width: 6),
            ],
          ],
        ),
        if (widget.message != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              widget.message!,
              key: const Key('logged_time_message'),
              style: const TextStyle(
                fontSize: 12,
                height: 1.3,
                color: Color(0xFF4B5563),
              ),
            ),
          ),
      ],
    );
  }
}
