import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/outcome_order.dart';
import 'package:jeeves/sync/ids.dart';

/// `b` starts after `a`, made in minute [minute].
StartsAfterLink _after(String b, String a, [int minute = 0]) => StartsAfterLink(
      outcomeId: b,
      startsAfterOutcomeId: a,
      linkedAt: '2026-07-28T06:${minute.toString().padLeft(2, '0')}:00.000Z',
    );

const _all = ['a', 'b', 'c', 'd'];

OutcomeOrder _order(List<StartsAfterLink> links,
        {List<String> members = _all}) =>
    OutcomeOrder(memberIds: members, links: links);

void main() {
  test('a link derives its id from the pair', () {
    expect(_after('b', 'a').id, startsAfterIdFor('b', 'a'));
  });

  test('links that form no loop are all kept, oldest first', () {
    final order = _order([_after('c', 'b', 2), _after('b', 'a', 1)]);

    expect(order.kept, [_after('b', 'a', 1), _after('c', 'b', 2)]);
    expect(order.ignored, isEmpty);
  });

  test('the newest link of a loop of two is ignored', () {
    final order = _order([_after('a', 'b', 2), _after('b', 'a', 1)]);

    expect(order.kept, [_after('b', 'a', 1)]);
    expect(order.ignored, [_after('a', 'b', 2)]);
  });

  test('the newest link of a loop of three is ignored', () {
    final order = _order([
      _after('a', 'c', 3),
      _after('b', 'a', 1),
      _after('c', 'b', 2),
    ]);

    expect(order.ignored, [_after('a', 'c', 3)]);
  });

  test('links made at the same instant fall back to their ids', () {
    final one = _after('b', 'a');
    final other = _after('a', 'b');
    final newer = one.id.compareTo(other.id) > 0 ? one : other;

    expect(_order([one, other]).ignored, [newer]);
    expect(_order([other, one]).ignored, [newer]);
  });

  test('any input order gives the same answer', () {
    final links = [
      _after('b', 'a', 1),
      _after('c', 'b', 2),
      _after('a', 'c', 3),
      _after('d', 'a', 4),
      _after('a', 'd', 5),
    ];
    final expected = _order(links);

    for (var shift = 0; shift < links.length; shift++) {
      final rotated = [...links.skip(shift), ...links.take(shift)];
      for (final input in [rotated, rotated.reversed.toList()]) {
        expect(_order(input).kept, expected.kept);
        expect(_order(input).ignored, expected.ignored);
      }
    }
  });

  test('a link with an end outside the Project does not count', () {
    final order = _order([_after('b', 'a'), _after('a', 'elsewhere')]);

    expect(order.kept, [_after('b', 'a')]);
    expect(order.ignored, isEmpty);
  });

  test('a new link that closes no loop never changes which others are kept',
      () {
    final links = [_after('b', 'a', 2), _after('a', 'b', 3)];
    final before = _order(links);
    expect(before.closesLoop('c', 'b'), isFalse);

    final after = _order([...links, _after('c', 'b', 1)]);

    expect(after.kept, [_after('c', 'b', 1), ...before.kept]);
    expect(after.ignored, before.ignored);
  });

  test('a link closes a loop when its ends already run the other way', () {
    final order = _order([_after('b', 'a', 1), _after('c', 'b', 2)]);

    expect(order.closesLoop('a', 'c'), isTrue);
    expect(order.closesLoop('a', 'a'), isTrue);
    expect(order.closesLoop('c', 'a'), isFalse);
  });

  test('what comes after follows the whole path', () {
    final order = _order([_after('b', 'a', 1), _after('c', 'b', 2)]);

    expect(order.comesAfter('c', 'a'), isTrue);
    expect(order.comesAfter('a', 'c'), isFalse);
    expect(order.startsAfter('c'), ['b']);
    expect(order.startedAfter('a'), ['b']);
  });

  test('B after A stops A offering B', () {
    final order = _order([_after('b', 'a')]);

    expect(order.offeredFor('a', _all), ['c', 'd']);
  });

  test('C after B stops A offering C, through a finished B too', () {
    final order = _order([_after('b', 'a', 1), _after('c', 'b', 2)]);

    // `b` is not among the open Outcomes offered: it is finished.
    expect(order.offeredFor('a', ['a', 'c', 'd']), ['d']);
  });

  test('what an Outcome already starts after stays offered', () {
    final order = _order([_after('b', 'a')]);

    expect(order.offeredFor('b', _all), ['a', 'c', 'd']);
  });

  test('the display order puts each Outcome after what it starts after', () {
    final order = _order([_after('a', 'c', 1), _after('b', 'd', 2)]);

    expect(order.inOrder(_all), ['c', 'a', 'd', 'b']);
  });

  test('the display order ignores a link to an Outcome not shown', () {
    final order = _order([_after('a', 'c')]);

    expect(order.inOrder(['a', 'b']), ['a', 'b']);
  });
}
