/// Journey: an Outcome's due date drives a notification at 09:00 local on the
/// due day, through the real database and DAO write paths. The OS is replaced
/// by [FakeOsNotifications], which keeps its pending set in memory — so these
/// tests prove what the app hands to the notification service, not Android's
/// alarm delivery.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/vacation.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/vacation_provider.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

class _Pending {
  _Pending(this.title, this.body, this.fireAt, this.payload);
  final String title;
  final String body;
  final DateTime fireAt;
  final String? payload;
}

class FakeOsNotifications extends NotificationService {
  FakeOsNotifications() : super.forTesting();

  final pending = <int, _Pending>{};
  String? deviceZone;

  @override
  Future<void> scheduleReminder({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) async {
    scheduleCount++;
    pending[id] = _Pending(title, body, scheduledAt, payload);
  }

  @override
  Future<void> cancelReminder(int id) async {
    pending.remove(id);
    delivered.remove(id);
  }

  /// Notifications that already fired and sit in the tray.
  final delivered = <int>{};

  /// Runs while the device query is in flight, before its answer is read.
  Future<void> Function()? duringDeviceQuery;
  var scheduleCount = 0;

  @override
  Future<
      ({
        Set<int> pending,
        Map<int, int> pendingFireAtMillis,
        Set<int> delivered
      })> dueDateNotificationsOnDevice() async {
    await duringDeviceQuery?.call();
    return (
        pending: pending.keys.toSet(),
        pendingFireAtMillis: {
          for (final e in pending.entries)
            if (fireAtMillisFromNotificationPayload(e.value.payload) != null)
              e.key: fireAtMillisFromNotificationPayload(e.value.payload)!,
        },
        delivered: delivered.toSet(),
      );
  }

  @override
  Future<bool> refreshLocalTimezone() async {
    final zone = deviceZone;
    if (zone == null || zone == tz.local.name) return false;
    tz.setLocalLocation(tz.getLocation(zone));
    return true;
  }
}

DateTime _dueDay(tz.Location location, int y, int m, int d) =>
    DateTime.fromMillisecondsSinceEpoch(
      tz.TZDateTime(location, y, m, d).millisecondsSinceEpoch,
      isUtc: true,
    );

void main() {
  setUpAll(() {
    configureSqliteForTests();
    tz_data.initializeTimeZones();
  });

  late tz.Location kolkata;
  late GtdDatabase db;
  late FakeOsNotifications os;
  late DueDateNotificationReconciler reconciler;
  var now = DateTime.utc(2026, 11, 10, 6); // 11:30 in Kolkata.

  DueDateNotificationReconciler startReconciler() =>
      DueDateNotificationReconciler(
        notifications: os,
        outcomes: db.todoDao.watchDueDateNotificationCandidates(),
        now: () => now,
      )..start(listenToLifecycle: false);

  /// Lets the Drift stream emit and the reconciler finish, twice over so an
  /// emission triggered by the first pass is also settled.
  Future<void> settle() async {
    for (var i = 0; i < 2; i++) {
      await pumpEventQueue();
      await reconciler.settled();
    }
  }

  Future<void> insert(String id, {DateTime? dueDate}) =>
      db.todoDao.insertOutcome(
          id: id, title: 'Title $id', userId: 'local', dueDate: dueDate);

  setUp(() {
    now = DateTime.utc(2026, 11, 10, 6);
    kolkata = tz.getLocation('Asia/Kolkata');
    tz.setLocalLocation(kolkata);
    db = GtdDatabase(NativeDatabase.memory());
    os = FakeOsNotifications()..deviceZone = 'Asia/Kolkata';
    reconciler = startReconciler();
  });

  tearDown(() async {
    reconciler.dispose();
    await db.close();
  });

  test('a due date produces one notification at 09:00 on the due day',
      () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();

    expect(os.pending, hasLength(1));
    final scheduled = os.pending[dueDateNotificationId('a')]!;
    expect(scheduled.title, 'Title a');
    expect(scheduled.body, 'Due today');
    expect(
        scheduled.payload,
        dueDateNotificationPayload('a', fireAt: scheduled.fireAt));
    expect(scheduled.fireAt.isAtSameMomentAs(tz.TZDateTime(kolkata, 2026, 11, 20, 9)),
        isTrue);
  });

