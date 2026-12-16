/// Journey: a day with an empty Plan still asks "Did you work on anything else
/// today?", and the time the user states on an Outcome is written when the
/// session closes (#1349).
///
/// Real Now screen and real ritual screen over a real in-memory store; only
/// the database and the notification service are overridden.
///
/// Per docs/TESTING.md the store is staged in `setUp` and read inside a test
/// body only through `tester.runAsync`.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';
import 'package:jeeves/services/notification_service.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _question = 'Did you work on anything else today?';

/// Stages an Outcome with a current Action, so a stint has something to ride.
Future<void> _insertOutcome(GtdDatabase db, String id, String title) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await seedCurrentAction(db,
      outcomeId: id, text: 'work on $title', userId: _userId);
}

Widget _app(GtdDatabase db) {
  final router = GoRouter(
    initialLocation: '/focus',
    routes: [
      GoRoute(path: '/focus', builder: (_, _) => const FocusScreen()),
      GoRoute(
        path: '/focus-session-planning',
        builder: (_, _) => const Scaffold(body: Text('planning')),
      ),
      GoRoute(
        path: '/shutdown',
        builder: (_, state) => ShutdownRitualScreen(
          allDone: state.uri.queryParameters['allDone'] == '1',
        ),
      ),
      GoRoute(
        path: '/inbox',
        builder: (_, _) => const Scaffold(body: Text('inbox-route')),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      nowTimelineExtrasProvider.overrideWithValue(const NowTimelineExtras()),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late String sessionId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    await _insertOutcome(db, 'X', 'Fix the bike');
    // A session with an empty Plan: nothing to resolve, nothing to dispose of.
    sessionId = await db.focusSessionDao
        .openSession(userId: _userId, taskIds: []);
  });
  tearDown(() async => db.close());

  /// Ends the session from Now, which opens the all-done ritual.
  Future<void> endSession(WidgetTester tester) async {
    await tester.pumpWidget(_app(db));
    await settleWithRealAsync(tester);
    await tester.ensureVisible(find.text('End Session'));
    await tester.tap(find.text('End Session'));
    await settleWithRealAsync(tester, rounds: 2);
  }

  /// Picks [outcomeId] in the picker and logs [minutes] on it.
  Future<void> logTime(
    WidgetTester tester,
    String outcomeId,
    String minutes,
  ) async {
    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settleWithRealAsync(tester);
    await tester.enterText(
        find.byKey(const Key('outcome_picker_search')), outcomeId);
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(Key('outcome_match_$outcomeId')));
    await settleWithRealAsync(tester);
    await tester.enterText(find.byKey(const Key('logged_time_field')), minutes);
    await tester.pump();
    final button = find.byKey(const Key('logged_time_sheet_log_time'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await settleWithRealAsync(tester);
  }

  /// The stints on the Outcomes, read through the store.
  Future<List<TimeLog>> logs(WidgetTester tester) async {
    final rows = await tester.runAsync(() => db.select(db.timeLogs).get());
    return rows ?? [];
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  testWidgets('an empty-Plan day asks the question, and "no" closes the '
      'session without writing a stint', (tester) async {
    await endSession(tester);

    expect(find.text(_question), findsOneWidget);
    expect(find.text('Review Your Day'), findsNothing);
    expect(find.text('Resolve Unfinished'), findsNothing);

    await tester.tap(find.byKey(const Key('anything_else_step_no')));
    await settleWithRealAsync(tester, rounds: 2);

    expect(find.text('inbox-route'), findsOneWidget);
    expect(
        await tester.runAsync(() => db.focusSessionDao.getActiveSession()),
        isNull);
    expect(await logs(tester), isEmpty);

    await unmount(tester);
  });

  testWidgets('a stint stated on an Outcome is written when the session '
      'closes', (tester) async {
    await endSession(tester);

    await logTime(tester, 'X', '20');
    expect(find.text(_question), findsOneWidget,
        reason: 'the question stays up, so more can be added');
    expect(find.text('20m'), findsOneWidget);
    // Nothing is written before the session closes.
    expect(await logs(tester), isEmpty);

    await tester.tap(find.byKey(const Key('anything_else_step_no')));
    await settleWithRealAsync(tester, rounds: 2);

    expect(find.text('inbox-route'), findsOneWidget);
    expect(
        await tester.runAsync(() => db.focusSessionDao.getActiveSession()),
        isNull);

    final rows = await logs(tester);
    expect(rows, hasLength(1));
    final log = rows.single;
    expect(log.endedAt, isNotNull, reason: 'the stint is written closed');
    expect(log.focusSessionId, sessionId,
        reason: 'the stint belongs to the session that was running');
    expect(log.taskId, 'X');
    expect(
      DateTime.parse(log.endedAt!)
          .difference(DateTime.parse(log.startedAt))
          .inMinutes,
      20,
      reason: 'the stint is exactly as long as the user typed',
    );

    // The stint rides X's current Action.
    final actionRows = await tester.runAsync(() => db.customSelect(
          'SELECT id FROM actions WHERE outcome_id = ?',
          variables: [Variable<String>('X')],
        ).get());
    expect(log.actionId, actionRows!.single.read<String>('id'));

    // X keeps a 'leave' Disposition and never joins the Plan.
    final dispositions = await tester.runAsync(
        () => db.select(db.focusSessionDispositions).get());
    expect(dispositions!.map((d) => d.disposition), ['leave']);
    expect(dispositions.single.taskId, 'X');
    final planRows = await tester.runAsync(() => db.customSelect(
          'SELECT task_id FROM focus_session_tasks WHERE focus_session_id = ?',
          variables: [Variable<String>(sessionId)],
        ).get());
    expect(planRows, isEmpty,
        reason: 'the Plan never grows from an off-Plan stint');

    await unmount(tester);
  });
}
