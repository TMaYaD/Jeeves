/// Widget tests for the chip views the Capture and the Outcome share
/// (issue #1506).
///
/// The Outcome's Place chip, the Outcome's Time context chip and the
/// clarify card's draft chips are one view each: the same words, whichever
/// surface draws them. These tests read the views themselves, so a chip
/// cannot drift between the two surfaces.
///
/// The words a chip reads are what these tests hold. How a chip is painted
/// is not: docs/TESTING.md says a test never asserts on visual styling, and
/// a colour assert only restates the palette.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/widgets/meta_chip.dart';
import 'package:jeeves/widgets/place_chip.dart';
import 'package:jeeves/widgets/time_context_sheet.dart';

/// The hours of a store that opens on the weekdays.
final _storeHours = TimeWindowHours.create({
  for (var day = 1; day <= 5; day++)
    day: (startMinute: 11 * 60, endMinute: 20 * 60),
})!;

/// The chip a view drew.
MetaChip _chip(WidgetTester tester) =>
    tester.widget<MetaChip>(find.byType(MetaChip));

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
}

void main() {
  group('TimeContextChipView', () {
    testWidgets('a chip with no time says Time context', (tester) async {
      await _pump(tester, TimeContextChipView(onTap: () {}));

      expect(_chip(tester).label, 'Time context');
    });

    testWidgets('a named window names the chip', (tester) async {
      await _pump(
        tester,
        TimeContextChipView(windowName: 'Work hours', onTap: () {}),
      );

      expect(_chip(tester).label, 'Work hours');
    });

    testWidgets('a one-time time describes itself', (tester) async {
      final context = TimeContext.create(days: {1})!;
      await _pump(
        tester,
        TimeContextChipView(timeContext: context, onTap: () {}),
      );

      expect(_chip(tester).label, context.describe());
    });

    testWidgets("a Place's hours say what they are and where they come from",
        (tester) async {
      await _pump(
        tester,
        TimeContextChipView(
          placeHours: (placeName: 'Hardware store', hours: _storeHours),
          onTap: () {},
        ),
      );

      expect(_chip(tester).label, 'Mon–Fri 11:00–20:00 · from Hardware store');
    });

    testWidgets("a time of the Action's own wins over the Place's hours",
        (tester) async {
      final context = TimeContext.create(days: {1})!;
      await _pump(
        tester,
        TimeContextChipView(
          timeContext: context,
          placeHours: (placeName: 'Hardware store', hours: _storeHours),
          onTap: () {},
        ),
      );

      expect(_chip(tester).label, context.describe());
    });

    testWidgets('a named window wins over everything else', (tester) async {
      await _pump(
        tester,
        TimeContextChipView(
          windowName: 'Work hours',
          timeContext: TimeContext.create(days: {1})!,
          placeHours: (placeName: 'Hardware store', hours: _storeHours),
          onTap: () {},
        ),
      );

      expect(_chip(tester).label, 'Work hours');
    });

    testWidgets('the chip is the tap target', (tester) async {
      var taps = 0;
      await _pump(tester, TimeContextChipView(onTap: () => taps++));

      await tester.tap(find.byType(TimeContextChipView));

      expect(taps, 1);
    });
  });

  group('PlaceChipView', () {
    testWidgets('a chip with no Place says Place', (tester) async {
      await _pump(tester, PlaceChipView(isSet: false, onTap: () {}));

      expect(_chip(tester).label, 'Place');
    });

    testWidgets('a Place names the chip', (tester) async {
      await _pump(
        tester,
        PlaceChipView(isSet: true, placeName: 'Hardware store', onTap: () {}),
      );

      expect(_chip(tester).label, 'Hardware store');
    });

    testWidgets('a one-time pin without a name of its own reads Pin',
        (tester) async {
      await _pump(tester, PlaceChipView(isSet: true, onTap: () {}));

      expect(_chip(tester).label, 'Pin');
    });

    testWidgets('the chip is the tap target', (tester) async {
      var taps = 0;
      await _pump(tester, PlaceChipView(isSet: false, onTap: () => taps++));

      await tester.tap(find.byType(PlaceChipView));

      expect(taps, 1);
    });
  });
}
