/// "Add Outcomes" from a Project's page (issue #1775), against a real store:
/// what it lists, what it says about each, and the one change with one Undo.
library;

import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/project/add_outcomes_screen.dart';
import 'package:jeeves/widgets/project_line.dart';

import '../../helpers/settle.dart';
import '../../test_helpers.dart';

const _userId = 'local';
final _ts = DateTime.utc(2026, 12, 1, 9);

/// Fails the next write of an Outcome, then lets writes through.
class _FailOnce extends QueryInterceptor {
  bool armed = false;

  @override
  Future<int> runUpdate(
      QueryExecutor executor, String statement, List<Object?> args) {
    if (armed && statement.contains('"todos"')) {
      armed = false;
      throw StateError('the store refused');
    }
    return super.runUpdate(executor, statement, args);
  }
}

void main() {
  setUpAll(() async {
    configureSqliteForTests();
    // The app's own font: the default test font is wider than a phone's.
    final manrope = FontLoader('Manrope')
      ..addFont(rootBundle.load('assets/fonts/Manrope-VariableFont_wght.ttf'));
    await manrope.load();
  });

  late _FailOnce fail;
  late GtdDatabase db;
  late int made;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    fail = _FailOnce();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(fail));
    made = 0;
    for (final (id, name) in [
      ('house', 'Move house'),
      ('concert', 'Village concert'),
    ]) {
      await db.into(db.projects).insert(ProjectsCompanion(
          id: Value(id),
          userId: const Value(_userId),
          name: Value(name),
          createdAt: Value(_ts)));
    }
  });
  tearDown(() async => db.close());

  Future<void> outcome(
    String id,
    String title, {
    String intent = 'next',
    String? projectId,
    String? notes,
    String? person,
  }) async {
    await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        notes: Value(notes),
        userId: const Value(_userId),
        createdAt: Value(_ts.add(Duration(minutes: made++))),
        intent: Value(intent),
        projectId: Value(projectId)));
    if (person != null) {
      await db.into(db.tags).insert(TagsCompanion(
          id: Value('person-$id'),
          name: Value(person),
          type: const Value('person'),
          userId: const Value(_userId)));
      await db.into(db.todoTags).insert(TodoTagsCompanion(
          id: Value('$id-person'),
          todoId: Value(id),
          tagId: Value('person-$id'),
          userId: const Value(_userId)));
    }
  }

  /// One Outcome of each kind, and one already in Move house.
  Future<void> seedAll() async {
    await outcome('piano', 'Hire a piano', projectId: 'concert');
    await outcome('parcel', 'Post the parcel', person: 'the Post Office');
    await outcome('garden', 'Dig the garden', intent: 'maybe');
    await outcome('van', 'Book the van', notes: 'the long wheelbase');
    await outcome('keys', 'Collect the keys', projectId: 'house');
  }

  Future<Map<String, String?>> stored(WidgetTester tester) async {
    await drainRealAsync(tester);
    final rows = (await tester.runAsync(() => db.select(db.todos).get()))!;
    return {for (final row in rows) row.id: row.projectId};
  }

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(390, 900),
    double textScale = 1,
    bool direct = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: direct ? '/projects/house/add' : '/projects/house',
      routes: [
        GoRoute(
          path: '/projects/:id',
          builder: (context, state) => Scaffold(
            body: Column(children: [
              Text('Project page ${state.pathParameters['id']}'),
              TextButton(
                onPressed: () => context.push('/projects/house/add'),
                child: const Text('go to add'),
              ),
            ]),
          ),
        ),
        GoRoute(
          path: '/projects/:id/add',
          builder: (context, state) =>
              AddOutcomesScreen(projectId: state.pathParameters['id']!),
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
        theme: ThemeData(fontFamily: 'Manrope'),
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ));
    await drainRealAsync(tester);
    if (!direct) {
      await tester.tap(find.text('go to add'));
      await drainRealAsync(tester);
    }
  }

  /// Unmounts, so the live watches close before the test ends.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await drainRealAsync(tester);
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const Key('add_outcomes_search')), text);
    await drainRealAsync(tester);
  }

  double top(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  FilledButton addButton(WidgetTester tester) => tester
      .widget<FilledButton>(find.byKey(const Key('add_outcomes_confirm')));

  Finder confirm() => find.byKey(const Key('add_outcomes_confirm'));

  testWidgets('lists the open Outcomes not in the Project, in two groups',
      (tester) async {
    await seedAll();
    await pump(tester);

    expect(find.text('Add Outcomes'), findsOneWidget);
    expect(find.text('Move house'), findsOneWidget);
    expect(find.text('Search your open Outcomes'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);
    expect(find.text('Collect the keys'), findsNothing);
    expect(
        [
          'With no Project',
          'Post the parcel',
          'Dig the garden',
          'Book the van',
          'In another Project',
          'Hire a piano',
        ].map((text) => top(tester, text)).toList(),
        orderedEquals([
          'With no Project',
          'Post the parcel',
          'Dig the garden',
          'Book the van',
          'In another Project',
          'Hire a piano',
        ].map((text) => top(tester, text)).toList()..sort()));
    expect(find.text('Waiting for the Post Office'), findsOneWidget);
    expect(find.text('Someday/Maybe'), findsOneWidget);
    expect(find.text('On Next'), findsOneWidget);
    expect(find.text('Village concert'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a group with nothing under it has no heading', (tester) async {
    await outcome('van', 'Book the van');
    await pump(tester);

    expect(find.text('With no Project'), findsOneWidget);
    expect(find.text('In another Project'), findsNothing);
    await leave(tester);
  });

  testWidgets('search matches notes, and hidden ticks stay and count',
      (tester) async {
    await seedAll();
    await pump(tester);
    expect(find.text('0 chosen'), findsOneWidget);
    expect(addButton(tester).onPressed, isNull);

    await tap(tester, find.text('Hire a piano'));
    await search(tester, 'wheelbase');

    expect(find.text('Hire a piano'), findsNothing);
    expect(find.text('In another Project'), findsNothing);
    await tap(tester, find.text('Book the van'));
    expect(find.text('2 chosen'), findsOneWidget);
    expect(find.text('Add 2'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('adding moves one from another Project, and one Undo returns both',
      (tester) async {
    await seedAll();
    await pump(tester);

    await tap(tester, find.text('Hire a piano'));
    await tap(tester, find.text('Book the van'));
    await tap(tester, confirm());

    expect(find.text('Project page house'), findsOneWidget);
    expect(find.text('2 Outcomes in Move house'), findsOneWidget);
    expect(find.text('Open'), findsNothing);
    var now = await stored(tester);
    expect((now['piano'], now['van']), ('house', 'house'));

    await tap(tester, find.text('Undo'));

    now = await stored(tester);
    expect((now['piano'], now['van']), ('concert', null));
    await leave(tester);
  });

  testWidgets('opened directly, adding goes to the Project page',
      (tester) async {
    await seedAll();
    await pump(tester, direct: true);

    await tap(tester, find.text('Book the van'));
    await tap(tester, confirm());

    expect(find.text('Project page house'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Close adds nothing', (tester) async {
    await seedAll();
    await pump(tester);

    await tap(tester, find.text('Book the van'));
    await tap(tester, find.byTooltip('Close'));

    expect(find.text('Project page house'), findsOneWidget);
    expect((await stored(tester))['van'], isNull);
    await leave(tester);
  });

  testWidgets('a chosen Outcome that closes drops out of the count',
      (tester) async {
    await seedAll();
    await pump(tester);
    await tap(tester, find.text('Hire a piano'));
    await tap(tester, find.text('Book the van'));

    await tester.runAsync(() => db.todoDao.deleteOutcome('van'));
    await drainRealAsync(tester);

    expect(find.text('1 chosen'), findsOneWidget);
    expect(find.text('Add 1'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('says so when nothing chosen is still open', (tester) async {
    await seedAll();
    await pump(tester);
    await tap(tester, find.text('Book the van'));

    // Closed by a plain statement, so the page has not heard of it.
    await tester.runAsync(() => db.customStatement(
        "UPDATE todos SET intent = 'trash' WHERE id = 'van'"));
    await tap(tester, confirm());

    expect(find.text('Nothing was added'), findsOneWidget);
    expect((await stored(tester))['van'], isNull);
    await leave(tester);
  });

  testWidgets('a second tap while saving does nothing', (tester) async {
    await seedAll();
    await pump(tester);
    await tap(tester, find.text('Book the van'));

    await tester.tap(confirm());
    await tester.tap(confirm(), warnIfMissed: false);
    await drainRealAsync(tester);

    expect(find.text('1 Outcome in Move house'), findsOneWidget);
    expect(find.text('Nothing was added'), findsNothing);
    await leave(tester);
  });

  testWidgets('a failed save keeps the page and its ticks', (tester) async {
    await seedAll();
    await pump(tester);
    await tap(tester, find.text('Book the van'));

    fail.armed = true;
    await tap(tester, confirm());

    expect(find.text(projectNotSavedMessage), findsOneWidget);
    expect(find.text('1 chosen'), findsOneWidget);
    expect((await stored(tester))['van'], isNull);

    await tap(tester, find.text('Try again'));

    expect((await stored(tester))['van'], 'house');
    expect(find.text('Project page house'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('leaves for Next when the Project goes', (tester) async {
    await seedAll();
    await pump(tester);

    await tester.runAsync(() =>
        (db.delete(db.projects)..where((p) => p.id.equals('house'))).go());
    await drainRealAsync(tester);

    expect(find.text('next'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('keeps clear of a cutout at either side', (tester) async {
    await seedAll();
    tester.view.padding = const FakeViewPadding(left: 48, right: 48);
    await pump(tester, size: const Size(800, 390));

    for (final finder in [
      find.byKey(const Key('add_outcomes_search')),
      find.byKey(const Key('add_outcomes_row_parcel')),
    ]) {
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(48));
      expect(rect.right, lessThanOrEqualTo(800 - 48));
    }
    await leave(tester);
  });

  testWidgets('fits 320 dp with text at 130%', (tester) async {
    await seedAll();
    await outcome('long', 'A very long Outcome title ' * 6,
        projectId: 'concert');
    await pump(tester, size: const Size(320, 640), textScale: 1.3);

    await tap(tester, find.text('Book the van'));

    expect(tester.takeException(), isNull);
    expect(confirm().hitTestable(), findsOneWidget);
    await leave(tester);
  });
}
