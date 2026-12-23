/// Adding an Outcome to Today's Plan during the day (issue #700).
///
/// Everything runs through the real Now screen and the real "Add to Today's
/// Plan" screen over a real in-memory store; only the database, the clock and
/// the notification service are overridden. The session opens at a fixed
/// instant with the default 480 available minutes, so "time left" is exact.
library;

import 'package:jeeves/widgets/outcome_row.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/add_to_plan/add_to_plan_screen.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:jeeves/screens/shutdown/steps/settled_review_step.dart';
import 'package:jeeves/screens/shutdown/steps/unfinished_tasks_step.dart';
import 'package:jeeves/screens/task_detail/new_outcome_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/active_filter_bar.dart';
import 'package:jeeves/widgets/added_during_the_day_tag.dart';
import 'package:jeeves/widgets/priority_label.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';
final _sessionStart = DateTime.utc(2026, 11, 16, 8, 0);

/// Seeds the Outcome [id] with its current Action.
///
/// [labelId] is the id of the Label the Outcome carries, so a test that
/// filters on a Label seeds it here.
Future<void> _insertOutcome(GtdDatabase db, String id,
    {int? estimate,
    String intent = 'next',
    int? priority,
    String? title,
    String? labelId}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title ?? 'Outcome $id'),
        intent: Value(intent),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
        timeEstimate: Value(estimate),
        priority: Value(priority),
      ));
  await seedCurrentAction(db,
      outcomeId: id, text: 'work on $id', userId: _userId);
  // The estimate an Outcome shows is its current Action's.
  if (estimate != null) {
    await db.customStatement(
        'UPDATE actions SET time_estimate = ? WHERE outcome_id = ?',
        [estimate, id]);
  }
  if (labelId != null) {
    await db.tagDao.assignTag(id, labelId, _userId);
  }
}

/// A Plan row's title on Now. The same title also names the Outcome's tile on
/// the day timeline, so a bare `find.text` would find two.
Finder _nowRowTitle(String title) => find.descendant(
    of: find.byType(OutcomeRow), matching: find.text(title));

/// The header's tri-state box on "Add to Today's Plan".
Finder _headerBox() => find.descendant(
    of: find.byKey(const Key('add_to_plan_select_all')),
    matching: find.byType(Checkbox));

/// The header's label on "Add to Today's Plan", which names the tap.
Finder _headerLabel(String label) => find.descendant(
    of: find.byKey(const Key('add_to_plan_select_all')),
    matching: find.text(label));

/// A row's tick on "Add to Today's Plan".
Finder _rowBox(String id) => find.descendant(
    of: find.byKey(ValueKey('add_to_plan_row_$id')),
    matching: find.byType(Checkbox));

