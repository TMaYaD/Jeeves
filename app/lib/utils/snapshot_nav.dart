/// Generic snapshot+index navigation primitive shared by the one-at-a-time
/// review flows in Daily Planning (inbox clarification, task review) and
/// Evening Shutdown (unfinished tasks).
///
/// Encodes the navigation skeleton agreed in #264:
/// - Snapshot loaded once at flow start (items == null until loaded).
/// - Index points at the current item.
/// - Back / forward / skip mutate only the index — pure navigation.
/// - A step may end its walk early with [skipRest], which jumps the cursor to
///   the end and remembers where it was, so Back returns to that item.
///
/// Action recording, revert, and per-flow side effects are intentionally
/// **not** modelled here — those shapes diverge across flows.
library;

class SnapshotNav<T> {
  const SnapshotNav({this.items, this.index = 0, this.skippedFromIndex});

  /// items == null means "not yet loaded".
  /// items == [] means "loaded and empty" (terminal).
  final List<T>? items;

  /// 0-based cursor into [items]. May equal [items.length] to mean
  /// "all items consumed" (terminal); never less than 0.
  final int index;

  /// The cursor position the walk was at when the user skipped the rest of
  /// the snapshot. Set by [skipRest]; [previous] returns to it, so Back
  /// from the end of a skipped walk lands on the Capture the user skipped
  /// from rather than on the last one in the snapshot.
  ///
  /// Null whenever the snapshot was walked item by item — the ordinary case.
  final int? skippedFromIndex;

  /// Convenience empty/unloaded sentinel for state defaults.
  static const SnapshotNav<Never> unloaded = SnapshotNav<Never>();

  bool get isLoaded => items != null;
  bool get isEmpty => items?.isEmpty ?? false;

  /// True when the snapshot is loaded and the index has reached or passed
  /// the end. Use to detect "all items resolved" / terminal-state UI.
  bool get isComplete => items != null && index >= items!.length;

  /// True when [previous] would move the cursor — i.e. the cursor is past
  /// the first item. Drives the enabled state of within-flow Back buttons.
  bool get canGoBack => index > 0;

  /// True when [next] would land on a real item — i.e. the snapshot is
  /// loaded and the cursor still points at an unconsumed entry. Drives
  /// Skip / Next affordances mid-flow.
  bool get canGoForward => items != null && index < items!.length;

  int get length => items?.length ?? 0;

  /// The item at [index], or null if not loaded / past the end.
  T? get current =>
      (items != null && index >= 0 && index < items!.length) ? items![index] : null;

  /// Replace the items list and reset the index to 0. Used by load.
  SnapshotNav<T> withItems(List<T> newItems) =>
      SnapshotNav<T>(items: newItems, index: 0);

  /// Increment the index by one. No bounds check — callers guard.
  SnapshotNav<T> next() => SnapshotNav<T>(
        items: items,
        index: index + 1,
        skippedFromIndex: skippedFromIndex,
      );

  /// End the walk: jump the cursor to the end of the snapshot, leaving every
  /// remaining item unconsumed. The item the cursor was on is remembered in
  /// [skippedFromIndex] so [previous] can return to it.
  SnapshotNav<T> skipRest() {
    final list = items;
    if (list == null) return this;
    // Already past the end: keep the origin an earlier skip recorded rather
    // than recording a position that is not an item.
    final origin = index < list.length ? index : skippedFromIndex;
    return SnapshotNav<T>(
      items: list,
      index: list.length,
      skippedFromIndex: origin,
    );
  }

  /// Decrement the index by one, clamped at 0.
  ///
  /// From the end of a **skipped** walk this returns to the item the user
  /// skipped from — the one they were looking at — rather than to the last
  /// item in the snapshot, and forgets the skipped origin so a second Back
  /// steps back one item at a time like any other.
  SnapshotNav<T> previous() {
    final list = items;
    final skipped = skippedFromIndex;
    if (list != null && skipped != null && index >= list.length) {
      return SnapshotNav<T>(items: list, index: skipped);
    }
    return SnapshotNav<T>(items: list, index: index > 0 ? index - 1 : 0);
  }

  /// General copy. `clearItems: true` resets [items] back to null
  /// (used on flow re-entry / shutdown reset).
  SnapshotNav<T> copyWith({
    List<T>? items,
    int? index,
    bool clearItems = false,
  }) =>
      SnapshotNav<T>(
        items: clearItems ? null : (items ?? this.items),
        index: clearItems ? 0 : (index ?? this.index),
        skippedFromIndex: clearItems ? null : skippedFromIndex,
      );

  @override
  bool operator ==(Object other) =>
      other is SnapshotNav<T> &&
      _listEquals(items, other.items) &&
      index == other.index &&
      skippedFromIndex == other.skippedFromIndex;

  @override
  int get hashCode => Object.hash(
        items == null ? null : Object.hashAll(items!),
        index,
        skippedFromIndex,
      );
}

bool _listEquals<T>(List<T>? a, List<T>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
