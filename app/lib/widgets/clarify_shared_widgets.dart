/// Shared *field* widgets for the clarification flow — the labels, energy
/// picker and estimate chips [ClarifyCard] renders above its action bar, and
/// which the n-m New Outcome form and the Plan section's action sheet reuse.
///
/// Routing buttons are **not** here: those come from [ProcessToHandlers], the
/// single canonical action bar, which owns the writes as well as the copy.
/// [ClarifyDestinationButton] survives for the one affordance the card renders
/// that is not a routing verdict — "Make it a Habit". Consolidating it with
/// `ProcessToHandlers`' own button (they are near-identical) is a follow-up.
library;

import 'package:flutter/material.dart';

import '../models/estimate.dart' show kEstimateOptionsMinutes;
import '../models/outcome_priority.dart';
import 'meta_chip.dart';
import 'priority_label.dart';
import 'state_surfaces.dart';
import 'timeboxed_glyph.dart';

export '../models/estimate.dart' show kEstimateOptionsMinutes;

const _labelGray = Color(0xFF9CA3AF);
const _textGray = Color(0xFF6B7280);
const _borderGray = Color(0xFFD1D5DB);
const _chipBlue = Color(0xFF2563EB);
const _energyLowColor = Color(0xFF16A34A);
const _energyMediumColor = Color(0xFFF59E0B);
const _energyHighColor = Color(0xFFDC2626);

// Canonical radii scale (docs/DESIGN.md § Roundedness): 2px buttons, 4px
// chips/tags/inputs. Mirrors the file-local consts in
// capture_outcomes_section.dart.
const _radiusButton = BorderRadius.all(Radius.circular(2));
const _radiusChip = BorderRadius.all(Radius.circular(4));

/// One option of a clarify picker: what focus, keyboard, tapping and a screen
/// reader all act on.
///
/// Every picker here draws its option as an [AnimatedContainer] and hands it
/// over as [child]; this widget owns everything else, so all three pickers
/// behave the same way:
///
/// - **Focus.** The option is a tab stop, and the focused one wears an ink
///   ring just outside its border ([docs/DESIGN.md] § Component contracts).
///   The ring follows the focus *highlight*, so it shows for keyboard use
///   only, and a tap never requests focus — a tap leaves the focus where it
///   was, because the card's text fields save when they lose it.
/// - **Keyboard.** Enter and Space choose the focused option, which is what
///   tapping it does: it chooses the option, or clears it when it is already
///   chosen. Both activation intents are handled: Flutter maps Enter and
///   Space to [ActivateIntent] everywhere except on the web, where Enter
///   maps to [ButtonActivateIntent].
/// - **Screen readers.** One node announces the label, that it is a button,
///   and whether it is chosen. The children's own semantics are dropped, so
///   the tap action is declared here as well as on the gesture that carries
///   it; the focus detector's "focusable" and "focused" state merges into
///   this node.
class _ClarifyOption extends StatefulWidget {
  const _ClarifyOption({
    required this.semanticsLabel,
    required this.selected,
    required this.onTap,
    required this.child,
  });

  final String semanticsLabel;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_ClarifyOption> createState() => _ClarifyOptionState();
}

