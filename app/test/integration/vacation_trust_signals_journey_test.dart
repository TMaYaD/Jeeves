/// Journey (#1542): a Vacation does not move System Trust. Days away neither
/// push an Outcome towards Bypassed nor make a Weekly Review later than it was.
///
/// Real database, real synced preferences and the real Settings screen. Only
/// the OS notification plugin and the clock are substituted.
@TestOn('!browser')
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/bypassed_outcomes_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/system_trust_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';
import 'package:jeeves/providers/vacation_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/settings/system_trust_section.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

const _userId = 'local';

/// The day the user leaves is the next one: Friday 20 November 2026, 09:00.
final _departureEve = DateTime(2026, 11, 20, 9);

/// The first and last day away: longer than the Weekly Review interval.
final _firstDay = DateTime(2026, 11, 21);
final _lastDay = DateTime(2026, 12, 4);
final _dayBack = DateTime(2026, 12, 5, 9);

/// Drains real database work a frame at a time: the Banner pulses forever, so
/// `pumpAndSettle` never settles.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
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
  late DateTime now;
  var containerDisposed = false;

  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    c.dispose();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    now = _departureEve;
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
      notificationServiceProvider
          .overrideWithValue(RecordingNotificationService()),
      nudgeNotificationDebounceProvider.overrideWithValue(Duration.zero),
    ]);
    containerDisposed = false;
    addTearDown(disposeContainer);
    await c.read(syncedPreferencesProvider.future);
    c.listen(nudgeNotificationSchedulerProvider, (_, _) {});
    c.listen(vacationSilencesProvider, (_, _) {});
  });

  tearDown(() async => db.close());

  Future<void> pumpApp(WidgetTester tester, String location) async {
    tester.view.physicalSize = const Size(1200, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appRouter.go(location);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(routerConfig: appRouter),
    ));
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

  /// Moves the clock, then re-reads everything that depends on it inside the
  /// test's own zone, so the timers they arm follow the test.
  Future<void> setClock(WidgetTester tester, DateTime value) async {
    now = value;
    c.invalidate(vacationSilencesProvider);
    c.read(vacationSilencesProvider);
    c.invalidate(nudgeBoundaryTickProvider);
    c.invalidate(nudgeNotificationFactsProvider);
    await _flush(tester);
  }

  /// Runs a write against the real database, outside the test's fake clock.
  Future<void> write(WidgetTester tester, Future<void> Function() body) =>
      tester.runAsync(body);

  Future<void> reviewedAt(WidgetTester tester, DateTime at) => write(
      tester,
      () => c.read(syncedPreferencesProvider.notifier).set(
          'periodic_review_last_completed_at', at.toUtc().toIso8601String()));

  Future<void> outcome(WidgetTester tester, String id) =>
      write(tester, () async {
    final createdAt = DateTime(2026, 11, 1, 9);
    await db.todoDao.insertOutcome(
      id: id,
      title: 'Outcome $id',
      userId: _userId,
      now: createdAt,
    );
    await seedCurrentAction(db,
        outcomeId: id,
        text: 'work on $id',
        userId: _userId,
        createdAt: createdAt);
      });

  /// A Daily Planning at [at] that skips the Outcome [id].
  Future<void> skip(WidgetTester tester, String id, DateTime at) =>
      write(tester, () async {
    final sessionId = await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [],
      skippedTaskIds: {id},
      now: at,
    );
    await db.focusSessionDao.closeSession(
        sessionId: sessionId, now: at.add(const Duration(hours: 1)));
      });

  Future<List<String>> bypassed(WidgetTester tester) async {
    final ids = await tester.runAsync(() async {
      final sub = c.listen(bypassedOutcomesProvider, (_, _) {});
      c.invalidate(bypassedOutcomesProvider);
      final rows = await c.read(bypassedOutcomesProvider.future);
      sub.close();
      return [for (final row in rows) row.outcome.id];
    });
    return ids!;
  }

  Future<void> goOnVacation(WidgetTester tester) async {
    await write(tester,
        () => c.read(vacationActionsProvider).setVacation(_firstDay, _lastDay));
    await _flush(tester);
  }

  // ListTile merges its trailing glyph's label into the row's semantics, so
  // match the glyph's own Semantics node rather than the merged label.
  Finder glyph(String label, {Finder? within}) => find.descendant(
        of: within ?? find.byType(SystemTrustSection),
        matching: find.byWidgetPredicate((widget) =>
            widget is Semantics && widget.properties.label == label),
      );
  final reviewRow = find.byKey(SystemTrustSection.weeklyReviewRowKey);

  void expectAllGood() {
    expect(glyph('All good'), findsNWidgets(4));
    expect(glyph('Needs attention'), findsNothing);
  }

  testWidgets(
      'a Vacation longer than the review interval leaves the indicator all '
      'good and nothing Stale or Bypassed', (tester) async {
    try {
      await reviewedAt(tester, DateTime(2026, 11, 17, 9));
      await outcome(tester, 'passed');
      await outcome(tester, 'current');
      await skip(tester, 'passed', DateTime(2026, 11, 18, 10));
      await skip(tester, 'passed', DateTime(2026, 11, 19, 10));

      await pumpApp(tester, '/settings');
      expectAllGood();

      await goOnVacation(tester);
      await setClock(tester, DateTime(2026, 11, 25, 9));
      await skip(tester, 'passed', DateTime(2026, 11, 25, 10));

      await setClock(tester, _dayBack);
      expectAllGood();
      expect(await bypassed(tester), isEmpty);
      expect(
          await tester.runAsync(() => db.todoDao
              .getActionTerminationStaleIds({'passed', 'current'})),
          isEmpty);

      // Ordinary days still count.
      await skip(tester, 'passed', DateTime(2026, 12, 5, 10));
      await setClock(tester, DateTime(2026, 12, 5, 12));
      expect(await bypassed(tester), ['passed']);
      expect(
          glyph('Needs attention',
              within: find.byKey(SystemTrustSection.bypassedRowKey)),
          findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'a review already overdue at departure is still overdue on return, and '
      'no later for the days away', (tester) async {
    try {
      await reviewedAt(tester, DateTime(2026, 11, 11, 9));
      await pumpApp(tester, '/settings');
      expect(glyph('Needs attention', within: reviewRow), findsOneWidget);
      expect(c.read(weeklyReviewDaysLateProvider), 2);

      await goOnVacation(tester);
      await setClock(tester, _dayBack);
      expect(glyph('Needs attention', within: reviewRow), findsOneWidget);
      expect(c.read(weeklyReviewDaysLateProvider), 3);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('a Vacation ended early leaves out only the days it ran',
      (tester) async {
    try {
      await reviewedAt(tester, DateTime(2026, 11, 17, 9));
      await outcome(tester, 'passed');
      await skip(tester, 'passed', DateTime(2026, 11, 18, 10));
      await skip(tester, 'passed', DateTime(2026, 11, 19, 10));
      await pumpApp(tester, '/settings');
      await goOnVacation(tester);

      await setClock(tester, DateTime(2026, 11, 22, 9));
      await skip(tester, 'passed', DateTime(2026, 11, 22, 10));

      await setClock(tester, DateTime(2026, 11, 24, 10));
      await write(
          tester,
          () => c
              .read(vacationActionsProvider)
              .cancelOrEnd(c.read(vacationsProvider)!.single));
      await _flush(tester);
      expect(await bypassed(tester), isEmpty);

      await skip(tester, 'passed', DateTime(2026, 11, 24, 15));
      await setClock(tester, DateTime(2026, 11, 24, 17));
      expect(await bypassed(tester), ['passed']);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('the app resuming rebuilds the Vacation day spans',
      (tester) async {
    try {
      c.read(timeBoundaryResumeProvider);
      await goOnVacation(tester);
      final spans = c.listen(vacationDaySpansProvider, (_, _) {});
      final before = c.read(vacationDaySpansProvider);
      expect(before, hasLength(1));

      // A phone can change its time zone in the background: the local
      // midnights must be built again.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _flush(tester);

      expect(c.read(vacationDaySpansProvider), isNot(same(before)));
      spans.close();
    } finally {
      await tearDownApp(tester);
    }
  });
}
