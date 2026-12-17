/// How clarifying a Capture is laid out: one question at a time, or every
/// field on one screen.
///
/// A user preference over the *same* clarify writes — both layouts end in the
/// same Outcome, Action, Blockers and clarified stamp, so toggling mid-stream
/// never changes stored data. Distinct from `ClarifyMode` (1-1 / n-m), which
/// decides how Captures map onto Outcomes.
library;

/// The `user_preferences` key the selected layout is stored under.
const kClarifyLayoutPrefKey = 'clarify_layout';

/// The two clarify layouts. Persisted by [name], so the wire values are
/// `guided` / `allOnOneScreen`.
enum ClarifyLayout {
  /// One question per screen. The shipped default.
  guided,

  /// Today's clarify card: every field and destination together.
  allOnOneScreen;

  /// Decodes a persisted value, falling back to [guided] for anything
  /// unrecognised, so a value from a future client degrades to the default.
  static ClarifyLayout fromString(String? value) =>
      ClarifyLayout.values.firstWhere(
        (layout) => layout.name == value,
        orElse: () => ClarifyLayout.guided,
      );
}
