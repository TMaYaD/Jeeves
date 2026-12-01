import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/utils/snapshot_nav.dart';

void main() {
  group('SnapshotNav', () {
    test('unloaded: not loaded, not empty, not complete, no movement', () {
      const nav = SnapshotNav<int>();
      expect(nav.isLoaded, isFalse);
      expect(nav.isEmpty, isFalse);
      expect(nav.isComplete, isFalse);
      expect(nav.canGoBack, isFalse);
      expect(nav.canGoForward, isFalse);
      expect(nav.current, isNull);
      expect(nav.length, 0);
    });

    test('loaded empty: complete, terminal, no movement', () {
      final nav = const SnapshotNav<int>().withItems([]);
      expect(nav.isLoaded, isTrue);
      expect(nav.isEmpty, isTrue);
      expect(nav.isComplete, isTrue);
      expect(nav.canGoBack, isFalse);
      expect(nav.canGoForward, isFalse);
    });

    test('first item: forward yes, back no', () {
      final nav = const SnapshotNav<int>().withItems([10, 20, 30]);
      expect(nav.index, 0);
      expect(nav.current, 10);
      expect(nav.canGoBack, isFalse);
      expect(nav.canGoForward, isTrue);
      expect(nav.isComplete, isFalse);
    });

    test('middle item: forward yes, back yes', () {
      final nav = const SnapshotNav<int>().withItems([10, 20, 30]).next();
      expect(nav.index, 1);
      expect(nav.current, 20);
      expect(nav.canGoBack, isTrue);
      expect(nav.canGoForward, isTrue);
    });

    test('past last: complete, back yes, forward no', () {
      final nav =
          const SnapshotNav<int>().withItems([10, 20]).next().next();
      expect(nav.index, 2);
      expect(nav.current, isNull);
      expect(nav.isComplete, isTrue);
      expect(nav.canGoBack, isTrue);
      expect(nav.canGoForward, isFalse);
    });

    test('previous clamps at 0', () {
      final nav = const SnapshotNav<int>().withItems([10]);
      expect(nav.previous().index, 0);
      expect(nav.previous().canGoBack, isFalse);
    });

    test('equality compares items and index', () {
      final a = const SnapshotNav<int>().withItems([1, 2, 3]).next();
      final b = const SnapshotNav<int>().withItems([1, 2, 3]).next();
      final c = const SnapshotNav<int>().withItems([1, 2, 3]);
      expect(a, equals(b));
      expect(a, isNot(equals(c)));
    });

    test('copyWith(clearItems: true) resets to unloaded', () {
      final nav = const SnapshotNav<int>().withItems([1, 2]).next();
      final cleared = nav.copyWith(clearItems: true);
      expect(cleared.isLoaded, isFalse);
      expect(cleared.index, 0);
    });
  });

  group('SnapshotNav.skipRest', () {
    test('skipping the rest from the first item lands on the end', () {
      final nav = const SnapshotNav<int>().withItems([10, 20, 30]).skipRest();
      expect(nav.isComplete, isTrue);
      expect(nav.index, 3);
      expect(nav.current, isNull);
      expect(nav.canGoBack, isTrue);
    });

    test('Back from a skipped walk returns to the item it was skipped from',
        () {
      final nav = const SnapshotNav<int>().withItems([10, 20, 30]).skipRest();
      final back = nav.previous();
      expect(back.index, 0);
      expect(back.current, 10);
      expect(back.isComplete, isFalse);
      expect(back.skippedFromIndex, isNull);
    });

    test('Back from a skip taken mid-walk returns to that item, and a second '
        'Back steps back by one', () {
      final nav = const SnapshotNav<int>()
          .withItems([10, 20, 30])
          .next()
          .skipRest();
      expect(nav.index, 3);

      final back = nav.previous();
      expect(back.index, 1);
      expect(back.current, 20);

      expect(back.previous().index, 0);
    });

    test('Back after an ordinary walk still goes to the last item', () {
      final nav = const SnapshotNav<int>()
          .withItems([10, 20, 30])
          .next()
          .next()
          .next();
      expect(nav.index, 3);
      expect(nav.previous().index, 2);
      expect(nav.previous().current, 30);
    });

    test('loading a new snapshot clears the skipped origin', () {
      final nav = const SnapshotNav<int>().withItems([10, 20, 30]).skipRest();
      final reloaded = nav.withItems([1, 2]);
      expect(reloaded.skippedFromIndex, isNull);
      expect(reloaded.index, 0);
      // With no origin recorded, Back walks back one item at a time.
      expect(reloaded.previous().index, 0);
    });

    test('clearing the snapshot clears the skipped origin', () {
      final nav = const SnapshotNav<int>().withItems([10, 20, 30]).skipRest();
      final cleared = nav.copyWith(clearItems: true);
      expect(cleared.isLoaded, isFalse);
      expect(cleared.skippedFromIndex, isNull);
    });

    test('equality takes the skipped origin into account', () {
      final skipped = const SnapshotNav<int>().withItems([1, 2, 3]).skipRest();
      final walked = const SnapshotNav<int>()
          .withItems([1, 2, 3])
          .next()
          .next()
          .next();
      expect(skipped, isNot(equals(walked)));
      expect(
        skipped,
        equals(const SnapshotNav<int>().withItems([1, 2, 3]).skipRest()),
      );
    });
  });
}
