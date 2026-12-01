/// Laying the day timeline's overlapping pieces out in lanes.
///
/// Two things that overlap in time are drawn side by side, in lanes of the
/// column they share, so neither hides the other. The layout is a pure
/// function of the spans: the same spans always give the same lanes, and it
/// is the same function for the tiles and for the calendar events.
library;

/// One thing in a lane layout: the span of the column it takes, and whether it
/// is drawn on the right of the things it overlaps.
class LaneItem<K> {
  const LaneItem({
    required this.key,
    required this.top,
    required this.bottom,
    this.goesRight = false,
  });

  /// Names the thing, so the layout can be looked up by it.
  final K key;

  /// The top of its span, in pixels from the top of the column.
  final double top;

  /// The bottom of its span.
  final double bottom;

  /// Whether it is drawn on the right of the things it overlaps. A tile kept
  /// at the start of its window is drawn on the right, so the ordinary tile it
  /// covers stays the one on the left.
  final bool goesRight;

  /// Whether this item's span overlaps [other]'s. Spans that only touch do not
  /// overlap: one ends where the next begins.
  bool overlaps(LaneItem<K> other) =>
      top < other.bottom && other.top < bottom;
}

/// Where a thing is drawn: its lane, and how many lanes its cluster has.
class LaneSlot {
  const LaneSlot({required this.lane, required this.laneCount});

  /// The lane it is drawn in, counted from the left.
  final int lane;

  /// How many lanes its cluster has. Everything in a cluster is drawn a share
  /// of the column, so the cluster's pieces line up with one another.
  final int laneCount;
}

/// Where each item of [items] is drawn.
///
/// Items whose spans overlap, directly or through others, form a cluster and
/// are drawn side by side. Within a cluster the items that do not ask for the
/// right come first, by their top, and then the ones that do, by their top.
/// Each takes the lowest lane that holds nothing it overlaps, except that an
/// item asking for the right starts after the ordinary items it covers, so it
/// is always drawn to the right of them. A cluster's lane count is the number
/// of lanes it uses.
///
/// Items that overlap nothing are alone in their cluster and take the whole
/// column.
Map<K, LaneSlot> layOutLanes<K>(List<LaneItem<K>> items) {
  final slots = <K, LaneSlot>{};
  for (final cluster in _clusters(items)) {
    _layOutCluster(cluster, slots);
  }
  return slots;
}

/// The groups of items that overlap, directly or through others.
List<List<LaneItem<K>>> _clusters<K>(List<LaneItem<K>> items) {
  final sorted = [...items]..sort(_byTopThenBottom);
  final clusters = <List<LaneItem<K>>>[];
  var current = <LaneItem<K>>[];
  var currentBottom = double.negativeInfinity;
  for (final item in sorted) {
    // The item joins the cluster when it starts before the cluster's lowest
    // bottom: it then overlaps the item that reaches that far.
    if (current.isNotEmpty && item.top < currentBottom) {
      current.add(item);
      if (item.bottom > currentBottom) currentBottom = item.bottom;
      continue;
    }
    if (current.isNotEmpty) clusters.add(current);
    current = [item];
    currentBottom = item.bottom;
  }
  if (current.isNotEmpty) clusters.add(current);
  return clusters;
}

/// Lays one cluster out, and records where each of its items is drawn.
void _layOutCluster<K>(List<LaneItem<K>> cluster, Map<K, LaneSlot> slots) {
  final lanes = <List<LaneItem<K>>>[];
  // The items that do not ask for the right come first, so they take the
  // lanes on the left and leave the right to the ones that ask for it.
  final ordered = [...cluster]..sort((a, b) {
        final side = (a.goesRight ? 1 : 0).compareTo(b.goesRight ? 1 : 0);
        if (side != 0) return side;
        return _byTopThenBottom(a, b);
      });
  for (final item in ordered) {
    var lane = 0;
    if (item.goesRight) {
      // The item that asks for the right is drawn to the right of the
      // ordinary items it covers, so it starts after the last of them.
      for (var i = 0; i < lanes.length; i++) {
        for (final placed in lanes[i]) {
          if (!placed.goesRight && placed.overlaps(item)) {
            lane = i + 1 > lane ? i + 1 : lane;
          }
        }
      }
    }
    while (lane < lanes.length &&
        lanes[lane].any((placed) => placed.overlaps(item))) {
      lane++;
    }
    if (lane == lanes.length) lanes.add([]);
    lanes[lane].add(item);
  }
  for (var lane = 0; lane < lanes.length; lane++) {
    for (final item in lanes[lane]) {
      slots[item.key] = LaneSlot(lane: lane, laneCount: lanes.length);
    }
  }
}

int _byTopThenBottom(LaneItem<Object?> a, LaneItem<Object?> b) {
  final byTop = a.top.compareTo(b.top);
  return byTop != 0 ? byTop : a.bottom.compareTo(b.bottom);
}
