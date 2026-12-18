/// A write that lands while Daily Planning reads the current Actions' times
/// must never build a day from two states of one Action (GitHub #1270).
///
/// The Outcome below is at a Place that opens 14:00–20:00. While the
/// planning screen reads the current Actions, the Action is given a time
/// window of its own (11:00–20:00) — what a sync pull would land. The day
/// must be worked out from one state of that Action: either the Place's
/// hours (14:00) or the Action's own window (11:00), never neither.
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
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
var _now = DateTime(2026, 11, 23, 9, 0);

/// Minutes from the top of the timeline (09:00) at which the Place opens
/// (14:00) and closes (20:00).
const _placeOpensMinute = 5 * 60;
const _placeClosesMinute = 11 * 60;

Future<void> _pumpFrames(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Lands a write in the gap between the planning screen's reads.
///
/// The write is the one a sync pull would land: the current Action is given
/// a time window of its own, so the Place's hours no longer apply to it.
/// Wall clock cannot schedule a write into that gap; intercepting the
/// executor can — the write lands the moment the read of the current
/// Actions answers, and nothing else about the database is faked.
class _WriteInTheGap extends QueryInterceptor {
  _WriteInTheGap(this.landWrite);

  /// Lands the rival write. Runs at most once.
  final Future<void> Function() landWrite;

  /// Set immediately before the planning screen reads the current Actions.
  bool armed = false;

  /// How many times the rival actually landed, so a test can assert the gap
  /// was reached rather than passing because the interleave never happened.
  int firedCount = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    // The read of the current Actions is the select over `"actions"` joined
    // with `"time_windows"` — drift quotes the identifiers it generates,
    // while the Place-hours query is raw SQL and does not quote them.
    if (armed &&
        statement.contains('"actions"') &&
        statement.contains('"time_windows"')) {
      armed = false;
      firedCount++;
      // Fire the write and do not wait for it: the statement that is
      // answering is still running. Waiting for the write here would wait
      // for that statement, which waits for this hook.
      //
      // The write is fired from the root zone, outside the zone of the read
      // that called this hook and outside the zone of the transaction the
      // snapshot opens: a write from another zone waits for an open
      // transaction, so it lands after the snapshot has closed.
      Zone.root.run(landWrite);
      await Future<void>.delayed(Duration.zero);
    }
    return rows;
  }
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => _now = DateTime(2026, 11, 23, 9, 0));

  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;
  late _WriteInTheGap gap;
  /// The id of the window the rival write gives the Action.
  late String windowId;

  Future<void> insert(String id, int minutes) async {
    await db.todoDao.insertOutcome(
        id: id, title: id, userId: _userId, timeEstimate: minutes);
    await seedCurrentAction(db,
        outcomeId: id, text: 'work on $id', userId: _userId);
  }

  /// Puts the current Action of [id] at a named Place that opens 14:00–20:00.
  Future<void> attachPlaceWithHours(String id) async {
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Hardware store',
      latitudeDegrees: 52.3702,
      longitudeDegrees: 4.8952,
      radiusMeters: 150,
      userId: _userId,
    );
    await db.placeDao.setPlaceHours(
      placeId: placeId!,
      timeWindowId: null,
      hours: TimeWindowHours.create({
        for (var day = 1; day <= 7; day++)
          day: (startMinute: 14 * 60, endMinute: 20 * 60),
      }),
    );
    final actionId = (await db.actionDao.getCurrentAction(id))!.id;
    await db.actionDao.setNamedPlace(actionId, placeId);
  }

  /// A named window of 11:00–20:00, not attached to anything yet.
  Future<String> createWindow() async {
    final windowId = await db.timeWindowDao.createTimeWindow(
      name: 'Morning',
      hours: {
        for (var day = 1; day <= 7; day++)
          day: (startMinute: 11 * 60, endMinute: 20 * 60),
      },
      userId: _userId,
    );
    return windowId!;
  }

  Future<void> setUpApp() async {
    SharedPreferences.setMockInitialValues({});
    gap = _WriteInTheGap(() async {
      final actionId = (await db.actionDao.getCurrentAction('errand'))!.id;
      await db.actionDao.setTimeWindow(actionId, windowId);
    });
    db = GtdDatabase(NativeDatabase.memory().interceptWith(gap));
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
  }

  tearDown(() async {
    router.dispose();
    await db.close();
  });

  /// Picks [ids], in that order, with 09:00 to 20:00 available, and opens the
  /// day timeline.
  Future<void> pickAndOpenTimeline(
      WidgetTester tester, List<String> ids) async {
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

  testWidgets('a write landing mid-read never mixes two states of an Action',
      (tester) async {
    await setUpApp();
    try {
      await insert('errand', 60);
      await attachPlaceWithHours('errand');
      windowId = await createWindow();

      // The write lands while the planning screen reads the current Actions.
      gap.armed = true;
      await pickAndOpenTimeline(tester, ['errand']);

      expect(gap.firedCount, 1,
          reason: 'the write never landed while the times were read');

      // The day is worked out from one state of the Action: the Place's
      // hours, so the Outcome starts when the Place opens. It is never placed
      // outside both states — at the flow origin, 09:00, which neither the
      // Place's hours nor the Action's window allows.
      final start = tileMinute(tester, 'errand');
      expect(start, closeTo(_placeOpensMinute, 1));
      expect(start, isNot(closeTo(0, 1)));
      expect(start + 60, lessThanOrEqualTo(_placeClosesMinute));
    } finally {
      await teardownApp(tester);
    }
  });
}
