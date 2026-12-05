/// One autosaved attribute of a clarify card: what the card *shows* and what
/// local storage is known to *hold*, kept apart so a failed write can put the
/// stored value back (#1259).
///
/// The two values are the same until the user picks something, and the card
/// used to keep them as one field plus a "baseline" that moved *before* the
/// write. That made a failed write invisible: both halves held a value that was
/// never stored, and the card showed it as if it had landed.
///
/// Three rules:
///
/// 1. A value arriving from storage always becomes the *stored* value. It also
///    becomes the *shown* value unless a save is in flight — a pick the user
///    has just made must not be overwritten by the stream's echo of the old
///    row.
/// 2. *Stored* moves to the picked value only after the write has landed.
/// 3. Only the **latest** pick of a field may put the shown value back or
///    report. Two quick taps overlap, and the failure of the first must not
///    undo — or complain about — the second.
///
/// Plain Dart, no Flutter import: the rules above are the whole behaviour, and
/// keeping them here is what lets a widget test assert them without a card.
class AutosavedField<T extends Object> {
  /// What the card renders, and a Capture's draft value.
  T? shown;

  /// The last value known to be in storage.
  T? _stored;

  /// The number of the most recent [save]. A save that is not the latest has
  /// been superseded by a newer pick and answers to nobody.
  int _latestSave = 0;

  /// Whether a [save] is in flight — a value from storage must not be shown
  /// while one is, or the stream's echo of the pre-pick row would wipe the
  /// pick off the screen.
  bool _saving = false;

  /// Seeds both halves from the row: nothing has been picked yet, so what is
  /// shown is what is stored.
  void seed(T? value) {
    shown = value;
    _stored = value;
  }

  /// Takes a value that arrived from storage. Returns whether [shown] changed,
  /// so the caller knows if it has to rebuild.
  ///
  /// The stored half always moves; the shown half only when no save is in
  /// flight and it would actually differ.
  bool adopt(T? incoming) {
    _stored = incoming;
    if (_saving || shown == incoming) return false;
    shown = incoming;
    return true;
  }

  /// Shows [picked] at once, then runs [write].
  ///
  /// [write] answers `true` when the value landed, `false` when the subject is
  /// gone (a deleted Outcome is not a failed save: nothing is put back and
  /// nothing is thrown), and throws when the write failed.
  ///
  /// A throw is rethrown only from the latest pick, which is the one whose
  /// failure the caller may report; by then [shown] is back at what storage
  /// holds. A superseded pick returns quietly whatever happened to it.
  Future<void> save(T? picked, Future<bool> Function() write) async {
    // Before the first await, so the caller can rebuild straight away and see
    // the pick.
    final number = ++_latestSave;
    shown = picked;
    _saving = true;

    final bool landed;
    try {
      landed = await write();
    } catch (_) {
      if (number != _latestSave) return;
      _saving = false;
      shown = _stored;
      rethrow;
    }

    // A landed write is a fact about storage even when a newer pick has since
    // started: it is what a failure of that newer pick must return to.
    if (landed) _stored = picked;
    if (number != _latestSave) return;
    _saving = false;
  }
}
