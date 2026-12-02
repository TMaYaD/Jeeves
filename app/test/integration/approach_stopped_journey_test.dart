/// Stopping an approach at its Timeboxed limit, end to end (issue #49).
///
/// The journey: an Outcome whose current Action is Timeboxed and past its
/// limit → the "Next sprint" gate → "Right ho" → the "Approach stopped" sheet
/// → a verdict. Every assertion is a statement about the rows the app reads —
/// the Action's role and its stopped-at-the-limit mark, the time it logged,
/// the Outcome's own row — and not about a stubbed status.
///
/// Driven through the real Task detail screen over a real in-memory database,
/// so the gate, the sheet and the landing are the ones the app runs.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/daos/action_dao.dart'
    show TerminatedAction;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_settings.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_settings_provider.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/widgets/next_action_dialog.dart';

import '../helpers/app_title_bar_test_helpers.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _outcomeId = 'report';
const _otherOutcomeId = 'invoice';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// Fixed settings: the real sprint timer reads them once there is an
/// engagement, and the live notifier would open a synced-preferences watch
/// whose close timer outlives the test.
class _FixedFocusSettings extends FocusSettingsNotifier {
  @override
  FocusSettings build() => const FocusSettings();
}

/// Lets the screen's real database reads and writes finish, then settles the
/// sheets' animations.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// Records every route pushed or replaced onto the navigator, so a test can
/// count landings instead of counting what happens to be visible.
class _RouteLog extends NavigatorObserver {
  final pushed = <String>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      pushed.add(route.settings.name ?? route.settings.toString());

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      pushed.add(newRoute?.settings.name ?? '$newRoute');
}

/// Runs [body] over the real Task detail screen, with Focus Mode stubbed as a
/// plain screen: the Sprint never starts on the paths this journey walks.
Future<void> _withApp(
  WidgetTester tester,
  GtdDatabase db,
  Future<void> Function() body, {
  required List<Todo> sessionTasks,
  NavigatorObserver? observer,
}) async {
  // The Plan is a real open session, and nothing on screen watches it: the
  // landing has to read it cold, as it does when the user comes to the
  // Outcome from another list.
  await tester.runAsync(
    () => db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [for (final t in sessionTasks) t.id],
    ),
  );

  final router = GoRouter(
    observers: [?observer],
    initialLocation: '/task/$_outcomeId',
    routes: [
      GoRoute(
        path: '/task/:id',
        builder: (context, state) =>
            TaskDetailScreen(todoId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/focus',
        builder: (_, _) => const Scaffold(body: Text('Focus list')),
      ),
      GoRoute(
        path: '/focus/active',
        builder: (_, _) => const Scaffold(body: Text('Active focus')),
      ),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        focusSettingsProvider.overrideWith(_FixedFocusSettings.new),
      ],
      child: MaterialApp.router(
        routerConfig: router,
      ),
    ),
  );
  try {
    await body();
  } finally {
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
    router.dispose();
  }
}

/// An Outcome with a current Action, carrying the estimate and the switch,
/// plus another Outcome on the Plan.
Future<List<Todo>> _seed(GtdDatabase db) async {
  final now = DateTime.now().toUtc();
  await db.todoDao.insertOutcome(
    id: _outcomeId,
    title: 'Write the report',
    userId: _userId,
    now: now,
  );
  await db.todoDao.insertOutcome(
    id: _otherOutcomeId,
    title: 'Pay the invoice',
    userId: _userId,
    now: now,
  );
  await db.actionDao.setCurrentAction(
    _outcomeId,
    'Draft the report',
    timeEstimate: 30,
    now: now,
  );
  await db.todoDao.updateFields(_outcomeId, timeboxed: true, now: now);
  // Work already done: the limit is behind the user.
  await db.timeLogDao.openLog(
    taskId: _outcomeId,
    userId: _userId,
    now: now.subtract(const Duration(minutes: 50)),
  );
  await db.timeLogDao.closeLog(taskId: _outcomeId, now: now);
  return [
    (await db.todoDao.getTodo(_outcomeId))!,
    (await db.todoDao.getTodo(_otherOutcomeId))!,
  ];
}

/// The Action the Outcome was working on, read back from the rows.
Future<Action?> _current(GtdDatabase db) =>
    db.actionDao.getCurrentAction(_outcomeId);

