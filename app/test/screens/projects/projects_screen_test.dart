/// The Projects tab (issue #1333): what a row says, the order, opening a
/// Project and coming back to the list, and the three states of the page.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/gtd_database.dart' show Project;
import 'package:jeeves/providers/projects_provider.dart';
import 'package:jeeves/screens/projects/projects_empty_state.dart';
import 'package:jeeves/screens/projects/projects_screen.dart';
import 'package:jeeves/widgets/state_surfaces.dart';

ProjectWithCounts _project(
  String id,
  String name, {
  int open = 0,
  int done = 0,
}) =>
    (
      project: Project(
        id: id,
        userId: 'u',
        name: name,
        projectPlace: 'next',
        createdAt: DateTime.utc(2026, 12, 1),
      ),
      openCount: open,
      doneCount: done,
    );

/// The four Projects the provider hands the page, in its own order.
final _listed = [
  _project('house', 'Move house', open: 4, done: 15),
  _project('concert', 'Village concert', open: 3),
  _project('allotment', 'Allotment', done: 4),
  _project('zebra', 'Zebra'),
];

void main() {
  /// Mounts the page on a small router: the tab, a stub Project page and a
  /// stub Next.
  Future<void> pump(
    WidgetTester tester,
    Stream<List<ProjectWithCounts>> projects, {
    Size size = const Size(390, 1600),
    double textScale = 1,
    double bottomInset = 0,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    if (bottomInset > 0) {
      // The system navigation bar takes this many pixels off the bottom.
      tester.view.padding = FakeViewPadding(bottom: bottomInset);
    }
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/projects',
      routes: [
        GoRoute(
          path: '/projects',
          builder: (context, state) => const Scaffold(body: ProjectsScreen()),
        ),
        GoRoute(
          path: '/projects/:id',
          builder: (context, state) => Scaffold(
            body: Text('project ${state.pathParameters['id']}'),
          ),
        ),
        GoRoute(
          path: '/next',
          builder: (context, state) => const Scaffold(body: Text('next')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [projectsProvider.overrideWith((_) => projects)],
      child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ));
    await tester.pump();
  }

  double top(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  /// The Jeeves lines of the empty tab that are on screen.
  List<String> shownLines(WidgetTester tester) => [
        for (final line in projectsEmptyPool)
          if (find.text(line).evaluate().isNotEmpty) line,
      ];

  testWidgets('a row says the open and done counts, or No Outcomes',
      (tester) async {
    await pump(tester, Stream.value(_listed));

    expect(find.text('4 open · 15 done'), findsOneWidget);
    expect(find.text('3 open'), findsOneWidget);
    expect(find.text('4 done'), findsOneWidget);
    expect(find.text('No Outcomes'), findsOneWidget);
    // A zero part is left out: no "0 open", no "0 done".
    expect(find.textContaining('0 open'), findsNothing);
    expect(find.textContaining('0 done'), findsNothing);
  });

  testWidgets('the rows keep the order of the read, and nothing is added',
      (tester) async {
    await pump(tester, Stream.value(_listed));

    expect(top(tester, 'Move house'), lessThan(top(tester, 'Village concert')));
    expect(top(tester, 'Village concert'), lessThan(top(tester, 'Allotment')));
    expect(top(tester, 'Allotment'), lessThan(top(tester, 'Zebra')));
    // No heading, no search, no button, no filter.
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(TextFormField), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byType(FilterChip), findsNothing);
  });

  testWidgets('a row is one button for a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, Stream.value(_listed));

    // One node carries the whole row: a button with a name and its counts,
    // not a button whose parts read as separate nodes.
    expect(
      find.bySemanticsLabel('Move house\n4 open · 15 done'),
      findsOneWidget,
    );

    final node = tester.getSemantics(find.byKey(const Key('project_row_house')));
    expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
    expect(node.label, contains('Move house'));
    expect(node.label, contains('4 open · 15 done'));
    handle.dispose();
  });

  testWidgets('a tap opens that Project, and Back returns to the list',
      (tester) async {
    await pump(tester, Stream.value(_listed));

    await tester.tap(find.text('Village concert'));
    await tester.pumpAndSettle();
    expect(find.text('project concert'), findsOneWidget);

    // The page was pushed, so the system Back has somewhere to return to.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('project concert'), findsNothing);
    expect(find.text('Village concert'), findsOneWidget);
    expect(find.text('Move house'), findsOneWidget);
  });

  testWidgets('with no Projects it says how one begins, and Go to Next',
      (tester) async {
    await pump(tester, Stream.value(const <ProjectWithCounts>[]));

    expect(find.text('One begins when an Outcome needs a next step.'),
        findsOneWidget);
    expect(find.text('How to begin one'), findsOneWidget);
    expect(find.text('Tap “No Project” and name one'), findsOneWidget);
    expect(find.text('On any Outcome'), findsOneWidget);
    expect(
        find.text('Select a few Outcomes, then Project'), findsOneWidget);
    expect(find.text('In any list, with a long press'), findsOneWidget);
    expect(find.text('Go to Next'), findsOneWidget);
    expect(shownLines(tester), hasLength(1));
    // The ways are the ones that work now: no way that does not exist is named.
    expect(find.textContaining('Add next step'), findsNothing);
    expect(find.textContaining('Name several'), findsNothing);
  });

  testWidgets('the Jeeves line is picked once, and stays through a rebuild',
      (tester) async {
    final controller = StreamController<List<ProjectWithCounts>>();
    addTearDown(controller.close);
    await pump(tester, controller.stream);
    controller.add(const <ProjectWithCounts>[]);
    await tester.pumpAndSettle();
    final line = shownLines(tester).single;

    // The read answers again with the same emptiness: the page rebuilds.
    controller.add(const <ProjectWithCounts>[]);
    await tester.pumpAndSettle();

    expect(shownLines(tester), [line]);
  });

  testWidgets('Go to Next lands on Next', (tester) async {
    await pump(tester, Stream.value(const <ProjectWithCounts>[]));

    await tester.tap(find.text('Go to Next'));
    await tester.pumpAndSettle();

    expect(find.text('next'), findsOneWidget);
  });

  testWidgets('while the read is pending there are still placeholder rows',
      (tester) async {
    final handle = tester.ensureSemantics();
    await pump(
      tester,
      Stream.fromFuture(Completer<List<ProjectWithCounts>>().future),
    );

    expect(find.byKey(ProjectsLoading.surfaceKey), findsOneWidget);
    expect(find.bySemanticsLabel('Loading'), findsOneWidget);
    expect(find.text('Go to Next'), findsNothing);
    expect(find.text('One begins when an Outcome needs a next step.'),
        findsNothing);
    handle.dispose();
  });

  testWidgets('a failed read shows the plain error surface', (tester) async {
    await pump(tester, Stream.error(StateError('the store refused')));

    expect(find.byKey(ErrorSurface.surfaceKey), findsOneWidget);
    expect(find.text('Go to Next'), findsNothing);
  });

  testWidgets('at 320 dp and 130% a long name wraps and is never cut',
      (tester) async {
    const long =
        'Renovate the cottage kitchen and the bathroom and the roof and the '
        'boiler and the garden wall again!';
    await pump(
      tester,
      Stream.value([_project('long', long, open: 12, done: 34)]),
      size: const Size(320, 800),
      textScale: 1.3,
    );

    expect(find.text(long), findsOneWidget);
    expect(find.text('12 open · 34 done'), findsOneWidget);
    // More than one line of the name is drawn.
    expect(tester.getSize(find.text(long)).height, greaterThan(40));
  });

  testWidgets('the empty tab scrolls to Go to Next when it does not fit',
      (tester) async {
    await pump(tester, Stream.value(const <ProjectWithCounts>[]),
        size: const Size(320, 240), textScale: 1.3);

    // Below the fold to begin with.
    expect(tester.getRect(find.text('Go to Next')).bottom, greaterThan(240));

    await tester.ensureVisible(find.text('Go to Next'));
    await tester.pumpAndSettle();

    expect(
        tester.getRect(find.text('Go to Next')).bottom, lessThanOrEqualTo(240));
  });

  testWidgets('the empty tab fills the height when there is room',
      (tester) async {
    await pump(tester, Stream.value(const <ProjectWithCounts>[]),
        size: const Size(390, 1200));

    expect(tester.getRect(find.text('Go to Next')).bottom,
        greaterThan(1200 - 64));
  });

  testWidgets('Go to Next clears the system navigation bar', (tester) async {
    await pump(tester, Stream.value(const <ProjectWithCounts>[]),
        size: const Size(360, 780), bottomInset: 48);

    // The bar takes the bottom 48 pixels: the button is above it, not under.
    expect(tester.getRect(find.text('Go to Next')).bottom,
        lessThanOrEqualTo(780 - 48));
  });

  testWidgets('Go to Next clears the bar when the tab is scrolled to the end',
      (tester) async {
    await pump(tester, Stream.value(const <ProjectWithCounts>[]),
        size: const Size(360, 420), bottomInset: 48);

    await tester.drag(
        find.byKey(ProjectsEmptyState.surfaceKey), const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(tester.getRect(find.text('Go to Next')).bottom,
        lessThanOrEqualTo(420 - 48));
  });

  testWidgets('the glyph and Jeeves\'s line sit in the middle of the tab',
      (tester) async {
    await pump(tester, Stream.value(const <ProjectWithCounts>[]),
        size: const Size(360, 780));

    final surface = tester.getRect(find.byKey(ProjectsEmptyState.surfaceKey));
    final glyph = tester.getRect(find.byKey(ProjectsEmptyState.glyphKey));
    final sentence = tester
        .getRect(find.text('One begins when an Outcome needs a next step.'));
    final ways = tester.getRect(find.text('How to begin one'));

    // The glyph is not at the top of the tab: the room above it and the room
    // below the sentence are about the same.
    final above = glyph.top - surface.top;
    final below = ways.top - sentence.bottom;
    expect(above, greaterThan(60));
    expect(below, closeTo(above, 40));
  });

  testWidgets('the chevron is centred on the row', (tester) async {
    const long =
        'Renovate the cottage kitchen and the bathroom and the roof and the '
        'boiler and the garden wall again!';
    await pump(
      tester,
      Stream.value([_project('long', long, open: 12, done: 34)]),
      size: const Size(320, 800),
      textScale: 1.3,
    );

    final row = tester.getRect(find.byKey(const Key('project_row_long')));
    final chevron = tester.getRect(find.byIcon(Icons.chevron_right));

    expect(chevron.center.dy, closeTo(row.center.dy, 2));
    // The Project glyph stays in line with the first line of the name.
    final glyph =
        tester.getRect(find.byIcon(Icons.account_tree_outlined).first);
    final name = tester.getRect(find.text(long));
    expect(glyph.top, closeTo(name.top + 2, 1));
  });

  testWidgets('the loading blocks are the grey of the design', (tester) async {
    await pump(
      tester,
      Stream.fromFuture(Completer<List<ProjectWithCounts>>().future),
    );

    final block = tester.widget<Container>(find
        .descendant(
          of: find.byKey(ProjectsLoading.surfaceKey),
          matching: find.byType(Container),
        )
        .first);
    final decoration = block.decoration! as BoxDecoration;
    expect(decoration.color, const Color(0xFFE5E7EB));
  });
}
