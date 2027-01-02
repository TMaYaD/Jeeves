/// A Project's own page (issue #1761), against a real store: its groups, the
/// two folds, the empty page and leaving a page whose Project has gone.
library;

import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/screens/project/project_screen.dart';
import 'package:jeeves/widgets/project_line.dart';

import '../../helpers/app_title_bar_test_helpers.dart';
import '../../helpers/settle.dart';
import '../../helpers/starts_after_helpers.dart';
import '../../test_helpers.dart';

const _userId = 'local';
final _ts = DateTime.utc(2026, 12, 1, 9);

/// Fails the next write of a Project, then lets writes through.
class _FailOnce extends QueryInterceptor {
  bool armed = false;

  @override
  Future<int> runUpdate(
      QueryExecutor executor, String statement, List<Object?> args) {
    if (armed && statement.contains('"projects"')) {
      armed = false;
      throw StateError('the store refused');
    }
    return super.runUpdate(executor, statement, args);
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late _FailOnce fail;
  late GtdDatabase db;
  late int made;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    fail = _FailOnce();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(fail));
    made = 0;
    await db.into(db.projects).insert(ProjectsCompanion(
        id: const Value('house'),
        userId: const Value(_userId),
        name: const Value('Move house'),
        createdAt: Value(_ts)));
  });
  tearDown(() async => db.close());

  Future<void> outcome(
    String id,
    String title, {
    String intent = 'next',
    DateTime? doneAt,
    DateTime? trashedAt,
    String? person,
  }) async {
    await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        userId: const Value(_userId),
        createdAt: Value(_ts.add(Duration(minutes: made++))),
        intent: Value(intent),
        doneAt: Value(doneAt?.toIso8601String()),
        lastClarifiedAt: Value(trashedAt),
        projectId: const Value('house')));
    if (person != null) {
      await db.into(db.tags).insert(
          TagsCompanion(
              id: Value('person-$person'),
              name: Value(person),
              type: const Value('person'),
              userId: const Value(_userId)),
          mode: InsertMode.insertOrIgnore);
      await db.into(db.todoTags).insert(TodoTagsCompanion(
          id: Value('$id-$person'),
          todoId: Value(id),
          tagId: Value('person-$person'),
          userId: const Value(_userId)));
    }
  }

  Future<void> pump(WidgetTester tester,
      {Size size = const Size(390, 1600), double textScale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/projects/house',
      routes: [
        GoRoute(
          path: '/projects/:id',
          builder: (context, state) =>
              ProjectScreen(projectId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: '/task/:id',
          builder: (context, state) {
            final id = state.pathParameters['id']!;
            return Scaffold(
              body: Column(
                children: [
                  Text('task $id'),
                  Consumer(builder: (context, ref, _) {
                    final outcome =
                        ref.watch(taskDetailTodoProvider(id)).asData?.value;
                    return outcome == null
                        ? const SizedBox.shrink()
                        : ProjectLine(outcome: outcome);
                  }),
                ],
              ),
            );
          },
        ),
        GoRoute(
          path: '/next',
          builder: (context, state) => const Scaffold(body: Text('next')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ));
    await drainRealAsync(tester);
  }

  /// Unmounts, so the live watches close before the test ends.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  double top(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  testWidgets('shows the name, the count and the two open groups',
      (tester) async {
    await outcome('a', 'Chase the solicitor');
    await outcome('b', 'Survey report', person: 'Mr Glossop');
    await outcome('c', 'Book the removal men', intent: 'maybe');
    await pump(tester);

    expect(find.text('PROJECT'), findsOneWidget);
    expect(find.text('Move house'), findsOneWidget);
    expect(find.text('3 open'), findsOneWidget);
    expect(top(tester, 'Can start now'),
        lessThan(top(tester, 'Chase the solicitor')));
    expect(top(tester, 'Book the removal men'),
        lessThan(top(tester, 'Waiting For')));
    expect(top(tester, 'Waiting For'), lessThan(top(tester, 'Survey report')));
    expect(find.text('Waiting for Mr Glossop'), findsOneWidget);
    expect(find.textContaining('done'), findsNothing);
    expect(find.textContaining('trashed'), findsNothing);
    await leave(tester);
  });

  testWidgets('a group with nothing under it has no heading', (tester) async {
    await outcome('b', 'Survey report', person: 'Mr Glossop');
    await pump(tester);

    expect(find.text('Waiting For'), findsOneWidget);
    expect(find.text('Can start now'), findsNothing);
    await leave(tester);
  });

  testWidgets('a tap opens the Outcome', (tester) async {
    await outcome('a', 'Chase the solicitor');
    await pump(tester);

    await tester.tap(find.text('Chase the solicitor'));
    await drainRealAsync(tester);

    expect(find.text('task a'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('the done fold opens to four, newest first, then all',
      (tester) async {
    for (var day = 1; day <= 6; day++) {
      await outcome('d$day', 'Step $day',
          doneAt: DateTime(2026, 12, day, 12).toUtc());
    }
    await pump(tester);

    expect(find.text('6 done'), findsOneWidget);
    expect(find.text('0 open'), findsOneWidget);
    expect(find.text('Step 6'), findsNothing);
    expect(find.byKey(const Key('project_empty')), findsNothing);

    await tester.tap(find.text('6 done'));
    await tester.pump();

    expect(find.text('Done 6 Dec'), findsOneWidget);
    expect(top(tester, 'Step 6'), lessThan(top(tester, 'Step 3')));
    expect(find.text('Step 2'), findsNothing);

    await tester.tap(find.text('Show all 6'));
    await tester.pump();

    expect(find.text('Step 1'), findsOneWidget);
    expect(find.text('Show all 6'), findsNothing);
    await leave(tester);
  });

  testWidgets('the trashed fold is under the done one, and a done Outcome '
      'that is trashed is only there', (tester) async {
    await outcome('a', 'Agree the price',
        doneAt: DateTime.utc(2026, 12, 8, 12));
    await outcome('t', 'Buy a cottage',
        intent: 'trash',
        doneAt: DateTime.utc(2026, 12, 9, 12),
        trashedAt: DateTime.utc(2026, 12, 10, 12));
    await pump(tester);

    expect(find.text('1 done'), findsOneWidget);
    expect(top(tester, '1 done'), lessThan(top(tester, '1 trashed')));

    await tester.tap(find.text('1 trashed'));
    await tester.pump();

    expect(find.text('Buy a cottage'), findsOneWidget);
    expect(find.text('In Trash'), findsOneWidget);
    expect(find.text('Agree the price'), findsNothing);
    expect(find.textContaining('Show all'), findsNothing);
    await leave(tester);
  });

  testWidgets('a Project with no Outcomes says so', (tester) async {
    await pump(tester);

    final line = tester.widget<Text>(find.byKey(const Key('project_empty')));
    expect(projectEmptyPool, contains(line.data));
    expect(find.text('Can start now'), findsNothing);
    expect(find.text('Waiting For'), findsNothing);
    await leave(tester);
  });

  testWidgets('leaves the page when the Project goes', (tester) async {
    await pump(tester);

    await tester.runAsync(() => (db.delete(db.projects)).go());
    await drainRealAsync(tester);

    expect(find.text('next'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Back with nothing to return to goes to Next', (tester) async {
    await pump(tester);

    await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
    await drainRealAsync(tester);

    expect(find.text('next'), findsOneWidget);
    await leave(tester);
  });

  Future<void> openRename(WidgetTester tester) async {
    await tapBarAction(tester, const Key('project_rename'));
  }

  Future<String> storedName(WidgetTester tester) async => (await tester
          .runAsync(() => db.select(db.projects).getSingle()))!
      .name;

  TextButton save(WidgetTester tester) => tester
      .widget<TextButton>(find.byKey(const Key('rename_project_save')));

  testWidgets('Rename changes the page, the line and the picker',
      (tester) async {
    await outcome('a', 'Chase the solicitor');
    await pump(tester);

    await openRename(tester);
    expect(find.text('Rename Project'), findsOneWidget);
    expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Move house');

    await tester.enterText(find.byType(TextField), '  Buy the house ');
    await tester.pump();
    await tester.tap(find.byKey(const Key('rename_project_save')));
    await drainRealAsync(tester);

    expect(find.text('Rename Project'), findsNothing);
    expect(find.text('Buy the house'), findsOneWidget);
    expect(await storedName(tester), 'Buy the house');

    await tester.tap(find.text('Chase the solicitor'));
    await drainRealAsync(tester);
    final line = find.byKey(const Key('project_line'));
    expect(find.descendant(of: line, matching: find.text('Buy the house')),
        findsOneWidget);

    await tester.tap(line);
    await drainRealAsync(tester);
    expect(find.text('Buy the house'), findsWidgets);
    expect(find.textContaining('Move house'), findsNothing);
    await leave(tester);
  });

  testWidgets('a blank name cannot be saved, and Cancel changes nothing',
      (tester) async {
    await pump(tester);

    await openRename(tester);
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(save(tester).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'Something else');
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await drainRealAsync(tester);

    expect(await storedName(tester), 'Move house');
    await leave(tester);
  });

  testWidgets('a name another Project has is allowed', (tester) async {
    await db.into(db.projects).insert(ProjectsCompanion(
        id: const Value('concert'),
        userId: const Value(_userId),
        name: const Value('Village concert'),
        createdAt: Value(_ts)));
    await pump(tester);

    await openRename(tester);
    await tester.enterText(find.byType(TextField), 'Village concert');
    await tester.pump();
    await tester.tap(find.byKey(const Key('rename_project_save')));
    await drainRealAsync(tester);

    expect(find.text('Village concert'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a save that fails says so, and Try again saves',
      (tester) async {
    await pump(tester);
    fail.armed = true;

    await openRename(tester);
    await tester.enterText(find.byType(TextField), 'Buy the house');
    await tester.pump();
    await tester.tap(find.byKey(const Key('rename_project_save')));
    await drainRealAsync(tester);
    await tester.pump(const Duration(seconds: 1));

    expect(find.byKey(projectNotSavedSnackBarKey), findsOneWidget);
    expect(await storedName(tester), 'Move house');

    await tester.tap(find.text('Try again'));
    await drainRealAsync(tester);

    expect(await storedName(tester), 'Buy the house');
    await leave(tester);
  });

  testWidgets('fits 320 dp at 130% text', (tester) async {
    await outcome('a', 'Chase the solicitor about the deeds of the house');
    await outcome('b', 'Survey report', person: 'Mr Glossop');
    await outcome('d', 'Agree the price',
        doneAt: DateTime.utc(2026, 12, 8, 12));
    await outcome('t', 'Buy a cottage', intent: 'trash');
    await pump(tester, size: const Size(320, 1600), textScale: 1.3);

    await tester.tap(find.text('1 done'));
    await tester.pump();
    await tester.tap(find.text('1 trashed'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    await leave(tester);
  });
  testWidgets('a held-up Outcome stands under Later until the earlier one is '
      'finished', (tester) async {
    await outcome('van', 'Book the van');
    await outcome('pack', 'Pack');
    await outcome('keys', 'Hand over the keys', person: 'Mr Glossop');
    await seedLink(db, 'keys', 'van');
    await seedLink(db, 'keys', 'pack', minute: 1);
    await pump(tester);
    final semantics = tester.ensureSemantics();

    expect(find.text('3 open'), findsOneWidget);
    expect(top(tester, 'Later'),
        lessThan(top(tester, 'Hand over the keys')));
    expect(find.text('Waiting For'), findsNothing);
    expect(find.text('Waiting for Mr Glossop'), findsOneWidget);
    expect(
        find.bySemanticsLabel(RegExp('Starts after Book the van and Pack')),
        findsOneWidget);
    expect(find.textContaining('Starts after'), findsNothing);

    Future<void> done(String id, String? at) async {
      await tester.runAsync(() => (db.update(db.todos)
            ..where((t) => t.id.equals(id)))
          .write(TodosCompanion(doneAt: Value(at))));
      await drainRealAsync(tester);
    }

    await done('van', '2026-12-02T00:00:00.000Z');
    await done('pack', '2026-12-02T00:00:00.000Z');
    expect(find.text('Later'), findsNothing);
    expect(find.text('Waiting For'), findsOneWidget);

    await done('pack', null);
    expect(find.text('Later'), findsOneWidget);
    semantics.dispose();
    await leave(tester);
  });

  testWidgets('names an ignored link, and "Very good" removes it and shows '
      'the next', (tester) async {
    await outcome('quotes', 'Get quotes');
    await outcome('keys', 'Hand over the keys');
    await outcome('van', 'Book the van');
    await outcome('pack', 'Pack');
    await seedLink(db, 'keys', 'quotes');
    await seedLink(db, 'quotes', 'keys', minute: 1);
    await seedLink(db, 'van', 'pack', minute: 2);
    await seedLink(db, 'pack', 'van', minute: 3);
    await pump(tester);

    final first = find.text('I have ignored the newer one: “Get quotes starts '
        'after Hand over the keys”.');
    expect(first, findsOneWidget);
    expect(find.byKey(const Key('ignored_link_card')), findsOneWidget);

    await tester.tap(find.text('Very good'));
    await drainRealAsync(tester);

    expect(first, findsNothing);
    expect(
        find.text('I have ignored the newer one: “Pack starts after Book the '
            'van”.'),
        findsOneWidget);
    expect(await tester.runAsync(() => storedLinks(db)),
        ['keys>quotes', 'pack>van', 'van>pack']);
    await leave(tester);
  });

}
