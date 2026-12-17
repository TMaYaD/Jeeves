/// The search sheet that finds an existing Outcome to add a Capture to
/// (#1191), and the match row it shares with the n-m clarify surface.
///
/// The sheet writes nothing: it answers with the Outcome the user picked, and
/// the surface that opened it decides what happens next.
///
/// Offered the new-Outcome row as well (#1350), the sheet still writes
/// nothing: a title that names no Outcome leaves it as [PickedNewOutcome], and
/// the surface that opened it decides what becomes of it.
library;

import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../providers/database_provider.dart';
import '../services/clarification_service.dart';

const _labelGray = Color(0xFF9CA3AF);
const _textGray = Color(0xFF6B7280);

/// What the picker answered.
///
/// Either an Outcome that already exists, or a title the user typed that
/// names none — the two things the sheet can offer.
sealed class OutcomePick {
  const OutcomePick();
}

/// The user picked an Outcome that already exists.
class PickedExistingOutcome extends OutcomePick {
  const PickedExistingOutcome(this.outcome);

  /// The Outcome the user picked.
  final Todo outcome;
}

/// The user typed a title that names no Outcome, and offered to make one.
class PickedNewOutcome extends OutcomePick {
  const PickedNewOutcome(this.title);

  /// The title the user typed, trimmed.
  final String title;
}

/// Opens the picker and answers the Outcome the user picked; null when they
/// backed out.
///
/// [excludedOutcomeIds] are Outcomes the caller will not accept — the ones the
/// Capture already claims, which would be a no-op row.
///
/// [title] is the heading the sheet opens with. The default asks about
/// adding to an Outcome; a surface that asks a different question names
/// itself.
///
/// The sheet never offers to create an Outcome here — a caller that wants
/// that offer asks for it with [showOutcomeOrNewPickerSheet].
Future<Todo?> showOutcomePickerSheet(
  BuildContext context, {
  Set<String> excludedOutcomeIds = const {},
  String title = 'Add to an existing Outcome',
}) async {
  final pick = await showModalBottomSheet<OutcomePick>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    builder: (_) => OutcomePickerSheet(
      excludedOutcomeIds: excludedOutcomeIds,
      title: title,
    ),
  );
  // Only the existing pick can come back: this sheet offers no new Outcome.
  // The other arm is there for the type, not for a case that can happen.
  return switch (pick) {
    PickedExistingOutcome(:final outcome) => outcome,
    _ => null,
  };
}

/// Opens the picker and answers what the user chose: an Outcome that already
/// exists, or a title that names none and will become one (#1350).
///
/// The sheet writes nothing either way: the title leaves here as
/// [PickedNewOutcome], and the surface that opened it decides what becomes of
/// it.
Future<OutcomePick?> showOutcomeOrNewPickerSheet(
  BuildContext context, {
  Set<String> excludedOutcomeIds = const {},
  String title = 'Add to an existing Outcome',
}) {
  return showModalBottomSheet<OutcomePick>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    builder: (_) => OutcomePickerSheet(
      excludedOutcomeIds: excludedOutcomeIds,
      title: title,
      offerNewOutcome: true,
    ),
  );
}

/// One matching Outcome, as a tappable row.
///
/// Shared with the n-m clarify surface's own suggestions so a match looks and
/// answers the same wherever it is offered.
class OutcomeMatchTile extends StatelessWidget {
  const OutcomeMatchTile({
    super.key,
    required this.outcome,
    required this.onTap,
    this.enabled = true,
    this.subtitle,
  });

  final Todo outcome;
  final VoidCallback onTap;
  final bool enabled;

  /// A second line under the title, such as the Outcome's next action.
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: Key('outcome_match_${outcome.id}'),
      dense: true,
      leading: const Icon(Icons.link, size: 18, color: _textGray),
      title: Text(outcome.title, style: const TextStyle(fontSize: 14)),
      subtitle: subtitle == null
          ? null
          : Text(subtitle!, style: const TextStyle(fontSize: 12)),
      enabled: enabled,
      onTap: enabled ? onTap : null,
    );
  }
}

