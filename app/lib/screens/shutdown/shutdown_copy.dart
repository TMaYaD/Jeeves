/// Every word the Evening Shutdown ceremony shows that a person wrote rather
/// than the data: the lines a refusal is said in. One file, so the ceremony's
/// lines are a one-file change.
library;

/// The line shown when a stated off-Plan stint cannot be written.
///
/// The user stated minutes for an Outcome that has no Action to hold them,
/// so the close is refused: nothing is committed, the session stays open and
/// the entries stay held. The line says what happened and what the user can
/// do about it.
const shutdownOffPlanTimeRefusedText =
    'That time could not be saved: the Outcome has no Action to hold it. '
    'Nothing was closed.';

/// The line shown when the session the ritual is for is no longer open.
///
/// The session was closed on another device, or a sync brought its close in,
/// while the ritual was open here — so the answers the user gave and the
/// time they stated cannot be written onto it. Nothing was committed, and the
/// entries stay held.
const shutdownSessionAlreadyClosedText =
    'This session has already closed, so your answers and the time you '
    'stated could not be saved.';

/// The lines that name what a close could not save.
///
/// One line per Outcome whose time was not written, so the naming grows
/// with the number of them. The name the user knows the Outcome by is in
/// the line; an Outcome with no name is named as one.
List<String> shutdownUnsavedDurationLines(
    Map<String, String> unsavedDurations) =>
    [
      for (final name in unsavedDurations.values)
        'The time for ${name.isEmpty ? 'an Outcome' : "'$name'"} was not saved.',
    ];
