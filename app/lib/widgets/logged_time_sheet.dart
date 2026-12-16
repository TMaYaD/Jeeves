/// The sheet behind **Log time** in Evening Shutdown (issue #1349).
///
/// Some days are worked without a Sprint or a Focus Session, so nothing
/// measures them. When the user says they spent time on an Outcome the day
/// never planned, this sheet asks how long: the Outcome's name, a Time spent
/// field, and a Log time button.
///
/// The sheet **writes nothing**. It answers with the minutes the user typed,
/// or null when the sheet was dismissed; the surface that opened it holds the
/// entry until Close Day writes it.
library;

import 'package:flutter/material.dart';

import 'logged_time_field.dart';

/// Opens the sheet and answers the minutes the user typed; null when they
/// backed out.
///
/// [outcomeTitle] is the Outcome's name, so the user can see which work the
/// time belongs to while they type it.
Future<int?> showLoggedTimeSheet(
  BuildContext context, {
  required String outcomeTitle,
}) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      // Sheets sit at 6px on the canonical 2/4/6 scale (DESIGN.md §Roundedness).
      borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
    ),
    builder: (_) => LoggedTimeSheet(outcomeTitle: outcomeTitle),
  );
}

/// The sheet's body. Split from [showLoggedTimeSheet] so a test can mount it
/// without a Navigator.
class LoggedTimeSheet extends StatefulWidget {
  const LoggedTimeSheet({super.key, required this.outcomeTitle});

  /// The Outcome the time belongs to.
  final String outcomeTitle;

  @override
  State<LoggedTimeSheet> createState() => _LoggedTimeSheetState();
}

class _LoggedTimeSheetState extends State<LoggedTimeSheet> {
  /// The minutes the user typed.
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// The minutes the field holds, or null when it holds none worth writing.
  ///
  /// A value past the ceiling is not "no time": the field says so, and the
  /// button refuses it rather than taking it for none and losing it without a
  /// word.
  int? get _minutes => _controller.minutesOf();

  @override
  Widget build(BuildContext context) {
    final minutes = _minutes;
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            8,
            20,
            20 + MediaQuery.of(context).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle for affordance, as on the Defer chooser.
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE5E7EB),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const Text(
                'How long did you spend on it?',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                widget.outcomeTitle,
                key: const Key('logged_time_sheet_outcome_title'),
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.3,
                  color: Color(0xFF6B7280),
                ),
              ),
              const SizedBox(height: 16),
              LoggedTimeField(
                controller: _controller,
                labelText: 'Time spent',
                // The button's state follows the field's, so the sheet
                // rebuilds when the value changes.
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const Key('logged_time_sheet_log_time'),
                  // The button takes no tap while the field holds no minutes:
                  // there is nothing to log.
                  onPressed: minutes == null
                      ? null
                      : () => Navigator.of(context).pop(minutes),
                  child: const Text('Log time'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
