/// The text a Capture contributes to an existing Outcome's notes (#1191).
///
/// Pure, so the shape of the draft the user edits is pinned on its own: the
/// Outcome's notes as they are, a blank line, then the Capture's title and —
/// when it has any — its notes on the next line. With no notes on the Outcome
/// the draft is the Capture's text alone, with no leading blank lines.
library;

/// The draft text: [existingNotes] followed by the Capture's own text.
///
/// Everything is trimmed at the edges: an Outcome whose notes end in newlines
/// must not stack blank lines above the Capture's text, and a Capture's
/// half-typed trailing space must not become a line of its own.
String notesWithCaptureAdded({
  String? existingNotes,
  required String captureTitle,
  String? captureNotes,
}) {
  final title = captureTitle.trim();
  final notes = captureNotes?.trim() ?? '';
  final captureText = notes.isEmpty ? title : '$title\n$notes';
  final existing = existingNotes?.trimRight() ?? '';
  // A notes field holding only whitespace is the same as none at all.
  if (existing.trim().isEmpty) return captureText;
  return '$existing\n\n$captureText';
}
