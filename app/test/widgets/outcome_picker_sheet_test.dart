/// Widget tests for [showOutcomePickerSheet] — the search sheet that finds an
/// existing Outcome to add a Capture to (#1191).
///
/// Real Drift database: what the sheet offers is what the production search
/// returns, and picking a row answers with that Outcome without writing
/// anything.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/outcome_picker_sheet.dart';

import '../test_helpers.dart';

const _userId = 'local';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// The sheet reads the store on the real event loop, so a plain pump never
/// sees the results; drain it, then draw a frame.
Future<void> settle(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Todo? picked;

  setUp(() => db = _openInMemory());
  tearDown(() => db.close());

  Future<void> openSheet(
    WidgetTester tester, {
    Set<String> excludedOutcomeIds = const {},
  }) async {
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    picked = null;
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                key: const Key('open_picker'),
                onPressed: () async {
                  picked = await showOutcomePickerSheet(
                    context,
                    excludedOutcomeIds: excludedOutcomeIds,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('open_picker')));
    await settle(tester);
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(
        find.byKey(const Key('outcome_picker_search')), query);
    await settle(tester);
  }

  testWidgets('typing lists the matching Outcomes', (tester) async {
    await db.todoDao
        .insertOutcome(id: 'o1', title: 'Floor the hallway', userId: _userId);
    await db.todoDao
        .insertOutcome(id: 'o2', title: 'Tile the kitchen', userId: _userId);

    await openSheet(tester);
    expect(find.byKey(const Key('outcome_match_o1')), findsNothing,
        reason: 'nothing typed, nothing offered');

    await search(tester, 'hall');

    expect(find.byKey(const Key('outcome_match_o1')), findsOneWidget);
    expect(find.byKey(const Key('outcome_match_o2')), findsNothing);
  });

  testWidgets('picking a row answers with that Outcome and writes nothing',
      (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Floor the hallway',
      userId: _userId,
      notes: 'Measured: 12 m2',
    );

    await openSheet(tester);
    await search(tester, 'hall');
    await tester.tap(find.byKey(const Key('outcome_match_o1')));
    await settle(tester);

    expect(picked?.id, 'o1');
    expect(picked?.title, 'Floor the hallway');
    // The sheet is a read: the Outcome's notes are exactly as they were.
    expect((await db.todoDao.getTodo('o1'))!.notes, 'Measured: 12 m2');
    expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
  });

  testWidgets('Done, trashed and excluded Outcomes are not offered',
      (tester) async {
    await db.todoDao
        .insertOutcome(id: 'live', title: 'Ship the thing', userId: _userId);
    await db.todoDao
        .insertOutcome(id: 'done', title: 'Ship the second', userId: _userId);
    await db.todoDao
        .insertOutcome(id: 'trashed', title: 'Ship the third', userId: _userId);
    await db.todoDao
        .insertOutcome(id: 'linked', title: 'Ship the fourth', userId: _userId);
    await db.todoDao.markDone('done');
    await db.todoDao.applyRouting('trashed', to: RoutingKind.trash);

    await openSheet(tester, excludedOutcomeIds: const {'linked'});
    await search(tester, 'Ship');

    expect(find.byKey(const Key('outcome_match_live')), findsOneWidget);
    expect(find.byKey(const Key('outcome_match_done')), findsNothing);
    expect(find.byKey(const Key('outcome_match_trashed')), findsNothing);
    expect(find.byKey(const Key('outcome_match_linked')), findsNothing);
  });

  testWidgets('excluded Outcomes do not use up the result page',
      (tester) async {
    for (var i = 1; i <= 9; i++) {
      await db.todoDao.insertOutcome(
        id: 'x$i',
        title: 'Ship $i',
        userId: _userId,
      );
    }
    await db.todoDao.insertOutcome(
      id: 'later',
      title: 'Zebra ship',
      userId: _userId,
    );

    await openSheet(
      tester,
      excludedOutcomeIds: {for (var i = 1; i <= 8; i++) 'x$i'},
    );
    await search(tester, 'Ship');

    // The excluded rows are gone before the page is counted, so the eligible
    // ones are still offered.
    expect(find.byKey(const Key('outcome_match_x1')), findsNothing);
    expect(find.byKey(const Key('outcome_match_x9')), findsOneWidget);
    expect(find.byKey(const Key('outcome_match_later')), findsOneWidget);
  });

  testWidgets('a query that matches nothing says so', (tester) async {
    await db.todoDao
        .insertOutcome(id: 'o1', title: 'Floor the hallway', userId: _userId);

    await openSheet(tester);
    await search(tester, 'kitchen');

    expect(find.text('No matching Outcomes'), findsOneWidget);
    expect(find.byKey(const Key('outcome_match_o1')), findsNothing);
  });

  testWidgets('backing out answers null', (tester) async {
    await db.todoDao
        .insertOutcome(id: 'o1', title: 'Floor the hallway', userId: _userId);

    await openSheet(tester);
    await search(tester, 'hall');
    // The sheet's own barrier dismissal.
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);

    expect(picked, isNull);
  });
}
