import 'dart:async';

import 'package:flutter/material.dart';
import 'package:jeeves/widgets/outcome_multi_select.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/current_action_provider.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/providers/inbox_provider.dart';
import 'package:jeeves/providers/place_gate_provider.dart';
import 'package:jeeves/providers/place_hours_provider.dart';
import 'package:jeeves/providers/projects_provider.dart';
import 'package:jeeves/screens/common/gtd_list_screen.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/screens/next/next_screen.dart';
import 'package:jeeves/screens/someday_maybe/someday_maybe_screen.dart';
import 'package:jeeves/widgets/project_group_frame.dart';
import 'package:jeeves/widgets/state_surfaces.dart';
import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// Builds a standalone GtdListScreen with a custom stream, bypassing routing.
Widget _buildScreen(Stream<List<Todo>> stream) {
  final provider = StreamProvider<List<Todo>>((_) => stream);
  return ProviderScope(
    overrides: [
      inboxItemsProvider.overrideWith((_) => Stream.value([])),
    ],
    child: MaterialApp(
      home: GtdListScreen(provider: provider),
    ),
  );
}

/// The same, with the screen grouping by Project or not, and the Project
/// names it groups with.
Widget _buildGroupingScreen(
  Stream<List<Todo>> stream, {
  required bool groupByProject,
  required Stream<Map<String, String>> projectNames,
}) {
  final provider = StreamProvider<List<Todo>>((_) => stream);
  return ProviderScope(
    overrides: [
      inboxItemsProvider.overrideWith((_) => Stream.value([])),
      projectNamesProvider.overrideWith((_) => projectNames),
    ],
    child: MaterialApp(
      home: GtdListScreen(provider: provider, groupByProject: groupByProject),
    ),
  );
}

/// The titles of the rows, top to bottom as drawn.
List<String> _rowTitles(WidgetTester tester) {
  final rows = find.byType(OutcomeRow);
  final drawn = <(double, String)>[
    for (var i = 0; i < rows.evaluate().length; i++)
      (tester.getTopLeft(rows.at(i)).dy, tester.widget<OutcomeRow>(rows.at(i)).title),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final row in drawn) row.$2];
}

