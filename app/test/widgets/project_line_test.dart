/// The Project line of an Outcome (issue #1761), against a real store: put,
/// move, take out, Undo, and a write that fails.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/widgets/outcome_peek_sheet.dart';
import 'package:jeeves/widgets/project_line.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';
final _ts = DateTime.utc(2026, 12, 30, 9);

/// Fails the next write of an Outcome's Project, then lets writes through.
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
  setUpAll(configureSqliteForTests);

  late _FailOnce fail;
  late GtdDatabase db;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    fail = _FailOnce();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(fail));
    for (final (id, name) in [('house', 'Move house'), ('concert', 'Village concert')]) {
      await db.into(db.projects).insert(ProjectsCompanion(
          id: Value(id),
          userId: const Value(_userId),
          name: Value(name),
          createdAt: Value(_ts)));
    }
  });
  tearDown(() async => db.close());

  Future<void> seed({String intent = 'next', String? projectId}) =>
      db.into(db.todos).insert(TodosCompanion(
          id: const Value('o-1'),
          title: const Value('Pack'),
          userId: const Value(_userId),
          createdAt: Value(_ts),
          intent: Value(intent),
          projectId: Value(projectId)));

  Future<(String?, String)> stored(WidgetTester tester) async {
    await drainRealAsync(tester);
    final row = (await tester.runAsync(
        () => (db.select(db.todos)..where((t) => t.id.equals('o-1')))
            .getSingle()))!;
    return (row.projectId, row.intent);
  }

  /// Stands for the sheet or screen that holds the line.
  final shown = ValueNotifier(true);

  Future<void> pump(WidgetTester tester, {double textScale = 1}) async {
    shown.value = true;
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: shown,
            builder: (context, isShown, _) => Consumer(
              builder: (context, ref, _) {
                final outcome =
                    ref.watch(taskDetailTodoProvider('o-1')).asData?.value;
                return !isShown || outcome == null
                    ? const SizedBox.shrink()
                    : ProjectLine(outcome: outcome);
              },
            ),
          ),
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

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await drainRealAsync(tester);
  }

  Future<void> choose(WidgetTester tester, String projectId) async {
    await tap(tester, find.byKey(const Key('project_line')));
    await tap(tester, find.byKey(Key('project_row_all_$projectId')));
  }

  testWidgets('puts an Outcome with no Project in one, and Undo',
      (tester) async {
    await seed();
    await pump(tester);
    expect(find.text('No Project'), findsOneWidget);
    expect(find.byKey(const Key('project_line_open')), findsNothing);

    await choose(tester, 'house');

    expect(await stored(tester), ('house', 'next'));
    expect(find.text('Put in Move house.'), findsOneWidget);
    expect(find.byKey(const Key('project_line_open')), findsOneWidget);

    await tap(tester, find.text('Undo'));
    expect(await stored(tester), (null, 'next'));
    expect(find.text('No Project'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('says that a Someday/Maybe Outcome went to Next',
      (tester) async {
    await seed(intent: 'maybe');
    await pump(tester);

    await choose(tester, 'house');

    expect(await stored(tester), ('house', 'next'));
    expect(
        find.text(
            'Put in Move house. It has left Someday/Maybe for Next.'),
        findsOneWidget);

    await tap(tester, find.text('Undo'));
    expect(await stored(tester), (null, 'maybe'));
    await leave(tester);
  });

  testWidgets('moves it, and Undo puts back the earlier Project',
      (tester) async {
    await seed(projectId: 'concert');
    await pump(tester);
    expect(find.text('Village concert'), findsOneWidget);

    await choose(tester, 'house');

    expect(await stored(tester), ('house', 'next'));
    expect(find.text('Moved to Move house.'), findsOneWidget);

    await tap(tester, find.text('Undo'));
    expect(await stored(tester), ('concert', 'next'));
    await leave(tester);
  });

  testWidgets('takes it out, and Undo', (tester) async {
    await seed(projectId: 'concert');
    await pump(tester);

    await tap(tester, find.byKey(const Key('project_line')));
    await tap(tester, find.byKey(const Key('project_picker_take_out')));

    expect(await stored(tester), (null, 'next'));
    expect(find.text('Taken out of Village concert.'), findsOneWidget);

    await tap(tester, find.text('Undo'));
    expect(await stored(tester), ('concert', 'next'));
    await leave(tester);
  });

  /// "Pack" in [projectId], starting after another Outcome of it.
  Future<void> seedTied(String projectId) async {
    await seed(projectId: projectId);
    await db.into(db.todos).insert(TodosCompanion(
        id: const Value('o-2'),
        title: const Value('Get boxes'),
        userId: const Value(_userId),
        createdAt: Value(_ts),
        projectId: Value(projectId)));
    await db.startsAfterDao.changeLinks(outcomeId: 'o-1', add: ['o-2']);
  }

  testWidgets('a move that cuts a tie says so', (tester) async {
    await tester.runAsync(() => seedTied('concert'));
    await pump(tester);

    await choose(tester, 'house');

    expect(
        find.text(
            'Moved to Move house. Its ties to Village concert are cut.'),
        findsOneWidget);
    await leave(tester);
  });

  testWidgets('taking out an Outcome with a tie says so', (tester) async {
    await tester.runAsync(() => seedTied('concert'));
    await pump(tester);

    await tap(tester, find.byKey(const Key('project_line')));
    await tap(tester, find.byKey(const Key('project_picker_take_out')));

    expect(find.text('Taken out of Village concert. Its ties there are cut.'),
        findsOneWidget);
    await leave(tester);
  });

  const cost = 'Moving it cuts its ties to the rest of Village concert.';

  testWidgets('the sheet says what moving a tied Outcome costs',
      (tester) async {
    await tester.runAsync(() => seedTied('concert'));
    await pump(tester);

    await tap(tester, find.byKey(const Key('project_line')));

    expect(find.text(cost), findsOneWidget);
    await leave(tester);
  });

  testWidgets('the sheet says no cost of an Outcome with no tie',
      (tester) async {
    await seed(projectId: 'concert');
    await pump(tester);

    await tap(tester, find.byKey(const Key('project_line')));

    expect(find.text('Project'), findsOneWidget);
    expect(find.text(cost), findsNothing);
    await leave(tester);
  });

  testWidgets('names a new Project, and Undo removes it', (tester) async {
    await seed();
    await pump(tester);

    await tap(tester, find.byKey(const Key('project_line')));
    await tester.enterText(
        find.byKey(const Key('project_picker_field')), 'Allotment');
    await drainRealAsync(tester);
    await tap(tester, find.byKey(const Key('project_picker_new')));

    expect(find.text('Put in Allotment.'), findsOneWidget);
    expect(find.text('Allotment'), findsOneWidget);

    await tap(tester, find.text('Undo'));
    expect(await stored(tester), (null, 'next'));
    final names = await tester.runAsync(() => db.select(db.projects).get());
    expect(names!.map((p) => p.name), isNot(contains('Allotment')));
    await leave(tester);
  });

  testWidgets('Undo works after the line has gone', (tester) async {
    await seed();
    await pump(tester);
    await choose(tester, 'house');

    shown.value = false;
    await drainRealAsync(tester);
    expect(find.byKey(const Key('project_line')), findsNothing);
    await tap(tester, find.text('Undo'));

    expect(await stored(tester), (null, 'next'));
    await leave(tester);
  });

  testWidgets('a write that fails says so, and "Try again" repeats it',
      (tester) async {
    await seed();
    await pump(tester);
    fail.armed = true;

    await choose(tester, 'house');

    expect(find.text(projectNotSavedMessage), findsOneWidget);
    expect(await stored(tester), (null, 'next'));

    await tap(tester, find.text('Try again'));
    expect(await stored(tester), ('house', 'next'));
    expect(find.text('Put in Move house.'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a Project gone meanwhile: "Try again" opens the picker',
      (tester) async {
    await seed();
    await pump(tester);
    await tap(tester, find.byKey(const Key('project_line')));
    await tester.runAsync(() =>
        (db.delete(db.projects)..where((p) => p.id.equals('house'))).go());

    // The row is still on screen: the watch has not been drawn yet.
    await tap(tester, find.byKey(const Key('project_row_all_house')));
    expect(find.text(projectNotSavedMessage), findsOneWidget);

    await tap(tester, find.text('Try again'));
    expect(find.byKey(const Key('project_picker_field')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a long name fits 320 dp with text at 130%', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await db.into(db.projects).insert(ProjectsCompanion(
        id: const Value('long'),
        userId: const Value(_userId),
        name: Value('A very long Project name ' * 4),
        createdAt: Value(_ts)));
    await seed(projectId: 'long');

    await pump(tester, textScale: 1.3);

    expect(tester.takeException(), isNull);
    expect(find.textContaining('A very long'), findsOneWidget);
    await leave(tester);
  });

  // The Daily Planning sheet covers the screen's snack bars, so what can be
  // done about a change has to be inside it.
  group('in the Outcome sheet', () {
    setUp(() => WidgetController.hitTestWarningShouldBeFatal = true);
    tearDown(() => WidgetController.hitTestWarningShouldBeFatal = false);

    Future<void> openSheet(WidgetTester tester, {double textScale = 1}) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    final outcome = await db.todoDao.getTodo('o-1');
                    if (context.mounted) {
                      await OutcomePeekSheet.show(context, outcome!);
                    }
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ));
      await tap(tester, find.text('open'));
    }

    testWidgets('Undo can be tapped while the sheet is open', (tester) async {
      await seed(projectId: 'concert');
      await openSheet(tester);

      await choose(tester, 'house');
      expect(find.text('Moved to Move house.'), findsOneWidget);
      await tap(tester, find.text('Undo'));

      expect(await stored(tester), ('concert', 'next'));
      expect(find.byType(OutcomePeekSheet), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
      await leave(tester);
    });

    testWidgets('Try again can be tapped while the sheet is open',
        (tester) async {
      await seed();
      await openSheet(tester);

      fail.armed = true;
      await choose(tester, 'house');
      expect(find.text(projectNotSavedMessage), findsOneWidget);
      await tap(tester, find.text('Try again'));

      expect(await stored(tester), ('house', 'next'));
      expect(find.text('Put in Move house.'), findsOneWidget);
      expect(find.text(projectNotSavedMessage), findsNothing);
      await leave(tester);
    });

    testWidgets('the longest message fits 320 dp with text at 130%',
        (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final name = 'Move house ' * 9;
      await (db.update(db.projects)..where((p) => p.id.equals('house')))
          .write(ProjectsCompanion(name: Value(name.trim())));
      await seed(intent: 'maybe');
      await openSheet(tester, textScale: 1.3);

      await choose(tester, 'house');

      expect(find.text('Undo'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await leave(tester);
    });

    testWidgets('an unused Undo is still offered once the sheet closes',
        (tester) async {
      await seed();
      await openSheet(tester);
      await choose(tester, 'house');

      await tap(tester, find.byIcon(Icons.close));
      expect(find.byType(OutcomePeekSheet), findsNothing);
      expect(find.text('Put in Move house.'), findsOneWidget);
      await tap(tester, find.text('Undo'));

      expect(await stored(tester), (null, 'next'));
      await leave(tester);
    });
  });
}