/// The row that offers to make an Outcome out of the typed title (#1350).
///
/// Shaped like [OutcomeMatchTile] — a leading icon where a match has its
/// link — so the two read as the same kind of answer.
class OutcomeNewTile extends StatelessWidget {
  const OutcomeNewTile({super.key, required this.title, required this.onTap});

  /// The title the user typed, trimmed.
  final String title;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: const Key('outcome_picker_new'),
      dense: true,
      leading: const Icon(Icons.add, size: 18, color: _textGray),
      title: Text('New Outcome "$title"', style: const TextStyle(fontSize: 14)),
      onTap: onTap,
    );
  }
}

/// The picker sheet: type, see the Outcomes whose title matches, tap one.
class OutcomePickerSheet extends StatelessWidget {
  const OutcomePickerSheet({
    super.key,
    this.excludedOutcomeIds = const {},
    this.title = 'Add to an existing Outcome',
    this.offerNewOutcome = false,
  });

  final Set<String> excludedOutcomeIds;

  /// The heading the sheet opens with.
  final String title;

  /// Whether a title that names no Outcome is offered as a new Outcome
  /// (#1350).
  ///
  /// Off by default: a caller that only wants an existing Outcome should not
  /// be offered one it did not ask for.
  final bool offerNewOutcome;

