/// Journey: a daily Habit sits out a Vacation without losing its streak, can
/// still be checked in while away, and comes back with its reminders.
///
/// The real Habits screen and Check-in calendar run over a real database and
/// real synced preferences. Only the OS notification plugin and the clock are
/// substituted.
@TestOn('!browser')
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:jeeves/database/daos/habit_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/habit_progress_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/vacation_provider.dart';
import 'package:jeeves/screens/habits/habit_calendar_screen.dart';
import 'package:jeeves/screens/habits/habits_screen.dart';
import 'package:jeeves/services/habit_notifications.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

const _userId = 'local';

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(() {
    configureSqliteForTests();
    TestWidgetsFlutterBinding.ensureInitialized();
    tz_data.initializeTimeZones();
  });

  late GtdDatabase db;
  late FakeHabitNotifications os;
  late ProviderContainer container;
  late GoRouter router;
  late String habitId;
  late String pausedHabitId;
  late DateTime now;
  var containerDisposed = false;

  Future<String> createHabit(String title, {String? clockTime}) async {
    final id = await db.habitDao.createHabit(
      userId: _userId,
      title: title,
      today: '2026-11-10',
      now: DateTime.utc(2026, 11, 10, 8),
      firstCommitment: defaultNewHabitCommitment,
    );
    if (clockTime != null) {
      await db.habitDao.setAnchor(
        habitId: id,
        userId: _userId,
        today: '2026-11-10',
        now: DateTime.utc(2026, 11, 10, 8),
        kind: HabitAnchorKind.clockTime,
        clockTime: clockTime,
      );
    }
    return id;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // The phone's system zone and the planner's zone are one zone: the host's.
    // The test reads wall-clock times, so it holds in every zone.
    tz.setLocalLocation(hostTimeZoneLocation());
    db = GtdDatabase(NativeDatabase.memory());
    os = FakeHabitNotifications()..deviceZone = tz.local.name;
    // Friday 20 November 2026, 08:00 local.
    now = tz.TZDateTime(tz.local, 2026, 11, 20, 8);

    habitId = await createHabit('Stretch', clockTime: '07:00');
    for (var day = 16; day <= 20; day++) {
      await db.habitDao.addCheckIn(
        habitId: habitId,
        userId: _userId,
        countsForDay: '2026-11-$day',
        now: tz.TZDateTime(tz.local, 2026, 11, day, 7),
      );
    }
    pausedHabitId = await createHabit('Read');
    await db.habitDao.pause(
      habitId: pausedHabitId,
      userId: _userId,
      today: '2026-11-20',
      now: DateTime.utc(2026, 11, 20, 8),
    );

    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider.overrideWithValue(os),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    containerDisposed = false;
    await container.read(syncedPreferencesProvider.future);
    container.listen(habitNotificationReconcilerProvider, (_, _) {});
  });

  tearDown(() async {
    if (!containerDisposed) container.dispose();
    await db.close();
  });

  Future<void> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    router = GoRouter(
      initialLocation: '/habits',
      routes: [
        GoRoute(path: '/habits', builder: (_, _) => const HabitsScreen()),
        GoRoute(
          path: '/habits/:id/calendar',
          builder: (_, state) =>
              HabitCalendarScreen(habitId: state.pathParameters['id']!),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _settle(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    container.dispose();
    containerDisposed = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
  }

  Future<void> settleNotifications(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 2; i++) {
        await pumpEventQueue();
        await container.read(habitNotificationReconcilerProvider)?.settled();
      }
    });
  }

  Future<void> setVacation(WidgetTester tester) async {
    await tester.runAsync(
      () => container
          .read(vacationActionsProvider)
          .setVacation(DateTime.utc(2026, 11, 21), DateTime.utc(2026, 11, 24)),
    );
    await _settle(tester);
    await settleNotifications(tester);
  }

  Future<void> moveClock(WidgetTester tester, DateTime value) async {
    // Rebuild the clock-dependent providers in the real zone: the Habit
    // reconciler they rebuild owns a live Drift subscription, which cannot
    // deliver under the widget test's fake clock.
    await tester.runAsync(() async {
      now = value;
      container.invalidate(clockProvider);
      container.invalidate(habitTodayProvider);
      container.invalidate(vacationSilencesProvider);
      await pumpEventQueue();
      for (var i = 0; i < 2; i++) {
        await pumpEventQueue();
        await container.read(habitNotificationReconcilerProvider)?.settled();
      }
    });
    await _settle(tester);
  }

  Finder inRow(String id, String text) => find.descendant(
    of: find.byKey(Key('habit_row_$id')),
    matching: find.textContaining(text),
  );

  Future<void> tapMark(WidgetTester tester, String id) async {
    await tester.tap(find.byKey(Key('habit_mark_$id')));
    await _settle(tester);
    await settleNotifications(tester);
  }

  int currentStreak() =>
      container.read(habitProgressProvider(habitId))!.currentStreak;

  DateTime fireAtFor(String day) {
    final payload = os.pending.values
        .map(parseHabitNotificationPayload)
        .singleWhere((payload) => payload!.day == day);
    return tz.TZDateTime.from(
      DateTime.fromMillisecondsSinceEpoch(payload!.atMillis),
      tz.local,
    );
  }

  testWidgets('a daily Habit keeps its streak across a Vacation and returns', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await openApp(tester);
    try {
      expect(currentStreak(), 5);
      await setVacation(tester);

      expect(os.days, isNot(contains('2026-11-21')));
      expect(os.days, isNot(contains('2026-11-22')));
      expect(os.days, isNot(contains('2026-11-23')));
      expect(os.days, isNot(contains('2026-11-24')));

      await moveClock(tester, tz.TZDateTime(tz.local, 2026, 11, 22, 9));
      expect(inRow(habitId, 'On Vacation'), findsOneWidget);
      expect(currentStreak(), 5);

      await tapMark(tester, habitId);
      expect(currentStreak(), 6);
      expect(
        await tester.runAsync(
          () => db.habitDao.checkInsFor(habitId, '2026-11-22', '2026-11-22'),
        ),
        hasLength(1),
      );

      // The first day back, before its 07:00 reminder: the Vacation silence
      // has not ended, so that reminder waits until Daily Planning at 08:00.
      await moveClock(tester, tz.TZDateTime(tz.local, 2026, 11, 25, 7, 30));
      expect(inRow(habitId, 'Not yet'), findsOneWidget);
      expect(currentStreak(), 6);
      expect(os.days, contains('2026-11-25'));
      expect(fireAtFor('2026-11-25').hour, 8);
      expect(fireAtFor('2026-11-25').minute, 0);

      router.go('/habits/$habitId/calendar');
      await _settle(tester);
      expect(find.bySemanticsLabel('21 November, on Vacation'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('^22 November, done')),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('23 November, on Vacation'), findsOneWidget);
      expect(find.bySemanticsLabel('24 November, on Vacation'), findsOneWidget);

      router.go('/habits');
      await _settle(tester);
      await tapMark(tester, habitId);
      expect(currentStreak(), 7);

      expect(
        await tester.runAsync(() => db.habitDao.stateOn(habitId, '2026-11-25')),
        HabitState.active,
      );
      expect(
        await tester.runAsync(
          () => db.habitDao.stateOn(pausedHabitId, '2026-11-25'),
        ),
        HabitState.paused,
      );
    } finally {
      await closeApp(tester);
      semantics.dispose();
    }
  });

  testWidgets('ending a Vacation early makes the Habit due again that day', (
    tester,
  ) async {
    await tester.runAsync(
      () => db.habitDao.setAnchor(
        habitId: habitId,
        userId: _userId,
        today: '2026-11-20',
        now: DateTime.utc(2026, 11, 20, 8),
        kind: HabitAnchorKind.clockTime,
        clockTime: '09:00',
      ),
    );
    await openApp(tester);
    try {
      await setVacation(tester);
      await moveClock(tester, tz.TZDateTime(tz.local, 2026, 11, 22, 8, 30));

      final vacation = container.read(vacationsProvider)!.single;
      await tester.runAsync(
        () => container.read(vacationActionsProvider).cancelOrEnd(vacation),
      );
      await _settle(tester);
      await settleNotifications(tester);

      expect(vacation.endedEarlyAt, isNull);
      expect(container.read(vacationsProvider)!.single.endedEarlyAt, isNotNull);
      expect(container.read(habitsForTodayProvider), contains(habitId));
      expect(inRow(habitId, 'Not yet'), findsOneWidget);
      expect(os.days, contains('2026-11-22'));
      expect(fireAtFor('2026-11-22').hour, 9);
      expect(fireAtFor('2026-11-22').minute, 0);
    } finally {
      await closeApp(tester);
    }
  });
}