class _ClarifyOptionState extends State<_ClarifyOption> {
  bool _showFocusRing = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      label: widget.semanticsLabel,
      selected: widget.selected,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (show) => setState(() => _showFocusRing = show),
        child: ExcludeSemantics(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                widget.child,
                if (_showFocusRing)
                  const Positioned(
                    left: -4,
                    top: -4,
                    right: -4,
                    bottom: -4,
                    child: DecoratedBox(
                      key: Key('clarify_option_focus_ring'),
                      decoration: BoxDecoration(
                        border: Border.fromBorderSide(
                          BorderSide(color: priorityInkColor, width: 2),
                        ),
                        borderRadius: BorderRadius.all(Radius.circular(6)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ClarifyFieldLabel extends StatelessWidget {
  const ClarifyFieldLabel(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.2,
        color: _labelGray,
      ),
    );
  }
}

/// The DUE DATE field of the clarify surfaces: a button that shows the date
/// in the shared format — `Nov 9, 2026` — or `Set date`, and a × that clears
/// it while one is set.
///
/// One widget for the clarify card, the New Outcome form and guided
/// clarify's last question, so the three read the same way: a date that
/// looked one way on one surface and another on the other was surfaces
/// drifting apart, which is what this field exists to prevent.
///
/// The host opens its own picker and holds the value: the field only says
/// what is set and asks for a change. The picker is therefore free to change
/// without this field changing with it.
class ClarifyDueDateField extends StatelessWidget {
  const ClarifyDueDateField({
    super.key,
    required this.dueDate,
    required this.onPick,
    required this.onClear,
    this.enabled = true,
  });

  /// The date that is set, or null while none is.
  final DateTime? dueDate;

  /// Asks the host to open its picker.
  final VoidCallback onPick;

  /// Asks the host to clear the date.
  final VoidCallback onClear;

  /// False disables both buttons — the New Outcome form while it is locked
  /// for a write.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final hasDate = dueDate != null;
    return Row(
      // The field takes only the width its children need, so a host that
      // starts it at its left keeps it there; the button gives way when the
      // host is narrower than that, rather than pushing the × out of it.
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: OutlinedButton.icon(
            onPressed: enabled ? onPick : null,
            icon: const Icon(Icons.calendar_today_outlined, size: 16),
            label: Text(hasDate ? formatDueDateLabel(dueDate!) : 'Set date'),
            style: OutlinedButton.styleFrom(
              foregroundColor: hasDate ? _chipBlue : _textGray,
            ),
          ),
        ),
        if (hasDate) ...[
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            color: _labelGray,
            tooltip: 'Clear date',
            onPressed: enabled ? onClear : null,
          ),
        ],
      ],
    );
  }
}

class ClarifyEnergyPicker extends StatelessWidget {
  const ClarifyEnergyPicker({
    super.key,
    required this.selected,
    required this.onSelect,
  });

  final String? selected;
  final void Function(String?) onSelect;

  static const _levels = [
    ('low', 'Low', _energyLowColor),
    ('medium', 'Medium', _energyMediumColor),
    ('high', 'High', _energyHighColor),
  ];

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _levels.map(((String, String, Color) level) {
        final (value, label, color) = level;
        final isSelected = selected == value;
        return _ClarifyOption(
          semanticsLabel: label,
          selected: isSelected,
          onTap: () => onSelect(isSelected ? null : value),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: isSelected ? color.withValues(alpha: 0.1) : Colors.transparent,
              border: Border.all(
                color: isSelected ? color : _borderGray,
                width: isSelected ? 2 : 1,
              ),
              borderRadius: _radiusChip,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? color : _textGray,
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

/// The Priority picker: High, Medium or Low, or none.
///
/// Tapping the selected option clears it, as the energy picker's does. The
/// selected option wears the level's own colour, so the control reads the
/// same way the label does on a row.
class ClarifyPriorityPicker extends StatelessWidget {
  const ClarifyPriorityPicker({
    super.key,
    required this.selected,
    required this.onSelect,
  });

  final OutcomePriority? selected;
  final ValueChanged<OutcomePriority?> onSelect;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final level in OutcomePriority.values) _option(level),
      ],
    );
  }

  Widget _option(OutcomePriority level) {
    final isSelected = selected == level;
    final fill = priorityFillColor(level);
    void select() => onSelect(isSelected ? null : level);

    return _ClarifyOption(
      semanticsLabel: 'Priority: ${level.label}',
      selected: isSelected,
      onTap: select,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? fill : Colors.transparent,
          border: Border.all(
            color: isSelected ? priorityInkColor : _borderGray,
            width: isSelected ? 2 : 1,
          ),
          borderRadius: _radiusChip,
        ),
        child: Text(
          level.label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            color: isSelected ? priorityInkColor : _textGray,
          ),
        ),
      ),
    );
  }
}

