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

/// The fill the label was painted with, read off the rendered box.
Color _renderedFill(WidgetTester tester) {
  final container = tester.widget<Container>(
    find
        .descendant(
          of: find.byType(PriorityLabel),
          matching: find.byType(Container),
        )
        .first,
  );
  return (container.decoration! as BoxDecoration).color!;
}

/// The ink the word was painted with, read off the rendered text.
Color _renderedInk(WidgetTester tester) {
  final text = tester.widget<Text>(find.text('High'));
  return text.style!.color!;
}

void main() {
  test('each level has the fill the design names', () {
    // The palette is a decision, not a derivation: the three fills are the
    // logo palette's peach, butter and sky, and never red or amber.
    expect(priorityFillColor(OutcomePriority.high), const Color(0xFFFDBA74));
    expect(priorityFillColor(OutcomePriority.medium), const Color(0xFFFDE68A));
    expect(priorityFillColor(OutcomePriority.low), const Color(0xFF60A5FA));
  });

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

  testWidgets('the label shows the level word on the level fill', (
    tester,
  ) async {
    for (final level in OutcomePriority.values) {
      await tester.pumpWidget(_host(PriorityLabel(priority: level)));
      expect(find.text(level.label), findsOneWidget);
      expect(_renderedFill(tester), priorityFillColor(level));
    }
  });

  testWidgets('the label keeps its colours under any theme', (tester) async {
    for (final theme in [ThemeData.light(), ThemeData.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(body: const PriorityLabel(priority: OutcomePriority.high)),
        ),
      );
      expect(_renderedFill(tester), const Color(0xFFFDBA74));
      expect(_renderedInk(tester), const Color(0xFF1A1A2E));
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
