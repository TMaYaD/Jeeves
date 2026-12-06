/// What the delete confirmation says about what loses the Place.
/// (issue #1102).
///
/// The words name what the delete really clears: the Actions that carry the
/// Place, and the Habits that carry it. A Place nothing uses still says so.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/place_editor_sheet.dart';

void main() {
  test('nothing uses it', () {
    expect(
      placeDeleteConsequence(actionCount: 0, habitCount: 0),
      'No Action or Habit uses it.',
    );
  });

  test('one Action', () {
    expect(
      placeDeleteConsequence(actionCount: 1, habitCount: 0),
      '1 Action will lose it.',
    );
  });

  test('several Actions', () {
    expect(
      placeDeleteConsequence(actionCount: 3, habitCount: 0),
      '3 Actions will lose it.',
    );
  });

  test('one Habit', () {
    expect(
      placeDeleteConsequence(actionCount: 0, habitCount: 1),
      '1 Habit will lose it.',
    );
  });

  test('several Habits', () {
    expect(
      placeDeleteConsequence(actionCount: 0, habitCount: 2),
      '2 Habits will lose it.',
    );
  });

  test('Actions and Habits', () {
    expect(
      placeDeleteConsequence(actionCount: 2, habitCount: 1),
      '2 Actions and 1 Habit will lose it.',
    );
  });
}
