/// The estimate ladder (issue #923).
///
/// One ladder, so an estimate means the same number of minutes wherever it was
/// set — and so the stepper the estimate sheet offers walks the same values
/// the clarify card lists.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/estimate.dart';

void main() {
  group('the ladder', () {
    test('the options are 2, 10, 30, 60, 120, 240 and 480 minutes', () {
      expect(kEstimateOptionsMinutes, [2, 10, 30, 60, 120, 240, 480]);
    });

    test('every option is a value on the ladder', () {
      for (final minutes in kEstimateOptionsMinutes) {
        expect(estimateLadderMinutes, contains(minutes));
      }
    });

    test('the ladder starts at two minutes and keeps five', () {
      expect(estimateLadderMinutes, [
        2,
        5,
        10,
        15,
        30,
        45,
        60,
        90,
        for (var m = 120; m <= kMaxEstimateMinutes; m += 30) m,
      ]);
    });

    test('the steps continue in half hours to the top', () {
      expect(estimateLadderMinutes, contains(150));
      expect(estimateLadderMinutes, contains(180));
      expect(estimateLadderMinutes, contains(210));
      expect(estimateLadderMinutes.last, kMaxEstimateMinutes);
      expect(
        estimateLadderMinutes.any((m) => m > kMaxEstimateMinutes),
        isFalse,
      );
    });

    test('the ladder never repeats a value', () {
      expect(
        estimateLadderMinutes.toSet(),
        hasLength(estimateLadderMinutes.length),
      );
    });
  });

  group('stepping down', () {
    test('steps to the next value below', () {
      expect(stepEstimateDown(30), 15);
      expect(stepEstimateDown(10), 5);
      expect(stepEstimateDown(120), 90);
    });

    test('a stored five steps down to two', () {
      expect(stepEstimateDown(5), 2);
    });

    test('below the shortest value there is no estimate', () {
      expect(stepEstimateDown(2), isNull);
      expect(stepEstimateDown(null), isNull);
    });

    test('a value off the ladder steps to the nearest one below it', () {
      expect(stepEstimateDown(25), 15);
      expect(stepEstimateDown(130), 120);
    });

    test('off the ladder below the floor there is no estimate', () {
      expect(stepEstimateDown(1), isNull);
    });

    test('off the ladder above the floor it steps down to the floor', () {
      expect(stepEstimateDown(3), 2);
    });

    test('off the ladder between values it steps to the nearest one', () {
      expect(stepEstimateDown(20), 15);
      expect(stepEstimateDown(155), 150);
    });

    test('off the ladder above the top it steps down to the top', () {
      expect(stepEstimateDown(615), 600);
    });

    test('the 4h and 8h options step by half hours', () {
      expect(stepEstimateDown(240), 210);
      expect(stepEstimateDown(480), 450);
    });
  });

  group('stepping up', () {
    test('steps to the next value above', () {
      expect(stepEstimateUp(5), 10);
      expect(stepEstimateUp(15), 30);
      expect(stepEstimateUp(120), 150);
    });

    test('two steps up to five', () {
      expect(stepEstimateUp(2), 5);
    });

    test('from no estimate the shortest value is one step up', () {
      expect(stepEstimateUp(null), 2);
    });

    test('at the top of the ladder there is nowhere to go', () {
      expect(stepEstimateUp(kMaxEstimateMinutes), isNull);
    });

    test('the top is ten hours', () {
      expect(kMaxEstimateMinutes, 600);
      expect(stepEstimateUp(570), 600);
      expect(stepEstimateDown(600), 570);
    });

    test('a value off the ladder steps to the nearest one above it', () {
      expect(stepEstimateUp(25), 30);
      expect(stepEstimateUp(130), 150);
    });

    test('off the ladder below the floor it steps up to the floor', () {
      expect(stepEstimateUp(3), 5);
    });

    test('off the ladder between values it steps to the nearest one', () {
      expect(stepEstimateUp(20), 30);
      expect(stepEstimateUp(155), 180);
    });

    test('off the ladder above the top there is nowhere to go', () {
      expect(stepEstimateUp(615), isNull);
    });

    test('the 4h and 8h options step by half hours', () {
      expect(stepEstimateUp(210), 240);
      expect(stepEstimateUp(240), 270);
      expect(stepEstimateUp(450), 480);
      expect(stepEstimateUp(480), 510);
    });
  });
}
