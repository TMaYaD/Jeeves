/// What one write of an Outcome's place did.
///
/// The write says what it did, and it says it from inside its own
/// transaction: a Folder deleted after the write landed is not a write that
/// failed, and a Folder that was already gone when the write ran is.
///
/// Organising is placing an Outcome in a Folder or a Sublist (CONTEXT.md).
/// It is not Clarification and stamps no `last_clarified_at`.
enum OrganisingOutcome {
  /// The write landed: the Outcome or Capture is in the Folder or Sublist the
  /// user chose, or was already there.
  organised,

  /// The chosen Folder or Sublist has gone: nothing was written, and the
  /// Outcome or Capture keeps the place it had.
  destinationGone,

  /// The Outcome or Capture has gone: there was nothing left to write for,
  /// and nobody left to tell.
  subjectGone,

  /// The write threw: nothing moved. The organising writers run in one
  /// transaction, so a throw leaves every Outcome where it was.
  failed,
}
