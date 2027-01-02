/// Project on the selection bar (issue #1775), against a real store: several
/// Outcomes put in a Project or taken out as one change, said once, with one
/// Undo.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/outcome_multi_select.dart';
import 'package:jeeves/widgets/project_line.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';
final _ts = DateTime.utc(2026, 12, 30, 9);

/// Fails the next write of an Outcome, or the next read that matches
/// [failSelect], then lets them through.
class _FailOnce extends QueryInterceptor {
  bool armed = false;
  String? failSelect;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) {
    final failing = failSelect;
    if (failing != null && statement.contains(failing)) {
      failSelect = null;
      throw StateError('the store refused');
    }
    return super.runSelect(executor, statement, args);
  }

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

  /// The selection the screen under test holds.
  late ValueNotifier<Set<String>> selected;

  /// Whether the screen that holds the list is still shown.
  late ValueNotifier<bool> shown;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    fail = _FailOnce();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(fail));
    selected = ValueNotifier({'quotes', 'pack'});
    shown = ValueNotifier(true);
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

  Future<void> seed(String id, String title,
          {String intent = 'next', String? projectId}) =>
      db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(title),
          userId: const Value(_userId),
          createdAt: Value(_ts),
          intent: Value(intent),
          projectId: Value(projectId)));

  Future<void> seedBoth({
    String? quotesIn,
    String? packIn,
    String packIntent = 'next',
  }) async {
    await seed('quotes', 'Get quotes', projectId: quotesIn);
    await seed('pack', 'Pack', projectId: packIn, intent: packIntent);
  }

  Future<Map<String, String?>> stored(WidgetTester tester) async {
    await drainRealAsync(tester);
    final rows =
        (await tester.runAsync(() => db.select(db.todos).get()))!;
    return {for (final row in rows) row.id: row.projectId};
  }

  Future<List<Project>> projects(WidgetTester tester) async =>
      (await tester.runAsync(() => db.select(db.projects).get()))!;

  Widget bar() => ValueListenableBuilder(
        valueListenable: shown,
        builder: (context, isShown, _) => !isShown
            ? const SizedBox.shrink()
            : ValueListenableBuilder(
                valueListenable: selected,
                builder: (context, ids, _) => ids.isEmpty
                    ? const Text('no selection')
                    : OutcomeSelectionBar(
                        selectedIds: ids,
                        allIds: ids,
                        onClear: () => selected.value = {},
                        onSelectAll: () {},
                      ),
              ),
      );

  Future<void> pump(
    WidgetTester tester, {
    double textScale = 1,
    Size size = const Size(400, 800),
    bool withRouter = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget scaled(BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        );
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => Scaffold(body: bar())),
      GoRoute(
        path: '/projects/:id',
        builder: (_, state) => Scaffold(
            body: Text('Project page ${state.pathParameters['id']}')),
      ),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        folderTagsProvider.overrideWith((ref) => Stream.value(const <Tag>[])),
      ],
      child: withRouter
          ? MaterialApp.router(
              theme: ThemeData(fontFamily: 'Manrope'),
              routerConfig: router,
              builder: scaled)
          : MaterialApp(
              theme: ThemeData(fontFamily: 'Manrope'),
              builder: scaled,
              home: Scaffold(body: bar())),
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

  Future<void> openSheet(WidgetTester tester) =>
      tap(tester, find.text('Project'));

  Future<void> choose(WidgetTester tester, String projectId) async {
    await openSheet(tester);
    await tap(tester, find.byKey(Key('project_row_all_$projectId')));
  }

  Future<void> name(WidgetTester tester, String name) async {
    await openSheet(tester);
    await tester.enterText(
        find.byKey(const Key('project_picker_field')), name);
    await drainRealAsync(tester);
    await tap(tester, find.byKey(const Key('project_picker_new')));
  }

  testWidgets('a new Project from two Outcomes, and one Undo', (tester) async {
    await seedBoth();
    await pump(tester);

    await name(tester, 'Garden party');

    expect(find.text('2 Outcomes in Garden party'), findsOneWidget);
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect(find.text('no selection'), findsOneWidget);
    final made = (await projects(tester))
        .singleWhere((p) => p.name == 'Garden party');
    expect(await stored(tester), {'quotes': made.id, 'pack': made.id});

    await tap(tester, find.text('Undo'));

    expect(await stored(tester), {'quotes': null, 'pack': null});
    expect(await projects(tester), hasLength(2));
    await leave(tester);
  });

  testWidgets('Open goes to the Project', (tester) async {
    await seedBoth();
    await pump(tester);

    await choose(tester, 'house');
    await tap(tester, find.text('Open'));

    expect(find.text('Project page house'), findsOneWidget);
    expect(find.text('2 Outcomes in Move house'), findsNothing);
    await leave(tester);
  });

  testWidgets('without a router there is no Open', (tester) async {
    await seedBoth();
    await pump(tester, withRouter: false);

    await choose(tester, 'house');

    expect(find.text('2 Outcomes in Move house'), findsOneWidget);
    expect(find.text('Open'), findsNothing);
    await leave(tester);
  });

  testWidgets('from two Projects into one, and Undo returns both',
      (tester) async {
    await seedBoth(quotesIn: 'house', packIn: 'concert');
    await pump(tester);

    await openSheet(tester);
    expect(find.byIcon(Icons.radio_button_checked), findsNothing);
    expect(
        find.text('2 Outcomes: from Move house and from Village concert.'),
        findsOneWidget);
    await tap(tester, find.byKey(const Key('project_row_all_concert')));

    expect(find.text('2 Outcomes in Village concert'), findsOneWidget);
    await tap(tester, find.text('Undo'));
    expect(await stored(tester), {'quotes': 'house', 'pack': 'concert'});
    await leave(tester);
  });

  testWidgets('takes them out of one Project', (tester) async {
    await seedBoth(quotesIn: 'concert', packIn: 'concert');
    await pump(tester);

    await openSheet(tester);
    await tap(tester, find.byKey(const Key('project_picker_take_out')));

    expect(find.text('2 Outcomes taken out of Village concert'),
        findsOneWidget);
    expect(find.text('Open'), findsNothing);
    expect(await stored(tester), {'quotes': null, 'pack': null});
    await tap(tester, find.text('Undo'));
    expect(await stored(tester), {'quotes': 'concert', 'pack': 'concert'});
    await leave(tester);
  });

  testWidgets('takes them out of their Projects', (tester) async {
    await seedBoth(quotesIn: 'house', packIn: 'concert');
    await pump(tester);

    await openSheet(tester);
    await tap(tester, find.byKey(const Key('project_picker_take_out')));

    expect(
        find.text('2 Outcomes taken out of their Projects'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('says that Someday/Maybe was left', (tester) async {
    await seedBoth(packIntent: 'maybe');
    await pump(tester);

    await choose(tester, 'house');

    expect(
        find.text('2 Outcomes in Move house. '
            '1 of them has left Someday/Maybe for Next.'),
        findsOneWidget);
    await leave(tester);
  });

  testWidgets('nothing to change keeps the selection and says nothing',
      (tester) async {
    await seedBoth(quotesIn: 'house', packIn: 'house');
    await pump(tester);

    await choose(tester, 'house');

    expect(find.byType(SnackBar), findsNothing);
    expect(selected.value, {'quotes', 'pack'});
    await leave(tester);
  });

  testWidgets('a failed write keeps the selection, and Try again saves',
      (tester) async {
    await seedBoth();
    await pump(tester);

    fail.armed = true;
    await choose(tester, 'house');

    expect(find.text(projectNotSavedMessage), findsOneWidget);
    expect(selected.value, {'quotes', 'pack'});
    expect(await stored(tester), {'quotes': null, 'pack': null});

    await tap(tester, find.text('Try again'));

    expect(await stored(tester), {'quotes': 'house', 'pack': 'house'});
    expect(find.text('2 Outcomes in Move house'), findsOneWidget);
    expect(selected.value, isEmpty);
    await leave(tester);
  });

  testWidgets('a failed read before the sheet says so, and Try again opens it',
      (tester) async {
    await seedBoth();
    await pump(tester);

    fail.failSelect = 'todos';
    await openSheet(tester);

    expect(find.byKey(const Key('project_picker_field')), findsNothing);
    expect(find.text(projectNotSavedMessage), findsOneWidget);
    expect(selected.value, {'quotes', 'pack'});

    await tap(tester, find.text('Try again'));

    expect(find.byKey(const Key('project_picker_field')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('two taps during the read open one sheet', (tester) async {
    await seedBoth();
    await pump(tester);

    await tester.tap(find.text('Project'));
    await tester.tap(find.text('Project'));
    await drainRealAsync(tester);

    expect(find.byKey(const Key('project_picker_field')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a take out whose Project name cannot be read keeps its Undo',
      (tester) async {
    await seedBoth(quotesIn: 'house', packIn: 'house');
    await pump(tester);

    await openSheet(tester);
    fail.failSelect = 'FROM "projects" WHERE "id"';
    await tap(tester, find.byKey(const Key('project_picker_take_out')));

    expect(fail.failSelect, isNull, reason: 'the name was read');
    expect(find.text('2 Outcomes taken out of their Projects'), findsOneWidget);
    expect(find.text(projectNotSavedMessage), findsNothing);

    await tap(tester, find.text('Undo'));

    expect(await stored(tester), {'quotes': 'house', 'pack': 'house'});
    await leave(tester);
  });

  testWidgets('a Project gone meanwhile: Try again opens the sheet again',
      (tester) async {
    await seedBoth();
    await pump(tester);

    await openSheet(tester);
    // Gone from the store while the sheet still lists it: a plain statement,
    // so no watch hears of it.
    await tester.runAsync(
        () => db.customStatement("DELETE FROM projects WHERE id = 'house'"));
    await tap(tester, find.byKey(const Key('project_row_all_house')));

    expect(find.text(projectNotSavedMessage), findsOneWidget);
    expect(selected.value, {'quotes', 'pack'});

    await tap(tester, find.text('Try again'));

    expect(find.byKey(const Key('project_picker_field')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Undo still works after the list has gone', (tester) async {
    await seedBoth();
    await pump(tester);
    await choose(tester, 'house');

    shown.value = false;
    await drainRealAsync(tester);
    await tap(tester, find.text('Undo'));

    expect(await stored(tester), {'quotes': null, 'pack': null});
    await leave(tester);
  });

  testWidgets('Open and Undo both fit 320 dp at 130%', (tester) async {
    await seedBoth(packIntent: 'maybe');
    await pump(tester, textScale: 1.3, size: const Size(320, 700));

    await choose(tester, 'concert');

    expect(tester.takeException(), isNull);
    for (final label in ['Open', 'Undo']) {
      final rect = tester.getRect(find.text(label));
      expect(rect.left, greaterThanOrEqualTo(0), reason: label);
      expect(rect.right, lessThanOrEqualTo(320), reason: label);
      expect(find.text(label).hitTestable(), findsOneWidget, reason: label);
    }
    await leave(tester);
  });
}
