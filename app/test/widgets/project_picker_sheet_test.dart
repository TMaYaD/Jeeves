/// The Project picker (issue #1761): what it lists, what typing offers, and
/// that it only returns a choice.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart' show Project;
import 'package:jeeves/providers/projects_provider.dart';
import 'package:jeeves/widgets/project_picker_sheet.dart';

ProjectWithCounts _project(
  String name, {
  int openCount = 0,
  int doneCount = 0,
  String? lastUsedAt,
}) =>
    (
      project: Project(
        id: name,
        userId: 'u',
        name: name,
        projectPlace: 'next',
        lastUsedAt: lastUsedAt,
        createdAt: DateTime.utc(2026, 12, 1),
      ),
      openCount: openCount,
      doneCount: doneCount,
    );

/// [count] Projects, named in list order.
List<ProjectWithCounts> _projects(int count) => [
      for (var i = 0; i < count; i++)
        _project('Project ${i.toString().padLeft(2, '0')}', openCount: 2),
    ];

void main() {
  late List<ProjectChoice?> choices;

  setUp(() => choices = []);

  Future<void> open(
    WidgetTester tester,
    List<ProjectWithCounts> projects, {
    String? currentProjectId,
    List<ChosenOutcome>? chosen,
    double textScale = 1,
    Size size = const Size(400, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        projectsProvider.overrideWith((ref) => Stream.value(projects)),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => choices.add(await showProjectPickerSheet(
                  context,
                  currentProjectId: currentProjectId,
                  chosen: chosen)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(
        find.byKey(const Key('project_picker_field')), text);
    await tester.pumpAndSettle();
  }

  Finder newOffer() => find.byKey(const Key('project_picker_new'));
  Finder takeOut() => find.byKey(const Key('project_picker_take_out'));

  testWidgets('with no Projects it says so and lists nothing', (tester) async {
    await open(tester, const []);

    expect(find.text('What would you call the whole thing?'), findsOneWidget);
    expect(find.text('Find one, or type a new name'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
          (w) => w is Text && noProjectsPool.contains(w.data)),
      findsOneWidget,
    );
    expect(find.text('This Outcome could be the first of one.'),
        findsOneWidget);
    expect(takeOut(), findsNothing);
  });

  testWidgets('seven Projects are one list, with their open counts',
      (tester) async {
    await open(tester,
        [..._projects(6), _project('Repaint the spare room')]);

    expect(find.text('LAST USED'), findsNothing);
    expect(find.text('ALL 7'), findsNothing);
    expect(find.text('2 open'), findsWidgets);
    expect(find.text('No Outcomes'), findsOneWidget);
    expect(find.text('Project 00'), findsOneWidget);
  });

  testWidgets('from eight, the three last used come first', (tester) async {
    await open(tester, [
      ..._projects(5),
      _project('Alpha', lastUsedAt: '2026-12-01T00:00:00.000Z'),
      _project('Beta', lastUsedAt: '2026-12-03T00:00:00.000Z'),
      _project('Gamma', lastUsedAt: '2026-12-02T00:00:00.000Z'),
    ]);

    expect(find.text('LAST USED'), findsOneWidget);
    final used = [
      for (final name in ['Beta', 'Gamma', 'Alpha'])
        tester.getTopLeft(find.byKey(Key('project_row_last_$name'))).dy,
    ];
    expect(used, [...used]..sort());
    expect(find.byKey(const Key('project_row_last_Project 00')), findsNothing);
    expect(find.text('ALL 8'), findsOneWidget);
    // Repeated in the whole list.
    await tester.scrollUntilVisible(
        find.byKey(const Key('project_row_all_Beta')), 100,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first);
  });

  testWidgets('with 58 the field stays in view while the list scrolls',
      (tester) async {
    await open(tester, _projects(58));
    final last = find.byKey(const Key('project_row_all_Project 57'));

    await tester.scrollUntilVisible(last, 300,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first);

    expect(
        find.byKey(const Key('project_picker_field')).hitTestable(),
        findsOneWidget);
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect((choices.single as ChosenProject).projectId, 'Project 57');
  });

  testWidgets('typing narrows the list and offers a new Project',
      (tester) async {
    await open(tester,
        [_project('Move house'), _project('Village concert')]);

    await type(tester, ' house ');

    expect(find.text('New Project “house”'), findsOneWidget);
    expect(find.textContaining('Move house'), findsOneWidget);
    expect(find.textContaining('Village concert'), findsNothing);
    final span = tester
        .widgetList<RichText>(find.byType(RichText))
        .firstWhere((w) => w.text.toPlainText() == 'Move house')
        .text;
    final bold = <String>[];
    span.visitChildren((child) {
      if (child is TextSpan && child.style?.fontWeight == FontWeight.w800) {
        bold.add(child.text!);
      }
      return true;
    });
    expect(bold, ['house']);

    await tester.tap(newOffer());
    await tester.pumpAndSettle();
    expect((choices.single as NewProjectName).name, 'house');
  });

  testWidgets('a name that exists already is not offered as new',
      (tester) async {
    await open(tester, [_project('Move house')]);

    await type(tester, '  MOVE HOUSE ');

    expect(newOffer(), findsNothing);
    expect(find.textContaining('Move house'), findsOneWidget);
  });

  testWidgets('no match says so', (tester) async {
    await open(tester, [_project('Move house')]);

    await type(tester, 'piano');

    expect(find.text('You have none by that name.'), findsOneWidget);
    expect(newOffer(), findsOneWidget);
  });

  testWidgets('a name stops at 100 characters', (tester) async {
    await open(tester, const []);

    await type(tester, 'x' * 130);
    await tester.tap(newOffer());
    await tester.pumpAndSettle();

    expect((choices.single as NewProjectName).name, 'x' * 100);
  });

  testWidgets('with a Project it ticks it and offers to take it out', (tester) async {
    await open(tester,
        [_project('Move house'), _project('Village concert', openCount: 6)],
        currentProjectId: 'Village concert');

    expect(find.text('Project'), findsOneWidget);
    expect(find.textContaining('ties'), findsNothing);
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);

    await tester.tap(takeOut());
    await tester.pumpAndSettle();
    expect(choices.single, isA<TakeOutOfProject>());
  });

  testWidgets('a Project that is not there reads as none', (tester) async {
    await open(tester, [_project('Move house')], currentProjectId: 'gone');

    expect(find.text('What would you call the whole thing?'), findsOneWidget);
    expect(takeOut(), findsNothing);
  });

  testWidgets('closing it chooses nothing', (tester) async {
    await open(tester, [_project('Move house')]);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(choices, [null]);
  });

  testWidgets('long names fit 320 dp with text at 130%, keyboard up',
      (tester) async {
    final long = 'A very long Project name ' * 4;
    await open(
      tester,
      [_project(long.substring(0, 100), openCount: 3), ..._projects(8)],
      currentProjectId: long.substring(0, 100),
      textScale: 1.3,
      size: const Size(320, 700),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  for (final (name, target, isExpected) in [
    (
      'take-out',
      () => takeOut(),
      isA<TakeOutOfProject>(),
    ),
    (
      'a Project',
      () => find.byKey(const Key('project_row_all_Project 03')),
      isA<ChosenProject>()
          .having((c) => c.projectId, 'projectId', 'Project 03'),
    ),
  ]) {
    testWidgets('$name can be tapped at 320 dp and 130%, keyboard up',
        (tester) async {
      await open(
        tester,
        _projects(8),
        currentProjectId: _projects(8).first.project.id,
        textScale: 1.3,
        size: const Size(320, 700),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(target(), 100,
          scrollable: find
              .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable))
              .first);
      await tester.ensureVisible(target());
      await tester.pumpAndSettle();
      expect(target().hitTestable(), findsOneWidget);
      await tester.tap(target());
      await tester.pumpAndSettle();

      expect(choices.single, isExpected);
    });
  }

  group('for several Outcomes', () {
    ChosenOutcome outcome(String title, [String? projectId]) =>
        (id: title, title: title, projectId: projectId);

    final projects = [
      _project('Move house', openCount: 2),
      _project('Village concert', openCount: 1),
    ];
    Finder ticked() => find.byIcon(Icons.radio_button_checked);

    testWidgets('with none in a Project: the question and the names',
        (tester) async {
      await open(tester, projects,
          chosen: [outcome('Get quotes'), outcome('Pack')]);

      expect(
          find.text('What would you call the whole thing?'), findsOneWidget);
      expect(find.text('For Get quotes and Pack'), findsOneWidget);
      expect(ticked(), findsNothing);
      expect(takeOut(), findsNothing);
    });

    testWidgets('with no Projects at all it speaks of them', (tester) async {
      await open(tester, const [],
          chosen: [outcome('Get quotes'), outcome('Pack')]);

      expect(find.text('These Outcomes could be the first of one.'),
          findsOneWidget);
    });

    testWidgets('all in one: it is ticked and can be left', (tester) async {
      await open(tester, projects, chosen: [
        outcome('Get quotes', 'Village concert'),
        outcome('Pack', 'Village concert'),
      ]);

      expect(find.text('Project'), findsOneWidget);
      expect(ticked(), findsOneWidget);
      await tester.tap(find.text('Take them out of Village concert'));
      await tester.pumpAndSettle();
      expect(choices.single, isA<TakeOutOfProject>());
    });

    testWidgets('one Project and none: nothing is ticked', (tester) async {
      await open(tester, projects, chosen: [
        outcome('Get quotes', 'Village concert'),
        outcome('Pack'),
      ]);

      expect(
          find.text(
              '2 Outcomes: from Village concert and one with no Project.'),
          findsOneWidget);
      expect(ticked(), findsNothing);
      expect(find.text('Take them out of Village concert'), findsOneWidget);
    });

    testWidgets('two Projects: neither ticked, both named', (tester) async {
      await open(tester, projects, chosen: [
        outcome('Get quotes', 'Village concert'),
        outcome('Pack', 'Move house'),
      ]);

      expect(
          find.text(
              '2 Outcomes: from Village concert and from Move house.'),
          findsOneWidget);
      expect(ticked(), findsNothing);
      expect(find.text('Take them out of their Projects'), findsOneWidget);
    });

    testWidgets('long names fit 320 dp with text at 130%, keyboard up',
        (tester) async {
      final long = ('A very long Project name ' * 4).substring(0, 100);
      final other = ('Another long Project name ' * 4).substring(0, 100);
      await open(
        tester,
        [_project(long, openCount: 3), _project(other), ..._projects(8)],
        chosen: [outcome(long, long), outcome(other, other), outcome(long)],
        textScale: 1.3,
        size: const Size(320, 700),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // The long line scrolls away with the title, and the field is still
      // there to type in.
      await tester.drag(
          find.byType(CustomScrollView), const Offset(0, -1000));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('project_picker_field')).hitTestable(),
          findsOneWidget);
    });
  });
}
