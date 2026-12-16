/// The journey behind the `Create "<term>"` row on "Add to Today's Plan"
/// (GitHub issue #1358).
///
/// The flow is driven the way a user drives it: from Now, into "Add to
/// Today's Plan", a term typed into the search, the create row tapped, and
/// the create state confirmed or cancelled. The screen is mounted through
/// the real router over a real in-memory store, so the test sees the wiring
/// the screen does and not a stand-in.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/screens/add_to_plan/add_to_plan_screen.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:jeeves/screens/task_detail/new_outcome_screen.dart';
import 'package:jeeves/widgets/added_during_the_day_tag.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';
import 'package:jeeves/widgets/outcome_row.dart';

import '../helpers/add_to_plan_harness.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

/// A Plan row's title on Now. The same title also names the Outcome's tile
/// on the day timeline, so a bare `find.text` would find two.
Finder _nowRowTitle(String title) => find.descendant(
    of: find.byType(OutcomeRow), matching: find.text(title));

/// The create row on "Add to Today's Plan".
Finder _createRow() => find.byKey(const Key('add_to_plan_create_row'));

/// A row on "Add to Today's Plan".
Finder _row(String id) => find.byKey(ValueKey('add_to_plan_row_$id'));

/// A tall surface, so every listed row is on screen and can be tapped.
void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

