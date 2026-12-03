import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/outcome_priority.dart';

void main() {
  group('OutcomePriority', () {
    test('each level stores its rank and shows its word', () {
      expect(OutcomePriority.high.storedRank, 1);
      expect(OutcomePriority.high.label, 'High');
      expect(OutcomePriority.medium.storedRank, 2);
      expect(OutcomePriority.medium.label, 'Medium');
      expect(OutcomePriority.low.storedRank, 3);
      expect(OutcomePriority.low.label, 'Low');
    });

    test('a stored rank maps back to its level', () {
      expect(OutcomePriority.fromStoredRank(1), OutcomePriority.high);
      expect(OutcomePriority.fromStoredRank(2), OutcomePriority.medium);
      expect(OutcomePriority.fromStoredRank(3), OutcomePriority.low);
    });

    test('a rank outside the levels has no level', () {
      // No Priority at all, and numbers a future build might write: they stay
      // stored, but nothing here claims to know what they mean.
      expect(OutcomePriority.fromStoredRank(null), isNull);
      expect(OutcomePriority.fromStoredRank(0), isNull);
      expect(OutcomePriority.fromStoredRank(4), isNull);
    });
  });
}
