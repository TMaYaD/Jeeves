/// The lines on an Outcome (issue #1334), on the Outcome screen and on the
/// Daily Planning sheet.
library;

import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/widgets/outcome_peek_sheet.dart';

import '../helpers/settle.dart';
import '../helpers/starts_after_helpers.dart';
import '../test_helpers.dart';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = GtdDatabase(NativeDatabase.memory());
    await seedHouse(db);
    await seedMoveHouse2(db);
  });
  tearDown(() async => db.close());

  Future<void> pumpScreen(WidgetTester tester, String outcomeId) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1200);
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/task/$outcomeId',
      routes: [
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp.router(routerConfig: router),
    ));
    await drainRealAsync(tester);
  }

  Future<void> pumpPeek(WidgetTester tester, String outcomeId) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1200);
    addTearDown(tester.view.reset);
    final todo =
        (await tester.runAsync(() => db.todoDao.getTodo(outcomeId)))!;
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => OutcomePeekSheet.show(context, todo),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await drainRealAsync(tester);
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  for (final (surface, pump) in [
    ('the Outcome screen', pumpScreen),
    ('the Daily Planning sheet', pumpPeek),
  ]) {
    testWidgets('$surface shows both lines, and the first opens the list',
        (tester) async {
      await pump(tester, 'van');

      expect(find.text('Starts after Get quotes'), findsOneWidget);
      expect(find.text('Hand over the keys starts after this'),
          findsOneWidget);
      expect(
          find.descendant(
              of: find.byKey(const Key('started_after_line')),
              matching: find.byType(InkWell)),
          findsNothing);

      await tester.tap(find.byKey(const Key('starts_after_line')));
      await drainRealAsync(tester);
      expect(find.text('What must finish before Book the van'),
          findsOneWidget);
      await leave(tester);
    });
  }

  testWidgets('with no link it says so, and several later ones are joined',
      (tester) async {
    await seedLink(db, 'van', 'pack', minute: 4);
    await seedLink(db, 'pack', 'quotes', minute: 5);
    await seedOutcome(db, 'bins', 'Empty the bins', minute: 4);
    await seedLink(db, 'bins', 'quotes', minute: 6);
    await pumpScreen(tester, 'quotes');

    expect(find.text('Starts after nothing'), findsOneWidget);
    expect(
        find.text(
            'Book the van, Pack and Empty the bins start after this'),
        findsOneWidget);
    await leave(tester);
  });

  testWidgets('a done Outcome has neither line', (tester) async {
    await tester.runAsync(() => (db.update(db.todos)
          ..where((t) => t.id.equals('van')))
        .write(const TodosCompanion(
            doneAt: Value('2026-12-02T00:00:00.000Z'))));
    await pumpScreen(tester, 'van');

    expect(find.byKey(const Key('starts_after_line')), findsNothing);
    expect(find.byKey(const Key('started_after_line')), findsNothing);
    await leave(tester);
  });

  testWidgets('the only open Outcome has no line to say it with',
      (tester) async {
    await seedOutcome(db, 'alone', 'Alone', projectId: 'attic');
    await tester.runAsync(() => db.into(db.projects).insert(ProjectsCompanion(
        id: const Value('attic'),
        userId: const Value(startsAfterUserId),
        name: const Value('Attic'),
        createdAt: Value(DateTime.utc(2026, 12, 1)))));
    await pumpScreen(tester, 'alone');

    expect(find.byKey(const Key('starts_after_line')), findsNothing);
    await leave(tester);
  });

  // The Daily Planning sheet covers the screen's snack bars, so what can be
  // done about a change has to be inside it.
  group('a change made in the Daily Planning sheet', () {
    setUp(() => WidgetController.hitTestWarningShouldBeFatal = true);
    tearDown(() => WidgetController.hitTestWarningShouldBeFatal = false);

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await drainRealAsync(tester);
    }

    /// Opens the sheet of "Book the van" and unticks "Get quotes".
    Future<void> untick(WidgetTester tester) async {
      await pumpPeek(tester, 'van');
      await tap(tester, find.byKey(const Key('starts_after_line')));
      await tap(tester, find.byKey(const Key('starts_after_option_quotes')));
      await tap(tester, find.byKey(const Key('starts_after_save')));
    }

    Future<List<String>> links(WidgetTester tester) async =>
        (await tester.runAsync(() => storedLinks(db)))!;

    testWidgets('can be undone while the sheet is open', (tester) async {
      await untick(tester);
      expect(find.text('Book the van starts after nothing'), findsOneWidget);

      await tap(tester, find.text('Undo'));

      expect(await links(tester), contains('van>quotes'));
      expect(find.byType(OutcomePeekSheet), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
      await leave(tester);
    });

    testWidgets('can still be undone once the sheet closes', (tester) async {
      await untick(tester);

      await tap(tester, find.byIcon(Icons.close));
      expect(find.byType(OutcomePeekSheet), findsNothing);
      await tap(tester, find.text('Undo'));

      expect(await links(tester), contains('van>quotes'));
      await leave(tester);
    });
  });
}
