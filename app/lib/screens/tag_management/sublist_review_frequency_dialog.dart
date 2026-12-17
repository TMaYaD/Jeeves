/// How often a Sublist is reviewed (issue #1306).
///
/// The dialog the Sublist's "Review" action opens. Three choices: Every week,
/// Every N weeks (2 to 52) and Never. The Sublist's current choice is
/// selected when the dialog opens, and Cancel writes nothing.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/gtd_database.dart' show Tag;
import '../../providers/sublist_review_provider.dart';
import '../../providers/synced_preferences_provider.dart';

/// The three ways a Sublist can be reviewed.
enum _ReviewChoice {
  /// Every week: in every Weekly Review, like the default list.
  weekly,

  /// Every N weeks: in a review once 7×N local calendar days have passed.
  everyNWeeks,

  /// Never: the Sublist stays browsable and the review leaves it out.
  never,
}

/// The shortest interval the number field accepts.
///
/// A week is the "Every week" choice, so the field starts at two.
const int _kMinIntervalWeeks = 2;

/// Asks how often a Sublist is reviewed, and writes the answer down.
///
/// The choice is the Sublist's own: each Sublist has a frequency of its own,
/// and the default Someday/Maybe list has none — it is reviewed in every
/// Weekly Review.
class SublistReviewFrequencyDialog extends ConsumerStatefulWidget {
  const SublistReviewFrequencyDialog({super.key, required this.tag});

  final Tag tag;

  @override
  ConsumerState<SublistReviewFrequencyDialog> createState() =>
      _SublistReviewFrequencyDialogState();
}

class _SublistReviewFrequencyDialogState
    extends ConsumerState<SublistReviewFrequencyDialog> {
  final TextEditingController _weeksController = TextEditingController();

  /// The choice the user is looking at. It starts at the Sublist's own
  /// frequency, once the preferences have been read.
  _ReviewChoice _choice = _ReviewChoice.weekly;

  /// Whether the stored frequency has been read yet.
  bool _readStored = false;

  /// Whether the user has chosen in this dialog.
  ///
  /// A choice the user made is theirs: the stored frequency arriving late
  /// must not overwrite it.
  bool _userChose = false;

  @override
  void initState() {
    super.initState();
    // The number field is what makes an interval valid, so the dialog has to
    // rebuild when it changes: otherwise Save would still be the button it
    // was before the number was typed.
    _weeksController.addListener(_onWeeksChanged);
  }

  void _onWeeksChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _weeksController.removeListener(_onWeeksChanged);
    _weeksController.dispose();
    super.dispose();
  }

  /// The frequency the dialog would write, or null when it cannot write one.
  ///
  /// The number field holds a number outside the range, so there is no
  /// frequency to write and Save stays disabled.
  int? get _everyWeeks => switch (_choice) {
        _ReviewChoice.weekly => kSublistReviewWeekly,
        _ReviewChoice.never => kSublistReviewNever,
        _ReviewChoice.everyNWeeks => _weeksInRange,
      };

  /// The weeks the number field holds, when it holds one in range.
  int? get _weeksInRange {
    final weeks = int.tryParse(_weeksController.text.trim());
    if (weeks == null) return null;
    if (weeks < _kMinIntervalWeeks || weeks > kSublistReviewMaxWeeks) {
      return null;
    }
    return weeks;
  }

  /// Whether the dialog can write the frequency down.
  ///
  /// It cannot until it has read the stored frequency, unless the user has
  /// chosen in this dialog: the dialog starts on a weekly one, and saving
  /// that before the stored one arrives would overwrite it with a default
  /// the user never chose. A choice the user made is theirs to save.
  bool get _canSave => (_readStored || _userChose) && _everyWeeks != null;

  @override
  Widget build(BuildContext context) {
    final preferences = ref.watch(syncedPreferencesProvider).value;
    if (preferences != null && !_readStored) {
      _readStored = true;
      // The stored frequency only opens the dialog on the Sublist's own
      // choice. A choice the user made while the preferences were still
      // loading is kept.
      if (!_userChose) _selectStored(preferences);
    }

    return AlertDialog(
      title: Text('Review "${widget.tag.name}"'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _ChoiceTile(
              label: 'Every week',
              selected: _choice == _ReviewChoice.weekly,
              onTap: () => setState(() {
                _userChose = true;
                _choice = _ReviewChoice.weekly;
              }),
            ),
            _ChoiceTile(
              label: 'Every N weeks',
              selected: _choice == _ReviewChoice.everyNWeeks,
              onTap: () => setState(() {
                _userChose = true;
                _choice = _ReviewChoice.everyNWeeks;
              }),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 16, right: 8, bottom: 8),
              child: TextField(
                key: const Key('sublist_review_weeks_field'),
                controller: _weeksController,
                enabled: _choice == _ReviewChoice.everyNWeeks,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Weeks between reviews',
                  helperText: '2 to 52',
                  isDense: true,
                ),
              ),
            ),
            _ChoiceTile(
              label: 'Never',
              selected: _choice == _ReviewChoice.never,
              onTap: () => setState(() {
                _userChose = true;
                _choice = _ReviewChoice.never;
              }),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _canSave ? _save : null,
          child: const Text('Save'),
        ),
      ],
    );
  }

  /// Puts the dialog on the Sublist's stored frequency.
  ///
  /// A frequency that was never set is a weekly one, and so is one that is
  /// out of range: the Sublist waits in every review rather than in none.
  void _selectStored(SyncedPreferences preferences) {
    final everyWeeks =
        sublistReviewEveryWeeks(preferences, widget.tag.id);
    if (everyWeeks == kSublistReviewNever) {
      _choice = _ReviewChoice.never;
      return;
    }
    if (everyWeeks == kSublistReviewWeekly) {
      _choice = _ReviewChoice.weekly;
      return;
    }
    _choice = _ReviewChoice.everyNWeeks;
    _weeksController.text = '$everyWeeks';
  }

  /// Writes the choice down, and closes the dialog.
  ///
  /// The dialog closes only once the write has landed: a failed write leaves
  /// it open, with the choice still in it, so the user can try again.
  Future<void> _save() async {
    final everyWeeks = _everyWeeks;
    if (everyWeeks == null) return;
    try {
      await setSublistReviewEveryWeeks(
        ref.read(syncedPreferencesProvider.notifier),
        widget.tag.id,
        everyWeeks,
      );
    } catch (error) {
      debugPrint(
          'SublistReviewFrequencyDialog: the frequency was not saved: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the review frequency.')),
      );
      return;
    }
    if (!mounted) return;
    Navigator.pop(context);
  }
}

/// One choice in the dialog: its name, and whether it is the chosen one.
class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        selected ? Icons.check_circle : Icons.radio_button_unchecked,
        color: selected ? const Color(0xFF1A1A2E) : const Color(0xFF9CA3AF),
      ),
      title: Text(
        label,
        style: const TextStyle(fontSize: 15, color: Color(0xFF374151)),
      ),
      onTap: onTap,
    );
  }
}
