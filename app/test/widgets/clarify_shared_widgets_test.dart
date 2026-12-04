import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';

void main() {
  testWidgets('estimate picker selects and clears the same option', (
    tester,
  ) async {
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyEstimatePicker(
              selectedMinutes: selected,
              onSelect: (minutes) => setState(() => selected = minutes),
            ),
          ),
        ),
      ),
    );
    expect(
      find.byType(ClarifyEstimateChip),
      findsNWidgets(kEstimateOptionsMinutes.length),
    );
    await tester.tap(find.text('30m'));
    await tester.pumpAndSettle();
    expect(selected, 30);
    await tester.tap(find.text('30m'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    await tester.tap(find.text('2h'));
    await tester.pumpAndSettle();
    expect(selected, 120);
  });

  testWidgets('priority picker selects and clears the same option', (
    tester,
  ) async {
    OutcomePriority? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyPriorityPicker(
              selected: selected,
              onSelect: (level) => setState(() => selected = level),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(selected, OutcomePriority.high);
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    await tester.tap(find.text('Low'));
    await tester.pumpAndSettle();
    expect(selected, OutcomePriority.low);
  });

  testWidgets('the priority picker names itself and its state for a reader', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ClarifyPriorityPicker(
            selected: OutcomePriority.medium,
            onSelect: (_) {},
          ),
        ),
      ),
    );

    expect(find.bySemanticsLabel('Priority: High'), findsOneWidget);
    expect(find.bySemanticsLabel('Priority: Medium'), findsOneWidget);
    expect(find.bySemanticsLabel('Priority: Low'), findsOneWidget);
    expect(
      tester
          .widget<Semantics>(find.bySemanticsLabel('Priority: Medium'))
          .properties
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<Semantics>(find.bySemanticsLabel('Priority: High'))
          .properties
          .selected,
      isFalse,
    );
  });
}
