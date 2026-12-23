import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/outcome_filter.dart';
import 'package:jeeves/models/search_query.dart';

void main() {
  group('SearchQuery.isEmpty', () {
    test('default instance is empty', () {
      expect(const SearchQuery().isEmpty, isTrue);
    });

    test('non-empty text makes it not empty', () {
      expect(const SearchQuery(text: 'hello').isEmpty, isFalse);
    });

    test('includeDone=true makes it not empty', () {
      expect(const SearchQuery(includeDone: true).isEmpty, isFalse);
    });

    test('an active Outcome filter makes it not empty', () {
      expect(
        const SearchQuery(
          outcomeFilter: OutcomeFilter(energyLevels: {'low'}),
        ).isEmpty,
        isFalse,
      );
      expect(
        const SearchQuery(
          outcomeFilter: OutcomeFilter(timeEstimateCeilingMinutes: 30),
        ).isEmpty,
        isFalse,
      );
      expect(
        const SearchQuery(
          outcomeFilter: OutcomeFilter(labelTagIds: {'home'}),
        ).isEmpty,
        isFalse,
      );
    });

    test('an inactive Outcome filter leaves it empty', () {
      expect(
        const SearchQuery(outcomeFilter: OutcomeFilter.none).isEmpty,
        isTrue,
      );
    });
  });

  group('SearchQuery.copyWith', () {
    test('changes the named field and preserves the rest', () {
      final original = SearchQuery(
        text: 'original',
        outcomeFilter: const OutcomeFilter(energyLevels: {'low'}),
        includeDone: true,
      );
      final updated = original.copyWith(text: 'updated');
      expect(updated.text, 'updated');
      expect(updated.outcomeFilter.energyLevels, {'low'});
      expect(updated.includeDone, isTrue);
    });

    test('replaces the Outcome filter whole', () {
      // The filter is one value: a copy that took a Label, an energy level and
      // a ceiling separately could leave a stale selection behind.
      final q = const SearchQuery(
        outcomeFilter: OutcomeFilter(energyLevels: {'low'}),
      ).copyWith(
        outcomeFilter: const OutcomeFilter(timeEstimateCeilingMinutes: 30),
      );
      expect(q.outcomeFilter.energyLevels, isEmpty);
      expect(q.outcomeFilter.timeEstimateCeilingMinutes, 30);
    });

    test('clears dueDateBefore', () {
      final date = DateTime(2025);
      final q = SearchQuery(dueDateBefore: date)
          .copyWith(clearDueDateBefore: true);
      expect(q.dueDateBefore, isNull);
    });
  });
}
