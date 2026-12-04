/// How much an Outcome matters to the user.
///
/// The stored number is a *rank from the top*: 1 always means "matters most",
/// however many levels there are. That keeps the column usable when the user
/// later chooses how many levels to have — the top level keeps its rank and
/// only the ones below it move.
///
/// A stored number outside the known ranks has no level. It stays stored
/// until the user picks one, so a row written by a future build is never
/// silently reinterpreted.
enum OutcomePriority {
  high(1, 'High'),
  medium(2, 'Medium'),
  low(3, 'Low');

  const OutcomePriority(this.storedRank, this.label);

  /// The number stored in `todos.priority`.
  final int storedRank;

  /// The word shown on the label, and read out by screen readers.
  final String label;

  /// The level stored as [rank], or null when there is none or the stored
  /// number is not one of the levels.
  static OutcomePriority? fromStoredRank(int? rank) {
    for (final level in OutcomePriority.values) {
      if (level.storedRank == rank) return level;
    }
    return null;
  }
}
