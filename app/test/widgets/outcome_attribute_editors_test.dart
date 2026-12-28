/// The energy sheet, driven by callbacks (#402).
///
/// The sheet used to write through an Outcome's notifier. It now reports
/// every change to the caller, so any surface can offer it. The estimate sheet
/// writes the estimate and the Timeboxed switch together, so it is covered by
/// `outcome_time_estimate_sheet_test.dart`. The due-date picker every Outcome
/// surface opens is covered here too (#1508).
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/widgets/outcome_attribute_editors.dart';

void main() {
  testWidgets('the energy sheet reports the chosen level', (tester) async {
    final chosen = <String>[];
    var cleared = false;

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showOutcomeEnergyLevelSheet(
              context,
              onSet: (level) => chosen.add(level),
              onClear: () => cleared = true,
              current: 'low',
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Energy Level'), findsOneWidget);

    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(chosen, ['high']);
    expect(cleared, isFalse);
  });

  testWidgets('the priority sheet reports the chosen level', (tester) async {
    final chosen = <OutcomePriority?>[];

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showOutcomePrioritySheet(
              context,
              onSelect: (level) => chosen.add(level),
              current: OutcomePriority.medium,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Priority'), findsOneWidget);

    await tester.tap(find.text('High').last);
    await tester.pumpAndSettle();
    expect(chosen, [OutcomePriority.high]);
  });

  testWidgets('the priority sheet clears when the chosen level is tapped', (
    tester,
  ) async {
    final chosen = <OutcomePriority?>[];

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showOutcomePrioritySheet(
              context,
              onSelect: (level) => chosen.add(level),
              current: OutcomePriority.high,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('High').last);
    await tester.pumpAndSettle();
    expect(chosen, [null]);
  });

  // The one due-date picker every Outcome surface opens (#1508): the same
  // header everywhere, and a starting day that always lies inside the bounds
  // the picker offers — so a stored date outside them cannot trip it.
  group('pickOutcomeDueDate', () {
    // The clock the picker is handed, and the one the expected days count
    // from, so local midnight cannot fall between the two.
    final now = DateTime(2026, 11, 23, 12);

    /// The calendar day [days] away from [from].
    ///
    /// Calendar arithmetic rather than a duration, so a daylight-saving change
    /// inside the span cannot move the day.
    DateTime dayFrom(DateTime from, int days) =>
        DateTime(from.year, from.month, from.day + days);

    /// Opens the picker from a button and answers it with OK.
    ///
    /// Returns the day the picker answered. The dialog's own asserts run
    /// before it is pushed, so a starting day outside the bounds leaves no
    /// dialog to confirm: the expectations below say so.
    Future<DateTime?> openAndConfirm(
      WidgetTester tester, {
      DateTime? current,
      bool clarifyBounds = false,
    }) async {
      DateTime? picked;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                picked = await pickOutcomeDueDate(
                  context,
                  current,
                  now: now,
                  clarifyBounds: clarifyBounds,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull,
          reason: 'the picker must open on a day inside its bounds');
      expect(find.byType(DatePickerDialog), findsOneWidget);
      expect(find.text('Set due date'), findsOneWidget,
          reason: 'every surface reads the same header');

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      return picked;
    }

    testWidgets(
        'opens on today when the date is in the past and the clarify bounds '
        'apply', (tester) async {
      final today = DateUtils.dateOnly(now);

      final picked = await openAndConfirm(tester,
          current: dayFrom(today, -1), clarifyBounds: true);

      expect(picked, isNotNull);
      expect(DateUtils.dateOnly(picked!), today);
    });

    testWidgets('keeps a past date reachable without the clarify bounds',
        (tester) async {
      final yesterday = dayFrom(DateUtils.dateOnly(now), -1);

      final picked = await openAndConfirm(tester, current: yesterday);

      expect(picked, isNotNull);
      expect(DateUtils.dateOnly(picked!), yesterday);
    });

    testWidgets('opens on tomorrow when no date is set', (tester) async {
      final tomorrow = dayFrom(DateUtils.dateOnly(now), 1);

      final picked = await openAndConfirm(tester);

      expect(picked, isNotNull);
      expect(DateUtils.dateOnly(picked!), tomorrow);
    });

    testWidgets('opens on tomorrow when no date is set, with the clarify '
        'bounds', (tester) async {
      final tomorrow = dayFrom(DateUtils.dateOnly(now), 1);

      final picked = await openAndConfirm(tester, clarifyBounds: true);

      expect(picked, isNotNull);
      expect(DateUtils.dateOnly(picked!), tomorrow);
    });

    testWidgets(
        'opens on the last allowed day when the date is more than a year '
        'ahead and the clarify bounds apply', (tester) async {
      final today = DateUtils.dateOnly(now);

      final picked = await openAndConfirm(tester,
          current: dayFrom(today, 400), clarifyBounds: true);

      expect(picked, isNotNull);
      expect(DateUtils.dateOnly(picked!), dayFrom(today, 365));
    });
  });
}
