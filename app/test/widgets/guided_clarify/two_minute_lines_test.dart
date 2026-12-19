import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/guided_clarify/two_minute_lines.dart';

void main() {
  test('the offer draws four lines, and the draw reaches every one', () {
    expect(kTwoMinuteOfferLines.length, 4);
    expect(kTwoMinuteOfferLines.toSet().length, 4);
    final drawn = <String>{};
    for (var i = 0; i < 200; i++) {
      final index = drawTwoMinuteLineIndex(Random(i));
      expect(index, inInclusiveRange(0, 3));
      drawn.add(kTwoMinuteOfferLines[index]);
    }
    expect(drawn.length, 4);
  });

  test('the time up has four lines of its own', () {
    expect(kTwoMinuteTimeUpLines.length, 4);
    expect(kTwoMinuteTimeUpLines.toSet().length, 4);
    expect(
      kTwoMinuteTimeUpLines.toSet().intersection(kTwoMinuteOfferLines.toSet()),
      isEmpty,
    );
  });
}
