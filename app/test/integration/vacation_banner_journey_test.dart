/// Journey for the Nudge Banner during a Vacation: a due Ritual's Banner shows
/// before the Vacation, nothing shows while it runs, and the Banner is back
/// when it ends — with only the clock moving. Inbox too full goes quiet too; a
/// live Focus keeps its Banner; ending the Vacation early brings a due Banner
/// back at once.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show FlutterLocalNotificationsPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/vacation_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/active_focus_harness.dart';
import '../helpers/periodic_review_test_helpers.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _outcomeId = 'outcome-report';

/// Drains real database work a frame at a time: the Banner pulses forever, so
/// `pumpAndSettle` never settles.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer c;
  late DateTime startedAt;
  var containerDisposed = false;

  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    c.dispose();
  }

  /// The wall clock the app reads: the start instant plus whatever the test's
  /// fake clock has advanced, so only elapsed time moves a boundary.
  late DateTime fakeClockStart;
  DateTime appClock() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    return startedAt.add(binding.clock.now().difference(fakeClockStart));
  }

  final planningBanner = find.byKey(const Key('planning_banner_visible'));
  final reviewBanner = find.byKey(const Key('periodic_review_banner_visible'));
  final shutdownBanner = find.byKey(const Key('shutdown_banner_visible'));
  final tooFull = find.byKey(const Key('inbox_too_full_banner_visible'));
  final liveFocusBanner = find.byKey(const Key('live_focus_banner_visible'));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // Focus Mode refreshes a persistent notification through a static
    // singleton; a no-op platform makes that a no-op (see the harness).
    FlutterLocalNotificationsPlatform.instance = FakeNotificationsPlatform();
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(focusNotificationsChannel, (_) async => null);
    db = GtdDatabase(NativeDatabase.memory());
    // 09:00 of the real local day: after the 08:00 Daily Planning anchor and
    // before the 18:00 Evening Shutdown anchor.
    final today = DateTime.now();
    startedAt = DateTime(today.year, today.month, today.day, 9);
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => appClock()),
      notificationServiceProvider
          .overrideWithValue(StubPeriodicReviewNotificationService()),
    ]);
    containerDisposed = false;
    addTearDown(disposeContainer);
    await c.read(syncedPreferencesProvider.future);
    // Daily Planning and the Weekly Review are only due when the database
    // holds something to plan or review; the review falls due seven days
    // after the earliest item, so the item is a month old.
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('next-1'),
          title: const Value('Something to do'),
          userId: const Value(_userId),
          intent: const Value('next'),
          createdAt: Value(startedAt.subtract(const Duration(days: 30))),
          updatedAt: Value(startedAt.subtract(const Duration(days: 30))),
        ));
  });

  tearDown(() async {
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(focusNotificationsChannel, null);
    await db.close();
  });

  /// Mounts the app on [location] with the clock following the test's fake time.
  Future<void> pumpApp(WidgetTester tester, String location) async {
    fakeClockStart = tester.binding.clock.now();
    appRouter.go(location);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(routerConfig: appRouter),
    ));
    // The list streams the Rituals read take a few real frames to deliver
    // their first snapshot.
    await _flush(tester);
    await _flush(tester);
  }

  Future<void> tearDownApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      disposeContainer();
      await pumpEventQueue();
    });
  }

  /// Re-reads the silences after a write, inside the test's fake async zone, so
  /// the boundary timer the app arms for the next start or end advances with
  /// the test's clock rather than with real time.
  Future<void> rearm(WidgetTester tester) async {
    c.invalidate(vacationSilencesProvider);
    // Read it here, in the test's own zone, so the timer it arms is a fake
    // one; a timer armed while `runAsync` drains the database would wait on
    // real time and never fire.
    c.read(vacationSilencesProvider);
    await _flush(tester);
  }

  /// Moves the test's fake clock forward to [target], a frame at a time, so
  /// every boundary timer the app armed along the way fires.
  Future<void> advanceTo(WidgetTester tester, DateTime target) async {
    // Bounded, so a clock that does not advance fails the test instead of
    // hanging the run.
    for (var step = 0; step < 200 && appClock().isBefore(target); step++) {
      final remaining = target.difference(appClock());
      await tester.pump(remaining < const Duration(hours: 6)
          ? remaining
          : const Duration(hours: 6));
      await _flush(tester);
    }
  }

  /// The local instant [days] after the test's first day, at [hour]:[minute].
  DateTime at(int days, int hour, [int minute = 0]) => DateTime(
      startedAt.year, startedAt.month, startedAt.day + days, hour, minute);

  /// The UTC calendar day [days] after the day the test starts on.
  DateTime day(int days) =>
      DateTime.utc(startedAt.year, startedAt.month, startedAt.day + days);

  Future<void> setVacation(DateTime firstDay, DateTime lastDay) async {
    await c.read(vacationActionsProvider).setVacation(firstDay, lastDay);
  }

  Future<void> setPref(String key, Object value) async {
    await c.read(syncedPreferencesProvider.notifier).set(key, value);
  }

  /// Leaves Daily Planning as the only Ritual whose Banner is enabled.
  Future<void> isolatePlanning() async {
    await setPref('periodic_review_banner_enabled', false);
    await setPref('shutdown_settings_banner_enabled', false);
  }

  Future<void> insertCaptures(int count) async {
    for (var i = 0; i < count; i++) {
      final createdAt = startedAt.subtract(Duration(days: 60 - i));
      await db.captureDao.insertCapture(CapturesCompanion(
        id: Value('c$i'),
        title: Value('Capture $i'),
        userId: const Value(_userId),
        createdAt: Value(createdAt),
        updatedAt: Value(createdAt),
      ));
    }
  }

  testWidgets(
      'Daily Planning is due: its Banner shows before the Vacation, not '
      'during it, and is back at the end', (tester) async {
    try {
      await tester.runAsync(isolatePlanning);
      await pumpApp(tester, '/inbox');
      expect(planningBanner, findsOneWidget, reason: 'planning is due at 09:00');

      await tester.runAsync(() => setVacation(day(0), day(2)));
      await rearm(tester);
      expect(planningBanner, findsNothing, reason: 'the Vacation is running');

      // One minute past the end: the silence excludes its end, and Daily
      // Planning is due again on the day back.
      await advanceTo(tester, at(3, 8, 1));
      expect(planningBanner, findsOneWidget, reason: 'only the clock moved');
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'a due Weekly Review is quiet during the Vacation and back after it',
      (tester) async {
    try {
      // Isolate the review: the other two Rituals' Banners are off.
      await tester.runAsync(() async {
        await setPref('focus_session_planning_settings_banner_enabled', false);
        await setPref('shutdown_settings_banner_enabled', false);
      });
      await pumpApp(tester, '/inbox');
      expect(reviewBanner, findsOneWidget,
          reason: 'the review has never been done');

      await tester.runAsync(() => setVacation(day(0), day(2)));
      await rearm(tester);
      expect(reviewBanner, findsNothing);

      await advanceTo(tester, at(3, 8, 1));
      expect(reviewBanner, findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'Evening Shutdown with a session left open: quiet during the Vacation, '
      'back after it, and the session is still open', (tester) async {
    try {
      await tester.runAsync(() async {
        await setPref('focus_session_planning_settings_banner_enabled', false);
        await setPref('periodic_review_banner_enabled', false);
        await db.focusSessionDao
            .openSession(userId: _userId, taskIds: const [], now: startedAt);
      });
      await pumpApp(tester, '/inbox');
      await advanceTo(tester, at(0, 19));
      expect(shutdownBanner, findsOneWidget,
          reason: 'shutdown is due at 18:00');

      await tester.runAsync(() => setVacation(day(0), day(2)));
      await rearm(tester);
      expect(shutdownBanner, findsNothing);

      await advanceTo(tester, at(3, 19));
      expect(shutdownBanner, findsOneWidget);

      final open = await tester.runAsync(() =>
          (db.select(db.focusSessions)..where((s) => s.endedAt.isNull())).get());
      expect(open, hasLength(1),
          reason: 'a Vacation never closes an open FocusSession');
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('51 Captures during a Vacation show no Banner', (tester) async {
    try {
      await tester.runAsync(() => insertCaptures(51));
      await pumpApp(tester, '/inbox');
      expect(tooFull, findsOneWidget, reason: 'Inbox too full holds the slot');

      await tester.runAsync(() => setVacation(day(0), day(2)));
      await rearm(tester);

      expect(tooFull, findsNothing);
      expect(planningBanner, findsNothing);
      expect(reviewBanner, findsNothing);
      expect(shutdownBanner, findsNothing);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('a live Focus during a Vacation still shows its Banner',
      (tester) async {
    try {
      await tester.runAsync(() async {
        final now = DateTime.now().toUtc();
        await db.todoDao.insertOutcome(
          id: _outcomeId,
          title: 'Write the report',
          userId: _userId,
          now: now,
        );
        await db.actionDao.setCurrentAction(_outcomeId, 'Draft it', now: now);
      });
      await tester.runAsync(
          () => c.read(focusModeProvider.notifier).startFocus(_outcomeId));
      await pumpApp(tester, '/next');
      expect(liveFocusBanner, findsOneWidget);

      await tester.runAsync(() => setVacation(day(0), day(2)));
      await rearm(tester);

      expect(liveFocusBanner, findsOneWidget,
          reason: 'the Banner is the only way back to a Focus the user started');
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('ending the Vacation early brings a due Banner back at once',
      (tester) async {
    try {
      await tester.runAsync(isolatePlanning);
      await pumpApp(tester, '/inbox');
      await tester.runAsync(() => setVacation(day(0), day(2)));
      await rearm(tester);
      expect(planningBanner, findsNothing);

      await tester.runAsync(() async {
        final vacation = c.read(vacationsProvider)!.single;
        await c.read(vacationActionsProvider).cancelOrEnd(vacation);
      });
      await rearm(tester);

      expect(planningBanner, findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });
}