  test('changing the due date replaces the notification', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    await db.todoDao.rescheduleTask('a', _dueDay(kolkata, 2026, 11, 25));
    await settle();

    expect(os.pending, hasLength(1));
    expect(
        os.pending.values.single.fireAt
            .isAtSameMomentAs(tz.TZDateTime(kolkata, 2026, 11, 25, 9)),
        isTrue);
  });

  test('renaming the Outcome updates the notification title', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    await db.todoDao.updateFields('a', title: 'Renamed');
    await settle();

    expect(os.pending.values.single.title, 'Renamed');
  });

  test('clearing the due date cancels it', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    await db.todoDao.updateFields('a', clearDueDate: true);
    await settle();

    expect(os.pending, isEmpty);
  });

  test('completing cancels it', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    await db.todoDao.markDone('a');
    await settle();

    expect(os.pending, isEmpty);
  });

  test('trashing cancels it', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    await db.todoDao.setIntent('a', Intent.trash);
    await settle();

    expect(os.pending, isEmpty);
  });

  test('deleting cancels it', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    await db.todoDao.deleteOutcome('a');
    await settle();

    expect(os.pending, isEmpty);
  });

  test('an Outcome with no due date gets none', () async {
    await insert('a');
    await settle();

    expect(os.pending, isEmpty);
  });

  test('after a restart the pending set matches the database', () async {
    await insert('keep', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await insert('lost', dueDate: _dueDay(kolkata, 2026, 11, 21));
    await settle();

    // App closes. The OS lost one notification, and another Outcome was
    // deleted (say, by sync) while the app was not running.
    reconciler.dispose();
    os.pending.remove(dueDateNotificationId('lost'));
    os.pending[dueDateNotificationId('orphan')] = _Pending(
        'Gone', 'Due today', now.add(const Duration(days: 3)), 'outcome:orphan');

    reconciler = startReconciler();
    await settle();

    expect(os.pending.keys.toSet(), {
      dueDateNotificationId('keep'),
      dueDateNotificationId('lost'),
    });
  });

  test('moving the due date into the past cancels the old alarm', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    await db.todoDao.rescheduleTask('a', _dueDay(kolkata, 2026, 11, 10));
    await settle();

    expect(os.pending, isEmpty);
  });

  test('after a restart an alarm for a past due date is cancelled', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    reconciler.dispose();
    // Edited into the past by another run of the app, which died before it
    // could cancel.
    await db.todoDao.rescheduleTask('a', _dueDay(kolkata, 2026, 11, 10));

    reconciler = startReconciler();
    await settle();

    expect(os.pending, isEmpty);
  });

  test('a delivered notification stays while its Outcome is overdue and open',
      () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
    os.delivered.add(dueDateNotificationId('a'));
    reconciler.dispose();
    reconciler = startReconciler();
    await settle();

    expect(os.delivered, {dueDateNotificationId('a')});

    await db.todoDao.markDone('a');
    await settle();
    expect(os.delivered, isEmpty);
  });

  test('a late alarm past 09:00 is still cancelled when the date moves back',
      () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
    now = DateTime.utc(2026, 11, 9, 6);
    reconciler.dispose();
    reconciler = startReconciler();
    await settle();
    expect(os.pending, hasLength(1));

    // 09:01 on the due day: the OS has not delivered the alarm yet.
    now = DateTime.utc(2026, 11, 10, 3, 31);
    await db.todoDao.rescheduleTask('a', _dueDay(kolkata, 2026, 11, 9));
    await settle();

    expect(os.pending, isEmpty);
    expect(os.delivered, isEmpty);
  });

  test('an unchanged alarm still pending after 09:00 survives a resume',
      () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
    now = DateTime.utc(2026, 11, 9, 6);
    reconciler.dispose();
    reconciler = startReconciler();
    await settle();
    final id = dueDateNotificationId('a');
    expect(os.pending, hasLength(1));

    // 09:01 on the due day: the OS has not delivered the alarm yet.
    now = DateTime.utc(2026, 11, 10, 3, 31);
    await reconciler.onResumed();
    await settle();
    expect(os.pending.keys, [id]);

    // An unrelated Outcome write must not cancel it either.
    await insert('b');
    await settle();
    expect(os.pending.keys, [id]);

    // After a restart (no in-memory tracking) it still survives.
    reconciler.dispose();
    reconciler = startReconciler();
    await settle();
    expect(os.pending.keys, [id]);
  });

  test('an alarm seen as both pending and delivered stays in the tray',
      () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
    final id = dueDateNotificationId('a');
    final firedAt =
        dueDateNotificationFireAt(_dueDay(kolkata, 2026, 11, 10), kolkata);
    os.pending[id] = _Pending('Title a', 'Due today', firedAt,
        dueDateNotificationPayload('a', fireAt: firedAt));
    os.delivered.add(id);
    reconciler.dispose();
    reconciler = startReconciler();
    await settle();

    expect(os.delivered, {id});
  });

  test('an alarm firing while the device query is in flight keeps its tray entry',
      () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
    final id = dueDateNotificationId('a');
    final firesAt =
        dueDateNotificationFireAt(_dueDay(kolkata, 2026, 11, 10), kolkata);
    os.pending[id] = _Pending('Title a', 'Due today', firesAt,
        dueDateNotificationPayload('a', fireAt: firesAt));
    reconciler.dispose();
    now = DateTime.utc(2026, 11, 10, 3, 29, 59); // 08:59:59 in Kolkata.
    await settle(); // OS state is settled before the racing pass.
    os.scheduleCount = 0;
    os.duringDeviceQuery = () async {
      // 09:00 passes mid-query; the alarm fires and is seen in both sets.
      now = DateTime.utc(2026, 11, 10, 3, 30, 1);
      os.delivered.add(id);
      os.duringDeviceQuery = null;
    };
    reconciler = startReconciler();
    await settle();

    expect(os.delivered, {id});
    expect(os.pending.keys, [id]);
    expect(os.scheduleCount, 0);
  });

  test('an old tray entry does not hide a newer pending alarm gone obsolete',
      () async {
    // Delivered on Nov 10, then rescheduled to Nov 20: the tray entry and the
    // pending alarm share the Outcome's notification id.
    now = DateTime.utc(2026, 11, 11, 6);
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 9));
    final id = dueDateNotificationId('a');
    final newerFireAt =
        dueDateNotificationFireAt(_dueDay(kolkata, 2026, 11, 20), kolkata);
    os.pending[id] = _Pending('Title a', 'Due today', newerFireAt,
        dueDateNotificationPayload('a', fireAt: newerFireAt));
    os.delivered.add(id);

    // The date is now in the past; both observations are present at startup.
    reconciler.dispose();
    reconciler = startReconciler();
    await settle();

    expect(os.pending, isEmpty);
  });

  test('delivered, then rescheduled ahead, then rescheduled into the past',
      () async {
    final id = dueDateNotificationId('a');
    now = DateTime.utc(2026, 11, 9, 6);
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
    await settle();
    expect(os.pending.keys, [id]);

    // 09:00 on Nov 10: the alarm fires; it leaves the pending set and sits in
    // the tray.
    now = DateTime.utc(2026, 11, 10, 4);
    os.pending.remove(id);
    os.delivered.add(id);
    await reconciler.onResumed();
    await settle();
    expect(os.delivered, {id});

    // Rescheduled ahead: the stale "Due today" leaves the tray and the new
    // alarm is pending.
    await db.todoDao.rescheduleTask('a', _dueDay(kolkata, 2026, 11, 20));
    await settle();
    expect(os.pending.keys, [id]);
    expect(os.delivered, isEmpty);

    // Rescheduled into the past while the reconciler keeps running.
    now = DateTime.utc(2026, 11, 11, 6);
    await db.todoDao.rescheduleTask('a', _dueDay(kolkata, 2026, 11, 9));
    await settle();
    expect(os.pending, isEmpty);

    // Same state after a restart with both observations present.
    final newerFireAt =
        dueDateNotificationFireAt(_dueDay(kolkata, 2026, 11, 20), kolkata);
    os.pending[id] = _Pending('Title a', 'Due today', newerFireAt,
        dueDateNotificationPayload('a', fireAt: newerFireAt));
    reconciler.dispose();
    reconciler = startReconciler();
    await settle();
    expect(os.pending, isEmpty);
  });

  test('an alarm the OS dropped is scheduled again on the next write',
      () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();
    expect(os.pending, hasLength(1));

    os.pending.clear();
    await insert('b');
    await settle();

    expect(os.pending.keys, [dueDateNotificationId('a')]);
  });

  test('a timezone change is picked up on the next resume', () async {
    await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 20));
    await settle();

    // The device travels to Los Angeles; the next resume re-reads the zone.
    os.deviceZone = 'America/Los_Angeles';
    await reconciler.onResumed();
    await settle();

    final la = tz.getLocation('America/Los_Angeles');
    // The due day is read in the zone the device is now in.
    expect(
        os.pending.values.single.fireAt
            .isAtSameMomentAs(tz.TZDateTime(la, 2026, 11, 19, 9)),
        isTrue);
  });

  group('a Vacation', () {
    /// Away from [firstDay] to [lastDay] of November, quiet from 08:00 on the
    /// first day to 08:00 on the day after the last.
    VacationSilence silence(int firstDay, int lastDay) => VacationSilence(
          vacation: Vacation(
            id: 'v',
            firstDay: DateTime.utc(2026, 11, firstDay),
            lastDay: DateTime.utc(2026, 11, lastDay),
          ),
          start: tz.TZDateTime(kolkata, 2026, 11, firstDay, 8),
          end: tz.TZDateTime(kolkata, 2026, 11, lastDay + 1, 8),
        );

    test('an alarm inside the Vacation is cancelled when it is set; one due '
        'after it keeps its alarm; cancelling brings it back', () async {
      await insert('inside', dueDate: _dueDay(kolkata, 2026, 11, 21));
      await insert('after', dueDate: _dueDay(kolkata, 2026, 11, 25));
      await settle();
      expect(os.pending.keys.toSet(),
          {dueDateNotificationId('inside'), dueDateNotificationId('after')});

      reconciler.updateSilences([silence(20, 22)]);
      await settle();
      expect(os.pending.keys.toSet(), {dueDateNotificationId('after')});

      reconciler.updateSilences(const []);
      await settle();
      expect(os.pending.keys.toSet(),
          {dueDateNotificationId('inside'), dueDateNotificationId('after')});
    });

    test('a late pending alarm from 09:00 today is cancelled when a Vacation '
        'starting today is set', () async {
      await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
      now = DateTime.utc(2026, 11, 9, 6);
      reconciler.dispose();
      reconciler = startReconciler();
      await settle();
      expect(os.pending, hasLength(1));

      // 09:01 on the due day: the OS has not delivered the alarm yet.
      now = DateTime.utc(2026, 11, 10, 3, 31);
      reconciler.updateSilences([silence(10, 12)]);
      await settle();

      expect(os.pending, isEmpty);
    });

    test('a late pending alarm from before the Vacation is cancelled while '
        'the Vacation is active', () async {
      await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
      now = DateTime.utc(2026, 11, 9, 6);
      reconciler.dispose();
      reconciler = startReconciler();
      await settle();
      expect(os.pending, hasLength(1));

      // 09:02 on the due day: the 09:00 alarm is still pending and the
      // Vacation started one minute after its recorded fire time.
      now = DateTime.utc(2026, 11, 10, 3, 32);
      reconciler.updateSilences([
        VacationSilence(
          vacation: Vacation(
            id: 'v',
            firstDay: DateTime.utc(2026, 11, 10),
            lastDay: DateTime.utc(2026, 11, 12),
          ),
          start: tz.TZDateTime(kolkata, 2026, 11, 10, 9, 1),
          end: tz.TZDateTime(kolkata, 2026, 11, 13, 8),
        ),
      ]);
      await settle();

      expect(os.pending, isEmpty);
    });

    test('candidates changed during the device query keep a delivered alarm',
        () async {
      final id = dueDateNotificationId('a');
      final today = _dueDay(kolkata, 2026, 11, 10);
      final firesAt = dueDateNotificationFireAt(today, kolkata);
      await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 11));
      os.pending[id] = _Pending('Title a', 'Due today', firesAt,
          dueDateNotificationPayload('a', fireAt: firesAt));
      now = DateTime.utc(2026, 11, 10, 3, 29, 59); // 08:59:59 in Kolkata.
      reconciler.dispose();
      os.duringDeviceQuery = () async {
        // Sync restores today's due date while the query is in flight, and
        // the OS delivers the alarm before answering.
        await db.todoDao.rescheduleTask('a', today);
        now = DateTime.utc(2026, 11, 10, 3, 30, 1);
        os.pending.remove(id);
        os.delivered.add(id);
        os.duringDeviceQuery = null;
        await pumpEventQueue();
      };
      reconciler = startReconciler();
      await settle();

      expect(os.delivered, {id},
          reason: 'the latest candidates say this notification is still due');
    });

    test('nothing is reconciled until the candidates have emitted', () async {
      reconciler.dispose();
      final outcomes = StreamController<List<Todo>>();
      addTearDown(outcomes.close);
      final waiting = DueDateNotificationReconciler(
        notifications: os,
        outcomes: outcomes.stream,
        now: () => now,
        silences: null,
      )..start(listenToLifecycle: false);
      addTearDown(waiting.dispose);
      final id = dueDateNotificationId('waiting');
      await os.scheduleReminder(
        id: id,
        title: 'Title waiting',
        body: 'Due today',
        scheduledAt: tz.TZDateTime(kolkata, 2026, 11, 20, 9),
        payload: dueDateNotificationPayload(
          'waiting',
          fireAt: tz.TZDateTime(kolkata, 2026, 11, 20, 9),
        ),
      );

      waiting.updateSilences(const []);
      await waiting.settled();

      expect(os.pending.keys, [id],
          reason: 'an empty candidate list is different from no emission yet');

      outcomes.add(const []);
      await pumpEventQueue();
      await waiting.settled();

      expect(os.pending, isEmpty);
    });

    test('a delivered notification inside the Vacation leaves the tray',
        () async {
      await insert('a', dueDate: _dueDay(kolkata, 2026, 11, 10));
      os.delivered.add(dueDateNotificationId('a'));
      reconciler.dispose();
      reconciler = startReconciler();
      await settle();
      expect(os.delivered, {dueDateNotificationId('a')});

      reconciler.updateSilences([silence(10, 12)]);
      await settle();

      expect(os.delivered, isEmpty);
    });

    test('through the real provider, a Vacation in preferences cancels the '
        'alarm', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final ownDb = GtdDatabase(NativeDatabase.memory());
      final ownOs = FakeOsNotifications()..deviceZone = 'Asia/Kolkata';
      // The reconciler's clock, and what the due date and the Vacation count
      // from.
      final today = DateTime(2026, 11, 23, 12);
      final container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(ownDb),
        notificationServiceProvider.overrideWithValue(ownOs),
        clockProvider.overrideWithValue(() => today),
      ]);
      addTearDown(() async {
        container.dispose();
        await ownDb.close();
      });
      await container.read(syncedPreferencesProvider.future);

      await ownDb.todoDao.insertOutcome(
        id: 'p',
        title: 'Title p',
        userId: 'local',
        dueDate: _dueDay(kolkata, today.year, today.month, today.day + 2),
      );

      // The app always has something else reading the silences (the Banner
      // gate, the Ritual planner); a provider nothing watches is not kept
      // fresh, and this reconciler's listener would never see the Vacation.
      container.listen(vacationSilencesProvider, (_, _) {});
      final providerReconciler =
          container.read(dueDateNotificationReconcilerProvider)!;
      // The silences reach the reconciler through a provider rebuild, so give
      // the whole chain several turns before judging the OS state.
      Future<void> settleProvider() async {
        for (var i = 0; i < 10; i++) {
          await pumpEventQueue();
          await providerReconciler.settled();
        }
      }

      await settleProvider();
      expect(ownOs.pending.keys, contains(dueDateNotificationId('p')));

      await container.read(vacationActionsProvider).setVacation(
            DateTime.utc(today.year, today.month, today.day + 1),
            DateTime.utc(today.year, today.month, today.day + 3),
          );
      await settleProvider();

      expect(ownOs.pending.keys, isNot(contains(dueDateNotificationId('p'))));
    });
  });
}