  @over  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
          left: 24,
          right: 24,
          top: 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            Flexible(
              child: OutcomeSearchBody(
                excludedOutcomeIds: excludedOutcomeIds,
                offerNewOutcome: offerNewOutcome,
                onPicked: (match) =>
                    Navigator.of(context).pop(PickedExistingOutcome(match)),
                onNewOutcome: (title) =>
                    Navigator.of(context).pop(PickedNewOutcome(title)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The search field and its matches, without a sheet around them: the sheet
/// above and the guided clarify flow's "Which Outcome is it about?" screen
/// both host it.
///
/// Writes nothing: a tap answers through [onPicked], or [onNewOutcome] for
/// the create row.
class OutcomeSearchBody extends ConsumerStatefulWidget {
  const OutcomeSearchBody({
    super.key,
    required this.onPicked,
    this.onNewOutcome,
    this.excludedOutcomeIds = const {},
    this.searchHint = "Part of the Outcome's title",
    this.showNextAction = false,
    this.offerNewOutcome = false,
  });

  final ValueChanged<Todo> onPicked;

  /// Answers the title typed when the create row is tapped (#1350).
  final ValueChanged<String>? onNewOutcome;
  final Set<String> excludedOutcomeIds;
  final String searchHint;

  /// Show each match's current Action under its title.
  final bool showNextAction;

  /// Whether a title that names no Outcome is offered as a new Outcome.
  final bool offerNewOutcome;

  @override
  ConsumerState<OutcomeSearchBody> createState() => _OutcomeSearchBodyState();
}

OutcomePickerSheetState extends ConsumerState<OutcomePickerSheet> {
  final TextEditingController _search = TextEditingController();

  /// Matches for the current query. Empty until something is typed.
  List<Todo> _matches = const [];

  /// The trimmed query the results belong to.
  String _query = '';

  /// Whether an open Outcome already carries the query's exact title.
  ///
  /// The create row is hidden then: the title is that Outcome's title, not a
  /// new one's. The check ignores the picker's exclusions — an Outcome the
  /// caller will not offer still carries its title, and a second Outcome with
  /// that title is the duplicate the row must not offer.
  bool _titleTaken = false;

  /// Monotonic token for the in-flight search, so a slow query for an earlier
  /// keystroke cannot overwrite the results of a later one.
  int _searchToken = 0;

  /// Set when the search itself fails, cleared when the next one starts.
  bool _failed = false;

  /// Whether a query has been typed at all — "no matches" is only an answer
  /// once there is a question.
  bool _searched = false;

  /// Whether the search for the current query is still running.
  ///
  /// While it runs, the sheet does not know yet whether an open Outcome
  /// carries the title the user typed, so it does not offer to make a new
  /// one: an offer made on the answer of an earlier search would create a
  /// second Outcome with a title that is already taken.
  bool _searching = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _onQueryChanged(String value) async {
    final query = value.trim();
    final token = ++_searchToken;
    if (query.isEmpty) {
      if (!mounted) return;
      setState(() {
        _matches = const [];
        _query = '';
        _titleTaken = false;
        _failed = false;
        _searched = false;
        _searching = false;
      });
      return;
    }
    final List<Todo> found;
    final bool titleTaken;
    setState(() {
      _searching = true;
    });
    try {
      final db = ref.read(databaseProvider);
      found = await db.todoDao.searchOutcomesByTitle(
        query,
        // Excluded in the query, not after it: the search caps its
        // results, so filtering afterwards could hide every eligible
        // match behind the excluded ones.
        excludedIds: widget.excludedOutcomeIds,
      );
      // Whether the title is taken is asked of every open Outcome, not only
      // of the ones on offer: an Outcome the caller leaves out still carries
      // its title. Only the callers that offer to make a new Outcome need to
      // know, and the others keep their one query.
      titleTaken = widget.offerNewOutcome
          ? await db.todoDao.openOutcomeTitled(query) != null
          : false;
    } catch (_) {
      if (!mounted || token != _searchToken) return;
      setState(() {
        _matches = const [];
        _titleTaken = false;
        _failed = true;
        _searched = true;
        _searching = false;
      });
      return;
    }
    if (!mounted || token != _searchToken) return;
    setState(() {
      _matches = found;
      _query = query;
      _titleTaken = titleTaken;
      _failed = false;
      _searched = true;
      _searching = false;
    });
  }

  /// Whether the create row is offered: a title was typed, the search for it
  /// has answered, and no open Outcome carries it.
  bool get _canCreateNew =>
      widget.offerNewOutcome &&
      _searched &&
      !_searching &&
      !_titleTaken &&
      _query.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const Key('outcome_picker_search'),
          controller: _search,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            isDense: true,
            labelText: 'Search',
            hintText: widget.searchHint,
            prefixIcon: const Icon(Icons.search, size: 18),
          ),
          onChanged: _onQueryChanged,
        ),
        const SizedBox(height: 8),
        if (_failed)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              "Couldn't search your Outcomes",
              style: TextStyle(color: _labelGray),
            ),
          )
        else
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // "No matching Outcomes" is an answer only when
                  // there is nothing else to offer: a title that will
                  // become an Outcome is an answer too. It is no answer
                  // at all while the search for the query is running.
                  if (_searched &&
                      !_searching &&
                      _matches.isEmpty &&
                      !_canCreateNew)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'No matching Outcomes',
                        style: TextStyle(color: _labelGray),
                      ),
                    ),
                  for (final match in _matches)
                    widget.showNextAction
                        ? _MatchWithNextAction(
                            outcome: match,
                            onTap: () => widget.onPicked(match),
                          )
                        : OutcomeMatchTile(
                            outcome: match,
                            onTap: () => widget.onPicked(match),
                          ),
                  if (_canCreateNew)
                    OutcomeNewTile(
                      title: _query,
                      onTap: () => widget.onNewOutcome?.call(_query),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// A match row that reads the Outcome's current Action for its subtitle.
class _MatchWithNextAction extends ConsumerWidget {
  const _MatchWithNextAction({required this.outcome, required this.onTap});

  final Todo outcome;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<Action?>(
      future: ref.read(clarificationServiceProvider).getCurrentAction(
        outcome.id,
      ),
      builder: (context, snapshot) => OutcomeMatchTile(
        outcome: outcome,
        onTap: onTap,
        subtitle: snapshot.data?.actionText,
      ),
    );
  }
}
