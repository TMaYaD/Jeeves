/// Widget tests for the chip views the Capture and the Outcome share
/// (issue #1506).
///
/// The Outcome's Place chip, the Outcome's Time context chip and the
/// clarify card's draft chips are one view each: the same words and the
/// same colour, whichever surface draws them. These tests read the views
/// themselves, so a chip cannot drift between the two surfaces.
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

/// The colour of a chip that carries a time.
const _teal = Color(0xFF0F766E);

/// The colour of a chip that carries none.
const _grey = Color(0xFF9CA3AF);

/// The colour of a chip that carries a Place.
const _greyBlue = Color(0xFF4A5568);

/// The chip a view drew.
MetaChip _chip(WidgetTester tester) =>
    tester.widget<MetaChip>(find.byType(MetaChip));

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
}

void main() {
  group('TimeContextChipView', () {
    testWidgets('a chip with no time says Time context, in grey',
        (tester) async {
      await _pump(tester, TimeContextChipView(onTap: () {}));

      expect(_chip(tester).label, 'Time context');
      expect(_chip(tester).color, _grey);
    });

    testWidgets('a named window names the chip, in teal', (tester) async {
      await _pump(
        tester,
        TimeContextChipView(windowName: 'Work hours', onTap: () {}),
      );

      expect(_chip(tester).label, 'Work hours');
      expect(_chip(tester).color, _teal);
    });

    testWidgets('a one-time time describes itself', (tester) async {
      final context = TimeContext.create(days: {1})!;
      await _pump(
        tester,
        TimeContextChipView(timeContext: context, onTap: () {}),
      );

      expect(_chip(tester).label, context.describe());
      expect(_chip(tester).color, _teal);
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
      expect(_chip(tester).color, _teal);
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
    testWidgets('a chip with no Place says Place, in grey', (tester) async {
      await _pump(tester, PlaceChipView(isSet: false, onTap: () {}));

      expect(_chip(tester).label, 'Place');
      expect(_chip(tester).color, _grey);
    });

    testWidgets('a Place names the chip, in grey-blue', (tester) async {
      await _pump(
        tester,
        PlaceChipView(isSet: true, placeName: 'Hardware store', onTap: () {}),
      );

      expect(_chip(tester).label, 'Hardware store');
      expect(_chip(tester).color, _greyBlue);
    });

    testWidgets('a one-time pin without a name of its own reads Pin',
        (tester) async {
      await _pump(tester, PlaceChipView(isSet: true, onTap: () {}));

      expect(_chip(tester).label, 'Pin');
      expect(_chip(tester).color, _greyBlue);
    });

    testWidgets('the chip is the tap target', (tester) async {
      var taps = 0;
      await _pump(tester, PlaceChipView(isSet: false, onTap: () => taps++));

      await tester.tap(find.byType(PlaceChipView));

      expect(taps, 1);
    });
  });
}
