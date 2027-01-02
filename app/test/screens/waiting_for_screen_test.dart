import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/inbox_provider.dart';
import 'package:jeeves/providers/projects_provider.dart';
import 'package:jeeves/screens/waiting_for/waiting_for_screen.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:jeeves/widgets/priority_label.dart';
import 'package:jeeves/widgets/project_group_frame.dart';

/// The titles of the rows, top to bottom as drawn.
List<String> _rowTitles(WidgetTester tester) {
  final rows = find.byType(OutcomeRow);
  final drawn = <(double, String)>[
    for (var i = 0; i < rows.evaluate().length; i++)
      (
        tester.getTopLeft(rows.at(i)).dy,
        tester.widget<OutcomeRow>(rows.at(i)).title,
      ),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final row in drawn) row.$2];
}

void main() {
  testWidgets('grouped Outcomes share metadata and retain detail routing', (
    tester,
  ) async {
    final todo = Todo(
      id: 'report',
      title: 'Report',
      userId: 'local',
      createdAt: DateTime(2030),
      intent: 'next',
      energyLevel: 'high',
      priority: 2,
      timeEstimate: 125,
      dueDate: DateTime(2030, 3, 15),
    );
    String? openedOutcomeId;
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const WaitingForScreen()),
        GoRoute(
          path: '/task/:id',
          builder: (_, state) {
            openedOutcomeId = state.pathParameters['id'];
            return const Scaffold(body: Text('Detail'));
          },
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inboxItemsProvider.overrideWith((_) => Stream.value([])),
          // The list has an Outcome in no Project, so it needs no names to
          // draw. The read is stood in for, so the test does not reach for a
          // database it has not got.
          projectNamesProvider.overrideWith((_) => Stream.value(const {})),
          waitingListGroupedProvider.overrideWith(
            (_) => Stream.value({
              const Tag(
                id: 'person',
                name: 'Trixy',
                type: 'person',
                userId: 'local',
              ): [
                todo,
              ],
            }),
          ),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump();
    expect(find.text('Trixy'), findsOneWidget);
    expect(find.byType(OutcomeRow), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
    expect(find.text('Mar 15, 2030'), findsOneWidget);
    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(find.text('Medium'), findsOneWidget);
    await tester.tap(find.text('2h 5m'));
    await tester.pumpAndSettle();
    expect(openedOutcomeId, 'report');
    await tester.pumpWidget(const SizedBox());
    router.dispose();
  });

  testWidgets("a Project's Outcomes stand together under each Person", (
    tester,
  ) async {
    Todo outcome(String id, {String? projectId}) => Todo(
          id: id,
          title: 'Outcome $id',
          userId: 'local',
          createdAt: DateTime(2030),
          intent: 'next',
          projectId: projectId,
        );
    const trixy =
        Tag(id: 'trixy', name: 'Trixy', type: 'person', userId: 'local');
    const robin =
        Tag(id: 'robin', name: 'Robin', type: 'person', userId: 'local');

    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const WaitingForScreen()),
        GoRoute(
          path: '/task/:id',
          builder: (_, _) => const Scaffold(body: Text('Detail')),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inboxItemsProvider.overrideWith((_) => Stream.value([])),
          waitingListGroupedProvider.overrideWith(
            (_) => Stream.value({
              trixy: [
                outcome('a', projectId: 'p1'),
                outcome('b'),
                outcome('c', projectId: 'p1'),
              ],
              robin: [outcome('c', projectId: 'p1')],
            }),
          ),
          projectNamesProvider
              .overrideWith((_) => Stream.value({'p1': 'Move house'})),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    // Under Trixy the two Outcomes of the Project stand together, and the
    // Outcome with no Project comes after the rule. Under Robin the one that
    // waits for both People stands alone.
    expect(_rowTitles(tester),
        ['Outcome a', 'Outcome c', 'Outcome b', 'Outcome c']);
    expect(find.byKey(projectGroupRuleKey), findsOneWidget);
    // Each of the Project's two rows under Trixy draws its part of the line;
    // the single row under Robin has none.
    expect(find.byKey(projectGroupLineKey), findsNWidgets(2));
    // The Project is named under both People, each time over its first row
    // there.
    expect(find.text('Move house'), findsNWidgets(2));

    // Selected under one Person, the Outcome that waits for two counts once.
    await tester.longPress(find.text('Outcome c').first);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    router.dispose();
  });
}
