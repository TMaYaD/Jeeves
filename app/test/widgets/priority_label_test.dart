import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/widgets/priority_label.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// The WCAG relative-luminance contrast ratio between two opaque colours.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  test('the ink clears AA on every fill', () {
    // The word is small text on a solid fill, so it needs 4.5:1.
    for (final level in OutcomePriority.values) {
      final ratio = _contrast(priorityInkColor, priorityFillColor(level));
      expect(
        ratio,
        greaterThanOrEqualTo(4.5),
        reason: '${level.label} on its fill is $ratio:1',
      );
    }
  });

  testWidgets('the label shows the level word', (tester) async {
    for (final level in OutcomePriority.values) {
      await tester.pumpWidget(_host(PriorityLabel(priority: level)));
      expect(find.text(level.label), findsOneWidget);
    }
  });

  testWidgets('a screen reader hears it as the Priority', (tester) async {
    // Energy uses the same three words, so the label has to say which of the
    // two it is — otherwise "High" is heard twice with no way to tell.
    await tester.pumpWidget(
      _host(const PriorityLabel(priority: OutcomePriority.high)),
    );
    expect(find.bySemanticsLabel('Priority: High'), findsOneWidget);
  });
}
