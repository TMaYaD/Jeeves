/// Whether [title] contains [term], ignoring case and the term's outer spaces.
///
/// The one rule every Outcome title search matches by: Daily Planning, Add to
/// Today's Plan and clarify's Outcome picker all call it, so a title one of
/// them finds is a title all of them find. Case is folded the way the app
/// folds it everywhere else, which is more than SQLite's `LIKE` folds: "Über
/// receipts" is found by "über".
library;

/// Whether [title] contains [term], ignoring case and the term's outer spaces.
bool outcomeTitleMatches(String title, String term) =>
    title.toLowerCase().contains(term.trim().toLowerCase());
