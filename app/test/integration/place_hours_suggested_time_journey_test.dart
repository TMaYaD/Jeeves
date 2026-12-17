/// The suggested time of an Outcome at a Place with opening hours (#1249),
/// end to end: Daily Planning's completion step lays the picked Outcomes on
/// the day timeline, and an Outcome whose Action is at a named Place with
/// hours gets a time inside those hours, not the first free minute of the day.
/// An Action's own time still replaces the Place's hours.
///
/// Harness shape follows `window_suggested_time_journey_test.dart`.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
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
final _now = DateTime(2026, 11, 23, 9, 0);

/// Minutes from the top of the timeline (09:00) at which the Place's hours
/// open and close (11:00 and 20:00).
const _hoursOpenMinute = 2 * 60;
const _hoursCloseMinute = 11 * 60;

/// The Action's own named window: 14:00 to 16:00.
const _ownWindowOpensMinute = 5 * 60;
const _ownWindowClosesMinute = 7 * 60;

/// Monday to Friday, 11:00 to 20:00.
final _storeHours = TimeWindowHours.create({
  for (var day = 1; day <= 5; day++)
    day: (startMinute: 11 * 60, endMinute: 20 * 60),
})!;

Future<void> _pumpFrames(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      calendarSourceProvider.overrideWithValue(InMemoryCalendarSource()),
      clockProvider.overrideWithValue(() => _now),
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
  });

  tearDown(() async {
    router.dispose();
    await db.close();
  });

  /// An Outcome of [minutes] with a current Action.
  Future<void> insert(String id, int minutes) async {
    await db.todoDao.insertOutcome(
        id: id, title: id, userId: _userId, timeEstimate: minutes);
    await seedCurrentAction(db,
        outcomeId: id, text: 'work on $id', userId: _userId);
  }

  /// The Place named "Hardware store", with [hours] or with none.
  Future<String> createStore({TimeWindowHours? hours}) async {
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Hardware store',
      latitudeDegrees: 52.3702,
      longitudeDegrees: 4.8952,
      radiusMeters: 150,
      userId: _userId,
    );
    expect(placeId, isNotNull);
    if (hours != null) {
      await db.placeDao.setPlaceHours(placeId: placeId!, hours: hours);
    }
    return placeId!;
  }

  /// Puts the current Action of [outcomeId] at the Place [placeId].
  Future<void> putAtPlace(String outcomeId, String placeId) async {
    final actionId = (await db.actionDao.getCurrentAction(outcomeId))!.id;
    await db.actionDao.setNamedPlace(actionId, placeId);
  }

  /// Gives the current Action of [outcomeId] a named window of its own.
  Future<void> attachOwnWindow(String outcomeId) async {
    final windowId = await db.timeWindowDao.createTimeWindow(
      name: 'Own window',
      hours: {
        for (var day = 1; day <= 7; day++)
          day: (startMinute: 14 * 60, endMinute: 16 * 60),
      },
      userId: _userId,
    );
    final actionId = (await db.actionDao.getCurrentAction(outcomeId))!.id;
    await db.actionDao.setTimeWindow(actionId, windowId!);
  }

  /// Picks [ids], in that order, with 09:00 to 20:00 available, and opens the
  /// day timeline.
  Future<void> pickAndOpenTimeline(WidgetTester tester, List<String> ids) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await _pumpFrames(tester);
    container.read(focusSessionPlanningProvider.notifier)
      ..selectTasks(ids)
      ..setAvailableTime(11 * 60)
      ..goToStep(6);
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

  testWidgets('an Outcome at a Place with hours, picked into an empty plan, '
      'is suggested inside those hours', (tester) async {
    try {
      await insert('store', 60);
      await putAtPlace('store', await createStore(hours: _storeHours));
      await pickAndOpenTimeline(tester, ['store']);

      final start = tileMinute(tester, 'store');
      expect(start, greaterThanOrEqualTo(_hoursOpenMinute));
      expect(start + 60, lessThanOrEqualTo(_hoursCloseMinute));
    } finally {
      await teardownApp(tester);
    }
  });

  testWidgets('the Action\'s own window wins over the Place\'s hours',
      (tester) async {
    try {
      await insert('store', 60);
      await putAtPlace('store', await createStore(hours: _storeHours));
      await attachOwnWindow('store');
      await pickAndOpenTimeline(tester, ['store']);

      final start = tileMinute(tester, 'store');
      expect(start, greaterThanOrEqualTo(_ownWindowOpensMinute));
      expect(start + 60, lessThanOrEqualTo(_ownWindowClosesMinute));
    } finally {
      await teardownApp(tester);
    }
  });

  testWidgets('an Outcome at a Place with no hours is placed as it was before',
      (tester) async {
    try {
      await insert('store', 60);
      await putAtPlace('store', await createStore());
      await pickAndOpenTimeline(tester, ['store']);

      expect(tileMinute(tester, 'store'), 0);
    } finally {
      await teardownApp(tester);
    }
  });
}
