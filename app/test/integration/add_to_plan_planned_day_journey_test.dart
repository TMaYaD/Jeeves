/// Add to Today's Plan judges the day being planned (GitHub issue #1516),
/// over a real in-memory store.
///
/// The screen and Daily Planning's Up Next answer "can I do this today?" the
/// same way: an Outcome whose time opens later in the day being planned is
/// offered and marked "from HH:MM", and one whose time stays shut for that
/// whole day is found only by search, with the reason Up Next gives.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/action_place_and_time_window.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/place_hours_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';

import '../helpers/add_to_plan_harness.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

/// Monday, 23 November 2026, 09:00. The Evening Shutdown time is the default
/// 18:00, so the day being planned runs from 09:00 to 18:00.
final _mondayMorning = DateTime(2026, 11, 23, 9);

/// Every ISO weekday: Monday is 1.
const _everyDay = {1, 2, 3, 4, 5, 6, 7};

/// Every day of the week, 11:00 to 20:00.
final _everyDayElevenToTwenty = <int, DayHours>{
  for (var day = 1; day <= 7; day++)
    day: (startMinute: 11 * 60, endMinute: 20 * 60),
};

/// Monday to Friday, 11:00 to 20:00.
final _weekdaysElevenToTwenty = <int, DayHours>{
  for (var day = 1; day <= 5; day++)
    day: (startMinute: 11 * 60, endMinute: 20 * 60),
};

/// Every day of the week, 19:00 to 21:00 — after the Evening Shutdown time.
final _everyDayNineteenToTwentyOne = <int, DayHours>{
  for (var day = 1; day <= 7; day++)
    day: (startMinute: 19 * 60, endMinute: 21 * 60),
};

/// Wednesday only, the whole day.
final _wednesdayOnly = <int, DayHours>{
  3: (startMinute: 0, endMinute: 24 * 60),
};

/// The Outcomes the screen offers: those whose time opens in the day being
/// planned.
const _offered = ['plain', 'context-later', 'window-later', 'place-later'];

/// The Outcomes search alone offers: those whose time stays shut for the
/// whole day being planned.
const _searchOnly = ['place-shut', 'window-late'];

/// The offered Outcomes whose time opens at 11:00, so each carries a mark.
const _marked = ['context-later', 'window-later', 'place-later'];

/// The id of the current Action of [outcomeId].
Future<String> _currentActionId(GtdDatabase db, String outcomeId) async =>
    (await db.actionDao.getCurrentAction(outcomeId))!.id;