/// How far the list under test is scrolled down.
double _scrollOffset(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;

Todo _todo(String id, String title, {String? projectId}) => Todo(
      id: id,
      title: title,
      doneAt: null,
      createdAt: DateTime(2024, 1, 1),
      intent: 'next',
      userId: kLocalUserId,
      projectId: projectId,
    );

void main() {
  setUpAll(configureSqliteForTests);

  group('GtdListScreen', () {
    for (final entry in <(Widget, String)>[
      (const NextScreen(), 'Nothing on Next'),
      (const SomedayMaybeScreen(), 'Nothing in Someday/Maybe'),
    ]) {
      testWidgets('empty List says ${entry.$2}', (tester) async {
        await tester.pumpWidget(ProviderScope(
          overrides: [
            nextProvider.overrideWith((_) => Stream.value([])),
            // The Next empty state reads the list before time and place hide
            // anything, to tell an empty Next from one where everything on
            // it is waiting (issue #1076).
            nextBeforeHidingProvider.overrideWith((_) => Stream.value([])),
            somedayMaybeProvider.overrideWith((_) => Stream.value([])),
            inboxItemsProvider.overrideWith((_) => Stream.value([])),
            // The Next screen reads the places for the rows and for the calm
            // line about not knowing where the user is.
            currentPlacesProvider.overrideWith((_) => Stream.value(const {})),
            placeHoursProvider.overrideWith((_) => Stream.value(const {})),
            // The hours read the current Actions to drop a replaced Action's, one more
            // live row stream, stubbed for the same reason.
            currentActionsProvider.overrideWith((_) => Stream.value(const {})),
          ],
          child: MaterialApp(home: entry.$1),
        ));
        await tester.pump();
        expect(find.text(entry.$2), findsOneWidget);
      });
    }

    testWidgets('shows empty state message when no items', (tester) async {
      await tester.pumpWidget(_buildScreen(Stream.value([])));
      await tester.pump();
      expect(find.textContaining('Nothing here yet'), findsOneWidget);
    });

    testWidgets('renders the todo titles', (tester) async {
      // The list title lives in the shared AppShell title bar now;
      // this screen renders standalone with no header of its own.
      final items = [
        _todo('a', 'Buy coffee'),
        _todo('b', 'Fix bug'),
      ];
      await tester.pumpWidget(_buildScreen(Stream.value(items)));
      await tester.pump();

      expect(find.byType(OutcomeRow), findsNWidgets(2));
      expect(find.text('Buy coffee'), findsOneWidget);
      expect(find.text('Fix bug'), findsOneWidget);
    });

    testWidgets('tapping item navigates to /task/:id', (tester) async {
      String? pushedRoute;
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) {
              final provider =
                  StreamProvider<List<Todo>>((_) => Stream.value([_todo('x', 'Do something')]));
              return GtdListScreen(provider: provider);
            },
          ),
          GoRoute(
            path: '/task/:id',
            builder: (context, state) {
              pushedRoute = state.pathParameters['id'];
              return const Scaffold(body: Text('Detail'));
            },
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            inboxItemsProvider.overrideWith((_) => Stream.value([])),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Do something'));
      await tester.pumpAndSettle();

      expect(pushedRoute, 'x');
      expect(find.text('Detail'), findsOneWidget);
    });

    testWidgets('a selection survives the list reloading', (tester) async {
      final controller = StreamController<List<Todo>>.broadcast();
      addTearDown(controller.close);
      final trigger = NotifierProvider<_ReloadTrigger, int>(_ReloadTrigger.new);
      final provider = StreamProvider<List<Todo>>((ref) {
        ref.watch(trigger);
        return controller.stream;
      });

      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(home: GtdListScreen(provider: provider)),
      ));
      controller.add([_todo('t1', 'First')]);
      await tester.pumpAndSettle();

      // The user selects the row.
      await tester.longPress(find.text('First'));
      await tester.pumpAndSettle();
      expect(find.byType(OutcomeSelectionBar), findsOneWidget);

      // The list reloads — the same row, and the list is reloading rather
      // than resolved.
      final container =
          ProviderScope.containerOf(tester.element(find.byType(GtdListScreen)));
      container.read(trigger.notifier).bump();
      await tester.pump();
      expect(container.read(provider).isLoading, isTrue);
      controller.add([_todo('t1', 'First')]);
      await tester.pumpAndSettle();

      // The selection is still there: a list that is reloading still holds
      // the rows it had.
      expect(find.byType(OutcomeSelectionBar), findsOneWidget);
    });
  });

  group('GtdListScreen grouping by Project', () {
    const projectNames = {'p1': 'Move house', 'p2': 'Garden'};
    final items = [
      _todo('a1', 'Pack', projectId: 'p1'),
      _todo('b1', 'Mow', projectId: 'p2'),
      _todo('a2', 'Lift', projectId: 'p1'),
      _todo('n1', 'Buy coffee'),
    ];

    testWidgets('names the Project, keeps its rows together, then the rule', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildGroupingScreen(
          Stream.value(items),
          groupByProject: true,
          projectNames: Stream.value(projectNames),
        ),
      );
      await tester.pumpAndSettle();

      // Each name is drawn once, on its Project's first row.
      expect(find.text('Move house'), findsOneWidget);
      expect(find.text('Garden'), findsOneWidget);
      // The rows of a Project stand together, in the order the list had, and
      // the Projects stand in the order of their first row.
      expect(_rowTitles(tester), ['Pack', 'Lift', 'Mow', 'Buy coffee']);
      // The rule parts the Projects from the Outcomes with no Project.
      expect(find.byKey(projectGroupRuleKey), findsOneWidget);
      // The line ties Lift to Pack: each of the Project's rows draws its part
      // of it. Mow is a Project of one row, so it has none.
      expect(find.byKey(projectGroupLineKey), findsNWidgets(2));
    });

    testWidgets("a list that does not group shows today's order", (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildGroupingScreen(
          Stream.value(items),
          groupByProject: false,
          projectNames: Stream.value(projectNames),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Move house'), findsNothing);
      expect(find.byKey(projectGroupRuleKey), findsNothing);
      expect(find.byKey(projectGroupLineKey), findsNothing);
      expect(_rowTitles(tester), ['Pack', 'Mow', 'Lift', 'Buy coffee']);
    });

    testWidgets('the list waits for the Project names', (tester) async {
      final names = StreamController<Map<String, String>>();
      addTearDown(names.close);
      await tester.pumpWidget(
        _buildGroupingScreen(
          Stream.value(items),
          groupByProject: true,
          projectNames: names.stream,
        ),
      );
      await tester.pump();

      // Rows cannot be grouped without the names, and a half-grouped list
      // would jump.
      expect(find.byType(LoadingSurface), findsOneWidget);
      expect(find.text('Pack'), findsNothing);

      names.add(projectNames);
      await tester.pumpAndSettle();

      expect(find.byType(LoadingSurface), findsNothing);
      expect(find.text('Pack'), findsOneWidget);
    });

    testWidgets('the list keeps its place when the Project names arrive and a '
        'row joins a Project', (tester) async {
      final rows = StreamController<List<Todo>>.broadcast();
      // A broadcast controller, so closing it never waits on the list's
      // subscription: a failing test must not hang the run.
      final names = StreamController<Map<String, String>>.broadcast();
      addTearDown(rows.close);
      addTearDown(names.close);

      await tester.pumpWidget(
        _buildGroupingScreen(
          rows.stream,
          groupByProject: true,
          projectNames: names.stream,
        ),
      );

      // The list draws its rows: none of them is in a Project, so it needs no
      // names to draw.
      rows.add([for (var i = 0; i < 30; i++) _todo('t$i', 'Task $i')]);
      await tester.pumpAndSettle();
      expect(find.byType(LoadingSurface), findsNothing);

      // The names are read from the first draw, and they arrive while no row
      // is in a Project: the list is still drawn, and it is not taken away.
      names.add({'p1': 'Move house'});
      await tester.pumpAndSettle();
      expect(find.byType(LoadingSurface), findsNothing);
      expect(find.text('Move house'), findsNothing);

      // The user scrolls down the list.
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
      final place = _scrollOffset(tester);
      expect(place, greaterThan(0));

      // An Outcome joins a Project. The names are here already, so the list
      // is not taken away to be built again: it keeps its rows. Two pumps:
      // the first delivers the rows, the second draws them.
      rows.add([
        _todo('t0', 'Task 0', projectId: 'p1'),
        for (var i = 1; i < 30; i++) _todo('t$i', 'Task $i'),
      ]);
      await tester.pump();
      await tester.pump();
      expect(find.byType(LoadingSurface), findsNothing);

      // The user is where they left off: the list did not scroll back to the
      // top, and it did not go away to be drawn again.
      expect(_scrollOffset(tester), closeTo(place, 0.5));

      // The list is grouped: the Project's name is on the first row of its
      // Outcomes, which is above the place the user is at.
      await tester.scrollUntilVisible(
        find.text('Move house'),
        -200,
        scrollable: find.byType(Scrollable),
      );
      expect(find.text('Move house'), findsOneWidget);
    });

    testWidgets('a failed read of the Project names shows the list ungrouped', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildGroupingScreen(
          Stream.value(items),
          groupByProject: true,
          projectNames: Stream<Map<String, String>>.error(
            Exception('the names did not come'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The list is shown rather than lost: without the names no row can be
      // grouped, so the rows keep the order the list had and draw no rule
      // and no line.
      expect(find.byType(LoadingSurface), findsNothing);
      expect(find.text('Move house'), findsNothing);
      expect(find.byKey(projectGroupRuleKey), findsNothing);
      expect(find.byKey(projectGroupLineKey), findsNothing);
      expect(_rowTitles(tester), ['Pack', 'Mow', 'Lift', 'Buy coffee']);
    });

    testWidgets('Select all and a checkbox work on grouped rows', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildGroupingScreen(
          Stream.value(items),
          groupByProject: true,
          projectNames: Stream.value(projectNames),
        ),
      );
      await tester.pumpAndSettle();

      await tester.longPress(find.text('Pack'));
      await tester.pumpAndSettle();
      expect(find.byType(OutcomeSelectionBar), findsOneWidget);

      await tester.tap(find.byKey(const Key('selection_bar_select_all')));
      await tester.pumpAndSettle();
      expect(find.text('4 selected'), findsOneWidget);
      final rowCheckboxes = find.descendant(
        of: find.byType(OutcomeRow),
        matching: find.byType(Checkbox),
      );
      expect(rowCheckboxes, findsNWidgets(4));
      expect(
        tester.widgetList<Checkbox>(rowCheckboxes).every((box) => box.value!),
        isTrue,
      );

      await tester.tap(rowCheckboxes.first);
      await tester.pumpAndSettle();
      expect(find.text('3 selected'), findsOneWidget);
    });
  });
}

/// Counts the reloads of the list under test.
class _ReloadTrigger extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state = state + 1;
}
