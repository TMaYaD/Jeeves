/// "What needs what" (issue #1334), against a real store: the rows, the crosses,
/// the buttons, and the way in from the Project's page.
library;

import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/project/project_order_screen.dart';
import 'package:jeeves/screens/project/project_screen.dart';

import '../../helpers/app_title_bar_test_helpers.dart';
import '../../helpers/settle.dart';
import '../../helpers/starts_after_helpers.dart';
import '../../test_helpers.dart';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = GtdDatabase(NativeDatabase.memory());
    await seedHouse(db);
  });
  tearDown(() async => db.close());

  Future<void> pump(WidgetTester tester,
      {String location = '/projects/house/order', double textScale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1600);
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(
          path: '/projects/:id',
          builder: (context, state) =>
              ProjectScreen(projectId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: '/projects/:id/order',
          builder: (context, state) =>
              ProjectOrderScreen(projectId: state.pathParameters['id']!),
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

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await drainRealAsync(tester);
  }

  double top(WidgetTester tester, String id) =>
      tester.getTopLeft(find.byKey(Key('order_row_$id'))).dy;

  Finder add(String id) => find.byKey(Key('order_add_$id'));

  testWidgets('rows start with those that start after nothing', (tester) async {
    await seedMoveHouse2(db);
    await pump(tester);

    expect(find.text('What has to finish before each one can start.'),
        findsOneWidget);
    expect(top(tester, 'quotes'), lessThan(top(tester, 'pack')));
    expect(top(tester, 'pack'), lessThan(top(tester, 'van')));
    expect(top(tester, 'van'), lessThan(top(tester, 'keys')));
    expect(find.text('Starts after Get quotes'), findsOneWidget);
    expect(find.text('And after…'), findsWidgets);
    expect(find.text('Starts after…'), findsWidgets);
    await leave(tester);
  });

  testWidgets('a cross removes at once and Undo restores', (tester) async {
    await seedMoveHouse2(db);
    await pump(tester);
    expect(find.byTooltip('Hand over the keys: remove “Starts after Pack”'),
        findsOneWidget);

    await tap(tester, find.byKey(const Key('order_remove_keys_pack')));
    expect(find.text('Hand over the keys no longer starts after Pack'),
        findsOneWidget);
    expect(await tester.runAsync(() => storedLinks(db)),
        ['keys>van', 'van>quotes']);

    await tap(tester, find.text('Undo'));
    expect(await tester.runAsync(() => storedLinks(db)),
        ['keys>pack', 'keys>van', 'van>quotes']);
    await leave(tester);
  });

  testWidgets('a button names its Outcome and opens its list', (tester) async {
    await seedMoveHouse2(db);
    await pump(tester);
    final semantics = tester.ensureSemantics();

    expect(
        find.bySemanticsLabel('Pack: choose what it starts after'),
        findsOneWidget);
    await tap(tester, add('pack'));
    expect(find.text('What must finish before Pack'), findsOneWidget);
    semantics.dispose();
    await leave(tester);
  });

  testWidgets('with nothing left to choose there is no button', (tester) async {
    await seedOutcome(db, 'quotes', 'Get quotes');
    await seedOutcome(db, 'van', 'Book the van', minute: 1);
    await seedLink(db, 'van', 'quotes');
    await pump(tester);

    expect(add('quotes'), findsNothing);
    expect(add('van'), findsNothing);
    expect(find.text('Starts after nothing'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('holds at large text', (tester) async {
    await seedMoveHouse2(db);
    await pump(tester, textScale: 2);

    expect(tester.takeException(), isNull);
    await leave(tester);
  });

  testWidgets('the Project page links to it from two open Outcomes',
      (tester) async {
    await seedOutcome(db, 'quotes', 'Get quotes');
    await seedOutcome(db, 'van', 'Book the van', minute: 1);
    await pump(tester, location: '/projects/house');

    await findBarAction(tester, const Key('project_order'));
    await tester.tapAt(const Offset(5, 700));
    await tester.pumpAndSettle();

    await tap(tester, find.byKey(const Key('project_order_link')));
    expect(find.text('What needs what'), findsOneWidget);
    expect(add('van'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('with one open Outcome neither the link nor the menu has it',
      (tester) async {
    await seedOutcome(db, 'quotes', 'Get quotes');
    await seedOutcome(db, 'van', 'Book the van',
        minute: 1, doneAt: '2026-12-02T00:00:00.000Z');
    await pump(tester, location: '/projects/house');

    expect(find.byKey(const Key('project_order_link')), findsNothing);
    expect(find.byKey(const Key('project_order')), findsNothing);
    await tap(tester, find.byKey(appTitleBarOverflowKey));
    expect(find.byKey(const Key('project_order')), findsNothing);
    await leave(tester);
  });
}
