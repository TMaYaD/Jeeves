/// The search sheet that finds an existing Outcome to add a Capture to
/// (#1191), and the match row it shares with the n-m clarify surface.
///
/// The sheet writes nothing: it answers with the Outcome the user picked, and
/// the surface that opened it decides what happens next.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../providers/database_provider.dart';

const _labelGray = Color(0xFF9CA3AF);
const _textGray = Color(0xFF6B7280);

/// Opens the picker and answers the Outcome the user picked; null when they
/// backed out.
///
/// [excludedOutcomeIds] are Outcomes the caller will not accept — the ones the
/// Capture already claims, which would be a no-op row.
///
/// [title] is the heading the sheet opens with. The default asks about
/// adding to an Outcome; a surface that asks a different question names
/// itself.
Future<Todo?> showOutcomePickerSheet(
  BuildContext context, {
  Set<String> excludedOutcomeIds = const {},
  String title = 'Add to an existing Outcome',
}) {
  return showModalBottomSheet<Todo>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    builder: (_) => OutcomePickerSheet(
      excludedOutcomeIds: excludedOutcomeIds,
      title: title,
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
  });

  final Todo outcome;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: Key('outcome_match_${outcome.id}'),
      dense: true,
      leading: const Icon(Icons.link, size: 18, color: _textGray),
      title: Text(outcome.title, style: const TextStyle(fontSize: 14)),
      enabled: enabled,
      onTap: enabled ? onTap : null,
    );
  }
}

/// The picker sheet: type, see the Outcomes whose title matches, tap one.
class OutcomePickerSheet extends ConsumerStatefulWidget {
  const OutcomePickerSheet({
    super.key,
    this.excludedOutcomeIds = const {},
    this.title = 'Add to an existing Outcome',
  });

  final Set<String> excludedOutcomeIds;

  /// The heading the sheet opens with.
  final String title;

  @override
  ConsumerState<OutcomePickerSheet> createState() => _OutcomePickerSheetState();
}

class _OutcomePickerSheetState extends ConsumerState<OutcomePickerSheet> {
  final TextEditingController _search = TextEditingController();

  /// Matches for the current query. Empty until something is typed.
  List<Todo> _matches = const [];

  /// Monotonic token for the in-flight search, so a slow query for an earlier
  /// keystroke cannot overwrite the results of a later one.
  int _searchToken = 0;

  /// Set when the search itself fails, cleared when the next one starts.
  bool _failed = false;

  /// Whether a query has been typed at all — "no matches" is only an answer
  /// once there is a question.
  bool _searched = false;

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
        _failed = false;
        _searched = false;
      });
      return;
    }
    final List<Todo> found;
    try {
      found = await ref
          .read(databaseProvider)
          .todoDao
          .searchOutcomesByTitle(
            query,
            // Excluded in the query, not after it: the search caps its
            // results, so filtering afterwards could hide every eligible
            // match behind the excluded ones.
            excludedIds: widget.excludedOutcomeIds,
          );
    } catch (_) {
      if (!mounted || token != _searchToken) return;
      setState(() {
        _matches = const [];
        _failed = true;
        _searched = true;
      });
      return;
    }
    if (!mounted || token != _searchToken) return;
    setState(() {
      _matches = found;
      _failed = false;
      _searched = true;
    });
  }

  @override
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
              widget.title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('outcome_picker_search'),
              controller: _search,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'Search',
                hintText: 'Part of the Outcome\'s title',
                prefixIcon: Icon(Icons.search, size: 18),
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
            else if (_searched && _matches.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'No matching Outcomes',
                  style: TextStyle(color: _labelGray),
                ),
              )
            else
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final match in _matches)
                        OutcomeMatchTile(
                          outcome: match,
                          onTap: () => Navigator.of(context).pop(match),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
