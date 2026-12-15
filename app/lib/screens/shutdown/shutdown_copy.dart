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
