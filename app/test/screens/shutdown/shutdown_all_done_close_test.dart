/// Widget tests for the all-done ritual's close (issue #1349).
///
/// The all-done ritual has no Close Day screen: the close runs when the user
/// answers the question, and its report — the minutes that were not written,
/// the refusals — has to reach the screen that asked the question, and stay
/// there until the user acts on it. A SnackBar would go on a timer, and the
/// control that answers a refusal cannot go with it.
///
/// The entries cannot be edited while the close is saving: the close reads
/// them and writes them in one transaction, so an entry added or taken back
/// under it would be written, or dropped, without the user knowing.
library;

import 'dart:async';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/screens/shutdown/shutdown_copy.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';
import 'package:jeeves/services/notification_service.dart';

import '../../helpers/settle.dart';
import '../../test_helpers.dart';

const _userId = 'local';

/// Holds the close at its read of the Review surface until [release].
///
/// The close reads the surface before it writes anything, so a test that
/// wants to look at the screen while the close is still saving needs the
/// close to be provably pending: this holds that read until the test lets it
/// go. The gate is armed just before the answer, so the read it catches is
/// the close's own.
class _HoldSurfaceRead extends QueryInterceptor {
  /// Completes when the close reaches the read it was gated at.
  final reached = Completer<void>();

  final _gate = Completer<void>();
  bool _armed = false;

  /// Arms the gate: the Review surface waits for [release].
  void arm() => _armed = true;

  /// Lets the held read go on. Safe to call twice: the test lets the close
  /// go in its body and again on the way out, whichever it reaches first.
  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (_armed && statement.contains('surface_order')) {
      if (!reached.isCompleted) reached.complete();
      await _gate.future;
    }
    return super.runSelect(executor, statement, args);
  }
}

/// Seeds an Outcome, with the name the user knows it by.
Future<void> _insertOutcome(
  GtdDatabase db,
  String id, {
  String intent = 'next',
  String title = '',
}) async {
  final now = DateTime.now();
  await db
      .into(db.todos)
      .insert(
        TodosCompanion(
          id: Value(id),
          title: Value(title),
          intent: Value(intent),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
}

/// Gives the Outcome a current Action, so a stint has somewhere to go.
Future<void> _seedNextMove(GtdDatabase db, String id) async {
  await db
      .into(db.actions)
      .insert(
        ActionsCompanion(
          id: Value('cur-$id'),
          outcomeId: Value(id),
          userId: const Value(_userId),
          actionText: const Value('the next move'),
          role: const Value('current'),
          createdAt: Value(DateTime.now()),
        ),
      );
}

(Widget, ProviderContainer) _app(GtdDatabase db) {
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
    ],
  );
  final router = GoRouter(
    initialLocation: '/shutdown',
    routes: [
      GoRoute(
        path: '/focus',
        builder: (_, _) => const Scaffold(body: Text('execution home')),
      ),
      GoRoute(
        path: '/inbox',
        builder: (_, _) => const Scaffold(body: Text('inbox')),
      ),
      GoRoute(
        path: '/shutdown',
        builder: (_, _) => const ShutdownRitualScreen(allDone: true),
      ),
    ],
  );
  final widget = UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(routerConfig: router),
  );
  return (widget, container);
}

Future<void> _settle(WidgetTester tester) => settleWithRealAsync(tester);

/// Takes the tree and the container down, inside the test body.
///
/// The shutdown rule re-reads the clock at the local midnight, so it arms a
/// timer; Flutter checks for pending timers before `tearDown` runs, so the
/// container has to go while the body is still running, and in the real-async
/// zone so Drift's cleanup timers can finish (docs/TESTING.md § Frontend).
Future<void> _dispose(WidgetTester tester, ProviderContainer container) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    container.dispose();
    await pumpEventQueue();
  });
}

