/// Journey: Evening Shutdown's Roll Over says when the Outcome's time window
/// does not open on the day it rolls over to (GitHub #1099).
///
/// Real shutdown screen, real in-memory database, a fixed Monday clock. Rolling
/// over works exactly as before; only a line on the choice is new.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart';
import 'package:jeeves/providers/time_gate_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _notTomorrow = 'Its time window does not open tomorrow';
const _notBeforeShutdown = 'Its time window does not open before Evening Shutdown';
const _placeNotTomorrow = 'Its place does not open tomorrow';
const _placeNotBeforeShutdown =
    'Its place does not open before Evening Shutdown';

class _StubPlanningNotifier extends FocusSessionPlanningNotifier {
  @override
  FocusSessionPlanningState build() => const FocusSessionPlanningState();

  @override
  Future<void> loadInboxSnapshot() async {}
}

void main() {
  setUpAll(configureSqliteForTests);
  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  // 2026-11-23 is a Monday.
  final monday = DateTime(2026, 11, 23, 20);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    await db.into(db.todos).insert(
          TodosCompanion(
            id: const Value('passport'),
            title: const Value('Renew passport'),
            intent: const Value('next'),
            userId: const Value('local'),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
    await seedCurrentAction(
      db,
      outcomeId: 'passport',
      text: 'Call the passport office',
      userId: 'local',
    );
    await db.focusSessionDao.openSession(
      userId: 'local',
      taskIds: ['passport'],
    );
  });

  tearDown(() async {
    router.dispose();
    container.dispose();
    await db.close();
  });

  Future<void> giveWindow(WidgetTester tester, int weekday) async {
    await tester.runAsync(() async {
      final windowId = await db.timeWindowDao.createTimeWindow(
        name: 'Office hours',
        hours: {weekday: (startMinute: 16 * 60, endMinute: 20 * 60)},
        userId: 'local',
      );
      final action = await db.actionDao.getCurrentAction('passport');
      await db.actionDao.setTimeWindow(action!.id, windowId);
    });
  }

  Future<void> giveTimeContext(WidgetTester tester, int weekday) async {
    await tester.runAsync(() async {
      final action = await db.actionDao.getCurrentAction('passport');
      await db.actionDao
          .setTimeContext(action!.id, TimeContext.create(days: {weekday})!);
    });
  }

  /// Monday to Friday, 11:00 to 20:00, with no zone.
  final storeHours = TimeWindowHours.create({
    for (var day = 1; day <= 5; day++)
      day: (startMinute: 11 * 60, endMinute: 20 * 60),
  })!;

  /// Puts the Outcome's current Action at a named Place with [storeHours].
  Future<void> givePlace(WidgetTester tester) async {
    await tester.runAsync(() async {
      final placeId = await db.placeDao.createNamedPlace(
        name: 'Hardware store',
        latitudeDegrees: 52.37,
        longitudeDegrees: 4.89,
        radiusMeters: 150,
        userId: 'local',
      );
      await db.placeDao.setPlaceHours(placeId: placeId!, hours: storeHours);
      final action = await db.actionDao.getCurrentAction('passport');
      await db.actionDao.setNamedPlace(action!.id, placeId);
    });
  }

  Future<void> pumpApp(WidgetTester tester, String initialLocation,
      {DateTime? clock}) async {
    container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => clock ?? monday),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      focusSessionPlanningProvider.overrideWith(() => _StubPlanningNotifier()),
      focusSessionPlanningIntroCountsProvider
          .overrideWith((ref) async => (inboxCount: 0, reviewCount: 0)),
    ]);
    router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        GoRoute(
          path: '/focus-session-planning',
          builder: (_, _) => const FocusSessionPlanningScreen(),
        ),
        GoRoute(
          path: '/shutdown',
          builder: (_, _) => const ShutdownRitualScreen(),
        ),
        GoRoute(
          path: '/focus',
          builder: (_, _) => const Scaffold(body: Text('Now')),
        ),
      ],
    );
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.tap(find.text(text));
    await settleWithRealAsync(tester);
  }

  Future<void> tapNextStep(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('shutdown_next_step')));
    await settleWithRealAsync(tester);
  }

  /// Answers "No" on the "Did you work on anything else today?" question.
  /// Nothing else was worked on, so the ritual goes on to Close Day.
  ///
  /// The frames are pumped with the clock moving instead of settling the
  /// tree: a shutdown launched by Daily Planning lands on the planning
  /// wizard, which never settles under fake-async.
  Future<void> answerNoOnTheQuestion(WidgetTester tester) async {
    final no = find.byKey(const Key('anything_else_step_no'));
    expect(no, findsOneWidget,
        reason: 'the question stands between Resolve Unfinished and Close Day');
    await tester.ensureVisible(no);
    await tester.tap(no);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tapCloseDay(WidgetTester tester) async {
    await answerNoOnTheQuestion(tester);
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pump();
    await tester.tap(find.text('Close Day'));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();
    }
  }

  Future<void> expectRolledOver(WidgetTester tester) async {
    final rolledOver = await tester.runAsync(
      () => db.focusSessionDao.getLastClosedSessionRolloverTaskIds(),
    );
    expect(rolledOver, ['passport']);
  }

  Future<void> rollOverAndClose(WidgetTester tester) async {
    await tapText(tester, 'Roll Over to Tomorrow');
    await tapCloseDay(tester);
    await expectRolledOver(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    // Daily Planning's timers live as long as the container does.
    container
      ..invalidate(timeGateProvider)
      ..invalidate(timeWindowBoundaryTickProvider)
      ..invalidate(timeContextBoundaryTickProvider);
  }

  /// An Action completed inside the session and a re-clarification stamp
  /// after it: the two facts that make the Outcome **Settled**.
  Future<void> settleOutcome() async {
    final session = await db.focusSessionDao.getActiveSession();
    final doneAt = DateTime.utc(2026, 11, 22, 10);
    await db.into(db.actions).insert(ActionsCompanion(
          id: const Value('act-done'),
          outcomeId: const Value('passport'),
          userId: const Value('local'),
          actionText: const Value('Ask for the forms'),
          role: const Value('done'),
          doneAt: Value(doneAt),
          createdAt: Value(doneAt.subtract(const Duration(hours: 1))),
        ));
    await db.into(db.timeLogs).insert(TimeLogsCompanion(
          id: const Value('tl-act-done'),
          userId: const Value('local'),
          taskId: const Value('passport'),
          actionId: const Value('act-done'),
          startedAt: Value(
              doneAt.subtract(const Duration(minutes: 25)).toIso8601String()),
          endedAt: Value(doneAt.toIso8601String()),
          focusSessionId: Value(session!.id),
        ));
    await (db.update(db.todos)..where((t) => t.id.equals('passport')))
        .write(TodosCompanion(
          lastClarifiedAt: Value(doneAt.add(const Duration(seconds: 5))),
        ));
  }

  /// Stages the Outcome as **Settled**: an Action completed inside the
  /// session, a re-clarification stamp after it, and a current Action
  /// carrying a one-time Time context on [weekday].
  Future<void> settleWithTimeContext(WidgetTester tester, int weekday) async {
    await tester.runAsync(() async {
      await settleOutcome();
      final action = await db.actionDao.getCurrentAction('passport');
      await db.actionDao
          .setTimeContext(action!.id, TimeContext.create(days: {weekday})!);
    });
  }

  /// The same, but the current Action carries a named window open on
  /// [weekday] — the shape a promoted planned Action already has.
  Future<void> settleWithWindow(WidgetTester tester, int weekday) async {
    await tester.runAsync(() async {
      await settleOutcome();
      final windowId = await db.timeWindowDao.createTimeWindow(
        name: 'Office hours',
        hours: {weekday: (startMinute: 16 * 60, endMinute: 20 * 60)},
        userId: 'local',
      );
      final action = await db.actionDao.getCurrentAction('passport');
      await db.actionDao.setTimeWindow(action!.id, windowId);
    });
  }

  /// The Dispositions the ritual committed, read the way the app reads them.
  Future<List<String>?> rolloverIds(WidgetTester tester) async =>
      await tester.runAsync(
        () => db.focusSessionDao.getLastClosedSessionRolloverTaskIds(),
      );

  testWidgets('a window only on Wednesday: Roll Over says so and still rolls over',
      (tester) async {
    await giveWindow(tester, DateTime.wednesday);
    await pumpApp(tester, '/shutdown');
    await tapNextStep(tester);

    expect(find.text('Roll Over to Tomorrow'), findsOneWidget);
    expect(find.text(_notTomorrow), findsOneWidget);
    await rollOverAndClose(tester);
    await unmount(tester);
  });

  testWidgets('a window that opens tomorrow shows Roll Over as before',
      (tester) async {
    await giveWindow(tester, DateTime.tuesday);
    await pumpApp(tester, '/shutdown');
    await tapNextStep(tester);

    expect(find.text("Add to tomorrow's plan"), findsOneWidget);
    expect(find.text(_notTomorrow), findsNothing);
    await rollOverAndClose(tester);
    await unmount(tester);
  });

  testWidgets('an Outcome with no time shows Roll Over as before',
      (tester) async {
    await pumpApp(tester, '/shutdown');
    await tapNextStep(tester);

    expect(find.text(_notTomorrow), findsNothing);
    await rollOverAndClose(tester);
    await unmount(tester);
  });

  testWidgets('a Time context only on Wednesday says so too', (tester) async {
    await giveTimeContext(tester, DateTime.wednesday);
    await pumpApp(tester, '/shutdown');
    await tapNextStep(tester);

    expect(find.text(_notTomorrow), findsOneWidget);
    await rollOverAndClose(tester);
    await unmount(tester);
  });

  testWidgets(
      'launched by Daily Planning, the note speaks of the shutdown, not tomorrow',
      (tester) async {
    await giveWindow(tester, DateTime.wednesday);
    await pumpApp(tester, '/focus-session-planning',
        clock: DateTime(2026, 11, 23, 9));
    await tapText(tester, 'Begin Evening Shutdown');
    await tapNextStep(tester);

    expect(find.text('Roll Over'), findsOneWidget);
    expect(find.text(_notBeforeShutdown), findsOneWidget);
    expect(find.text(_notTomorrow), findsNothing);
    await unmount(tester);
  });
  testWidgets(
      'launched by Daily Planning: work whose time does not open today is '
      'named in the summary and left out of the next plan', (tester) async {
    await settleWithTimeContext(tester, DateTime.thursday);
    await pumpApp(tester, '/focus-session-planning',
        clock: DateTime(2026, 11, 23, 9));
    await tapText(tester, 'Begin Evening Shutdown');

    // The summary says which work is left out until its time opens, so the
    // Disposition it mints is not a surprise.
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'),
        findsOneWidget);
    expect(find.textContaining('MORE WORK LATER'), findsNothing);

    // Launched by Daily Planning there is no Close Day button: the ritual
    // commits on the Resolve step and lands back in planning. So the summary
    // is where this change has to be visible — the user is told which work
    // is left out before the Disposition that leaves it out is minted.
    expect(find.text('These stay on Next and are left out of your next plan.'),
        findsOneWidget);

    // Walk on to the end of the ritual: there is nothing left to resolve (the
    // Outcome is Settled), so the wizard goes to the "anything else"
    // question — and answering it advances to Close Day, which commits by
    // itself on this path, without a button.
    await tapNextStep(tester);
    await settleWithRealAsync(tester);
    await answerNoOnTheQuestion(tester);
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();
    }

    // The session is closed, and the work is not carried over.
    expect(await tester.runAsync(() => db.focusSessionDao.getActiveSession()),
        isNull,
        reason: 'the ritual committed');
    expect(await rolloverIds(tester), isNot(contains('passport')),
        reason: 'its time does not open on the day the next plan is for');
    await unmount(tester);
  });

  testWidgets('an ordinary shutdown names the work that is left out until '
      'its time opens, and leaves it out of the next plan', (tester) async {
    await settleWithTimeContext(tester, DateTime.thursday);
    await pumpApp(tester, '/shutdown');

    // The summary splits the work: what carries over, and what does not.
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsOneWidget);
    expect(find.textContaining('MORE WORK LATER'), findsNothing);
    expect(find.text('These stay on Next and are left out of your next plan.'),
        findsOneWidget);

    // Walk on to the end: the Outcome is Settled, so there is nothing left to
    // resolve and the wizard goes straight to Close Day.
    await tapNextStep(tester);
    await settleWithRealAsync(tester);
    await tapCloseDay(tester);

    expect(await tester.runAsync(() => db.focusSessionDao.getActiveSession()),
        isNull,
        reason: 'the ritual committed');
    expect(await rolloverIds(tester), isNot(contains('passport')),
        reason: 'its time does not open on the day the next plan is for');
    await unmount(tester);
  });

  testWidgets('an ordinary shutdown says which work carries over, and carries '
      'it over', (tester) async {
    await settleWithWindow(tester, DateTime.tuesday);
    await pumpApp(tester, '/shutdown');

    // Tuesday is the next plan's day, so the work carries over.
    expect(find.textContaining('MORE WORK LATER'), findsOneWidget);
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsNothing);
    expect(find.text('These carry over to your next session.'), findsOneWidget);

    await tapNextStep(tester);
    await settleWithRealAsync(tester);
    await tapCloseDay(tester);

    expect(await tester.runAsync(() => db.focusSessionDao.getActiveSession()),
        isNull,
        reason: 'the ritual committed');
    expect(await rolloverIds(tester), contains('passport'));
    await unmount(tester);
  });

  // 2026-11-28 is a Saturday, 2026-11-29 a Sunday: the store is shut on both.

  testWidgets('a Place shut tomorrow: Roll Over says so and still rolls over',
      (tester) async {
    await givePlace(tester);
    await pumpApp(tester, '/shutdown', clock: DateTime(2026, 11, 28, 20));
    await tapNextStep(tester);

    expect(find.text(_placeNotTomorrow), findsOneWidget);
    expect(find.text(_notTomorrow), findsNothing);
    await rollOverAndClose(tester);
    await unmount(tester);
  });

  testWidgets("an Action's own time wins over its Place's hours",
      (tester) async {
    await givePlace(tester);
    await giveWindow(tester, DateTime.wednesday);
    await pumpApp(tester, '/shutdown', clock: DateTime(2026, 11, 28, 20));
    await tapNextStep(tester);

    expect(find.text(_notTomorrow), findsOneWidget);
    expect(find.text(_placeNotTomorrow), findsNothing);
    await rollOverAndClose(tester);
    await unmount(tester);
  });

  testWidgets('a Place that opens tomorrow shows Roll Over as before',
      (tester) async {
    await givePlace(tester);
    await pumpApp(tester, '/shutdown', clock: DateTime(2026, 11, 29, 20));
    await tapNextStep(tester);

    expect(find.text(_placeNotTomorrow), findsNothing);
    expect(find.text(_notTomorrow), findsNothing);
    await rollOverAndClose(tester);
    await unmount(tester);
  });

  testWidgets('an ordinary shutdown names the work whose Place is shut, and '
      'leaves it out of the next plan', (tester) async {
    await tester.runAsync(settleOutcome);
    await givePlace(tester);
    await pumpApp(tester, '/shutdown', clock: DateTime(2026, 11, 28, 20));

    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsOneWidget);
    expect(find.textContaining('MORE WORK LATER'), findsNothing);
    expect(find.text('These stay on Next and are left out of your next plan.'),
        findsOneWidget);

    await tapNextStep(tester);
    await settleWithRealAsync(tester);
    await tapCloseDay(tester);

    expect(await tester.runAsync(() => db.focusSessionDao.getActiveSession()),
        isNull,
        reason: 'the ritual committed');
    expect(await rolloverIds(tester), isNot(contains('passport')),
        reason: 'its Place does not open on the day the next plan is for');
    await unmount(tester);
  });

  testWidgets(
      'launched by Daily Planning, the note speaks of the Place and of the '
      'shutdown', (tester) async {
    await givePlace(tester);
    await pumpApp(tester, '/focus-session-planning',
        clock: DateTime(2026, 11, 29, 9));
    await tapText(tester, 'Begin Evening Shutdown');
    await tapNextStep(tester);

    expect(find.text('Roll Over'), findsOneWidget);
    expect(find.text(_placeNotBeforeShutdown), findsOneWidget);
    expect(find.text(_notBeforeShutdown), findsNothing);
    await unmount(tester);
  });
}
