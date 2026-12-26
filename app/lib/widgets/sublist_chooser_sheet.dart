/// The chooser behind **Someday** (issues #1305 and #1521).
///
/// A user with Sublists wants to say *which* one when they put an Outcome
/// down, so wherever an Outcome goes to Someday this sheet opens instead of
/// routing straight to the default Someday/Maybe list. Surfaces reach it
/// through [askSublistForSomeday] or [askSublistForSomedayWithRef]. The rows are the default list, then each
/// Sublist in the order the user put them in, then a row that makes a new
/// one.
///
/// The sheet **writes nothing** but the Sublist it creates: it hands back a
/// [SublistChoice] and the surface that opened it applies the answer its own
/// way. Dismissing it hands back null, and the caller writes nothing at all.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/tag_dao.dart' show sublistTagType;
import '../database/gtd_database.dart';
import '../models/sublist_choice.dart';
import '../providers/auth_provider.dart';
import '../providers/database_provider.dart';
import '../providers/tags_provider.dart';
import 'filing_report.dart';

/// Opens the Sublist chooser and resolves to the choice made.
///
/// Null when the sheet was dismissed — barrier tap, swipe or system back.
/// Nothing is written either way.
///
/// [sublists] are the Sublists to offer, in the order the user put them in.
/// [currentSublistId] is the Sublist the Outcome is in now, if any; it is
/// preselected, and with none the default list is. [markCurrent] is false when
/// the choice is for several Outcomes at once: they have no one current
/// Sublist, so no row is preselected.
Future<SublistChoice?> showSublistChooser(
  BuildContext context, {
  required List<Tag> sublists,
  String? currentSublistId,
  bool markCurrent = true,
}) {
  return showModalBottomSheet<SublistChoice>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      // Sheets sit at 6px on the canonical 2/4/6 scale (DESIGN.md §Roundedness).
      borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
    ),
    builder: (_) => SublistChooserSheet(
      sublists: sublists,
      currentSublistId: currentSublistId,
      markCurrent: markCurrent,
    ),
  );
}

/// Asks which Sublist Outcomes going to Someday/Maybe should wait in.
///
/// - null: the user dismissed the chooser, or chose a Sublist that has since
///   gone (reported through [messenger]), or the chooser could not open
///   because the asking surface had closed or another sheet was over it. The
///   caller writes nothing: which Sublist was never answered.
/// - `(sublist: null)`: no Sublist exists, so nothing was asked. Route to
///   Someday without a Sublist; membership is left alone.
/// - `(sublist: choice)`: the user chose. Pass it to the routing write.
///
/// Either non-null answer is a whole verdict: write it even if the asking
/// surface has closed meanwhile, as it can while the Sublists are being read.
///
/// [outcomeId] preselects that Outcome's current Sublist; a Capture passes
/// none. Bulk passes `markCurrent: false`, see [showSublistChooser].
///
/// The Sublists are read once, here, rather than watched: the asking surface
/// holds no query open. [database] and [userId] are passed in because that
/// surface may unmount while the sheet is open.
Future<({SublistChoice? sublist})?> askSublistForSomeday(
  BuildContext context, {
  required GtdDatabase database,
  required String userId,
  ScaffoldMessengerState? messenger,
  String? outcomeId,
  bool markCurrent = true,
}) async {
  final sublists = await readOrderedSublistsFrom(database, userId);
  if (sublists.isEmpty) return (sublist: null);
  String? currentSublistId;
  if (outcomeId != null) {
    final links = await database.tagDao.sublistOfOutcomes({outcomeId});
    currentSublistId = links[outcomeId];
  }
  // The surface may have gone while the Sublists were read, or a second tap
  // may have opened the chooser already: ask once, over the surface that
  // asked.
  if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
    return null;
  }
  final choice = await showSublistChooser(
    context,
    sublists: sublists,
    currentSublistId: currentSublistId,
    markCurrent: markCurrent,
  );
  if (choice == null || !context.mounted) return null; // dismissed
  // A Sublist deleted while the chooser was open cannot hold the Outcome:
  // nothing is filed, and the Outcome keeps the Sublist it was in. The
  // routing write still falls back to the default list for the race that
  // remains between this check and the write (#1305) — the default list is
  // a choice like any other, and is never refused.
  if (!await database.tagDao.isLiveSublistTag(choice.sublistTagId)) {
    reportFilingDestinationGone(messenger, 'Sublist');
    return null;
  }
  return (sublist: choice);
}

/// [askSublistForSomeday] for a caller that holds a [WidgetRef]: the database
/// and the user id are read here, at the tap. A screen asks through this one,
/// since it reaches the database only through providers.
Future<({SublistChoice? sublist})?> askSublistForSomedayWithRef(
  BuildContext context,
  WidgetRef ref, {
  ScaffoldMessengerState? messenger,
  String? outcomeId,
}) =>
    askSublistForSomeday(
      context,
      database: ref.read(databaseProvider),
      userId: ref.read(currentUserIdProvider),
      messenger: messenger,
      outcomeId: outcomeId,
    );

