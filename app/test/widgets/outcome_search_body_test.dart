/// [OutcomeSearchBody] on its own: the search the guided clarify flow hosts
/// without a sheet, with the next action under each match.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/outcome_picker_sheet.dart';

import '../test_helpers.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<List<Todo>> pump(
    WidgetTester tester, {
    bool showNextAction = false,
    String? hint,
  }) async {
    final picked = <Todo>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(
            body: OutcomeSearchBody(
              onPicked: picked.add,
              showNextAction: showNextAction,
              searchHint: hint ?? "Part of the Outcome's title",
            ),
          ),
        ),
      ),
    );
    return picked;
  }

  testWidgets('a tap answers with the Outcome, writing nothing', (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Floor the hallway',
      userId: 'local',
    );
    final picked = await pump(tester);
    await tester.enterText(find.byKey(const Key('outcome_picker_search')), 'hall');
    await _settle(tester);
    await tester.tap(find.byKey(const Key('outcome_match_o1')));
    expect(picked.single.id, 'o1');
  });

  testWidgets('showNextAction puts the current Action under the match',
      (tester) async {
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Floor the hallway',
      userId: 'local',
    );
    await db.actionDao.setCurrentAction('o1', 'Measure the hall');
    await pump(tester, showNextAction: true);
    await tester.enterText(find.byKey(const Key('outcome_picker_search')), 'hall');
    await _settle(tester);
    expect(find.text('Measure the hall'), findsOneWidget);
  });

  testWidgets('the search hint is configurable', (tester) async {
    await pump(tester, hint: 'Find an Outcome');
    expect(find.text('Find an Outcome'), findsOneWidget);
  });
}
