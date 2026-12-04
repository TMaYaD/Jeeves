import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/widgets/meta_chip.dart';
import 'package:jeeves/widgets/outcome_attribute_strip.dart';
import 'package:jeeves/widgets/priority_label.dart';
import 'package:jeeves/widgets/timeboxed_glyph.dart';

void main() {
  testWidgets('editable chips dispatch separately; logged time is read-only', (
    tester,
  ) async {
    final taps = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OutcomeAttributeStrip(
            energyLevel: 'high',
            timeEstimateMinutes: 125,
            timeLoggedMinutes: const AsyncData(30),
            dueDate: DateTime(2030, 3, 15),
            onPriorityTap: () => taps.add('priority'),
            onEnergyTap: () => taps.add('energy'),
            onEstimateTap: () => taps.add('estimate'),
            onDueTap: () => taps.add('due'),
            onClearDue: () => taps.add('clear'),
          ),
        ),
      ),
    );
    expect(
      tester
          .widgetList<MetaChip>(find.byType(MetaChip))
          .map((chip) => chip.label),
      ['Priority', 'High', '2h 5m', '30m', 'Mar 15, 2030'],
    );
    for (final label in ['Priority', 'High', '2h 5m', '30m', 'Mar 15, 2030']) {
      await tester.tap(find.text(label));
    }
    await tester.tap(find.byTooltip('Clear date'));
    expect(taps, ['priority', 'energy', 'estimate', 'due', 'clear']);
  });

  testWidgets(
    'unset attributes keep edit prompts without a clear-date action',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OutcomeAttributeStrip(
              onPriorityTap: () {},
              onEnergyTap: () {},
              onEstimateTap: () {},
              onDueTap: () {},
              onClearDue: () {},
            ),
          ),
        ),
      );
      expect(
        tester
            .widgetList<MetaChip>(find.byType(MetaChip))
            .map((chip) => chip.label),
        ['Priority', 'Energy', 'Set', 'Due'],
      );
      expect(find.byTooltip('Clear date'), findsNothing);
    },
  );

  testWidgets('a Timeboxed estimate carries the limit mark', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OutcomeAttributeStrip(
            timeEstimateMinutes: 30,
            timeboxed: true,
            onPriorityTap: () {},
            onEnergyTap: () {},
            onEstimateTap: () {},
            onDueTap: () {},
            onClearDue: () {},
          ),
        ),
      ),
    );

    expect(find.byType(TimeboxedGlyph), findsOneWidget);
  });

  testWidgets('a plain estimate carries no mark', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OutcomeAttributeStrip(
            timeEstimateMinutes: 30,
            onPriorityTap: () {},
            onEnergyTap: () {},
            onEstimateTap: () {},
            onDueTap: () {},
            onClearDue: () {},
          ),
        ),
      ),
    );

    expect(find.byType(TimeboxedGlyph), findsNothing);
  });

  testWidgets('the Priority chip shows the level when one is set', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OutcomeAttributeStrip(
            priority: 1,
            onPriorityTap: () {},
            onEnergyTap: () {},
            onEstimateTap: () {},
            onDueTap: () {},
            onClearDue: () {},
          ),
        ),
      ),
    );

    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
    // The unset prompt is gone once a level is set.
    expect(
      tester
          .widgetList<MetaChip>(find.byType(MetaChip))
          .map((chip) => chip.label),
      ['Energy', 'Set', 'Due'],
    );
  });
}
