/// Widget tests for the Evening Shutdown "anything else" step (#1349).
///
/// The step asks whether the user worked on anything the day never planned,
/// and holds the time they say they spent until Close Day writes it. The
/// store here is real: the picker offers what the production search returns,
/// and the Review surface decides which Outcomes are left out.
///
/// A title that names no Outcome is offered as well (#1350): the entry it
/// holds is marked, so the user can tell it will become an Outcome.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/shutdown/steps/anything_else_step.dart';

import '../../helpers/settle.dart';
import '../../test_helpers.dart';

const _userId = 'local';

/// The sheet reads the store on the real event loop, so a plain pump never
/// sees the results; drain it, then draw a frame — and let the sheet's
/// entrance finish, so a button is where it will be when it is tapped.
Future<void> settle(WidgetTester tester) =>
    settleWithRealAsync(tester, rounds: 2);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  bool noAnswered = false;

  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    noAnswered = false;
  });
  tearDown(() async => db.close());

  /// The step under test, over the real store.
  Widget step() => ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(
            body: AnythingElseStep(onNo: () => noAnswered = true),
          ),
        ),
      );

  /// Searches the open Outcome picker and taps the match for [outcomeId].
  Future<void> pickOutcome(
    WidgetTester tester,
    String query,
    String outcomeId,
  ) async {
    await tester.enterText(
        find.byKey(const Key('outcome_picker_search')), query);
    await settle(tester);
    await tester.tap(find.byKey(Key('outcome_match_$outcomeId')));
    await settle(tester);
  }

  /// Types [minutes] into the open time sheet and logs them.
  Future<void> logMinutes(WidgetTester tester, String minutes) async {
    await tester.enterText(find.byKey(const Key('logged_time_field')), minutes);
    await tester.pump();
    final button = find.byKey(const Key('logged_time_sheet_log_time'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await settle(tester);
  }

  /// Types [query] into the open picker and taps the create row.
  Future<void> createNewOutcome(WidgetTester tester, String query) async {
    await tester.enterText(
        find.byKey(const Key('outcome_picker_search')), query);
    await settle(tester);
    await tester.tap(find.byKey(const Key('outcome_picker_new')));
    await settle(tester);
  }

  testWidgets('the question is asked, and No answers it', (tester) async {
    await tester.pumpWidget(step());
    await tester.pumpAndSettle();

    expect(find.text('Did you work on anything else today?'), findsOneWidget);
    expect(find.byKey(const Key('anything_else_step_log_time')),
        findsOneWidget);

    await tester.tap(find.byKey(const Key('anything_else_step_no')));
    await tester.pumpAndSettle();

    expect(noAnswered, isTrue);
  });

  testWidgets('a picked Outcome and a duration are held and listed',
      (tester) async {
    await db.todoDao
        .insertOutcome(id: 'X', title: 'Fix the bike', userId: _userId);

    await tester.pumpWidget(step());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settle(tester);

    // The picker asks its own question.
    expect(find.text('What did you work on?'), findsOneWidget);

    await pickOutcome(tester, 'Fix', 'X');
    expect(find.byKey(const Key('logged_time_sheet_outcome_title')),
        findsOneWidget,
        reason: 'the time sheet names the Outcome the time belongs to');

    await logMinutes(tester, '30');
    await tester.pumpAndSettle();

    // The entry is listed under the question, with its minutes.
    expect(find.byKey(const Key('anything_else_entry_X')), findsOneWidget);
    expect(find.text('30m'), findsOneWidget);

    // The question stays up, so the user can add more.
    expect(find.text('Did you work on anything else today?'), findsOneWidget);
  });

  testWidgets('the entry can be taken back', (tester) async {
    await db.todoDao
        .insertOutcome(id: 'X', title: 'Fix the bike', userId: _userId);

    await tester.pumpWidget(step());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settle(tester);
    await pickOutcome(tester, 'Fix', 'X');
    await logMinutes(tester, '30');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anything_else_entry_X')), findsOneWidget);

    await tester.tap(find.byKey(const Key('anything_else_remove_X')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anything_else_entry_X')), findsNothing);
  });

  testWidgets('backing out of the picker holds nothing', (tester) async {
    await db.todoDao
        .insertOutcome(id: 'X', title: 'Fix the bike', userId: _userId);

    await tester.pumpWidget(step());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settle(tester);
    // The sheet's own barrier dismissal.
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anything_else_entry_X')), findsNothing);
  });

  testWidgets('the Outcomes already on the Review surface are left out',
      (tester) async {
    await db.todoDao
        .insertOutcome(id: 'P', title: 'Fix the bike', userId: _userId);
    await db.todoDao
        .insertOutcome(id: 'X', title: 'Fix the shed', userId: _userId);
    // 'P' is on the Plan of the open session, so it was reviewed already.
    await db.focusSessionDao.openSession(userId: _userId, taskIds: ['P']);

    await tester.pumpWidget(step());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settle(tester);

    await tester.enterText(
        find.byKey(const Key('outcome_picker_search')), 'Fix');
    await settle(tester);

    expect(find.byKey(const Key('outcome_match_P')), findsNothing);
    expect(find.byKey(const Key('outcome_match_X')), findsOneWidget);
  });

  testWidgets('a title that names no Outcome is held, and marked as new',
      (tester) async {
    await tester.pumpWidget(step());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settle(tester);

    await createNewOutcome(tester, 'Call the plumber');
    expect(find.byKey(const Key('logged_time_sheet_outcome_title')),
        findsOneWidget,
        reason: 'the time sheet names the work the time belongs to');
    expect(find.text('Call the plumber'), findsWidgets);

    await logMinutes(tester, '45');
    await tester.pumpAndSettle();

    // The entry is listed under the question, with its minutes and the mark
    // that says it will become an Outcome.
    expect(find.byKey(const Key('anything_else_new_entry_call the plumber')),
        findsOneWidget);
    expect(find.text('New'), findsOneWidget);
    expect(find.text('45m'), findsOneWidget);

    // The question stays up, so the user can add more.
    expect(find.text('Did you work on anything else today?'), findsOneWidget);
  });

  testWidgets('a typed entry can be taken back', (tester) async {
    await tester.pumpWidget(step());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settle(tester);
    await createNewOutcome(tester, 'Call the plumber');
    await logMinutes(tester, '45');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anything_else_new_entry_call the plumber')),
        findsOneWidget);

    await tester.tap(
        find.byKey(const Key('anything_else_new_remove_call the plumber')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anything_else_new_entry_call the plumber')),
        findsNothing);
  });

  testWidgets('a title an open Outcome already carries is not offered again',
      (tester) async {
    await db.todoDao
        .insertOutcome(id: 'X', title: 'Fix the bike', userId: _userId);

    await tester.pumpWidget(step());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settle(tester);

    await tester.enterText(
        find.byKey(const Key('outcome_picker_search')), 'Fix the bike');
    await settle(tester);

    expect(find.byKey(const Key('outcome_match_X')), findsOneWidget);
    expect(find.byKey(const Key('outcome_picker_new')), findsNothing);
  });
}
