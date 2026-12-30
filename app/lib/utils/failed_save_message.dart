/// The one copy of the failed-save message, so every surface that writes an
/// attribute reports a write that did not land the same way.
///
/// A write that **throws** is a save that did not land: the stored value is
/// unchanged, so the user is told to try again. A write that is *dropped* —
/// the Outcome is gone, or the Action is no longer the current one — is not a
/// failure: the guard returns without throwing, the choice is dropped on
/// purpose, and nothing is reported.
library;

/// The message shown when a write of [field] did not land.
///
/// [field] is the field as the user sees it — the chip's own label, or the
/// card's field name.
String failedSaveMessage(String field) =>
    failedActionMessage('save the $field');

/// The message shown when [action], a write the user asked for by name, did
/// not land: "pause the Habit", say.
String failedActionMessage(String action) => "Couldn't $action. Try again.";
