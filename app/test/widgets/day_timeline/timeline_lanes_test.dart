import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/widgets/day_timeline/timeline_lanes.dart';

LaneItem<String> _item(String key, double top, double bottom,
        {bool goesRight = false}) =>
    LaneItem(key: key, top: top, bottom: bottom, goesRight: goesRight);

void main() {
  test('an item that overlaps nothing keeps the whole column', () {
    final slots = layOutLanes([_item('a', 0, 10)]);

    expect(slots['a']!.lane, 0);
    expect(slots['a']!.laneCount, 1);
  });

  test('three items that overlap each other take a lane each', () {
    final slots = layOutLanes([
      _item('a', 0, 20),
      _item('b', 5, 25),
      _item('c', 10, 30),
    ]);

    expect(slots['a']!.lane, 0);
    expect(slots['b']!.lane, 1);
    expect(slots['c']!.lane, 2);
    expect(slots['a']!.laneCount, 3);
    expect(slots['b']!.laneCount, 3);
    expect(slots['c']!.laneCount, 3);
  });

  test('a chain of overlaps is one cluster, and the ends share a lane', () {
    // A overlaps B, B overlaps C, A and C only touch.
    final slots = layOutLanes([
      _item('a', 0, 10),
      _item('b', 5, 15),
      _item('c', 10, 20),
    ]);

    expect(slots['a']!.laneCount, 2);
    expect(slots['b']!.laneCount, 2);
    expect(slots['c']!.laneCount, 2);
    expect(slots['a']!.lane, slots['c']!.lane,
        reason: 'the two ends do not overlap, so they share a lane');
    expect(slots['b']!.lane, isNot(slots['a']!.lane));
  });

  test('items that only touch do not overlap', () {
    final slots = layOutLanes([
      _item('a', 0, 10),
      _item('b', 10, 20),
    ]);

    expect(slots['a']!.laneCount, 1);
    expect(slots['b']!.laneCount, 1);
    expect(slots['a']!.lane, slots['b']!.lane);
  });

  test('an item that asks for the right lands right of an ordinary one', () {
    // The ordinary item starts later and overlaps the kept one.
    final slots = layOutLanes([
      _item('kept', 0, 20, goesRight: true),
      _item('plain', 10, 30),
    ]);

    expect(slots['plain']!.lane, 0);
    expect(slots['kept']!.lane, 1);
    expect(slots['kept']!.laneCount, 2);
  });

  test('an item that asks for the right lands right of the ordinary one it '
      'covers, even when that one is in a later lane', () {
    // A and B overlap each other, so B is in the lane beside A. The kept
    // item covers B but not A, so it lands in A's lane, on the left of the
    // tile it covers.
    final slots = layOutLanes([
      _item('a', 0, 10),
      _item('b', 5, 30),
      _item('kept', 12, 20, goesRight: true),
    ]);

    expect(slots['kept']!.lane, greaterThan(slots['b']!.lane),
        reason: 'the kept item is on the right of the ordinary one it covers');
  });

  test('two items that ask for the right take the right lanes in order', () {
    final slots = layOutLanes([
      _item('kept1', 0, 20, goesRight: true),
      _item('kept2', 0, 20, goesRight: true),
      _item('plain', 5, 25),
    ]);

    expect(slots['plain']!.lane, 0);
    expect(slots['kept1']!.lane, 1);
    expect(slots['kept2']!.lane, 2);
    expect(slots['kept1']!.laneCount, 3);
  });

  test('an item that asks for the right and overlaps nothing keeps the column',
      () {
    final slots = layOutLanes([
      _item('kept', 0, 10, goesRight: true),
      _item('plain', 20, 30),
    ]);

    expect(slots['kept']!.laneCount, 1);
    expect(slots['plain']!.laneCount, 1);
  });

  test('the layout does not depend on the order of the items', () {
    final slots = layOutLanes([
      _item('c', 10, 30),
      _item('a', 0, 20),
      _item('b', 5, 25),
    ]);

    expect(slots['a']!.lane, 0);
    expect(slots['b']!.lane, 1);
    expect(slots['c']!.lane, 2);
  });
}