/// The title the create state was handed.
String _createTitle(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const Key('new_outcome_title')))
    .controller!
    .text;

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late AddToPlanApp app;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    // A session is open, with one Outcome already on its Plan: the screen
    // offers the Outcomes that are not on it.
    await insertAddToPlanOutcome(db, id: 'planned', title: 'Morning Outcome');
    await db.focusSessionDao.openSession(
        userId: addToPlanUserId,
        taskIds: ['planned'],
        now: addToPlanSessionStart);
    app = AddToPlanApp(db);
  });

  tearDown(() async => db.close());

  testWidgets('a term becomes an Outcome on the Plan, and Now shows it',
      (tester) async {
    _useTallSurface(tester);
    try {
      await app.open(tester);

      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'Call Sam back');
      await tester.pump();
      await tester.tap(_createRow());
      await pumpUntilFound(tester, find.byType(NewOutcomeScreen));
      await drainRealAsync(tester);

      // The create state is the Outcome detail page, with the term in it.
      expect(_createTitle(tester), 'Call Sam back');

      await tester.tap(find.byKey(const Key('new_outcome_confirm')));
      await drainRealAsync(tester);

      // Back on Now, with the Outcome on the Plan, marked as added today.
      expect(find.byType(FocusScreen), findsOneWidget);
      expect(_nowRowTitle('Call Sam back'), findsOneWidget);
      expect(find.byType(AddedDuringTheDayTag), findsOneWidget);

      // The store has the Outcome, its current Action and its Plan entry.
      final todos = await db.select(db.todos).get();
      final created = todos.singleWhere((t) => t.title == 'Call Sam back');
      final actions = await (db.select(db.actions)
            ..where((a) => a.outcomeId.equals(created.id)))
          .get();
      expect(actions.single.role, 'current');
      expect(actions.single.actionText, 'Call Sam back');
      final plan = await (db.select(db.focusSessionTasks)
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
      expect(plan.map((r) => r.taskId), ['planned', created.id]);
      expect(await db.select(db.captureOutcomes).get(), isEmpty,
          reason: 'the Outcome came from no Capture');
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a term with no matches offers only the Create row',
      (tester) async {
    _useTallSurface(tester);
    try {
      await app.open(tester);

      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'Call Sam back');
      await tester.pump();

      // The search found nothing, so the create row is the whole list.
      expect(_createRow(), findsOneWidget);
      expect(find.text('Create "Call Sam back"'), findsOneWidget);
      expect(find.text('Nothing else to add.'), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a term with matches offers them, then the Create row',
      (tester) async {
    _useTallSurface(tester);
    try {
      await insertAddToPlanOutcome(db, id: 'bank', title: 'Call the bank');
      await insertAddToPlanOutcome(db,
          id: 'plumber', title: 'Call the plumber', intent: 'maybe');
      await app.open(tester);

      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'call');
      await tester.pump();

      // Both Outcomes are on show: the Next one, and the Someday one under
      // "Not in Up Next".
      expect(_row('bank'), findsOneWidget);
      expect(_row('plumber'), findsOneWidget);
      expect(find.text('Not in Up Next'), findsOneWidget);

      // The create row comes after them.
      expect(_createRow(), findsOneWidget);
      expect(find.text('Create "call"'), findsOneWidget);
      expect(
        tester.getCenter(_createRow()).dy,
        greaterThan(tester.getCenter(_row('plumber')).dy),
      );
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('an empty search offers no Create row', (tester) async {
    _useTallSurface(tester);
    try {
      await insertAddToPlanOutcome(db, id: 'bank', title: 'Call the bank');
      await app.open(tester);

      expect(_createRow(), findsNothing);

      // Even with the search emptied again, there is nothing to create.
      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'call');
      await tester.pump();
      expect(_createRow(), findsOneWidget);

      await tester.enterText(find.byKey(const Key('add_to_plan_search')), '');
      await tester.pump();
      expect(_createRow(), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('cancelling the create state writes nothing', (tester) async {
    _useTallSurface(tester);
    try {
      await app.open(tester);

      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'Call Sam back');
      await tester.pump();
      await tester.tap(_createRow());
      await pumpUntilFound(tester, find.byType(NewOutcomeScreen));
      await drainRealAsync(tester);

      // Backing out of the create state returns to "Add to Today's Plan",
      // with the search as it was.
      await tester.tap(find.descendant(
          of: find.byType(NewOutcomeScreen),
          matching: find.byKey(appTitleBarLeadingKey)));
      await drainRealAsync(tester);
      expect(find.byType(AddToPlanScreen), findsOneWidget);
      final search = tester.widget<TextField>(
          find.byKey(const Key('add_to_plan_search')));
      expect(search.controller!.text, 'Call Sam back');

      // Nothing was written: no Outcome, and the Plan is as it was.
      final todos = await db.select(db.todos).get();
      expect(todos.map((t) => t.id), ['planned']);
      final plan = await db.select(db.focusSessionTasks).get();
      expect(plan.map((r) => r.taskId), ['planned']);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a ticked Outcome joins the Plan with the new one',
      (tester) async {
    _useTallSurface(tester);
    try {
      await insertAddToPlanOutcome(db, id: 'bank', title: 'Call the bank');
      await app.open(tester);

      // One Outcome is ticked, and the search then hides it.
      await tester.tap(_row('bank'));
      await tester.pump();
      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'Call Sam back');
      await tester.pump();
      expect(_row('bank'), findsNothing);

      await tester.tap(_createRow());
      await pumpUntilFound(tester, find.byType(NewOutcomeScreen));
      await drainRealAsync(tester);
      await tester.tap(find.byKey(const Key('new_outcome_confirm')));
      await drainRealAsync(tester);

      // Both are on the Plan, the ticked one first, and both are marked as
      // added during the day.
      final created = (await db.select(db.todos).get())
          .singleWhere((t) => t.title == 'Call Sam back');
      final plan = await (db.select(db.focusSessionTasks)
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
      expect(plan.map((r) => r.taskId), ['planned', 'bank', created.id]);
      expect(
        await db.focusSessionDao
            .watchActiveSessionAddedDuringExecutionTaskIds()
            .first,
        {'bank', created.id},
      );
      expect(_nowRowTitle('Call the bank'), findsOneWidget);
      expect(_nowRowTitle('Call Sam back'), findsOneWidget);
      expect(find.byType(AddedDuringTheDayTag), findsNWidgets(2));
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a ticked Outcome done while the form is open stays off the Plan',
      (tester) async {
    _useTallSurface(tester);
    try {
      await insertAddToPlanOutcome(db, id: 'bank', title: 'Call the bank');
      await app.open(tester);

      await tester.tap(_row('bank'));
      await tester.pump();
      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'Call Sam back');
      await tester.pump();
      await tester.tap(_createRow());
      await pumpUntilFound(tester, find.byType(NewOutcomeScreen));
      await drainRealAsync(tester);

      // The Outcome is done while the user is away in the create state.
      await db.todoDao.markDone('bank');
      await drainRealAsync(tester);

      await tester.tap(find.byKey(const Key('new_outcome_confirm')));
      await drainRealAsync(tester);

      // The new Outcome is on the Plan; the finished one is not, and the
      // user is told it did not join.
      final created = (await db.select(db.todos).get())
          .singleWhere((t) => t.title == 'Call Sam back');
      final plan = await (db.select(db.focusSessionTasks)
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
      expect(plan.map((r) => r.taskId), ['planned', created.id]);
      expect(find.textContaining('no longer on offer'), findsOneWidget);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a failed create keeps the draft for the next create',
      (tester) async {
    _useTallSurface(tester);
    try {
      await app.open(tester);

      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'Call Sam back');
      await tester.pump();
      await tester.tap(_createRow());
      await pumpUntilFound(tester, find.byType(NewOutcomeScreen));
      await drainRealAsync(tester);

      // The user fills the form in.
      await tester.enterText(
          find.byKey(const Key('new_outcome_notes')), 'Ring him at nine');
      await tester.pump();

      // The session closes while the form is open, so the write is refused.
      final session = (await db.select(db.focusSessions).get()).single;
      await db.focusSessionDao.closeSession(sessionId: session.id);
      await drainRealAsync(tester);

      await tester.tap(find.byKey(const Key('new_outcome_confirm')));
      await drainRealAsync(tester);

      // The write failed and nothing was written.
      expect(find.text("Couldn't add that to today's plan."), findsOneWidget);
      expect(await db.select(db.todos).get(), hasLength(1),
          reason: 'only the Outcome of the morning is in the store');

      // A session opens again, and the create row comes back with it.
      await db.focusSessionDao.openSession(
          userId: addToPlanUserId, taskIds: [], now: addToPlanSessionStart);
      await drainRealAsync(tester);
      expect(_createRow(), findsOneWidget);

      // The next create opens with what the user typed, not the bare term.
      await tester.tap(_createRow());
      await pumpUntilFound(tester, find.byType(NewOutcomeScreen));
      await drainRealAsync(tester);
      expect(_createTitle(tester), 'Call Sam back');
      final notes = tester.widget<TextField>(
          find.byKey(const Key('new_outcome_notes')));
      expect(notes.controller!.text, 'Ring him at nine');
    } finally {
      await app.release(tester);
    }
  });
}
