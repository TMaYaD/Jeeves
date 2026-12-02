/// The chooser behind **Defer** (issues #1234 and #1235).
///
/// Deferring used to mean one thing: put the Outcome on Someday/Maybe, where
/// it is easily lost. Now it is a choice between the two ways a user can put
/// work aside — until a time, or with no date at all — so the re-clarify
/// prompt opens this sheet, and so does Evening Shutdown's Resolve Unfinished
/// card; the sheet answers with the choice.
///
/// The sheet **writes nothing**. It knows no routing type and no Action: it
/// hands back a [DeferChoice] and the surface that opened it applies the
/// answer its own way. That is what lets the two callers mean something
/// slightly different by the same sheet.
library;

import 'package:flutter/material.dart';

/// What the user chose to defer until.
enum DeferChoice {
  /// Put a time on the Outcome's next Action, so it stays on Next and is
  /// hidden from the Next List and Up Next until that time opens.
  timeContext,

  /// Put the Outcome down with no date: Someday/Maybe.
  someday,
}

/// Opens the Defer chooser and resolves to the choice made.
///
/// Null when the sheet was dismissed — barrier tap, swipe or system back.
/// Nothing is written either way.
///
/// [offerTimeContext] is false when the Outcome has no current Action to put
/// a time on: there would be nothing to time, so only Someday/Maybe is on
/// offer.
Future<DeferChoice?> showDeferChooser(
  BuildContext context, {
  bool offerTimeContext = true,
}) {
  return showModalBottomSheet<DeferChoice>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      // Sheets sit at 6px on the canonical 2/4/6 scale (DESIGN.md §Roundedness).
      borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
    ),
    builder: (_) => DeferChooserSheet(offerTimeContext: offerTimeContext),
  );
}

/// The chooser's body. Split from [showDeferChooser] so a test can mount it
/// without a Navigator.
class DeferChooserSheet extends StatelessWidget {
  const DeferChooserSheet({super.key, this.offerTimeContext = true});

  /// Whether the "Set a Time context" row is offered. False when there is no
  /// current Action to put a time on.
  final bool offerTimeContext;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle for affordance, as on the prompt sheet.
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
                'Defer until when?',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              const SizedBox(height: 16),
              if (offerTimeContext) ...[
                _DeferRow(
                  key: const Key('defer_chooser_time_context'),
                  icon: Icons.event_repeat_outlined,
                  color: const Color(0xFF0F766E),
                  label: 'Set a Time context',
                  subtitle: 'Stays on Next, hidden until its time opens',
                  onTap: () =>
                      Navigator.pop(context, DeferChoice.timeContext),
                ),
                const SizedBox(height: 8),
              ],
              _DeferRow(
                key: const Key('defer_chooser_someday'),
                icon: Icons.star_border,
                color: const Color(0xFF6B7280),
                label: 'Someday/Maybe',
                subtitle: 'Put it down with no date',
                onTap: () => Navigator.pop(context, DeferChoice.someday),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One row of the chooser: an icon, a label and a line saying what it means.
class _DeferRow extends StatelessWidget {
  const _DeferRow({
    super.key,
    required this.icon,
    required this.color,
    required this.label,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String label;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: ConstrainedBox(
        // At least a 48dp tap target (Material's minimum interactive
        // dimension), so a row is comfortably tappable.
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.3,
                        color: Color(0xFF6B7280),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