/// The terminated Actions of the Outcome.
Future<List<TerminatedAction>> _history(GtdDatabase db) =>
    db.actionDao.getTerminatedActions(_outcomeId);

/// The minutes the Outcome logged, read the way the app reads them.
Future<int> _loggedMinutes(GtdDatabase db) =>
    db.timeLogDao.totalMinutesForTask(_outcomeId);

/// Walks the gate and stops the approach: Start → "Right ho".
Future<void> _rightHo(WidgetTester tester) async {
  await tapBarAction(tester, const Key('task_detail_start_focus'));
  await _settle(tester);
  expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);
  await tester.tap(find.byKey(const Key('timeboxed_gate_stop')));
  await _settle(tester);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = _openInMemory();
  });
  tearDown(() async => db.close());

  testWidgets('"Right ho" opens the "Approach stopped" sheet', (tester) async {
    final sessionTasks = (await tester.runAsync(() => _seed(db)))!;

    await _withApp(tester, db, () async {
      await _settle(tester);
      await _rightHo(tester);

      // The gate is gone and the sheet it opened is here: the same four
      // choices as the Done sheet, under the heading "Approach stopped".
      expect(find.byKey(const Key('timeboxed_gate_stop')), findsNothing);
      expect(find.text('Approach stopped'), findsOneWidget);
      expect(find.text('Outcome achieved'), findsOneWidget);
      expect(find.text('More to do…'), findsOneWidget);
      expect(find.text('Waiting on someone…'), findsOneWidget);
      expect(find.text('Defer'), findsOneWidget);

      // Nothing has been written yet: the Action is still current.
      expect(await tester.runAsync(() => _current(db)), isNotNull);
    }, sessionTasks: sessionTasks);
  });

  testWidgets('"Outcome achieved" closes the Action at its limit and lands '
      'on the focus list', (tester) async {
    final seeded = await tester.runAsync(() => _seed(db));
    // Nothing else is planned, so the landing says the day is done.
    final sessionTasks = <Todo>[seeded!.first];

    await _withApp(tester, db, () async {
      await _settle(tester);
      await _rightHo(tester);
      await tester.tap(find.text('Outcome achieved'));
      await _settle(tester);

      // The Action was stopped at its limit: not done, not abandoned.
      final history = await tester.runAsync(() => _history(db));
      expect(history, hasLength(1));
      expect(history!.single.action.role, 'superseded');
      expect(history.single.action.stoppedAtLimitAt, isNotNull);
      expect(history.single.action.doneAt, isNull);

      // The time it logged is still its own.
      expect(await tester.runAsync(() => _loggedMinutes(db)), 50);

      // The Outcome is achieved.
      final row = await tester.runAsync(() => db.todoDao.getTodo(_outcomeId));
      expect(row!.doneAt, isNotNull);

      // The landing: the focus list, and what it says.
      expect(find.text('Focus list'), findsOneWidget);
      expect(find.text('All done for today!'), findsOneWidget);
    }, sessionTasks: sessionTasks);
  });

  testWidgets('"Defer" closes the Action at its limit and says '
      'what is next', (tester) async {
    final sessionTasks = (await tester.runAsync(() => _seed(db)))!;

    await _withApp(tester, db, () async {
      await _settle(tester);
      await _rightHo(tester);
      await tester.tap(find.text('Defer'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('defer_chooser_someday')));
      await _settle(tester);

      final history = await tester.runAsync(() => _history(db));
      expect(history!.single.action.role, 'superseded');
      expect(history.single.action.stoppedAtLimitAt, isNotNull);

      // The Outcome is deferred, not achieved.
      final row = await tester.runAsync(() => db.todoDao.getTodo(_outcomeId));
      expect(row!.intent, 'maybe');
      expect(row.doneAt, isNull);

      // The landing names the next member of the Plan.
      expect(find.text('Focus list'), findsOneWidget);
      expect(find.text('Stopped there. Next up: Pay the invoice'), findsOneWidget);
    }, sessionTasks: sessionTasks);
  });

  testWidgets('"More to do…" promotes a planned Action without asking to '
      'replace anything', (tester) async {
    final sessionTasks = (await tester.runAsync(() async {
      final tasks = await _seed(db);
      await db.actionDao.addPlannedAction(
        _outcomeId,
        'Draft the outline',
        now: DateTime.now().toUtc(),
      );
      return tasks;
    }))!;

    await _withApp(tester, db, () async {
      await _settle(tester);
      await _rightHo(tester);
      await tester.tap(find.text('More to do…'));
      await _settle(tester);

      // The queue is offered, and picking one promotes it without a
      // "Replace current action" confirm — the Action is being closed, not
      // swapped.
      final offered = find.descendant(
        of: find.byType(NextActionDialog),
        matching: find.text('Draft the outline'),
      );
      expect(offered, findsOneWidget);
      await tester.tap(offered);
      await _settle(tester);

      final current = await tester.runAsync(() => _current(db));
      expect(current!.actionText, 'Draft the outline');
      expect(current.stoppedAtLimitAt, isNull);

      // The Action that was stopped is in the history, stopped at its limit.
      final history = await tester.runAsync(() => _history(db));
      expect(history!.single.action.role, 'superseded');
      expect(history.single.action.stoppedAtLimitAt, isNotNull);
    }, sessionTasks: sessionTasks);
  });

  testWidgets('"More to do…" with no queue lets the user name a new Action', (
    tester,
  ) async {
    final sessionTasks = (await tester.runAsync(() => _seed(db)))!;

    await _withApp(tester, db, () async {
      await _settle(tester);
      await _rightHo(tester);
      await tester.tap(find.text('More to do…'));
      await _settle(tester);

      // No queue to offer, so the dialog is the plain text field.
      final field = find.descendant(
        of: find.byType(NextActionDialog),
        matching: find.byType(TextField),
      );
      expect(field, findsOneWidget);
      await tester.enterText(field, 'Draft the outline');
      await tester.tap(find.text('Save'));
      await _settle(tester);

      // The named Action is the Outcome's current one, and the Action that
      // ran out of time is in the history, stopped at its limit.
      final current = await tester.runAsync(() => _current(db));
      expect(current!.actionText, 'Draft the outline');
      expect(current.stoppedAtLimitAt, isNull);

      final history = await tester.runAsync(() => _history(db));
      expect(history!.single.action.role, 'superseded');
      expect(history.single.action.stoppedAtLimitAt, isNotNull);
    }, sessionTasks: sessionTasks);
  });

  testWidgets('dismissing the sheet writes nothing, and the gate asks again',
      (tester) async {
    final seeded = await tester.runAsync(() => _seed(db));
    final sessionTasks = seeded!;
    final stampBefore = seeded.first.lastClarifiedAt;

    await _withApp(tester, db, () async {
      await _settle(tester);
      await _rightHo(tester);

      // Tap the modal barrier above the sheet to dismiss it.
      await tester.tapAt(const Offset(400, 20));
      await _settle(tester);

      // Nothing was written: the Action is still current, still Timeboxed,
      // and the Outcome is untouched.
      final current = await tester.runAsync(() => _current(db));
      expect(current, isNotNull);
      expect(current!.stoppedAtLimitAt, isNull);
      final row = await tester.runAsync(() => db.todoDao.getTodo(_outcomeId));
      expect(row!.doneAt, isNull);
      expect(row.lastClarifiedAt, stampBefore,
          reason: 'the Outcome was not re-clarified');
      expect(await tester.runAsync(() => _history(db)), isEmpty);

      // The next Start asks again: the Action is still past its limit.
      await tapBarAction(tester, const Key('task_detail_start_focus'));
      await _settle(tester);
      expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);
    }, sessionTasks: sessionTasks);
  });

  testWidgets('the time logged across two stints is kept when the approach '
      'stops', (tester) async {
    final sessionTasks = (await tester.runAsync(() async {
      final tasks = await _seed(db);
      // A second stint on the same Action: the limit is reached in pieces.
      // One instant for both ends, so the stint is exactly twenty minutes.
      final second = DateTime.now().toUtc();
      await db.timeLogDao.openLog(
        taskId: _outcomeId,
        userId: _userId,
        now: second.subtract(const Duration(minutes: 20)),
      );
      await db.timeLogDao.closeLog(taskId: _outcomeId, now: second);
      return tasks;
    }))!;

    await _withApp(tester, db, () async {
      await _settle(tester);
      await _rightHo(tester);
      await tester.tap(find.text('Defer'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('defer_chooser_someday')));
      await _settle(tester);

      // Both stints are still the Action's own time.
      expect(await tester.runAsync(() => _loggedMinutes(db)), 70);
      final history = await tester.runAsync(() => _history(db));
      expect(history!.single.loggedMinutes, 70);
    }, sessionTasks: sessionTasks);
  });

  testWidgets('an Action that replaced the warned one is not stopped by '
      '"Right ho"', (tester) async {
    final sessionTasks = (await tester.runAsync(() => _seed(db)))!;

    await _withApp(tester, db, () async {
      await _settle(tester);
      await tapBarAction(tester, const Key('task_detail_start_focus'));
      await _settle(tester);
      expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);

      // Sync replaces the Action while the gate is open.
      // (setCurrentAction alone edits the same row, so the first Action is
      // closed first to make the successor a row of its own.) Each write has
      // its own runAsync, with a pump between: the first write wakes the
      // screen's live queries, and a second write in the same runAsync waits
      // behind them while they wait on the fake clock, which hangs the run.
      await tester.runAsync(
        () => db.actionDao.completeCurrentAction(_outcomeId),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.runAsync(
        () => db.actionDao.setCurrentAction(
          _outcomeId,
          'A different Action',
          now: DateTime.now().toUtc(),
        ),
      );
      await tester.tap(find.byKey(const Key('timeboxed_gate_stop')));
      await _settle(tester);

      // The warning was about the first Action: no sheet, nothing stopped.
      expect(find.text('Approach stopped'), findsNothing);
      final current = await tester.runAsync(() => _current(db));
      expect(current!.actionText, 'A different Action');
      expect(current.stoppedAtLimitAt, isNull);
      final history = await tester.runAsync(() => _history(db));
      expect(history!.any((t) => t.action.stoppedAtLimitAt != null), isFalse);
    }, sessionTasks: sessionTasks);
  });

  testWidgets('dismissing the sheet while the verdict is still being written '
      'keeps the verdict and lands once', (tester) async {
    final seeded = await tester.runAsync(() => _seed(db));
    final sessionTasks = <Todo>[seeded!.first, seeded[1]];

    final routes = _RouteLog();
    await _withApp(tester, db, () async {
      await _settle(tester);
      await _rightHo(tester);

      // Hold the database: a transaction that waits on [release] makes the
      // verdict's real write queue behind it, so it is still pending when
      // the sheet is dismissed.
      final release = Completer<void>();
      final held = Completer<void>();
      final holder = db.uncapturedTransaction(() async {
        held.complete();
        await release.future;
      });
      await tester.runAsync(() => held.future);

      await tester.tap(find.text('Defer'));
      // The chooser slides in; let it finish before its row is tapped, or the
      // tap lands below the screen.
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
      await tester.tap(find.byKey(const Key('defer_chooser_someday')));
      // The chooser pops and the verdict's write starts behind the held
      // transaction; let both settle before the sheet is dismissed.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
      // Dismiss while the write is pending: tap the barrier above the sheet.
      await tester.tapAt(const Offset(400, 20));
      await tester.pump(const Duration(milliseconds: 150));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }

      // The sheet is gone while the write is still held: nothing has landed.
      expect(find.text('Approach stopped'), findsNothing);
      expect(find.text('Focus list'), findsNothing);
      expect(routes.pushed.where((r) => r == '/focus'), isEmpty);

      release.complete();
      await tester.runAsync(() => holder);
      await _settle(tester);

      // The verdict persisted, and the Action stopped with it.
      final history = await tester.runAsync(() => _history(db));
      expect(history!.single.action.stoppedAtLimitAt, isNotNull);
      final row = await tester.runAsync(() => db.todoDao.getTodo(_outcomeId));
      expect(row!.intent, 'maybe');

      // The landing happened: one navigation to Focus, one message.
      expect(routes.pushed.where((r) => r == '/focus'), hasLength(1));
      expect(find.text('Focus list'), findsOneWidget);
      expect(find.text('Stopped there. Next up: Pay the invoice'),
          findsOneWidget);

      // Nothing lands a second time: let every queued message run its course.
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 5));
      }
      expect(routes.pushed.where((r) => r == '/focus'), hasLength(1));
      expect(find.text('Stopped there. Next up: Pay the invoice'),
          findsNothing);
    }, sessionTasks: sessionTasks, observer: routes);
  });
}