/// Gives each seeded Outcome its time: a Time context and a named window that
/// open at 11:00, a named Place that opens at 11:00, a named Place that is
/// shut every day but Wednesday, and a named window that opens only after the
/// Evening Shutdown time.
Future<void> _seedTimes(GtdDatabase db) async {
  await db.actionDao.setTimeContext(
    await _currentActionId(db, 'context-later'),
    TimeContext.create(
        days: _everyDay, startMinute: 11 * 60, endMinute: 20 * 60),
  );
  final laterWindowId = await db.timeWindowDao.createTimeWindow(
    name: 'Later',
    hours: _everyDayElevenToTwenty,
    userId: addToPlanUserId,
  );
  await db.actionDao.setTimeWindow(
      await _currentActionId(db, 'window-later'), laterWindowId!);
  final lateWindowId = await db.timeWindowDao.createTimeWindow(
    name: 'Late',
    hours: _everyDayNineteenToTwentyOne,
    userId: addToPlanUserId,
  );
  await db.actionDao.setTimeWindow(
      await _currentActionId(db, 'window-late'), lateWindowId!);
  for (final (id, hours) in [
    ('place-later', _weekdaysElevenToTwenty),
    ('place-shut', _wednesdayOnly),
  ]) {
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Place $id',
      latitudeDegrees: 52.3702,
      longitudeDegrees: 4.8952,
      radiusMeters: 150,
      userId: addToPlanUserId,
    );
    await db.placeDao.setPlaceHours(
      placeId: placeId!,
      timeWindowId: null,
      hours: TimeWindowHours.create(hours),
      timeZone: null,
    );
    await db.actionDao.setNamedPlace(await _currentActionId(db, id), placeId);
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late AddToPlanApp app;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    // A session is open, with one Outcome already on its Plan: the screen
    // offers the Outcomes that are not on it.
    await insertAddToPlanOutcome(db, id: 'planned');
    await db.focusSessionDao.openSession(
        userId: addToPlanUserId, taskIds: ['planned'], now: _mondayMorning);
    for (final id in [..._offered, ..._searchOnly]) {
      await insertAddToPlanOutcome(db, id: id);
    }
    await _seedTimes(db);
    app = AddToPlanApp(db, now: _mondayMorning);
  });

  tearDown(() async => db.close());

  /// A row on "Add to Today's Plan".
  Finder row(String id) => find.byKey(ValueKey('add_to_plan_row_$id'));

  /// The mark inside [id]'s own row.
  Finder markIn(String id) =>
      find.descendant(of: row(id), matching: find.text('from 11:00'));

  /// A tall surface, so every row is on screen and can be tapped.
  void useTallSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  /// Waits for a provider to answer, on the real event loop.
  Future<T> eventually<T>(
    WidgetTester tester,
    ProviderListenable<T> provider,
    bool Function(T) done,
  ) async {
    late T answer;
    await tester.runAsync(() async {
      final container = app.container!;
      final subscription = container.listen(provider, (_, _) {});
      try {
        for (var i = 0; i < 800; i++) {
          answer = subscription.read();
          if (done(answer)) return;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        answer = subscription.read();
      } finally {
        subscription.close();
      }
    });
    return answer;
  }

  /// Waits until every time the screen judges has loaded, so its rows are the
  /// settled ones and not the first emission, which carries no time at all.
  Future<void> awaitTimesLoaded(WidgetTester tester) async {
    await eventually<AsyncValue<Map<String, TimeContext>>>(
      tester,
      currentTimeContextsProvider,
      (v) => v.hasValue && v.value!.containsKey('context-later'),
    );
    await eventually<AsyncValue<Map<String, ActionTimeWindow>>>(
      tester,
      currentTimeWindowsProvider,
      (v) =>
          v.hasValue &&
          v.value!.containsKey('window-later') &&
          v.value!.containsKey('window-late'),
    );
    await eventually<Map<String, ActionPlaceHours>>(
      tester,
      currentPlaceHoursProvider,
      (v) => v.containsKey('place-later') && v.containsKey('place-shut'),
    );
    await drainRealAsync(tester);
  }

  /// Up Next's Outcome ids, read the way `add_to_plan_filter_test.dart` reads
  /// the Next list: on the real event loop, where the drift watch can run.
  Future<Set<String>> upNextIds(WidgetTester tester) async {
    final ids = await tester.runAsync(() async {
      final container = app.container!;
      final subscription =
          container.listen(nextForFocusSessionPlanningProvider, (_, _) {});
      try {
        final rows =
            await container.read(nextForFocusSessionPlanningProvider.future);
        return {for (final todo in rows) todo.id};
      } finally {
        subscription.close();
      }
    });
    return ids ?? const <String>{};
  }

  /// The Outcomes Up Next's search offers, by id, once its pools have
  /// answered.
  Future<Map<String, OffUpNextReason>> offUpNextReasons(
    WidgetTester tester,
  ) async {
    final candidates = await eventually<List<OffUpNextCandidate>>(
      tester,
      offUpNextForFocusSessionPlanningProvider,
      (v) => v.isNotEmpty,
    );
    return {for (final c in candidates) c.todo.id: c.reason};
  }

  testWidgets('a time that opens later in the day being planned is offered, '
      'marked', (tester) async {
    useTallSurface(tester);
    try {
      await app.open(tester);
      await awaitTimesLoaded(tester);

      // The four whose time opens in the day being planned are offered, and
      // nothing else is.
      for (final id in _offered) {
        expect(row(id), findsOneWidget, reason: '$id is offered');
      }
      for (final id in [..._searchOnly, 'planned']) {
        expect(row(id), findsNothing, reason: '$id is not offered');
      }

      // Each of the three that open at 11:00 carries the mark in its own row;
      // the Outcome with no time carries none.
      for (final id in _marked) {
        expect(markIn(id), findsOneWidget, reason: '$id is marked');
      }
      expect(markIn('plain'), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a time that stays shut for the whole day being planned is '
      'found by search alone, with Up Next\'s reason', (tester) async {
    useTallSurface(tester);
    try {
      await app.open(tester);
      await awaitTimesLoaded(tester);

      await tester.enterText(
          find.byKey(const Key('add_to_plan_search')), 'outcome');
      await tester.pump();

      // The search finds both Outcomes whose time stays shut, under the
      // heading Up Next uses, each with the reason Up Next gives.
      expect(find.text('Not in Up Next'), findsOneWidget);
      for (final id in _searchOnly) {
        expect(row(id), findsOneWidget, reason: 'search finds $id');
        expect(
          find.descendant(
            of: row(id),
            matching: find.text('Not open before Evening Shutdown'),
          ),
          findsOneWidget,
          reason: '$id says why it is not in Up Next',
        );
      }
      // The offered rows are still there, marks included.
      for (final id in _marked) {
        expect(markIn(id), findsOneWidget, reason: '$id is still marked');
      }
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('Up Next agrees with the screen, and an Outcome that opens '
      'later can still be added', (tester) async {
    useTallSurface(tester);
    try {
      await app.open(tester);
      await awaitTimesLoaded(tester);

      // Up Next holds the same Outcomes the screen offers, and its search
      // leaves out the same two for the same reason.
      final upNext = await upNextIds(tester);
      expect(upNext.difference({'planned'}), _offered.toSet());
      expect(await offUpNextReasons(tester), {
        for (final id in _searchOnly) id: OffUpNextReason.notOpenBeforeShutdown,
      });

      // Ticking one that opens later and adding it puts it on the Plan.
      await tester.tap(row('window-later'));
      await tester.pump();
      expect(find.text('Add 1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('add_to_plan_confirm')));
      await drainRealAsync(tester);

      final tasks = await db.select(db.focusSessionTasks).get();
      expect(tasks.map((t) => t.taskId),
          containsAll(['planned', 'window-later']));
    } finally {
      await app.release(tester);
    }
  });
}
