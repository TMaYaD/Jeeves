/// The Vacation providers over real preferences and a real database.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/vacation.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/vacation_provider.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

class _StubNotificationService extends NotificationService {
  _StubNotificationService() : super.forTesting();

  @override
  Future<void> cancelReminder(int id) async {}

  @override
  Future<void> cancelAll() async {}
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  late GtdDatabase db;
  late ProviderContainer c;
  late DateTime now;

  Future<void> open() async {
    db = GtdDatabase(NativeDatabase.memory());
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider
          .overrideWithValue(_StubNotificationService()),
      clockProvider.overrideWithValue(() => now),
    ]);
    addTearDown(db.close);
    addTearDown(c.dispose);
    await c.read(syncedPreferencesProvider.future);
  }

  /// Re-reads the silences against the clock as it is now.
  void tick() => c.invalidate(vacationSilencesProvider);

  group('set, change, cancel and end early', () {
    test('setting a Vacation stores it and makes a silence', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();

      await c.read(vacationActionsProvider).setVacation(
            DateTime.utc(2026, 12, 24),
            DateTime.utc(2027, 1, 2),
          );

      final vacations = c.read(vacationsProvider)!;
      expect(vacations, hasLength(1));
      expect(vacations.single.firstDay, DateTime.utc(2026, 12, 24));
      expect(vacations.single.lastDay, DateTime.utc(2027, 1, 2));
      expect(vacations.single.endedEarlyAt, isNull);

      final silence = c.read(vacationSilencesProvider)!.single;
      expect(silence.start, DateTime(2026, 12, 24, 8));
      expect(silence.end, DateTime(2027, 1, 3, 8));
    });

    test('the days are stored as the calendar days that were picked', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();

      await c.read(vacationActionsProvider).setVacation(
            DateTime(2026, 12, 24, 17, 30),
            DateTime(2026, 12, 26, 9),
          );

      final vacation = c.read(vacationsProvider)!.single;
      expect(vacation.firstDay, DateTime.utc(2026, 12, 24));
      expect(vacation.lastDay, DateTime.utc(2026, 12, 26));
    });

    test('the days can be changed before the Vacation starts', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();
      final actions = c.read(vacationActionsProvider);
      await actions.setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      final vacation = c.read(vacationsProvider)!.single;

      final changed = await actions.changeDays(
          vacation, DateTime.utc(2026, 12, 25), DateTime.utc(2027, 1, 3));

      expect(changed, VacationDaysChangeResult.changed);
      final stored = c.read(vacationsProvider)!.single;
      expect(stored.id, vacation.id, reason: 'a change keeps the Vacation');
      expect(stored.firstDay, DateTime.utc(2026, 12, 25));
      expect(stored.lastDay, DateTime.utc(2027, 1, 3));
    });

    test('a stale snapshot cannot change or recreate a Vacation', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();
      final actions = c.read(vacationActionsProvider);
      await actions.setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      final stale = c.read(vacationsProvider)!.single;

      // Another device moves the start earlier while the dialog is open.
      await c.read(syncedPreferencesProvider.notifier).set(
            vacationKey(stale.id),
            stale
                .copyWith(firstDay: DateTime.utc(2026, 12, 20))
                .toStored(),
          );
      now = DateTime(2026, 12, 20, 13);

      expect(
        await actions.changeDays(
            stale, DateTime.utc(2026, 12, 25), DateTime.utc(2027, 1, 3)),
        VacationDaysChangeResult.alreadyStarted,
        reason: 'the stored Vacation has already started',
      );
      expect(c.read(vacationsProvider)!.single.firstDay,
          DateTime.utc(2026, 12, 20));

      await actions.cancelOrEnd(stale);
      final stored = c.read(vacationsProvider)!.single;
      expect(stored.endedEarlyAt, now.toUtc(),
          reason: 'a running Vacation is ended, not deleted');
      expect(stored.firstDay, DateTime.utc(2026, 12, 20));
    });

    test('a stale snapshot cannot recreate a cancelled Vacation', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();
      final actions = c.read(vacationActionsProvider);
      await actions.setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      final stale = c.read(vacationsProvider)!.single;
      await c.read(syncedPreferencesProvider.notifier).remove(vacationKey(stale.id));

      expect(
        await actions.changeDays(
            stale, DateTime.utc(2026, 12, 25), DateTime.utc(2027, 1, 3)),
        VacationDaysChangeResult.cancelled,
      );
      await actions.cancelOrEnd(stale);

      expect(c.read(vacationsProvider), isEmpty);
    });

    test('the days cannot be changed once the Vacation has started', () async {
      now = DateTime(2026, 12, 24, 8);
      await open();
      final actions = c.read(vacationActionsProvider);
      await actions.setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      final vacation = c.read(vacationsProvider)!.single;

      final changed = await actions.changeDays(
          vacation, DateTime.utc(2026, 12, 26), DateTime.utc(2027, 1, 3));

      expect(changed, VacationDaysChangeResult.alreadyStarted);
      final stored = c.read(vacationsProvider)!.single;
      expect(stored.firstDay, DateTime.utc(2026, 12, 24));
      expect(stored.lastDay, DateTime.utc(2027, 1, 2));
    });

    test('cancelling before the start removes the Vacation', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();
      final actions = c.read(vacationActionsProvider);
      await actions.setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      final vacation = c.read(vacationsProvider)!.single;

      await actions.cancelOrEnd(vacation);

      expect(c.read(vacationsProvider), isEmpty);
      expect(c.read(vacationSilencesProvider), isEmpty);
    });

    test('ending early keeps the Vacation and stores the instant', () async {
      now = DateTime(2026, 12, 26, 9, 15);
      await open();
      final actions = c.read(vacationActionsProvider);
      await actions.setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      final vacation = c.read(vacationsProvider)!.single;

      await actions.cancelOrEnd(vacation);

      final stored = c.read(vacationsProvider)!.single;
      expect(stored.endedEarlyAt, now.toUtc());
      expect(stored.firstDay, DateTime.utc(2026, 12, 24),
          reason: 'the days stay, so the Habits story can read them');

      final silence = c.read(vacationSilencesProvider)!.single;
      expect(silence.end, now.toUtc());
      expect(c.read(onVacationProvider), isFalse,
          reason: 'ending early takes effect at once');
    });

    test('a past Vacation stays after a new one is set', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();
      final actions = c.read(vacationActionsProvider);
      await actions.setVacation(
          DateTime.utc(2026, 8, 1), DateTime.utc(2026, 8, 10));
      await actions.setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));

      final vacations = c.read(vacationsProvider)!;
      expect(vacations, hasLength(2));
      expect(vacations.first.firstDay, DateTime.utc(2026, 8, 1),
          reason: 'sorted by first day');
      expect(vacations.last.firstDay, DateTime.utc(2026, 12, 24));
      expect(c.read(currentVacationProvider)!.vacation.firstDay,
          DateTime.utc(2026, 12, 24),
          reason: 'the past one is over');
    });
  });

  group('onVacationProvider', () {
    test('is false one minute before the start', () async {
      now = DateTime(2026, 12, 24, 7, 59);
      await open();
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      tick();
      expect(c.read(onVacationProvider), isFalse);
    });

    test('is true at the start', () async {
      now = DateTime(2026, 12, 24, 8);
      await open();
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      tick();
      expect(c.read(onVacationProvider), isTrue);
    });

    test('is true one minute before the end', () async {
      now = DateTime(2027, 1, 3, 7, 59);
      await open();
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      tick();
      expect(c.read(onVacationProvider), isTrue);
    });

    test('is false at the end', () async {
      now = DateTime(2027, 1, 3, 8);
      await open();
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      tick();
      expect(c.read(onVacationProvider), isFalse);
    });

    test('is null while preferences load', () async {
      now = DateTime(2026, 12, 20, 12);
      db = GtdDatabase(NativeDatabase.memory());
      c = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(_StubNotificationService()),
        clockProvider.overrideWithValue(() => now),
      ]);
      addTearDown(db.close);
      addTearDown(c.dispose);

      expect(c.read(vacationsProvider), isNull);
      expect(c.read(vacationSilencesProvider), isNull);
      expect(c.read(onVacationProvider), isNull);
    });
  });

  group('reads', () {
    test('the silence follows the current Daily Planning time', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      expect(c.read(vacationSilencesProvider)!.single.start,
          DateTime(2026, 12, 24, 8));

      await c
          .read(focusSessionPlanningSettingsProvider.notifier)
          .setPlanningTime(const TimeOfDay(hour: 9, minute: 30));

      expect(c.read(vacationSilencesProvider)!.single.start,
          DateTime(2026, 12, 24, 9, 30));
    });

    test('a malformed row never hides a good one', () async {
      now = DateTime(2026, 12, 20, 12);
      await open();
      final actions = c.read(vacationActionsProvider);
      await actions.setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      await c
          .read(syncedPreferencesProvider.notifier)
          .set('vacation.broken', {'first_day': 'yesterday'});

      final vacations = c.read(vacationsProvider)!;
      expect(vacations, hasLength(1));
      expect(vacations.single.firstDay, DateTime.utc(2026, 12, 24));
    });

    test('an unrelated preference write does not rebuild the silences',
        () async {
      now = DateTime(2026, 12, 20, 12);
      await open();
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));

      final before = c.read(vacationSilencesProvider);
      await c.read(syncedPreferencesProvider.notifier).set('bypass_threshold', 42);
      final after = c.read(vacationSilencesProvider);

      expect(identical(before, after), isTrue,
          reason: 'every preference write would otherwise re-run every '
              'notification reconciler');
    });
  });
}
