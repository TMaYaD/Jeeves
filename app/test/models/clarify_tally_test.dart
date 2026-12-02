import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/clarify_tally.dart';

void main() {
  group('ClarifyTally', () {
    test('holds the clarified and skipped counts', () {
      const tally = ClarifyTally(clarifiedCount: 2, skippedCount: 1);
      expect(tally.clarifiedCount, 2);
      expect(tally.skippedCount, 1);
    });

    test('two tallies with the same counts are equal', () {
      const a = ClarifyTally(clarifiedCount: 2, skippedCount: 1);
      const b = ClarifyTally(clarifiedCount: 2, skippedCount: 1);
      const c = ClarifyTally(clarifiedCount: 1, skippedCount: 2);
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
    });

    test('an unavailable tally is not a tally of zero', () {
      const unavailable = ClarifyTally.unavailable();
      expect(unavailable.unavailable, isTrue);
      expect(unavailable, isNot(equals(const ClarifyTally(clarifiedCount: 0, skippedCount: 0))));
    });
  });

  group('clarifyTallySubtitle', () {
    test('while walking: the clarified count of the snapshot', () {
      const tally = ClarifyTally(clarifiedCount: 1, skippedCount: 0);
      final subtitle = clarifyTallySubtitle(
        tally,
        snapshotLength: 3,
        onLastPage: false,
      );
      expect(subtitle, contains('1'));
      expect(subtitle, contains('3'));
      expect(subtitle, isNot(contains('skipped')));
    });

    test('on the last page: the clarified count, with no skipped clause when '
        'nothing was set aside', () {
      const tally = ClarifyTally(clarifiedCount: 3, skippedCount: 0);
      final subtitle = clarifyTallySubtitle(
        tally,
        snapshotLength: 3,
        onLastPage: true,
      );
      expect(subtitle, contains('3'));
      expect(subtitle, isNot(contains('skipped')));
    });

    test('on the last page: the skipped count is reported when Captures were '
        'set aside', () {
      const tally = ClarifyTally(clarifiedCount: 2, skippedCount: 1);
      final subtitle = clarifyTallySubtitle(
        tally,
        snapshotLength: 3,
        onLastPage: true,
      );
      expect(subtitle, contains('2'));
      expect(subtitle, contains('1'));
      expect(subtitle, contains('skipped'));
    });

    test('on the last page: nothing clarified and everything set aside still '
        'reads as a count, not a hollow congratulation', () {
      const tally = ClarifyTally(clarifiedCount: 0, skippedCount: 3);
      final subtitle = clarifyTallySubtitle(
        tally,
        snapshotLength: 3,
        onLastPage: true,
      );
      expect(subtitle, contains('0'));
      expect(subtitle, contains('3'));
      expect(subtitle, contains('skipped'));
    });

    test('a count that could not be read says so, rather than reading as a '
        'count of zero', () {
      final subtitle = clarifyTallySubtitle(
        const ClarifyTally.unavailable(),
        snapshotLength: 3,
        onLastPage: true,
      );
      expect(subtitle, contains('unavailable'));
      expect(subtitle, isNot(contains('0')));
    });
  });
}
