/// The Estimate note's condition and its dismissal day (issue #1361).
///
/// The bounds are strict — a week at exactly 1.2 or exactly 0.8 is not a
/// note — and a period needs three counted Outcomes before it says anything
/// about the user's estimates.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/estimate_accuracy.dart';
import 'package:jeeves/models/estimate_note.dart';

/// A week's figure with the given totals.
EstimatePeriodFigure _week({
  required int outcomeCount,
  required int estimateMinutesTotal,
  required int loggedMinutesTotal,
}) {
  return EstimatePeriodFigure(
    outcomeCount: outcomeCount,
    estimateMinutesTotal: estimateMinutesTotal,
    loggedMinutesTotal: loggedMinutesTotal,
  );
}

void main() {
  group('the Estimate note condition', () {
    test('a week at exactly 1.2 is not a note', () {
      final figure = _week(
        outcomeCount: 3,
        estimateMinutesTotal: 100,
        loggedMinutesTotal: 120,
      );

      expect(estimateNoteDirection(figure), isNull);
    });

    test('a week just over 1.2 runs short', () {
      final figure = _week(
        outcomeCount: 3,
        estimateMinutesTotal: 100,
        loggedMinutesTotal: 121,
      );

      expect(estimateNoteDirection(figure), EstimateNoteDirection.runningShort);
    });

    test('a week at exactly 0.8 is not a note', () {
      final figure = _week(
        outcomeCount: 3,
        estimateMinutesTotal: 100,
        loggedMinutesTotal: 80,
      );

      expect(estimateNoteDirection(figure), isNull);
    });

    test('a week just under 0.8 runs long', () {
      final figure = _week(
        outcomeCount: 3,
        estimateMinutesTotal: 100,
        loggedMinutesTotal: 79,
      );

      expect(estimateNoteDirection(figure), EstimateNoteDirection.runningLong);
    });

    test('a large pair reads the same way as a small one', () {
      expect(
        estimateNoteDirection(_week(
          outcomeCount: 3,
          estimateMinutesTotal: 500,
          loggedMinutesTotal: 601,
        )),
        EstimateNoteDirection.runningShort,
      );
      expect(
        estimateNoteDirection(_week(
          outcomeCount: 3,
          estimateMinutesTotal: 500,
          loggedMinutesTotal: 399,
        )),
        EstimateNoteDirection.runningLong,
      );
    });

    test('two Outcomes over the bound are not enough', () {
      final figure = _week(
        outcomeCount: 2,
        estimateMinutesTotal: 100,
        loggedMinutesTotal: 200,
      );

      expect(estimateNoteDirection(figure), isNull);
    });

    test('three Outcomes over the bound are a note', () {
      final figure = _week(
        outcomeCount: 3,
        estimateMinutesTotal: 100,
        loggedMinutesTotal: 200,
      );

      expect(estimateNoteDirection(figure), EstimateNoteDirection.runningShort);
    });

    test('a week without an estimate says nothing', () {
      final figure = _week(
        outcomeCount: 3,
        estimateMinutesTotal: 0,
        loggedMinutesTotal: 0,
      );

      expect(estimateNoteDirection(figure), isNull);
    });
  });

  group('the dismissal day', () {
    test('the day key is the local calendar day', () {
      expect(
        estimateNoteDayKey(DateTime(2026, 12, 14, 9, 30)),
        '2026-12-14',
      );
    });

    test('the day key pads a short month and day', () {
      expect(estimateNoteDayKey(DateTime(2026, 1, 2, 23, 59)), '2026-01-02');
    });

    test('a dismissal on the same local day holds', () {
      expect(
        estimateNoteDismissedToday(
          dismissedOnDayKey: '2026-12-14',
          nowLocal: DateTime(2026, 12, 14, 9, 30),
        ),
        isTrue,
      );
    });

    test('a dismissal still holds at the last minute of the day', () {
      expect(
        estimateNoteDismissedToday(
          dismissedOnDayKey: '2026-12-14',
          nowLocal: DateTime(2026, 12, 14, 23, 59),
        ),
        isTrue,
      );
    });

    test('a dismissal expires at the next local day', () {
      expect(
        estimateNoteDismissedToday(
          dismissedOnDayKey: '2026-12-14',
          nowLocal: DateTime(2026, 12, 15, 0, 0),
        ),
        isFalse,
      );
    });

    test('no dismissal means the note is not dismissed', () {
      expect(
        estimateNoteDismissedToday(
          dismissedOnDayKey: null,
          nowLocal: DateTime(2026, 12, 14, 9, 30),
        ),
        isFalse,
      );
    });
  });
}