/// Holds [minutes] on [id] for the open session.
Future<void> _hold(
  WidgetTester tester,
  ProviderContainer container,
  GtdDatabase db,
  String id,
  int minutes,
) async {
  final notifier = container.read(eveningShutdownProvider.notifier);
  await notifier.holdOffPlanTime((await db.todoDao.getTodo(id))!, minutes);
  await _settle(tester);
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Evening Shutdown — the all-done ritual', () {
    late GtdDatabase db;

    setUp(() => db = GtdDatabase(NativeDatabase.memory()));
    tearDown(() async => db.close());

    testWidgets('the minutes that were not written are named before the '
        'ritual lets go of the screen', (tester) async {
      // The Outcome was thrown away before the close, so the minutes the
      // user stated have nowhere to go.
      await _insertOutcome(db, 'X', intent: 'trash', title: 'Fix the bike');
      await _seedNextMove(db, 'X');
      await db.focusSessionDao.openSession(userId: _userId, taskIds: []);

      final (widget, container) = _app(db);
      try {
        await tester.pumpWidget(widget);
        await _settle(tester);
        await _hold(tester, container, db, 'X', 30);

        await tester.tap(find.byKey(const Key('anything_else_step_no')));
        await _settle(tester);

        expect(
          find.textContaining('Fix the bike'),
          findsOneWidget,
          reason: 'the Outcome whose time was not written is named',
        );
        expect(
          find.byKey(const Key('shutdown_all_done_report_action')),
          findsOneWidget,
          reason: 'the way on is offered with the line',
        );
        expect(
          find.text('inbox'),
          findsNothing,
          reason:
              'the ritual does not leave before it has said what it '
              'could not save',
        );

        await tester.tap(
          find.byKey(const Key('shutdown_all_done_report_action')),
        );
        await _settle(tester);

        expect(find.text('inbox'), findsOneWidget);
      } finally {
        await _dispose(tester, container);
      }
    });

    testWidgets('the entries cannot be edited while the close is saving', (
      tester,
    ) async {
      // The close's read of the Review surface is held, so the close is
      // provably still saving while the screen is looked at.
      await db.close();
      final hold = _HoldSurfaceRead();
      db = GtdDatabase(NativeDatabase.memory().interceptWith(hold));

      await _insertOutcome(db, 'X', title: 'Fix the bike');
      await _seedNextMove(db, 'X');
      await db.focusSessionDao.openSession(userId: _userId, taskIds: []);

      final (widget, container) = _app(db);
      try {
        await tester.pumpWidget(widget);
        await _settle(tester);
        await _hold(tester, container, db, 'X', 30);

        hold.arm();
        await tester.tap(find.byKey(const Key('anything_else_step_no')));
        // The close runs on the answer: it is waiting on the read it was
        // gated at, so the screen is showing the close still saving.
        await settleWithRealAsync(tester, rounds: 3);

        expect(
          hold.reached.isCompleted,
          isTrue,
          reason: 'the close is waiting on the read it was gated at',
        );

        // The close is saving: the entry cannot be taken back, and the
        // question cannot be answered again, under it.
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const Key('anything_else_remove_X')),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const Key('anything_else_step_log_time')),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const Key('anything_else_step_no')),
              )
              .onPressed,
          isNull,
        );

        hold.release();
        await _settle(tester);

        expect(
          find.text('inbox'),
          findsOneWidget,
          reason: 'the close landed and the day is closed',
        );
      } finally {
        // The gate is let go of even when the test failed on the way, so the
        // open transaction cannot hold the store shut.
        hold.release();
        await _dispose(tester, container);
      }
    });

    testWidgets('a refused close keeps the refusal on the screen, and the '
        'entries stay editable', (tester) async {
      // An Outcome with no Action and no name: there is nothing to put the
      // minutes on, and none can be minted for it.
      await _insertOutcome(db, 'X');
      await db.focusSessionDao.openSession(userId: _userId, taskIds: []);

      final (widget, container) = _app(db);
      try {
        await tester.pumpWidget(widget);
        await _settle(tester);
        await _hold(tester, container, db, 'X', 30);

        await tester.tap(find.byKey(const Key('anything_else_step_no')));
        await _settle(tester);

        expect(
          find.text(shutdownOffPlanTimeRefusedText),
          findsOneWidget,
          reason: 'the refusal says why the minutes were not written',
        );
        expect(
          find.text('Try again'),
          findsOneWidget,
          reason: 'the way on is offered with the refusal',
        );
        expect(
          await db.focusSessionDao.getActiveSession(),
          isNotNull,
          reason: 'the close rolled back: the session is still open',
        );
        expect(
          container
              .read(eveningShutdownProvider)
              .heldOffPlanTimes['X']!
              .minutes,
          30,
          reason: 'the minutes the user stated stay held',
        );
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const Key('anything_else_remove_X')),
              )
              .onPressed,
          isNotNull,
          reason: 'the entry can be taken back: the close has settled',
        );

        // The entry is taken back and the day closed again.
        await tester.tap(find.byKey(const Key('anything_else_remove_X')));
        await _settle(tester);
        await tester.tap(find.text('Try again'));
        await _settle(tester);

        expect(
          find.text('inbox'),
          findsOneWidget,
          reason: 'the day closes once there is nothing left to write',
        );
        expect(await db.focusSessionDao.getActiveSession(), isNull);
      } finally {
        await _dispose(tester, container);
      }
    });

    testWidgets('a session closed elsewhere offers the way out', (
      tester,
    ) async {
      await _insertOutcome(db, 'X', title: 'Fix the bike');
      await _seedNextMove(db, 'X');
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [],
      );

      final (widget, container) = _app(db);
      try {
        await tester.pumpWidget(widget);
        await _settle(tester);
        await _hold(tester, container, db, 'X', 30);

        // The session closes on another device while the ritual is open.
        await db.focusSessionDao.closeSession(sessionId: sessionId);

        await tester.tap(find.byKey(const Key('anything_else_step_no')));
        await _settle(tester);

        expect(
          find.text(shutdownSessionAlreadyClosedText),
          findsOneWidget,
          reason: 'the user is told the session had already closed',
        );
        expect(
          find.text('Go to Now'),
          findsOneWidget,
          reason: 'the button offers the way out, not another close',
        );
        expect(
          await db.select(db.timeLogs).get(),
          isEmpty,
          reason: 'nothing was written into a session that was closed',
        );
        expect(
          container
              .read(eveningShutdownProvider)
              .heldOffPlanTimes['X']!
              .minutes,
          30,
          reason: 'the minutes the user stated stay held, not lost',
        );

        await tester.tap(find.text('Go to Now'));
        await _settle(tester);

        expect(
          find.text('execution home'),
          findsOneWidget,
          reason: 'the ceremony is left for Now',
        );
      } finally {
        await _dispose(tester, container);
      }
    });
  });
}