/// The shared estimate picker: the coarse options in one row.
///
/// The seven coarse presets, plus the stored estimate when it is not one of
/// them. An estimate set with Task detail's stepper — 45m, say — reads as
/// set here too, rather than as no estimate at all, so every surface that
/// edits an estimate shows the same value for the same Outcome.
///
/// All the options share one row at every width: each chip takes an equal
/// share of the row and its label shrinks to fit rather than wrapping, so the
/// picker cannot overflow on a narrow screen.
class ClarifyEstimatePicker extends StatelessWidget {
  const ClarifyEstimatePicker({
    super.key,
    required this.selectedMinutes,
    required this.onSelect,
    this.timeboxed = false,
  });

  final int? selectedMinutes;
  final ValueChanged<int?> onSelect;

  /// Whether the stored estimate is a limit: the Outcome's current Action is
  /// Timeboxed.
  ///
  /// The chosen chip then carries the Timeboxed mark, the same one Task
  /// detail and Peek put after the estimate. Clarify shows the limit; it does
  /// not switch it — the estimate sheet on Task detail and Peek does that.
  final bool timeboxed;

  @override
  Widget build(BuildContext context) {
    // The presets, plus the stored estimate when it is not one of them. The
    // extra chip sits among the presets in order, so the row still reads as
    // one ascending ladder.
    final stored = selectedMinutes;
    final options = <int>[
      ...kEstimateOptionsMinutes,
      if (stored != null && !kEstimateOptionsMinutes.contains(stored)) stored,
    ]..sort();

    return Row(
      // The chips are aligned to the top of the row. Every chip has the same
      // height, because a compact chip's label sits in a box of a fixed height.
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, minutes) in options.indexed) ...[
          // The gap keeps the focus ring, which extends 4dp outside a chip,
          // clear of the next chip.
          if (index > 0) const SizedBox(width: 6),
          Expanded(
            // Each chip is keyed by the estimate it holds. The extra chip
            // for a stored estimate comes and goes, and the chips that stay
            // move along the row when it goes. Keyed by the estimate, they
            // keep their own state — the keyboard focus and the chosen chip's
            // fill — instead of taking over the state of the chip that left.
            key: ValueKey(minutes),
            child: ClarifyEstimateChip(
              compact: true,
              label: formatMinutesLabel(minutes),
              selected: selectedMinutes == minutes,
              // Only the chosen estimate is the limit, so only it is marked.
              timeboxed: timeboxed && selectedMinutes == minutes,
              onTap: () => onSelect(selectedMinutes == minutes ? null : minutes),
            ),
          ),
        ],
      ],
    );
  }
}

class ClarifyEstimateChip extends StatelessWidget {
  const ClarifyEstimateChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
    this.timeboxed = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Whether the chip takes only the share of a row it is given.
  ///
  /// A compact chip shrinks its label to fit, so a row of chips of any number
  /// fits the width it is given. Its label sits in a box whose height depends
  /// on the text scale only, so every compact chip is exactly as tall as its
  /// neighbours however much one of the labels had to shrink. A chip that is
  /// not compact keeps its own padding and its label's natural size.
  final bool compact;

  /// Whether this estimate is a limit rather than a guess.
  ///
  /// The chip then wears the Timeboxed mark after its label, the same one
  /// Task detail and Peek put after the estimate: an estimate that is a limit
  /// is not a guess, and the line under the clock is the whole of the
  /// difference.
  final bool timeboxed;