/// The chooser's body. Split from [showSublistChooser] so a test can mount it
/// without a Navigator.
class SublistChooserSheet extends ConsumerStatefulWidget {
  const SublistChooserSheet({
    super.key,
    required this.sublists,
    this.currentSublistId,
    this.markCurrent = true,
  });

  /// The Sublists to offer, in the order the user put them in.
  final List<Tag> sublists;

  /// The Sublist the Outcome is in now, if any. Preselected.
  final String? currentSublistId;

  /// Whether a row is preselected at all.
  final bool markCurrent;

  @override
  ConsumerState<SublistChooserSheet> createState() =>
      _SublistChooserSheetState();
}

class _SublistChooserSheetState extends ConsumerState<SublistChooserSheet> {
  final _nameCtrl = TextEditingController();

  /// Whether the "make a new Sublist" field is open.
  bool _creating = false;

  /// Whether the new Sublist is being written, so a second tap cannot make
  /// two of them.
  bool _saving = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  /// Makes the Sublist the user named and picks it.
  ///
  /// The write is the only thing this sheet does: the link to the Outcome is
  /// the caller's, in the caller's own transaction.
  Future<void> _create() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      final tag =
          await ref.read(tagNotifierProvider).createTag(name, sublistTagType);
      if (!mounted) return;
      // The sheet may have been dismissed while the Sublist was being
      // written: the sheet is still mounted through the dismiss animation, so
      // a pop then lands on the route beneath — the clarify route, whose
      // answer is a different type — and the Sublist looks like it failed to
      // be made. Only pop when this sheet's route is still the current one
      // and is not on its way out.
      final route = ModalRoute.of(context);
      if (route == null || !route.isCurrent) return;
      final status = route.animation?.status;
      if (status == AnimationStatus.reverse ||
          status == AnimationStatus.dismissed) {
        return;
      }
      Navigator.of(context).pop(SublistChoice.sublist(tag.id));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not create the Sublist.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          // The keyboard inset is part of the bottom padding, so the name
          // field and the Create button stay above it.
          padding: EdgeInsets.fromLTRB(
            20,
            8,
            20,
            20 + MediaQuery.viewInsetsOf(context).bottom,
          ),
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
                'Move to Sublist',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              const SizedBox(height: 16),
              _SublistRow(
                key: const Key('sublist_chooser_default'),
                icon: Icons.star_border,
                color: const Color(0xFF6B7280),
                label: 'Someday/Maybe',
                subtitle: 'No Sublist',
                selected: widget.markCurrent && widget.currentSublistId == null,
                onTap: () => Navigator.of(
                  context,
                ).pop(const SublistChoice.defaultList()),
              ),
              for (final sublist in widget.sublists) ...[
                const SizedBox(height: 8),
                _SublistRow(
                  key: Key('sublist_chooser_${sublist.id}'),
                  icon: Icons.bookmark,
                  color: const Color(0xFF0F766E),
                  label: sublist.name,
                  selected: widget.markCurrent && widget.currentSublistId == sublist.id,
                  onTap: () => Navigator.of(
                    context,
                  ).pop(SublistChoice.sublist(sublist.id)),
                ),
              ],
              const SizedBox(height: 8),
              _SublistRow(
                key: const Key('sublist_chooser_new'),
                icon: Icons.add,
                color: const Color(0xFF6B7280),
                label: 'New Sublist…',
                onTap: () => setState(() => _creating = true),
              ),
              if (_creating) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('sublist_chooser_name_field'),
                        controller: _nameCtrl,
                        autofocus: true,
                        enabled: !_saving,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _create(),
                        decoration: const InputDecoration(
                          hintText: 'Sublist name',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      key: const Key('sublist_chooser_create'),
                      onPressed: _saving ? null : _create,
                      child: const Text('Create'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One row of the chooser: an icon, a label and a line saying what it means.
class _SublistRow extends StatelessWidget {
  const _SublistRow({
    super.key,
    required this.icon,
    required this.color,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.selected = false,
  });

  final IconData icon;
  final Color color;
  final String label;

  /// The line under the label, when the row has one to say.
  final String? subtitle;
  final VoidCallback onTap;

  /// Whether this is the Sublist the Outcome is in now.
  final bool selected;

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
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.3,
                          color: Color(0xFF6B7280),
                        ),
                      ),
                  ],
                ),
              ),
              if (selected)
                const Icon(Icons.check, size: 20, color: Color(0xFF0F766E)),
            ],
          ),
        ),
      ),
    );
  }
}
