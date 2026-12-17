/// Where an Outcome waits: the default Someday/Maybe list, or one Sublist.
///
/// The default list is not a Sublist — it is the Someday/Maybe list of the
/// `maybe` Outcomes in no Sublist — so it is spelled as the absence of one
/// rather than as a Sublist of its own.
///
/// A choice is what the clarify card's Sublist chooser hands back. It travels
/// with the routing write, so the Sublist is linked in the same transaction as
/// the route it belongs to.
library;

/// The synced preference that holds the order of the Sublists: a JSON list of
/// Tag ids, last-writer-wins as a whole.
///
/// One preference, not a column on every Tag: two Devices reordering at once
/// produce one of the two orders, never a mix. A union would interleave the
/// two devices' orders instead of keeping one of them.
const kSublistOrderPrefKey = 'someday_sublist_order';

/// A choice of Sublist.
class SublistChoice {
  /// The default Someday/Maybe list: no Sublist.
  const SublistChoice.defaultList() : sublistTagId = null;

  /// The Sublist named by [sublistTagId].
  const SublistChoice.sublist(this.sublistTagId);

  /// The Sublist's Tag id, or null for the default Someday/Maybe list.
  final String? sublistTagId;

  /// Whether the choice is the default Someday/Maybe list.
  bool get isDefaultList => sublistTagId == null;

  @override
  bool operator ==(Object other) =>
      other is SublistChoice && other.sublistTagId == sublistTagId;

  @override
  int get hashCode => sublistTagId.hashCode;

  @override
  String toString() => isDefaultList
      ? 'SublistChoice.defaultList()'
      : 'SublistChoice($sublistTagId)';
}