/// A tall surface, so every listed row is on screen and can be tapped.
void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Widget _app(GtdDatabase db, {required DateTime now}) {
  final router = GoRouter(
    initialLocation: '/focus',
    routes: [
      GoRoute(path: '/focus', builder: (_, _) => const FocusScreen()),
      GoRoute(
          path: '/add-to-plan', builder: (_, _) => const AddToPlanScreen()),
      NewOutcomeScreen.route,
      GoRoute(
        path: '/focus-session-planning',
        builder: (_, _) => const Scaffold(body: Text('planning')),
      ),
      GoRoute(
        path: '/inbox',
        builder: (_, _) => const Scaffold(body: Text('inbox-route')),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      nowTimelineExtrasProvider.overrideWithValue(const NowTimelineExtras()),
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

Future<void> _openAddScreen(WidgetTester tester, GtdDatabase db,
    {required DateTime now}) async {
  await tester.pumpWidget(_app(db, now: now));
  await settleWithRealAsync(tester);
  final context = tester.element(find.byType(FocusScreen));
  GoRouter.of(context).push('/add-to-plan');
  await settleWithRealAsync(tester);
}

Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late String sessionId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    await _insertOutcome(db, 'morning', estimate: 60);
    await _insertOutcome(db, 'later', estimate: 30, priority: 1);
    sessionId = await db.focusSessionDao
        .openSession(userId: _userId, taskIds: ['morning'], now: _sessionStart);
  });
  tearDown(() async => db.close());

  testWidgets('adding within the time left shows no warning and marks the row',
      (tester) async {
    await _openAddScreen(tester, db, now: _sessionStart);

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_later')));
    await tester.pump();
    expect(find.byKey(const Key('add_to_plan_warning')), findsNothing);
    expect(find.text('Add 1'), findsOneWidget);
    // The ticked row shows a ticked box.
    final laterBox = find.descendant(
        of: find.byKey(const ValueKey('add_to_plan_row_later')),
        matching: find.byType(Checkbox));
    expect(laterBox, findsOneWidget);
    expect(tester.widget<Checkbox>(laterBox).value, isTrue);

    await tester.tap(find.byKey(const Key('add_to_plan_confirm')));
    await settleWithRealAsync(tester);

    // Back on Now: both Outcomes are on the Plan, only the added one is marked.
    expect(_nowRowTitle('Outcome morning'), findsOneWidget);
    expect(_nowRowTitle('Outcome later'), findsOneWidget);
    expect(find.byType(AddedDuringTheDayTag), findsOneWidget);
    expect(find.text(AddedDuringTheDayTag.label), findsOneWidget);
    // Only the added Outcome carries a Priority, so only one row shows it.
    expect(find.byType(PriorityLabel), findsOneWidget);

    await _dispose(tester);
  });

  testWidgets('over the time left it warns with both figures and still adds',
      (tester) async {
    // 6 hours into the 8-hour day: 120 minutes remain; 60 planned + 30 fits,
    // so make the candidate large.
    await db.customStatement(
        "UPDATE todos SET time_estimate = 90 WHERE id = 'later'");
    await db.customStatement(
        "UPDATE actions SET time_estimate = 90 WHERE outcome_id = 'later'");
    final lateInDay = _sessionStart.add(const Duration(hours: 6));
    await _openAddScreen(tester, db, now: lateInDay);

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_later')));
    await tester.pump();
    final warning = find.byKey(const Key('add_to_plan_warning'));
    expect(warning, findsOneWidget);
    expect(
      tester.widget<Text>(warning).data,
      contains('Estimates total 2h 30m; 2h remain.'),
    );
    expect(find.text('Add 1 anyway'), findsOneWidget);

    await tester.tap(find.byKey(const Key('add_to_plan_confirm')));
    await settleWithRealAsync(tester);

    expect(_nowRowTitle('Outcome later'), findsOneWidget);
    expect(find.byType(AddedDuringTheDayTag), findsOneWidget);

    await _dispose(tester);
  });

  testWidgets('ticks several, one found by search, and adds them all',
      (tester) async {
    await _insertOutcome(db, 'third', estimate: 25);
    await _insertOutcome(db, 'dream', intent: 'maybe');
    await _openAddScreen(tester, db, now: _sessionStart);

    // Nothing ticked: the button is disabled and reads "Add".
    final confirm = find.byKey(const Key('add_to_plan_confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    expect(find.text('Add'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_later')));
    await tester.pump();
    expect(find.text('Add 1'), findsOneWidget);

    // A search that hides the ticked Outcome keeps the tick.
    await tester.enterText(find.byKey(const Key('add_to_plan_search')), 'dream');
    await tester.pump();
    expect(find.byKey(const ValueKey('add_to_plan_row_later')), findsNothing);
    expect(find.text('Add 1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_dream')));
    await tester.pump();
    expect(find.text('Add 2'), findsOneWidget);

    // Clearing the search brings the ticked Outcome back, still ticked.
    await tester.enterText(find.byKey(const Key('add_to_plan_search')), '');
    await tester.pump();
    final laterBox = find.descendant(
        of: find.byKey(const ValueKey('add_to_plan_row_later')),
        matching: find.byType(Checkbox));
    expect(laterBox, findsOneWidget);
    expect(tester.widget<Checkbox>(laterBox).value, isTrue);

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_third')));
    await tester.pump();
    expect(find.text('Add 3'), findsOneWidget);

    // A tap toggles: untick, then tick again.
    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_third')));
    await tester.pump();
    expect(find.text('Add 2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_third')));
    await tester.pump();
    expect(find.text('Add 3'), findsOneWidget);

    await tester.tap(confirm);
    await settleWithRealAsync(tester);

    // Back on Now: all three are on the Plan, each marked as added today.
    expect(_nowRowTitle('Outcome later'), findsOneWidget);
    expect(_nowRowTitle('Outcome third'), findsOneWidget);
    expect(_nowRowTitle('Outcome dream'), findsOneWidget);
    expect(find.byType(AddedDuringTheDayTag), findsNWidgets(3));

    await _dispose(tester);
  });

  testWidgets('the search finds an Outcome whose title differs in case '
      'outside ASCII', (tester) async {
    await _insertOutcome(db, 'Über', estimate: 25);
    await _openAddScreen(tester, db, now: _sessionStart);

    await tester.enterText(find.byKey(const Key('add_to_plan_search')), 'über');
    await tester.pump();
    expect(find.byKey(const ValueKey('add_to_plan_row_Über')), findsOneWidget);

    await _dispose(tester);
  });

  testWidgets('the note totals every ticked estimate', (tester) async {
    await _insertOutcome(db, 'third', estimate: 25);
    await _insertOutcome(db, 'dream', intent: 'maybe');
    // 6 hours into the 8-hour day: 120 minutes remain, 60 of them planned.
    final lateInDay = _sessionStart.add(const Duration(hours: 6));
    await _openAddScreen(tester, db, now: lateInDay);

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_later')));
    await tester.pump();
    expect(find.byKey(const Key('add_to_plan_warning')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_third')));
    await tester.pump();
    expect(find.byKey(const Key('add_to_plan_warning')), findsNothing);

    // 'dream' carries no estimate, so it counts at the 10-minute default.
    await tester.enterText(find.byKey(const Key('add_to_plan_search')), 'dream');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_dream')));
    await tester.pump();

    final warning = find.byKey(const Key('add_to_plan_warning'));
    expect(warning, findsOneWidget);
    expect(
      tester.widget<Text>(warning).data,
      contains('Estimates total 2h 5m; 2h remain.'),
    );
    expect(tester.widget<Text>(warning).data, contains('them'));
    // The note advises; it never blocks the add.
    expect(find.text('Add 3 anyway'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('add_to_plan_confirm')))
          .onPressed,
      isNotNull,
    );

    // Untick, and the note goes with it.
    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_dream')));
    await tester.pump();
    expect(find.byKey(const Key('add_to_plan_warning')), findsNothing);

    await tester.tap(find.byKey(const Key('add_to_plan_confirm')));
    await settleWithRealAsync(tester);

    expect(_nowRowTitle('Outcome later'), findsOneWidget);
    expect(_nowRowTitle('Outcome third'), findsOneWidget);
    expect(find.byType(AddedDuringTheDayTag), findsNWidgets(2));

    await _dispose(tester);
  });

  testWidgets('Select all on a narrowed list keeps hidden ticks and adds them',
      (tester) async {
    _useTallSurface(tester);
    await _insertOutcome(db, 'a', title: 'Call the bank');
    await _insertOutcome(db, 'b', title: 'Buy milk');
    await _insertOutcome(db, 'c', title: 'Buy bread');
    await _insertOutcome(db, 'd', title: 'Buy eggs');
    await _insertOutcome(db, 'e', title: 'Walk the dog');
    await _openAddScreen(tester, db, now: _sessionStart);

    // Two of the six listed rows are ticked: the header is the dash.
    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_a')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_c')));
    await tester.pump();
    expect(tester.widget<Checkbox>(_headerBox()).value, isNull);

    // The search narrows the list to b, c and d. 'a' is hidden but stays
    // ticked, so the header is still the dash and reads "Select all".
    await tester.enterText(find.byKey(const Key('add_to_plan_search')), 'buy');
    await tester.pump();
    expect(find.byKey(const ValueKey('add_to_plan_row_b')), findsOneWidget);
    expect(find.byKey(const ValueKey('add_to_plan_row_a')), findsNothing);
    expect(tester.widget<Checkbox>(_headerBox()).value, isNull);
    expect(_headerLabel('Select all'), findsOneWidget);
    expect(find.text('Add 2'), findsOneWidget);

    // One tap on the header ticks every row on show: b, c and d.
    await tester.tap(_headerBox());
    await tester.pump();
    expect(tester.widget<Checkbox>(_headerBox()).value, isTrue);
    expect(_headerLabel('Deselect all'), findsOneWidget);
    expect(find.text('Add 4'), findsOneWidget);

    // Clearing the search brings the hidden tick back, still ticked.
    await tester.enterText(find.byKey(const Key('add_to_plan_search')), '');
    await tester.pump();
    expect(tester.widget<Checkbox>(_rowBox('a')).value, isTrue);
    expect(tester.widget<Checkbox>(_rowBox('b')).value, isTrue);
    expect(tester.widget<Checkbox>(_rowBox('c')).value, isTrue);
    expect(tester.widget<Checkbox>(_rowBox('d')).value, isTrue);
    expect(tester.widget<Checkbox>(_rowBox('e')).value, isFalse);
    expect(tester.widget<Checkbox>(_rowBox('later')).value, isFalse);

    await tester.tap(find.byKey(const Key('add_to_plan_confirm')));
    await settleWithRealAsync(tester);

    // Back on Now: a, b, c and d joined the Plan; e and later did not.
    expect(_nowRowTitle('Call the bank'), findsOneWidget);
    expect(_nowRowTitle('Buy milk'), findsOneWidget);
    expect(_nowRowTitle('Buy bread'), findsOneWidget);
    expect(_nowRowTitle('Buy eggs'), findsOneWidget);
    expect(_nowRowTitle('Walk the dog'), findsNothing);
    expect(_nowRowTitle('Outcome later'), findsNothing);
    expect(find.byType(AddedDuringTheDayTag), findsNWidgets(4));

    await _dispose(tester);
  });

  testWidgets('Deselect all on a narrowed list leaves hidden ticks',
      (tester) async {
    _useTallSurface(tester);
    await _insertOutcome(db, 'a', title: 'Call the bank');
    await _insertOutcome(db, 'b', title: 'Buy milk');
    await _insertOutcome(db, 'c', title: 'Buy bread');
    await _insertOutcome(db, 'd', title: 'Buy eggs');
    await _insertOutcome(db, 'e', title: 'Walk the dog');
    await _openAddScreen(tester, db, now: _sessionStart);

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_a')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_c')));
    await tester.pump();

    await tester.enterText(find.byKey(const Key('add_to_plan_search')), 'buy');
    await tester.pump();
    expect(tester.widget<Checkbox>(_headerBox()).value, isNull);

    // The first tap ticks every row on show, which is what puts Deselect all
    // one tap away.
    await tester.tap(_headerBox());
    await tester.pump();
    expect(tester.widget<Checkbox>(_headerBox()).value, isTrue);
    expect(_headerLabel('Deselect all'), findsOneWidget);
    expect(find.text('Add 4'), findsOneWidget);

    // The second tap unticks them again and leaves the hidden tick alone.
    await tester.tap(_headerBox());
    await tester.pump();
    expect(tester.widget<Checkbox>(_headerBox()).value, isFalse);
    expect(find.text('Add 1'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('add_to_plan_search')), '');
    await tester.pump();
    expect(tester.widget<Checkbox>(_rowBox('a')).value, isTrue);
    expect(tester.widget<Checkbox>(_rowBox('b')).value, isFalse);
    expect(tester.widget<Checkbox>(_rowBox('c')).value, isFalse);
    expect(tester.widget<Checkbox>(_rowBox('d')).value, isFalse);

    await tester.tap(find.byKey(const Key('add_to_plan_confirm')));
    await settleWithRealAsync(tester);

    expect(_nowRowTitle('Call the bank'), findsOneWidget);
    expect(_nowRowTitle('Buy milk'), findsNothing);
    expect(find.byType(AddedDuringTheDayTag), findsOneWidget);

    await _dispose(tester);
  });

  testWidgets('Select all with no search acts on every row', (tester) async {
    _useTallSurface(tester);
    await _insertOutcome(db, 'a', title: 'Call the bank');
    await _insertOutcome(db, 'b', title: 'Buy milk');
    await _insertOutcome(db, 'c', title: 'Buy bread');
    await _insertOutcome(db, 'd', title: 'Buy eggs');
    await _insertOutcome(db, 'e', title: 'Walk the dog');
    await _openAddScreen(tester, db, now: _sessionStart);

    expect(tester.widget<Checkbox>(_headerBox()).value, isFalse);
    expect(_headerLabel('Select all'), findsOneWidget);

    // Every listed row is ticked: a to e and 'later'.
    await tester.tap(_headerBox());
    await tester.pump();
    expect(tester.widget<Checkbox>(_headerBox()).value, isTrue);
    expect(_headerLabel('Deselect all'), findsOneWidget);
    expect(find.text('Add 6'), findsOneWidget);

    // A second tap unticks them all.
    await tester.tap(_headerBox());
    await tester.pump();
    expect(tester.widget<Checkbox>(_headerBox()).value, isFalse);
    expect(find.text('Add'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('add_to_plan_confirm')))
          .onPressed,
      isNull,
    );

    await _dispose(tester);
  });

  testWidgets('the control is disabled when nothing is on show',
      (tester) async {
    _useTallSurface(tester);
    await _insertOutcome(db, 'a', title: 'Call the bank');
    await _openAddScreen(tester, db, now: _sessionStart);

    await tester.enterText(find.byKey(const Key('add_to_plan_search')), 'zzz');
    await tester.pump();

    // The search found nothing, so the list offers the create row instead of
    // the empty-list text (#1358).
    expect(find.byKey(const Key('add_to_plan_create_row')), findsOneWidget);
    expect(find.text('Nothing else to add.'), findsNothing);
    expect(tester.widget<Checkbox>(_headerBox()).onChanged, isNull);

    // A tap on the disabled control changes nothing.
    await tester.tap(_headerBox());
    await tester.pump();
    expect(find.text('Add'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('add_to_plan_confirm')))
          .onPressed,
      isNull,
    );

    await _dispose(tester);
  });

  testWidgets('a Label filter narrows the list, and the matching Outcome '
      'joins the Plan', (tester) async {
    _useTallSurface(tester);
    await db.tagDao.upsertTag(TagsCompanion(
      id: const Value('home'),
      name: const Value('Home'),
      type: const Value('context'),
      userId: const Value(_userId),
    ));
    await _insertOutcome(db, 'third', estimate: 25, labelId: 'home');
    await _openAddScreen(tester, db, now: _sessionStart);

    // Both listed Outcomes are on show, and nothing is filtered.
    expect(find.byKey(const ValueKey('add_to_plan_row_later')), findsOneWidget);
    expect(find.byKey(const ValueKey('add_to_plan_row_third')), findsOneWidget);

    // The funnel opens the sidebar, and the Label chip is in it.
    await tester.tap(find.byKey(appTitleBarFilterKey));
    await settleWithRealAsync(tester);
    expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('tag_chip_home')));
    await settleWithRealAsync(tester);

    // Close the sidebar, so the rows are reachable.
    await tester.tapAt(const Offset(20, 300));
    await settleWithRealAsync(tester);

    // Only the Outcome carrying the Label is listed.
    expect(find.byKey(const ValueKey('add_to_plan_row_third')), findsOneWidget);
    expect(find.byKey(const ValueKey('add_to_plan_row_later')), findsNothing);

    // The strip names the Label that narrows the list, so the list is not
    // silently narrowed.
    expect(
      find.descendant(
        of: find.byType(ActiveFilterBar),
        matching: find.text('@Home'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('add_to_plan_row_third')));
    await tester.pump();
    expect(find.text('Add 1'), findsOneWidget);

    await tester.tap(find.byKey(const Key('add_to_plan_confirm')));
    await settleWithRealAsync(tester);

    // Back on Now: the Outcome that carried the Label joined the Plan, and
    // the one that did not did not.
    expect(_nowRowTitle('Outcome third'), findsOneWidget);
    expect(find.byType(AddedDuringTheDayTag), findsOneWidget);
    expect(_nowRowTitle('Outcome later'), findsNothing);

    await _dispose(tester);
  });

  testWidgets('Evening Shutdown marks the added Outcome and not a morning one',
      (tester) async {
    await db.focusSessionDao.addOutcomeToPlan(
        sessionId: sessionId, taskId: 'later', now: _sessionStart);

    // Unfinished card: the morning Outcome is done, so the added one is up.
    await db.todoDao.markDone('morning');
    var host = ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: const MaterialApp(
          home: Scaffold(body: UnfinishedTasksStep())),
    );
    await tester.pumpWidget(host);
    await settleWithRealAsync(tester);
    expect(find.text('Outcome later'), findsWidgets);
    expect(find.byType(AddedDuringTheDayTag), findsOneWidget);
    await _dispose(tester);

    // Settled rows: both done, only the added one carries the mark.
    await db.todoDao.markDone('later');
    host = ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: const MaterialApp(home: Scaffold(body: SettledReviewStep())),
    );
    await tester.pumpWidget(host);
    await settleWithRealAsync(tester);
    expect(find.text('Outcome morning'), findsOneWidget);
    expect(find.text('Outcome later'), findsOneWidget);
    expect(find.byType(AddedDuringTheDayTag), findsOneWidget);
    await _dispose(tester);
  });

  test('engaging an off-Plan Outcome leaves the Plan unchanged', () async {
    await db.focusSessionDao
        .setCurrentTask(sessionId: sessionId, taskId: 'later');
    await db.focusSessionDao.setCurrentTask(sessionId: sessionId, taskId: null);

    final rows = await db.select(db.focusSessionTasks).get();
    expect(rows.map((r) => r.taskId), ['morning']);
    expect(rows.single.addedDuringExecutionAt, isNull);
    expect(
        await db.focusSessionDao
            .watchActiveSessionAddedDuringExecutionTaskIds()
            .first,
        isEmpty);
  });
}