  @override
  Widget build(BuildContext context) {
    final scaledFontSize = MediaQuery.textScalerOf(context).scale(13);
    final text = Text(
      label,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: selected ? Colors.white : _textGray,
      ),
    );
    // The mark sits inside the chip's own label, so a compact chip shrinks it
    // with the label it belongs to.
    final labelContent = timeboxed
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              text,
              const SizedBox(width: 4),
              TimeboxedGlyph(
                size: 12,
                color: selected ? Colors.white : _chipBlue,
                // The chip's own semantics node says what the estimate is, so
                // the mark needs no label of its own.
                semanticLabel: null,
              ),
            ],
          )
        : text;
    final labelBox = compact
        ? SizedBox(
            // A fixed height for the label box. A label that had to shrink to
            // fit its share of the row then does not make its chip shorter
            // than its neighbours. The height follows the text scale, so a
            // larger text gets a taller chip.
            width: double.infinity,
            height: scaledFontSize * _compactLabelHeightFactor,
            // The FittedBox fills the box and centres the label in it, so the
            // label sits in the middle of the chip.
            child: FittedBox(fit: BoxFit.scaleDown, child: labelContent),
          )
        : labelContent;
    return _ClarifyOption(
      semanticsLabel: timeboxed ? '$label, Timeboxed' : label,
      selected: selected,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: EdgeInsets.symmetric(horizontal: compact ? 2 : 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? _chipBlue : Colors.transparent,
          border: Border.all(
            color: selected ? _chipBlue : _borderGray,
          ),
          borderRadius: _radiusChip,
        ),
        child: labelBox,
      ),
    );
  }
}

/// The height of a compact chip's label box, as a multiple of the font size.
const double _compactLabelHeightFactor = 1.4;


class ClarifyDestinationButton extends StatelessWidget {
  const ClarifyDestinationButton({
    super.key,
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
    this.enabled = true,
    this.isPreviouslySelected = false,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final bool enabled;

  /// When true, the button shows a stronger border and light background tint
  /// to indicate it was the previously chosen routing for this item.
  final bool isPreviouslySelected;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: enabled ? onTap : null,
      icon: Icon(icon, size: 18, color: enabled ? color : color.withValues(alpha: 0.38)),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        backgroundColor: isPreviouslySelected ? color.withValues(alpha: 0.08) : null,
        side: BorderSide(
          color: isPreviouslySelected
              ? color
              : color.withValues(alpha: enabled ? 0.4 : 0.2),
          width: isPreviouslySelected ? 2.0 : 1.0,
        ),
        alignment: Alignment.centerLeft,
        minimumSize: const Size.fromHeight(44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: _radiusButton),
      ),
    );
  }
}

/// **Add to an existing Outcome** — the clarify-time destination that puts a
/// Capture's text into the notes of work that already exists (#1191).
///
/// One widget so its label, icon and colour exist once: the 1-1 card and the
/// n-m section both draw it, and a destination that looked different on the
/// two surfaces would read as two different acts.
class AddToExistingOutcomeButton extends StatelessWidget {
  const AddToExistingOutcomeButton({
    super.key,
    required this.onTap,
    this.enabled = true,
  });

  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return ClarifyDestinationButton(
      label: 'Add to an existing Outcome',
      icon: Icons.notes,
      color: const Color(0xFF0F766E),
      enabled: enabled,
      onTap: onTap,
    );
  }
}

/// What a clarify surface renders once its subject is gone from local storage.
///
/// Deliberately says nothing about *why* it is gone. A clarify surface reads
/// the local row and cannot tell a delete made on this device from one
/// replicated in from another — "the row is no longer there" is the whole
/// signal it has (ARCHITECTURE.md § Sync Engine — the UI's contract is with
/// the local row).
///
/// Built on [EmptySurface] so a clarify subject that is gone and a list with
/// nothing in it read as the same thing, because to the user they are.
///
/// [cta] is the way out. Callsites reached as their own route supply one —
/// a pushed clarify screen has no other exit once its fields are gone. The
/// shared ceremony step supplies one too: **Continue**, which moves on to
/// the next Capture, so a Capture deleted mid-sitting does not strand the
/// walk.
class ClarifySubjectMissing extends StatelessWidget {
  const ClarifySubjectMissing({super.key, this.cta});

  final Widget? cta;

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: const Key('clarify_subject_missing'),
      child: EmptySurface(
        icon: Icons.inventory_2_outlined,
        title: 'This item is no longer here',
        subtitle: 'It was removed while you had it open, so there is '
            'nothing left to clarify.',
        cta: cta,
      ),
    );
  }
}
