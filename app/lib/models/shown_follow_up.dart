/// The follow-up a Waiting For sheet showed when it opened, and where it read
/// it from.
///
/// The follow-up date lives on the current Action's TimeContext. A sheet reads
/// it when it opens and offers to clear it; the route commits later, and a peer
/// can change the Action or its date in between. A removal therefore travels
/// with what the sheet showed, so the route can refuse to clear a date the user
/// never saw.
library;

/// The follow-up [date] a sheet showed, read from the Action [actionId].
class ShownFollowUp {
  const ShownFollowUp({required this.actionId, required this.date});

  /// The Outcome's current Action when the sheet opened.
  final String actionId;

  /// The follow-up date that Action carried.
  final DateTime date;
}
