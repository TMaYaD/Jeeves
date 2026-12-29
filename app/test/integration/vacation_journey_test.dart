/// The journey the Vacation story asks for, through the real Settings screen
/// and the real app shell: set a Vacation, hear nothing from Jeeves while it
/// runs, and get everything back when it ends — with only the clock moving.
///
/// Real database, real synced preferences, real scheduler and Banner. Only the
/// OS notification plugin and the clock are substituted.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/models/vacation.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/system_trust_provider.dart';
import 'package:jeeves/providers/vacation_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

const _userId = 'local';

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
  late RecordingNotificationService service;
  late DateTime now;
  var containerDisposed = false;

  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    c.dispose();
  }

  final tile = find.byKey(const Key('vacation_tile'));
  final planningBanner = find.byKey(const Key('planning_banner_visible'));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    service = RecordingNotificationService();
    // 09:00 of the real local day: Daily Planning is due, and the picker's
    // first day is today.
    final today = DateTime.now();
    now = DateTime(today.year, today.month, today.day, 9);
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
      notificationServiceProvider.overrideWithValue(service),
      nudgeNotificationDebounceProvider.overrideWithValue(Duration.zero),
    ]);
    containerDisposed = false;
    addTearDown(disposeContainer);
    await c.read(syncedPreferencesProvider.future);
    // The Weekly Review was just done, so it neither outranks Daily Planning
    // on the Banner nor takes the 08:00 notification instant.
    await c
        .read(syncedPreferencesProvider.notifier)
        .set('periodic_review_last_completed_at', now.toIso8601String());
    // Something to plan, so Daily Planning is due.
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('next-1'),
          title: const Value('Something to do'),
          userId: const Value(_userId),
          intent: const Value('next'),
          createdAt: Value(now.subtract(const Duration(days: 30))),
          updatedAt: Value(now.subtract(const Duration(days: 30))),
        ));
    // As the app root does: the reconcilers and the scheduler only run while
    // something listens to them.
    c.listen(nudgeNotificationSchedulerProvider, (_, _) {});
    c.listen(vacationSilencesProvider, (_, _) {});
  });

  tearDown(() async => db.close());

  Future<void> pumpApp(WidgetTester tester, String location) async {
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

  /// The last day of the month [day] is in.
  int lastDayOfMonth(DateTime day) =>
      DateTime(day.year, day.month + 1, 0).day;

  /// Opens the Vacation tile and picks [first] to [last] in the date-range
  /// picker, as the user does.
  Future<void> pickDays(WidgetTester tester, int first, int last) async {
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await _flush(tester);
    expect(find.text('First and last day away'), findsOneWidget);

    for (final day in [first, last]) {
      // The picker shows two months side by side, so the same day number is
      // two cells; the first is this month's.
      final cell = find.text('$day').first;
      await tester.tap(cell);
      await tester.pump();
    }
    final save = find.text('Save');
    final saveUpper = find.text('SAVE');
    await tester.tap(save.evaluate().isNotEmpty ? save : saveUpper);
    await _flush(tester);
  }

  Iterable<DateTime> planningAlarms() =>
      service.alarmsOf(RitualId.dailyPlanning).map((a) => a.fireAt);

  testWidgets(
      'the journey: set a Vacation in Settings, hear nothing while it runs, '
      'and get everything back when it ends', (tester) async {
    try {
      await pumpApp(tester, '/settings');
      expect(find.text('Set a Vacation'), findsOneWidget);

      // Today to two days out, or to the end of the month when today is close
      // to it: the picker shows one month at a time.
      final first = now.day;
      final last = (now.day + 2) > lastDayOfMonth(now)
          ? lastDayOfMonth(now)
          : now.day + 2;
      await pickDays(tester, first, last);

      final vacation = c.read(vacationsProvider)!.single;
      expect(vacation.firstDay,
          DateTime.utc(now.year, now.month, first));
      expect(vacation.lastDay, DateTime.utc(now.year, now.month, last));
      expect(find.text('On Vacation'), findsOneWidget,
          reason: 'the first day may be today, and its planning time has '
              'passed');

      // Daily Planning is due inside the Vacation: no Banner, and no Ritual
      // alarm held inside it.
      appRouter.go('/inbox');
      await _flush(tester);
      final silence = c.read(vacationSilencesProvider)!.single;
      expect(planningBanner, findsNothing);
      expect(planningAlarms().where(silence.covers), isEmpty,
          reason: 'nothing rings inside the Vacation');

      // Only the clock moves: past the end of the silence.
      await setClock(tester, silence.end.add(const Duration(minutes: 1)));

      expect(planningBanner, findsOneWidget,
          reason: 'reminders come back by themselves');
      expect(planningAlarms().where((at) => !at.isBefore(silence.end)),
          isNotEmpty,
          reason: 'and the next alarm is armed again');
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('a planned Vacation can be changed, cancelled and ended early',
      (tester) async {
    try {
      await pumpApp(tester, '/settings');
      // A Vacation that has not started: tomorrow, for one day.
      final tomorrow = DateTime.utc(now.year, now.month, now.day + 1);
      await tester.runAsync(() => c
          .read(vacationActionsProvider)
          .setVacation(tomorrow, tomorrow));
      await _flush(tester);
      expect(find.text('Vacation'), findsOneWidget);
      expect(find.textContaining('Quiet from'), findsOneWidget);

      // Change the days: the picker opens on the stored days.
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      await tester.tap(find.byKey(const Key('vacation_dialog_keep')));
      await _flush(tester);
      expect(find.text('First and last day away'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await _flush(tester);
      expect(c.read(vacationsProvider)!.single.lastDay, tomorrow,
          reason: 'an unchanged range changes nothing');

      // Cancel it before it starts: the tile offers a new Vacation.
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      await tester.tap(find.byKey(const Key('vacation_dialog_end')));
      await _flush(tester);
      expect(c.read(vacationsProvider), isEmpty);
      expect(find.text('Set a Vacation'), findsOneWidget);

      // Set it again, let it start, then end it early.
      await tester.runAsync(() => c
          .read(vacationActionsProvider)
          .setVacation(tomorrow, tomorrow));
      await setClock(tester, DateTime(
          now.year, now.month, now.day + 1, 9));
      expect(find.text('On Vacation'), findsOneWidget);

      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      await tester.tap(find.byKey(const Key('vacation_dialog_end')));
      await _flush(tester);

      expect(c.read(vacationsProvider)!.single.endedEarlyAt, isNotNull,
          reason: 'a running Vacation is ended, and its days are kept');
      expect(find.text('Set a Vacation'), findsOneWidget,
          reason: 'the tile offers a new Vacation');
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('a Vacation cancelled elsewhere says it was cancelled',
      (tester) async {
    try {
      await pumpApp(tester, '/settings');
      final tomorrow = DateTime.utc(now.year, now.month, now.day + 1);
      await tester.runAsync(() => c
          .read(vacationActionsProvider)
          .setVacation(tomorrow, tomorrow));
      await _flush(tester);

      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      await tester.tap(find.byKey(const Key('vacation_dialog_keep')));
      await _flush(tester);
      expect(find.text('First and last day away'), findsOneWidget);

      // Another device cancels it while the picker is open.
      await tester.runAsync(() => c
          .read(syncedPreferencesProvider.notifier)
          .remove(vacationKey(c.read(vacationsProvider)!.single.id)));
      await _flush(tester);
      await tester.tap(find.text('Save'));
      await _flush(tester);

      expect(find.text('This Vacation was cancelled.'), findsOneWidget);
      expect(find.text('Your Vacation has already started.'), findsNothing);
      expect(c.read(vacationsProvider), isEmpty);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('a Vacation that started while picking says it has started',
      (tester) async {
    try {
      await pumpApp(tester, '/settings');
      final tomorrow = DateTime.utc(now.year, now.month, now.day + 1);
      await tester.runAsync(() => c
          .read(vacationActionsProvider)
          .setVacation(tomorrow, tomorrow));
      await _flush(tester);

      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      await tester.tap(find.byKey(const Key('vacation_dialog_keep')));
      await _flush(tester);
      expect(find.text('First and last day away'), findsOneWidget);

      // The Vacation starts while the picker is open.
      await setClock(tester,
          DateTime(now.year, now.month, now.day + 1, 9));
      await tester.tap(find.text('Save'));
      await _flush(tester);

      expect(find.text('Your Vacation has already started.'), findsOneWidget);
      expect(find.text('This Vacation was cancelled.'), findsNothing);
      expect(c.read(vacationsProvider)!.single.firstDay, tomorrow);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'a dialog opened before the start and confirmed after it ends the '
      'Vacation instead of deleting it', (tester) async {
    try {
      await pumpApp(tester, '/settings');
      final tomorrow = DateTime.utc(now.year, now.month, now.day + 1);
      await tester.runAsync(() => c
          .read(vacationActionsProvider)
          .setVacation(tomorrow, tomorrow));
      await _flush(tester);

      // The dialog is opened while the Vacation is still planned…
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      expect(find.byKey(const Key('vacation_dialog_end')), findsOneWidget);

      // …and confirmed after it has started.
      await setClock(tester,
          DateTime(now.year, now.month, now.day + 1, 9));
      await tester.tap(find.byKey(const Key('vacation_dialog_end')));
      await _flush(tester);

      final vacation = c.read(vacationsProvider)!.single;
      expect(vacation.firstDay, tomorrow,
          reason: 'the Vacation is ended, not deleted');
      expect(vacation.endedEarlyAt, isNotNull);
      expect(find.text('Set a Vacation'), findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  // The Weekly Review falls due on day 1 at 12:00, day 0 being today.
  DateTime weeklyAnchor() => DateTime(now.year, now.month, now.day + 1, 12);
  const week = Duration(days: 7);
  final weeklyReviewBanner =
      find.byKey(const Key('periodic_review_banner_visible'));

  Iterable<DateTime> weeklyReviewAlarms() =>
      service.alarmsOf(RitualId.weeklyReview).map((a) => a.fireAt);

  /// Moves the last Weekly Review back so the next one falls due at [anchor],
  /// then sets a Vacation from today to [lastDay].
  Future<void> setVacationOverAnchor(
    WidgetTester tester,
    DateTime anchor,
    DateTime lastDay,
  ) async {
    await tester.runAsync(() async {
      await c.read(syncedPreferencesProvider.notifier).set(
          'periodic_review_last_completed_at',
          anchor.subtract(week).toIso8601String());
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(now.year, now.month, now.day), lastDay);
    });
    await _flush(tester);
  }

  testWidgets(
      'a Vacation over the Weekly Review anchor: one Nudge on return, and the '
      'review nudges on its following anchor', (tester) async {
    try {
      await pumpApp(tester, '/inbox');
      final anchor = weeklyAnchor();
      final nextAnchor = anchor.add(week);
      await setVacationOverAnchor(
          tester, anchor, DateTime.utc(now.year, now.month, now.day + 2));
      final silence = c.read(vacationSilencesProvider)!.single;

      await setClock(tester, silence.end.add(const Duration(minutes: 1)));

      expect(planningBanner, findsOneWidget);
      expect(weeklyReviewBanner, findsNothing);
      expect(c.read(nudgeQueueProvider), [RitualId.dailyPlanning]);
      expect(
          c
              .read(systemTrustProvider)
              .signals
              .singleWhere((s) => s.kind == TrustSignalKind.weeklyReview)
              .needsAttention,
          isFalse);
      // The re-plan the clock move queued crosses zones, and takes several
      // rounds of pumping to reach the notification service.
      for (var i = 0; i < 5; i++) {
        await _flush(tester);
      }
      expect(weeklyReviewAlarms(), isNotEmpty);
      expect(weeklyReviewAlarms().where((at) => at.isBefore(nextAnchor)),
          isEmpty);

      await setClock(tester, nextAnchor.add(const Duration(minutes: 1)));
      expect(weeklyReviewBanner, findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('ending a Vacation early behaves the same way', (tester) async {
    try {
      await pumpApp(tester, '/inbox');
      final nextAnchor = weeklyAnchor().add(week);
      // Nine days past today, so the following anchor is inside the planned
      // days: only the early end lets it nudge.
      await setVacationOverAnchor(tester, weeklyAnchor(),
          DateTime.utc(now.year, now.month, now.day + 9));

      await setClock(
          tester, DateTime(now.year, now.month, now.day + 2, 10));
      await tester.runAsync(() => c
          .read(vacationActionsProvider)
          .cancelOrEnd(c.read(vacationsProvider)!.single));
      await _flush(tester);

      expect(c.read(nudgeQueueProvider), [RitualId.dailyPlanning]);

      await setClock(tester, nextAnchor.add(const Duration(minutes: 1)));
      expect(weeklyReviewBanner, findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });
}
