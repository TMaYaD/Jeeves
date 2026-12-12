/// A picked Outcome with a Time context keeps its time inside that context on
/// the Now screen.
///
/// The real Now screen over a real in-memory database: the session opens at
/// 09:00 and an Outcome whose Action carries a Time context open 11:00–20:00
/// is drawn at or after 11:00, the time the context allows, not back at 09:00.
///
/// The Now screen waits for that read, and a read that fails before its first
/// value works no day out and offers a retry (issue #1311). Harness shape
/// follows `window_time_on_now_journey_test.dart`.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

const _userId = 'local';

/// Monday 23 November 2026, 09:00 local.
final _sessionStart = DateTime(2026, 11, 23, 9, 0);

/// Every day, 11:00 to 20:00: the Time context of the `store` Action.
final _storeTimeContext = TimeContext.create(
  days: {1, 2, 3, 4, 5, 6, 7},
  startMinute: 11 * 60,
  endMinute: 20 * 60,
)!;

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
    for (final entry in {'store': 60, 'plain': 30}.entries) {
      await db.todoDao.insertOutcome(
        id: entry.key,
        title: entry.key,
        userId: _userId,
        timeEstimate: entry.value,
      );
      await seedCurrentAction(
        db,
        outcomeId: entry.key,
        text: 'Do ${entry.key}',
        userId: _userId,
        createdAt: _sessionStart,
      );
    }
    // The `store` Action can only be done inside its Time context.
    final actionId = (await db.actionDao.getCurrentAction('store'))!.id;
    await db.actionDao.setTimeContext(actionId, _storeTimeContext);
    await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: ['plain', 'store'],
      now: _sessionStart,
    );
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(
          () => _sessionStart.add(const Duration(minutes: 5))),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
    ]);
    router = GoRouter(
      initialLocation: '/focus',
      routes: [
        GoRoute(path: '/focus', builder: (_, _) => const FocusScreen()),
      ],
    );
  });

  tearDown(() async {
    router.dispose();
    await db.close();
  });

  testWidgets('the Now timeline keeps a Time-context Outcome inside its '
      'Time context', (tester) async {
    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ));
      await _pumpFrames(tester, frames: 20);

      // The plain Outcome has no Time context and comes first, so its tile
      // marks 09:00; the Time-context Outcome sits at or after 11:00, two
      // hours below it, instead of directly after it at 09:30.
      double top(String id) => tester
          .getTopLeft(find.byKey(Key('day_timeline_tile_${id}_1')))
          .dy;
      final storeMinute = top('store') - top('plain');
      expect(storeMinute, greaterThanOrEqualTo(120));
      expect(storeMinute + 60, lessThanOrEqualTo(660));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => pumpEventQueue());
      container.dispose();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
    }
  });

  testWidgets('the Now timeline waits for the Time contexts before placing '
      'anything', (tester) async {
    final timeContexts = StreamController<Map<String, TimeContext>>();
    final realTimeContexts = (await tester
        .runAsync(() => db.actionDao.getCurrentTimeContexts()))!;
    final held = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(
          () => _sessionStart.add(const Duration(minutes: 5))),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      currentTimeContextsProvider.overrideWith((_) => timeContexts.stream),
    ]);
    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: held,
        child: MaterialApp.router(routerConfig: router),
      ));
      await _pumpFrames(tester, frames: 20);
      // No Time contexts yet: no tile is drawn, so none can start at 09:00.
      expect(find.byKey(const Key('day_timeline_tile_store_1')), findsNothing);
      // A read that is still pending is not a failed read: no error is shown.
      expect(find.byKey(const Key('now_timeline_read_error')), findsNothing);

      timeContexts.add(realTimeContexts);
      await _pumpFrames(tester, frames: 20);
      double top(String id) => tester
          .getTopLeft(find.byKey(Key('day_timeline_tile_${id}_1')))
          .dy;
      expect(top('store') - top('plain'), greaterThanOrEqualTo(120));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      // The container goes first, inside the real zone, and the controller is
      // closed there too, and the close is awaited in that same runAsync
      // block, as the trap in docs/TESTING.md says.
      await tester.runAsync(() async {
        held.dispose();
        await pumpEventQueue();
        await timeContexts.close();
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
    }
  });

  testWidgets('the Now timeline offers Try again when the Time contexts '
      'cannot be read', (tester) async {
    // A failed read says nothing about the Time contexts: a day worked out
    // without them puts a Time-context Outcome at the flow origin, and the
    // day keeps that placement. So a failed read works no day out, and says
    // so with a retry (issue #1311).
    final attempts = <StreamController<Map<String, TimeContext>>>[];
    final realTimeContexts = (await tester
        .runAsync(() => db.actionDao.getCurrentTimeContexts()))!;
    final held = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(
          () => _sessionStart.add(const Duration(minutes: 5))),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      currentTimeContextsProvider.overrideWith((_) {
        final attempt = StreamController<Map<String, TimeContext>>();
        attempts.add(attempt);
        return attempt.stream;
      }),
    ]);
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
      expect(find.textContaining('Time contexts'), findsOneWidget);

      // Trying again reads the Time contexts afresh.
      await tester.tap(find.byKey(const Key('now_timeline_read_retry')));
      await _pumpFrames(tester, frames: 20);
      expect(attempts.length, 2);

      // The read that succeeds works the day out.
      attempts.last.add(realTimeContexts);
      await _pumpFrames(tester, frames: 20);
      expect(find.byKey(const Key('now_timeline_read_error')), findsNothing);
      double top(String id) => tester
          .getTopLeft(find.byKey(Key('day_timeline_tile_${id}_1')))
          .dy;
      expect(top('store') - top('plain'), greaterThanOrEqualTo(120));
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
    }
  });
}
