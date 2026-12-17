/// A picked Outcome at a Place with hours keeps its time on the Now screen
/// (#1249): Daily Planning suggests a time inside the Place's hours, and the
/// Now timeline draws the same time.
///
/// The real planning screen and the real Now screen over a real in-memory
/// database, on one router. Harness shape follows
/// `window_time_on_now_journey_test.dart`.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/action_place_and_time_window.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/place_hours_provider.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/services/calendar/in_memory_calendar_source.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _userId = 'local';

/// Monday 23 November 2026, 09:00 local.
final _now = DateTime(2026, 11, 23, 9, 0);

/// Monday to Friday, 11:00 to 20:00.
final _storeHours = TimeWindowHours.create({
  for (var day = 1; day <= 5; day++)
    day: (startMinute: 11 * 60, endMinute: 20 * 60),
})!;

/// The time the tile of a one-hour Outcome inside those hours carries. The
/// tile's meta line is that time followed by its length.
const _suggestedTime = '11:00 AM – 12:00 PM';

Future<void> _pumpFrames(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    await db.todoDao.insertOutcome(
      id: 'store',
      title: 'store',
      userId: _userId,
      timeEstimate: 60,
    );
    await seedCurrentAction(
      db,
      outcomeId: 'store',
      text: 'Do store',
      userId: _userId,
      createdAt: _now,
    );
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Hardware store',
      latitudeDegrees: 52.3702,
      longitudeDegrees: 4.8952,
      radiusMeters: 150,
      userId: _userId,
    );
    await db.placeDao.setPlaceHours(placeId: placeId!, hours: _storeHours);
    final actionId = (await db.actionDao.getCurrentAction('store'))!.id;
    await db.actionDao.setNamedPlace(actionId, placeId);
  });

  tearDown(() async => db.close());

  testWidgets('Daily Planning and the Now page suggest the same time',
      (tester) async {
    final container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      calendarSourceProvider.overrideWithValue(InMemoryCalendarSource()),
      clockProvider.overrideWithValue(() => _now),
    ]);
    final router = GoRouter(
      initialLocation: '/focus-session-planning',
      routes: [
        GoRoute(
          path: '/focus-session-planning',
          builder: (_, _) => const FocusSessionPlanningScreen(),
        ),
        GoRoute(path: '/focus', builder: (_, _) => const FocusScreen()),
        GoRoute(path: '/shutdown', builder: (_, _) => const SizedBox()),
      ],
    );
    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ));
      await _pumpFrames(tester);
      container.read(focusSessionPlanningProvider.notifier)
        ..selectTasks(['store'])
        ..setAvailableTime(11 * 60)
        ..goToStep(6);
      await _pumpFrames(tester);

      // Daily Planning suggests a time inside the Place's hours.
      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsOneWidget);
      expect(find.textContaining(_suggestedTime), findsOneWidget);

      await tester.ensureVisible(find.text('Start Day'));
      await tester.tap(find.text('Start Day'));
      await _pumpFrames(tester, frames: 20);

      expect(router.routeInformationProvider.value.uri.path, '/focus');
      // startDay() stamps the session with the device clock, which a fixed test
      // clock cannot reach. Give the row the stamp the app would have written
      // at 09:00 on the fixed day, so the Now timeline starts where Daily
      // Planning did.
      await tester.runAsync(() async {
        await (db.update(db.focusSessions)
              ..where((s) => s.endedAt.isNull()))
            .write(FocusSessionsCompanion(
          startedAt: Value(_now.toUtc().toIso8601String()),
        ));
      });
      await _pumpFrames(tester, frames: 20);

      // The Now page draws the same time, not 09:00.
      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsOneWidget);
      expect(find.textContaining(_suggestedTime), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => pumpEventQueue());
      container.dispose();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      router.dispose();
    }
  });

  testWidgets('the Now timeline waits for the place hours before placing '
      'anything', (tester) async {
    await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: ['store'],
      now: _now,
    );
    final placeHours = StreamController<Map<String, ActionPlaceHours>>();
    final realPlaceHours = await db.actionDao.getCurrentPlaceHours();
    final held = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      calendarSourceProvider.overrideWithValue(InMemoryCalendarSource()),
      clockProvider.overrideWithValue(() => _now),
      placeHoursProvider.overrideWith((_) => placeHours.stream),
    ]);
    final router = GoRouter(
      initialLocation: '/focus',
      routes: [
        GoRoute(path: '/focus', builder: (_, _) => const FocusScreen()),
      ],
    );
    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: held,
        child: MaterialApp.router(routerConfig: router),
      ));
      await _pumpFrames(tester, frames: 20);
      // No Place hours yet: no tile is drawn, so none can start at 09:00.
      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsNothing);
      // A read that is still pending is not a failed read: no error is shown.
      expect(find.byKey(const Key('now_timeline_read_error')), findsNothing);

      placeHours.add(realPlaceHours);
      await _pumpFrames(tester, frames: 20);
      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsOneWidget);
      expect(find.textContaining(_suggestedTime), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      // The container goes first, inside the real zone, and the controller is
      // closed there too, and the close is awaited in that same runAsync
      // block, as the trap in docs/TESTING.md says.
      await tester.runAsync(() async {
        held.dispose();
        await pumpEventQueue();
        await placeHours.close();
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      router.dispose();
    }
  });

  testWidgets('the Now timeline offers Try again when the place hours cannot '
      'be read', (tester) async {
    // A failed read says nothing about the Place's hours: a day worked out
    // without them puts an Outcome at a Place at the flow origin, outside its
    // hours, and the day keeps that placement. So a failed read works no day
    // out, and says so with a retry (issue #1271).
    await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: ['store'],
      now: _now,
    );
    final attempts = <StreamController<Map<String, ActionPlaceHours>>>[];
    final realPlaceHours = await db.actionDao.getCurrentPlaceHours();
    final held = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      calendarSourceProvider.overrideWithValue(InMemoryCalendarSource()),
      clockProvider.overrideWithValue(() => _now),
      placeHoursProvider.overrideWith((_) {
        final attempt = StreamController<Map<String, ActionPlaceHours>>();
        attempts.add(attempt);
        return attempt.stream;
      }),
    ]);
    final router = GoRouter(
      initialLocation: '/focus',
      routes: [
        GoRoute(path: '/focus', builder: (_, _) => const FocusScreen()),
      ],
    );
    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: held,
        child: MaterialApp.router(routerConfig: router),
      ));
      await _pumpFrames(tester, frames: 20);
      expect(attempts.length, 1);

      attempts.first.addError(StateError('the read failed'));
      await _pumpFrames(tester, frames: 20);

      // The read failed: no day is worked out, and the user is told.
      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsNothing);
      expect(find.byKey(const Key('now_timeline_read_error')), findsOneWidget);

      // Trying again reads the Place's hours afresh.
      await tester.tap(find.byKey(const Key('now_timeline_read_retry')));
      await _pumpFrames(tester, frames: 20);
      expect(attempts.length, 2);

      // The read that succeeds works the day out, at the Place's hours.
      attempts.last.add(realPlaceHours);
      await _pumpFrames(tester, frames: 20);
      expect(find.byKey(const Key('now_timeline_read_error')), findsNothing);
      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsOneWidget);
      expect(find.textContaining(_suggestedTime), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      // Every per-attempt controller is closed inside the runAsync that
      // disposes the container, as the trap in docs/TESTING.md says.
      await tester.runAsync(() async {
        held.dispose();
        await pumpEventQueue();
        for (final attempt in attempts) {
          await attempt.close();
        }
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      router.dispose();
    }
  });
}
