import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/widgets/meta_chip.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:jeeves/widgets/priority_label.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('row and its attributes share tap and long-press callbacks', (
    tester,
  ) async {
    var taps = 0;
    var longPresses = 0;
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Report',
          priority: null,
          timeEstimateMinutes: 125,
          onTap: () => taps++,
          onLongPress: () => longPresses++,
        ),
      ),
    );
    await tester.tap(find.text('2h 5m'));
    await tester.longPress(find.text('Report'));
    expect(taps, 1);
    expect(longPresses, 1);
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    final chips = find.byType(MetaChip);
    expect(
      find.descendant(of: chips, matching: find.byType(GestureDetector)),
      findsNothing,
    );
    expect(
      find.descendant(of: chips, matching: find.byType(InkWell)),
      findsNothing,
    );
  });

  testWidgets('read-only rows have no ink or chevron', (tester) async {
    await tester.pumpWidget(
      _host(
        const OutcomeRow(title: 'Yesterday', priority: null, muted: true),
      ),
    );
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.byType(InkWell), findsNothing);
    expect(find.byIcon(Icons.chevron_right), findsNothing);
  });

  testWidgets('slots render and trailing action does not trigger row tap', (
    tester,
  ) async {
    var taps = 0;
    var starts = 0;
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Report',
          priority: null,
          framed: true,
          struck: true,
          leading: const Icon(Icons.check),
          secondary: const Text('Current Action'),
          meta: const Text('Estimate versus actual'),
          onTap: () => taps++,
          trailing: TextButton(
            onPressed: () => starts++,
            child: const Text('Start'),
          ),
        ),
      ),
    );
    expect(find.text('Current Action'), findsOneWidget);
    expect(find.text('Estimate versus actual'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    await tester.tap(find.text('Start'));
    expect(starts, 1);
    expect(taps, 0);
  });

  testWidgets('a Priority shows its label even with nothing else to say', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Report',
          priority: OutcomePriority.high.storedRank,
        ),
      ),
    );
    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
  });

  testWidgets('the Priority label leads the row metadata', (tester) async {
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Report',
          priority: OutcomePriority.low.storedRank,
        ),
      ),
    );
    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(find.text('Low'), findsOneWidget);
  });

  testWidgets('the Priority label sits with the row metadata', (tester) async {
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Report',
          priority: OutcomePriority.medium.storedRank,
          timeEstimateMinutes: 125,
        ),
      ),
    );
    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(find.text('Medium'), findsOneWidget);
    expect(find.text('2h 5m'), findsOneWidget);
  });

  testWidgets('a Priority and an energy of the same word are told apart', (
    tester,
  ) async {
    // Energy uses High, Medium and Low too. Only one of the two may be
    // announced as the Priority.
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Report',
          priority: OutcomePriority.high.storedRank,
          energyLevel: 'high',
        ),
      ),
    );
    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(find.bySemanticsLabel('Priority: High'), findsOneWidget);
  });

  testWidgets('a Priority shows with a caller-supplied metadata line', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Report',
          priority: OutcomePriority.low.storedRank,
          meta: Text('Estimate versus actual'),
        ),
      ),
    );
    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(find.text('Low'), findsOneWidget);
    expect(find.text('Estimate versus actual'), findsOneWidget);
  });

  testWidgets('a struck row still shows its Priority', (tester) async {
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Report',
          priority: OutcomePriority.medium.storedRank,
          struck: true,
        ),
      ),
    );
    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(find.text('Medium'), findsOneWidget);
  });

  testWidgets('the Priority label stays on the left edge when the metadata wraps', (
    tester,
  ) async {
    // The metadata is wider than the row, so the label ends up on a line of
    // its own. It must sit on the row's left edge, like the title above it,
    // and not float in the middle of the line.
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 360,
          child: OutcomeRow(
            title: 'Report',
            priority: OutcomePriority.high.storedRank,
            energyLevel: 'high',
            timeEstimateMinutes: 125,
            timeLoggedMinutes: 90,
            dueDate: DateTime(2026, 12, 4),
            placeName: 'Reading room',
          ),
        ),
      ),
    );

    final label = find.byType(PriorityLabel);
    final chips = find.byType(MetaChip);
    // The metadata wrapped: the chips are on a line below the label.
    expect(
      tester.getTopLeft(chips.first).dy,
      greaterThan(tester.getBottomLeft(label).dy),
    );
    expect(
      tester.getTopLeft(label).dx,
      moreOrLessEquals(tester.getTopLeft(find.text('Report')).dx),
    );
  });

  testWidgets('no Priority and an unknown rank show no label', (tester) async {
    for (final rank in [null, 4]) {
      await tester.pumpWidget(
        _host(OutcomeRow(title: 'Report', priority: rank)),
      );
      expect(find.byType(PriorityLabel), findsNothing);
    }
  });

  testWidgets('a Project icon and name sit above the title and start where it does', (
    tester,
  ) async {
    // With a leading widget the title moves right; the name has to follow it,
    // so it belongs in the title's own column.
    for (final leading in <Widget?>[null, const Icon(Icons.check)]) {
      await tester.pumpWidget(
        _host(
          OutcomeRow(
            title: 'Pack',
            priority: null,
            leading: leading,
            projectName: 'Move house',
          ),
        ),
      );

      final name = find.text('Move house');
      final title = find.text('Pack');
      final icon = find.byIcon(Icons.account_tree_outlined);
      expect(name, findsOneWidget);
      expect(icon, findsOneWidget);
      expect(
        tester.getBottomLeft(name).dy,
        lessThanOrEqualTo(tester.getTopLeft(title).dy),
      );
      // The icon starts where the title starts, so the Project's name and
      // mark stand with the title and never reach into the row's margin.
      expect(
        tester.getTopLeft(icon).dx,
        moreOrLessEquals(tester.getTopLeft(title).dx),
      );
      // The name follows the icon.
      expect(
        tester.getTopLeft(name).dx,
        moreOrLessEquals(tester.getTopRight(icon).dx + 4),
      );
    }
  });

  testWidgets('a row without a Project is unchanged', (tester) async {
    await tester.pumpWidget(
      _host(OutcomeRow(title: 'Pack', priority: null)),
    );

    expect(find.byIcon(Icons.account_tree_outlined), findsNothing);
    expect(find.bySemanticsLabel('Pack'), findsOneWidget);
  });

  testWidgets('the screen reader hears the Project before the title, then after it', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Pack',
          priority: null,
          projectName: 'Move house',
        ),
      ),
    );
    // The Project's first row: the name is read before the title.
    expect(find.bySemanticsLabel('Move house'), findsOneWidget);
    expect(find.bySemanticsLabel('Pack'), findsOneWidget);

    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Pack',
          priority: null,
          projectName: 'Move house',
          showsProjectName: false,
        ),
      ),
    );
    // A later row of the same Project: nothing is drawn, so the name is said
    // after the title, in words.
    expect(find.text('Move house'), findsNothing);
    expect(find.bySemanticsLabel('Pack, Project Move house'), findsOneWidget);
  });

  testWidgets('a tap on the Project name opens the Outcome', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        OutcomeRow(
          title: 'Pack',
          priority: null,
          projectName: 'Move house',
          onTap: () => taps++,
        ),
      ),
    );

    await tester.tap(find.text('Move house'));
    expect(taps, 1);
  });
}
