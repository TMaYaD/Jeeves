/// How often a Sublist is reviewed (issue #1306).
///
/// A Sublist waits in the Weekly Review every week, every N weeks, or never.
/// These are the rules the Weekly Review and the Settings screen share.
@TestOn('!browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/sublist_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart' show localDayOf;

/// A stand-in for the synced preferences that keeps the values in memory, so
/// the test can read back what was written.
class _FakeSyncedPreferences extends SyncedPreferencesNotifier {
  final Map<String, dynamic> values = <String, dynamic>{};

  @override
  Future<SyncedPreferences> build() async => SyncedPreferences(Map.of(values));

  @override
  Future<void> set(String key, dynamic value) async {
    values[key] = value;
  }

  @override
  Future<void> setMany(Map<String, dynamic> entries) async {
    values.addAll(entries);
  }

  SyncedPreferences get preferences => SyncedPreferences(Map.of(values));
}

/// The local day [instant] falls on, and [daysLater] calendar days after it.
DateTime _localDay(DateTime instant, {int daysLater = 0}) {
  final day = localDayOf(instant.toLocal());
  return DateTime(day.year, day.month, day.day + daysLater);
}

void main() {
  group('how often a Sublist is reviewed', () {
    test('a Sublist nobody has set is reviewed weekly', () {
      final prefs = SyncedPreferences(const {});
      expect(sublistReviewEveryWeeks(prefs, 's1'), kSublistReviewWeekly);
    });

    test('the frequency is written under the Sublist\'s own key', () async {
      final notifier = _FakeSyncedPreferences();

      await setSublistReviewEveryWeeks(notifier, 's1', 4);
      await setSublistReviewEveryWeeks(notifier, 's2', kSublistReviewNever);

      expect(notifier.values[sublistReviewEveryWeeksKey('s1')], 4);
      expect(notifier.values[sublistReviewEveryWeeksKey('s2')], 0,
          reason: 'one Sublist\'s frequency never touches another\'s');
      expect(sublistReviewEveryWeeks(notifier.preferences, 's1'), 4);
      expect(
          sublistReviewEveryWeeks(notifier.preferences, 's2'),
          kSublistReviewNever);
    });

    test('a frequency out of range is refused', () async {
      final notifier = _FakeSyncedPreferences();

      await expectLater(
          () => setSublistReviewEveryWeeks(notifier, 's1', 53),
          throwsArgumentError);
      await expectLater(
          () => setSublistReviewEveryWeeks(notifier, 's1', -1),
          throwsArgumentError);
    });

    test('a stored frequency out of range reads as weekly', () {
      // A preference written by a hand-edited file, or by an older build.
      final prefs = SyncedPreferences({
        sublistReviewEveryWeeksKey('s1'): 99,
        sublistReviewEveryWeeksKey('s2'): -3,
      });

      expect(sublistReviewEveryWeeks(prefs, 's1'), kSublistReviewWeekly);
      expect(sublistReviewEveryWeeks(prefs, 's2'), kSublistReviewWeekly);
    });

    test('a frequency reads back what the user chose', () {
      expect(sublistReviewFrequencyLabel(kSublistReviewWeekly),
          'Reviewed weekly');
      expect(sublistReviewFrequencyLabel(4), 'Reviewed every 4 weeks');
      expect(sublistReviewFrequencyLabel(kSublistReviewNever),
          'Never reviewed. Browse only.');
    });
  });

  group('when a Sublist is due', () {
    final lastReview = DateTime.utc(2026, 12, 1, 23, 30);

    test('a Sublist reviewed weekly is due in every review', () {
      expect(
        isSublistReviewDue(
          everyWeeks: kSublistReviewWeekly,
          lastReviewedAtUtc: lastReview,
          reviewDayLocal: _localDay(lastReview, daysLater: 1),
        ),
        isTrue,
      );
    });

    test('a Sublist never reviewed is not due, ever', () {
      expect(
        isSublistReviewDue(
          everyWeeks: kSublistReviewNever,
          lastReviewedAtUtc: lastReview,
          reviewDayLocal: _localDay(lastReview, daysLater: 400),
        ),
        isFalse,
      );
    });

    test('a Sublist never reviewed before is due', () {
      expect(
        isSublistReviewDue(
          everyWeeks: 4,
          lastReviewedAtUtc: null,
          reviewDayLocal: DateTime(2026, 12, 2),
        ),
        isTrue,
      );
    });

    test('a Sublist reviewed every four weeks is not due before then', () {
      expect(
        isSublistReviewDue(
          everyWeeks: 4,
          lastReviewedAtUtc: lastReview,
          reviewDayLocal: _localDay(lastReview, daysLater: 27),
        ),
        isFalse,
        reason: 'the fourth week has not come round yet',
      );
    });

    test('a Sublist reviewed every four weeks is due on the fourth week', () {
      expect(
        isSublistReviewDue(
          everyWeeks: 4,
          lastReviewedAtUtc: lastReview,
          reviewDayLocal: _localDay(lastReview, daysLater: 28),
        ),
        isTrue,
      );
    });

    test('the days are calendar days, not instants', () {
      // A review finished at 23:30 and the next one at 00:10, a day short of
      // four weeks later in clock time, are four weeks apart in days.
      expect(
        isSublistReviewDue(
          everyWeeks: 4,
          lastReviewedAtUtc: lastReview,
          reviewDayLocal: _localDay(lastReview, daysLater: 27),
        ),
        isFalse,
      );
    });

    test('only the due Sublists are due', () {
      final prefs = SyncedPreferences({
        sublistReviewEveryWeeksKey('weekly'): kSublistReviewWeekly,
        sublistReviewEveryWeeksKey('monthly'): 4,
        sublistReviewEveryWeeksKey('never'): kSublistReviewNever,
        sublistLastReviewedAtKey('monthly'): lastReview.toIso8601String(),
      });

      final due = dueSublistIds(
        sublistIds: ['weekly', 'monthly', 'never', 'unset'],
        prefs: prefs,
        reviewDayLocal: _localDay(lastReview, daysLater: 28),
      );

      expect(due, containsAll(['weekly', 'monthly', 'unset']));
      expect(due, isNot(contains('never')));
    });
  });

  group('the last review', () {
    test('a completed review stamps the Sublists it held', () async {
      final notifier = _FakeSyncedPreferences();

      await notifier.setMany(
          sublistReviewStamps(['s1', 's2'], DateTime.utc(2026, 12, 16, 9)));

      expect(notifier.values[sublistLastReviewedAtKey('s1')],
          '2026-12-16T09:00:00.000Z');
      expect(notifier.values[sublistLastReviewedAtKey('s2')],
          '2026-12-16T09:00:00.000Z');
      expect(sublistLastReviewedAtUtc(notifier.preferences, 's1'),
          DateTime.utc(2026, 12, 16, 9));
    });

    test('a review that held no Sublist writes nothing', () async {
      final notifier = _FakeSyncedPreferences();

      await notifier.setMany(
          sublistReviewStamps(const [], DateTime.utc(2026, 12, 16)));

      expect(notifier.values, isEmpty);
    });

    test('a Sublist never reviewed has no last-review time', () {
      final prefs = SyncedPreferences(const {});
      expect(sublistLastReviewedAtUtc(prefs, 's1'), isNull);
    });
  });
}
