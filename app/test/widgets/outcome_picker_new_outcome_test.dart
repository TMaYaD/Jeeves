/// Widget tests for the picker's new-Outcome offer (#1350).
///
/// The sheet writes nothing: a title that names no Outcome leaves it as a
/// pick, and the surface that opened it decides what becomes of it. What the
/// sheet must get right is which offer it makes: an existing Outcome first,
/// and a new one only for a title no open Outcome carries.
library;

import 'dart:async';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/outcome_picker_sheet.dart';

import '../test_helpers.dart';

const _userId = 'local';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// Records the statements the store was asked, so a test can see whether the
/// picker asked whether the title is taken.
class _RecordStatements extends QueryInterceptor {
  final statements = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    statements.add(statement);
    return super.runSelect(executor, statement, args);
  }

  /// Whether the store was asked whether an open Outcome carries the query's
  /// exact title.
  bool get askedForTakenTitle =>
      statements.any((statement) => statement.contains('trim(todos.title)'));
}

/// Holds the sheet's search at a gate until the test lets it through, so
/// the window in which the answer is not known yet can be seen.
class _GatedSearch extends QueryInterceptor {
  /// Whether the searches wait at the gate.
  bool hold = false;

  /// The gate the held searches wait at.
  final gate = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (hold) await gate.future;
    return super.runSelect(executor, statement, args);
  }
}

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
  late OutcomePick? picked;
  Todo? plainPicked;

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
                  picked = await showOutcomeOrNewPickerSheet(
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

  Future<void> openPlainSheet(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                key: const Key('open_picker'),
                onPressed: () async {
                  plainPicked = await showOutcomePickerSheet(context);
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

  testWidgets('a title that names no Outcome is offered as a new one',
      (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openSheet(tester);
    await search(tester, 'Call the plumber');

    expect(find.byKey(const Key('outcome_picker_new')), findsOneWidget);
    expect(find.text('New Outcome "Call the plumber"'), findsOneWidget);
    expect(find.text('No matching Outcomes'), findsNothing,
        reason: 'the sheet does offer something for this title');
  });

  testWidgets('an existing Outcome is listed above the create row',
      (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openSheet(tester);
    await search(tester, 'bike');

    expect(find.byKey(const Key('outcome_match_o1')), findsOneWidget);
    expect(find.byKey(const Key('outcome_picker_new')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('outcome_match_o1'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const Key('outcome_picker_new'))).dy),
      reason: 'an Outcome that already exists is offered first',
    );
  });

  testWidgets('the create row is not offered while the search is pending',
      (tester) async {
    final gated = _GatedSearch();
    await db.close();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(gated));
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openSheet(tester);
    await search(tester, 'Call');

    expect(find.byKey(const Key('outcome_picker_new')), findsOneWidget,
        reason: 'the title typed so far is free');

    // The search for the title now typed is held at the gate: the sheet does
    // not know yet whether an open Outcome carries it, so it does not offer
    // to make a new one. An offer made on the answer of an earlier search
    // would create a second Outcome with a title that is already taken.
    gated.hold = true;
    await tester.enterText(
        find.byKey(const Key('outcome_picker_search')), 'Call the plumber');
    await tester.pump();

    expect(find.byKey(const Key('outcome_picker_new')), findsNothing);
    expect(find.text('New Outcome "Call the plumber"'), findsNothing);
    expect(find.text('No matching Outcomes'), findsNothing,
        reason: 'the sheet does not know yet whether the title is free');

    gated.gate.complete();
    await settle(tester);

    expect(find.byKey(const Key('outcome_picker_new')), findsOneWidget);
    expect(find.text('New Outcome "Call the plumber"'), findsOneWidget);
  });

  testWidgets('a title an open Outcome already carries is not offered again',
      (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openSheet(tester);
    await search(tester, 'fix the bike');

    expect(find.byKey(const Key('outcome_match_o1')), findsOneWidget);
    expect(find.byKey(const Key('outcome_picker_new')), findsNothing,
        reason: 'the title is that Outcome\'s title, not a new one\'s');
  });

  testWidgets('a title an excluded Outcome carries is not offered either',
      (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openSheet(tester, excludedOutcomeIds: const {'o1'});
    await search(tester, 'Fix the bike');

    expect(find.byKey(const Key('outcome_match_o1')), findsNothing);
    expect(find.byKey(const Key('outcome_picker_new')), findsNothing,
        reason: 'an Outcome the caller leaves out still carries its title');
    expect(find.text('No matching Outcomes'), findsOneWidget,
        reason: 'there is nothing to offer for this title');
  });

  testWidgets('the create row answers with the trimmed title', (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openSheet(tester);
    await search(tester, '  Call the plumber  ');
    await tester.tap(find.byKey(const Key('outcome_picker_new')));
    await settle(tester);

    expect(picked, isA<PickedNewOutcome>());
    expect((picked! as PickedNewOutcome).title, 'Call the plumber');
  });

  testWidgets('picking a match still answers with the Outcome',
      (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openSheet(tester);
    await search(tester, 'bike');
    await tester.tap(find.byKey(const Key('outcome_match_o1')));
    await settle(tester);

    expect(picked, isA<PickedExistingOutcome>());
    expect((picked! as PickedExistingOutcome).outcome.id, 'o1');
  });

  testWidgets('nothing typed, nothing offered', (tester) async {
    await openSheet(tester);

    expect(find.byKey(const Key('outcome_picker_new')), findsNothing);
  });

  testWidgets('the plain picker answers with the Outcome and never offers a '
      'new one', (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openPlainSheet(tester);
    await search(tester, 'bike');

    expect(find.byKey(const Key('outcome_picker_new')), findsNothing,
        reason: 'a caller that wants the offer asks for it');
    await tester.tap(find.byKey(const Key('outcome_match_o1')));
    await settle(tester);

    expect(plainPicked?.id, 'o1');
  });

  testWidgets('the picker that offers a new Outcome asks whether the title is '
      'taken', (tester) async {
    final recorded = _RecordStatements();
    await db.close();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(recorded));
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openSheet(tester);
    await search(tester, 'bike');

    expect(recorded.askedForTakenTitle, isTrue,
        reason: 'the create row is offered only when the title is free');
  });

  testWidgets('the picker that does not offer a new Outcome does not ask '
      'whether the title is taken', (tester) async {
    final recorded = _RecordStatements();
    await db.close();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(recorded));
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Fix the bike',
      userId: _userId,
    );

    await openPlainSheet(tester);
    await search(tester, 'bike');

    expect(recorded.askedForTakenTitle, isFalse,
        reason: 'a caller that does not offer a new Outcome has no use for '
            'the answer, and must not pay for it');
  });
}
