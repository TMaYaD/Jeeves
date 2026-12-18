/// The Outcome kept at the start of a window that is too short or already
/// full (#1098), end to end: Daily Planning's completion step lays the picked
/// Outcomes on the day timeline, and an Outcome whose window cannot take its
/// whole estimate stays in the Plan, whole, at the start of that window, and
/// the plan says why. Harness shape follows
/// `window_suggested_time_journey_test.dart`.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/current_action.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/services/calendar/in_memory_calendar_source.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/day_timeline/day_timeline.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _userId = 'local';

/// Monday, 23 November 2026, 09:00: the top of the timeline.
///
/// A test that needs the clock to move sets it.
var _now = DateTime(2026, 11, 23, 9, 0);

/// Minutes from the top of the timeline (09:00) at which the window opens
/// (11:00).
const _windowOpensMinute = 2 * 60;

Future<void> _pumpFrames(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => _now = DateTime(2026, 11, 23, 9, 0));

  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  Future<void> insert(String id, int minutes) async {
    await db.todoDao.insertOutcome(
        id: id, title: id, userId: _userId, timeEstimate: minutes);
    await seedCurrentAction(db,
        outcomeId: id, text: 'work on $id', userId: _userId);
  }

  /// A named window that opens at 11:00 and closes at 12:00, every day.
  Future<void> attachNamedWindow(String id) async {
    final windowId = await db.timeWindowDao.createTimeWindow(
      name: 'Store hours',
      hours: {
        for (var day = 1; day <= 7; day++)
          day: (startMinute: 11 * 60, endMinute: 12 * 60),
      },
      userId: _userId,
    );
    final actionId = (await db.actionDao.getCurrentAction(id))!.id;
    await db.actionDao.setTimeWindow(actionId, windowId!);
  }

  /// The one-time kind of window, the same hour.
  Future<void> attachOneTimeWindow(String id) async {
    final actionId = (await db.actionDao.getCurrentAction(id))!.id;
    await db.actionDao.setTimeContext(
        actionId,
        TimeContext.create(
            days: {1, 2, 3, 4, 5, 6, 7},
            startMinute: 11 * 60,
            endMinute: 12 * 60));
  }

  Future<void> setUpApp(
      {Completer<CurrentActionTimesAndPlaceHours>? times}) async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      calendarSourceProvider.overrideWithValue(InMemoryCalendarSource()),
      clockProvider.overrideWithValue(() => _now),
      if (times != null)
        planningCurrentTimesProvider.overrideWith((_) => times.future),
    ]);
    router = GoRouter(
      initialLocation: '/focus-session-planning',
      routes: [
        GoRoute(
          path: '/focus-session-planning',
          builder: (_, _) => const FocusSessionPlanningScreen(),
        ),
        GoRoute(path: '/focus', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/shutdown', builder: (_, _) => const SizedBox()),
      ],
    );
  }

  tearDown(() async {
    router.dispose();
    await db.close();
  });

  /// Picks [ids], in that order, with 09:00 to 20:00 available, and opens the
  /// day timeline. With [pinFirst], the first one is given the time 11:00.
  Future<void> pickAndOpenTimeline(
      WidgetTester tester, List<String> ids,
      {bool pinFirst = false}) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await _pumpFrames(tester);
    container.read(focusSessionPlanningProvider.notifier)
      ..selectTasks(ids)
      ..setAvailableTime(11 * 60);
    if (pinFirst) {
      container.read(focusSessionPlanningProvider.notifier)
          .setPinnedStart(ids.first, DateTime(2026, 11, 23, 11));
    }
    container.read(focusSessionPlanningProvider.notifier).goToStep(6);
    await _pumpFrames(tester);
  }

  Future<void> teardownApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    container.dispose();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
  }

  /// Minutes from the top of the timeline to a tile's start.
  double tileMinute(WidgetTester tester, String outcomeId) =>
      (tester
              .getTopLeft(find.byKey(Key('day_timeline_tile_${outcomeId}_1')))
              .dy -
          tester.getTopLeft(find.byType(DragTarget<String>)).dy) /
      dayTimelinePhonePixelsPerMinute;

  testWidgets('a two-hour Outcome on a one-hour window stays whole at the '
      'start of the window, and the plan says why', (tester) async {
    await setUpApp();
    try {
      await insert('store', 120);
      await attachNamedWindow('store');
      await pickAndOpenTimeline(tester, ['store']);

      // One tile for the whole estimate, at the start of the window.
      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsOneWidget);
      expect(find.byKey(const Key('day_timeline_tile_store_2')), findsNothing);
      expect(tileMinute(tester, 'store'), _windowOpensMinute);
      expect(
        tester
            .getSize(find.byKey(const Key('day_timeline_tile_store_1')))
            .height,
        120 * dayTimelinePhonePixelsPerMinute - 2,
        reason: 'the tile is the whole estimate',
      );
      expect(find.textContaining('Window too short'), findsOneWidget);

      // The plan says why, in words.
      final nudge =
          find.byKey(const Key('day_timeline_window_nudge_store'));
      expect(nudge, findsOneWidget);
      final nudgeText = tester.widget<Text>(nudge).data!;
      expect(nudgeText, contains('store'));
      expect(nudgeText, contains('stays in your Plan'));

      // Nothing is dropped into the tray, and the Outcome stays picked.
      expect(find.byKey(const Key('day_timeline_tray')), findsNothing);
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        contains('store'),
      );
    } finally {
      await teardownApp(tester);
    }
  });

  testWidgets('the one-time kind of window behaves the same way',
      (tester) async {
    await setUpApp();
    try {
      await insert('store', 120);
      await attachOneTimeWindow('store');
      await pickAndOpenTimeline(tester, ['store']);

      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsOneWidget);
      expect(find.byKey(const Key('day_timeline_tile_store_2')), findsNothing);
      expect(tileMinute(tester, 'store'), _windowOpensMinute);
      expect(find.textContaining('Window too short'), findsOneWidget);
      expect(
          find.byKey(const Key('day_timeline_window_nudge_store')),
          findsOneWidget);
      expect(find.byKey(const Key('day_timeline_tray')), findsNothing);
    } finally {
      await teardownApp(tester);
    }
  });

  testWidgets('an Outcome picked into a plan already full from 11:00 to '
      '12:00 sits at 11:00, over what is there', (tester) async {
    await setUpApp();
    try {
      await insert('pinned', 60);
      await insert('store', 60);
      await attachNamedWindow('store');
      await pickAndOpenTimeline(tester, ['pinned', 'store'], pinFirst: true);

      expect(tileMinute(tester, 'store'), _windowOpensMinute);
      expect(find.textContaining('Window full'), findsOneWidget);
      expect(
          find.byKey(const Key('day_timeline_window_nudge_store')),
          findsOneWidget);

      // The kept tile is drawn beside the one it overlaps, not over it.
      final pinned =
          tester.getTopLeft(find.byKey(const Key('day_timeline_tile_pinned_1')));
      final store =
          tester.getTopLeft(find.byKey(const Key('day_timeline_tile_store_1')));
      expect(store.dx, greaterThan(pinned.dx));
      expect(find.byKey(const Key('day_timeline_tray')), findsNothing);
    } finally {
      await teardownApp(tester);
    }
  });
}
