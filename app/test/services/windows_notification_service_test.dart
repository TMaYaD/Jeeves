// bundle: alone — sets the process's time zone, which nothing puts back.
/// [NotificationService] on Windows, over a stand-in for its toast store
/// (issue #1474).
@TestOn('!browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/follow_up_notifications.dart';
import 'package:jeeves/services/habit_notification_response.dart';
import 'package:jeeves/services/habit_notifications.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/windows_toasts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import '../helpers/fake_action_center.dart';

const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeActionCenter center;
  late String zone;
  late List<NotificationResponse> responses;

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() {
    center = FakeActionCenter();
    zone = 'UTC';
    responses = [];
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    FlutterLocalNotificationsPlatform.instance = center;
    messenger.setMockMethodCallHandler(_timezoneChannel, (call) async => zone);
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_timezoneChannel, null);
  });

  tearDownAll(() {
    final original = originalPlatform;
    if (original != null) {
      FlutterLocalNotificationsPlatform.instance = original;
    }
  });

  Future<void> start() => NotificationService.initialize(
      onNotificationResponse: responses.add);

  final service = NotificationService.instance;
  final tomorrow = DateTime.now().add(const Duration(days: 1));

  final ritualIds = {
    for (final (i, ritual) in RitualId.values.indexed) ritual: 900 + i,
  };

  String ritualPayload(RitualId ritual) => ritualNotificationPayload(ritual,
      edge: tomorrow,
      snoozeMinutes: 10,
      fireAt: tomorrow,
      coveredUntil: tomorrow.add(const Duration(days: 7)));

  final duePayload = dueDateNotificationPayload('due', fireAt: tomorrow);
  final followUpPayload =
      followUpNotificationPayload('waiting', fireAt: tomorrow);
  String habitPayload(HabitNotificationAction action) =>
      habitNotificationPayload(
        firstHabitId: 'stretch',
        clockTimeHabitId: 'stretch',
        day: '2026-12-29',
        fireAt: tomorrow,
        action: action,
        signature: 'x',
      );
  const habitIds = {
    HabitNotificationAction.checkIn: 800,
    HabitNotificationAction.startFocus: 801,
    HabitNotificationAction.none: 802,
  };

  Future<void> scheduleEveryKind() async {
    await service.scheduleReminder(
        id: 700,
        title: 'Due',
        body: 'body',
        scheduledAt: tomorrow,
        payload: duePayload);
    await service.scheduleFollowUpNotification(
        id: 701,
        title: 'Follow up',
        body: 'body',
        scheduledAt: tomorrow,
        payload: followUpPayload);
    for (final MapEntry(key: action, value: id) in habitIds.entries) {
      await service.scheduleHabitNotification(
          id: id,
          title: 'Stretch',
          body: 'body',
          fireAt: tomorrow,
          payload: habitPayload(action),
          action: action);
    }
    for (final MapEntry(key: ritual, value: id) in ritualIds.entries) {
      await service.scheduleRitualNotification(
          id: id,
          ritual: ritual,
          fireAt: tomorrow,
          payload: ritualPayload(ritual));
    }
    await service.scheduleSprintEndNotification(
        endTime: tomorrow, taskTitle: 'Write');
    await service.scheduleBreakEndNotification(
        endTime: tomorrow, durationMinutes: 5);
  }

  group('start-up', () {
    test('the plugin starts with Jeeves\' identity', () async {
      await start();

      final settings = center.starts.single;
      expect(settings.appName, 'Jeeves');
      expect(settings.appUserModelId, 'loonyb.in.jeeves');
      expect(settings.guid, '2630b2a3-8c95-4417-bb03-ae57f6d1e3c6');
      expect(settings.groupName, 'jeeves');
    });

    test('a plugin that cannot start does not stop the app', () async {
      center.startFails = true;
      await expectLater(start(), completes);

      center
        ..startFails = false
        ..startThrows = true;
      await expectLater(start(), completes);
    });

    test('a time zone Windows cannot name does not stop the app', () async {
      await start();

      zone = 'Europe/Paris';
      expect(await NotificationService.instance.refreshLocalTimezone(), isTrue);
      zone = 'Etc/Unknown';
      expect(
          await NotificationService.instance.refreshLocalTimezone(), isFalse);
      expect(tz.local.name, 'Europe/Paris');

      // At start-up there is no earlier zone to keep.
      await expectLater(start(), completes);
    });

    test('a record of another type does not stop the app', () async {
      SharedPreferences.setMockInitialValues({'windows_toast_payloads': 7});

      await expectLater(start(), completes);

      await service.scheduleReminder(
          id: 700,
          title: 'Due',
          body: 'body',
          scheduledAt: tomorrow,
          payload: duePayload);
      expect((await service.dueDateNotificationsOnDevice()).pending, {700});
    });
  });

  // Each call is started before the one before it has finished, as the Snooze
  // handler and the Nudge scheduler do with a Ritual's one snooze toast.
  group('overlapping calls', () {
    Future<void> schedule(String payload, {DateTime? at}) =>
        service.scheduleReminder(
            id: 700,
            title: 'Due',
            body: 'body',
            scheduledAt: at ?? tomorrow,
            payload: payload);

    /// Every toast still held is recorded with [payload], also after a restart.
    Future<void> expectHeld(String payload) async {
      expect(center.scheduled.keys, [700]);
      expect(center.scheduled[700]!.payload, payload);
      await start();
      expect(center.scheduled.keys, [700], reason: 'discarded at restart');
      await (await SharedPreferences.getInstance()).reload();
      final record = WindowsToastPayloadRecord();
      await record.load();
      expect(record.payloadOf(700), payload);
    }

    Future<void> expectNothing() async {
      expect(center.scheduled, isEmpty);
      final record = WindowsToastPayloadRecord();
      await record.load();
      expect(record.payloadOf(700), isNull);
    }

    test('a cancel after a schedule leaves nothing', () async {
      await start();

      await Future.wait(
          [schedule(duePayload), service.cancelReminder(700)]);

      await expectNothing();
    });

    test('a schedule after a cancel keeps its payload', () async {
      await start();
      await schedule(duePayload);

      await Future.wait(
          [service.cancelReminder(700), schedule(followUpPayload)]);

      await expectHeld(followUpPayload);
    });

    test('a cancel of everything after a schedule leaves nothing', () async {
      await start();

      await Future.wait([schedule(duePayload), service.cancelAll()]);

      await expectNothing();
    });

    test('a failed replacement does not undo a later one', () async {
      await start();
      await schedule(duePayload);

      final failed = expectLater(
          schedule('unused', at: DateTime(2000)), throwsArgumentError);
      await Future.wait([failed, schedule(followUpPayload)]);

      await expectHeld(followUpPayload);
    });
  });

  group('toasts', () {
    test('each kind is scheduled with its buttons', () async {
      await start();

      await scheduleEveryKind();

      expect(center.scheduled.keys, hasLength(10));
      expect(center.buttonLabels(ritualIds[RitualId.dailyPlanning]!),
          ['Open', 'Snooze', 'Skip today']);
      expect(center.buttonLabels(ritualIds[RitualId.eveningShutdown]!),
          ['Open', 'Snooze', 'Skip today']);
      expect(center.buttonLabels(ritualIds[RitualId.weeklyReview]!),
          ['Start Review', 'Snooze', 'Skip this week']);
      expect(center.buttonLabels(800), ['Check in']);
      expect(center.buttonLabels(801), ['Start Focus']);
      for (final id in [802, 700, 701, 2, 3]) {
        expect(center.buttonLabels(id), isEmpty, reason: '$id');
      }

      final planning = ritualIds[RitualId.dailyPlanning]!;
      center
        ..pressButton(planning, 'Open')
        ..pressButton(planning, 'Snooze')
        ..pressButton(800, 'Check in')
        ..click(700);
      expect([for (final r in responses) (r.actionId, r.payload)], [
        (kNotificationActionOpen, ''),
        (kNotificationActionSnooze, ritualPayload(RitualId.dailyPlanning)),
        (
          kNotificationActionHabitCheckIn,
          habitPayload(HabitNotificationAction.checkIn)
        ),
        (null, duePayload),
      ]);
    });

    test('each kind is recognised, scheduled and shown, and cancelled',
        () async {
      await start();
      await scheduleEveryKind();

      Future<void> expectRecognised({required bool delivered}) async {
        final due = await service.dueDateNotificationsOnDevice();
        final followUp = await service.followUpNotificationsOnDevice();
        final habits = await service.habitNotificationsOnDevice();
        expect(delivered ? due.delivered : due.pending, {700});
        expect(delivered ? followUp.delivered : followUp.pending, {701});
        expect(delivered ? habits.delivered : habits.pending,
            habitIds.values.toSet());
        final rituals = delivered
            ? [for (final r in await service.deliveredRitualNotifications()) r.id]
            : [for (final r in await service.pendingRitualNotifications()) r.id];
        expect(rituals.toSet(), ritualIds.values.toSet());
      }

      await expectRecognised(delivered: false);
      expect((await service.habitNotificationsOnDevice()).pendingPayloads[800],
          habitPayload(HabitNotificationAction.checkIn));

      center.scheduled.keys.toList().forEach(center.deliver);
      await expectRecognised(delivered: true);

      for (final id in [700, 701, ...habitIds.values, ...ritualIds.values]) {
        await service.cancelReminder(id);
      }
      await service.cancelSprintNotifications();
      expect(center.scheduled, isEmpty);
      expect(center.shown, isEmpty);

      await scheduleEveryKind();
      await service.cancelAll();
      expect(center.scheduled, isEmpty);
      final record = WindowsToastPayloadRecord();
      await record.load();
      expect(record.payloadOf(700), isNull);
    });

    test('a toast that cannot be replaced keeps what it was for', () async {
      await start();
      await service.scheduleReminder(
          id: 700,
          title: 'Due',
          body: 'body',
          scheduledAt: tomorrow,
          payload: duePayload);

      await expectLater(
          service.scheduleReminder(
              id: 700,
              title: 'Due',
              body: 'body',
              scheduledAt: DateTime(2000),
              payload: followUpPayload),
          throwsArgumentError);

      expect((await service.dueDateNotificationsOnDevice()).pending, {700});
    });

    test('a toast Windows failed to remove is still recognised', () async {
      await start();
      await scheduleEveryKind();
      center.removalFails = true;

      await service.cancelReminder(700);
      expect((await service.dueDateNotificationsOnDevice()).pending, {700});
      await service.cancelAll();
      expect((await service.dueDateNotificationsOnDevice()).pending, {700});
      expect((await service.followUpNotificationsOnDevice()).pending, {701});

      center.removalFails = false;
      await service.cancelReminder(700);
      expect(center.scheduled.keys, isNot(contains(700)));
    });

    test('a toast nothing is known about is removed at start', () async {
      await start();
      await scheduleEveryKind();
      center.deliver(700);
      final record = WindowsToastPayloadRecord();
      await record.load();
      await record.remove(700);
      await record.remove(701);
      await record.put(999, 'gone');

      await start();

      expect(center.shown.keys, isNot(contains(700)));
      expect(center.scheduled.keys, isNot(contains(701)));
      expect(center.scheduled.keys, contains(800));
      await record.load();
      expect(record.payloadOf(999), isNull);
      expect(record.payloadOf(800), isNotNull);
    });

    test('a Snooze that started the app keeps the toast it sets', () async {
      final planning = RitualId.dailyPlanning;
      final handled = <Future<void>>[];
      center.launchPress = windowsToastButtonArguments(
          kNotificationActionSnooze, ritualPayload(planning));

      await NotificationService.initialize(
          onNotificationResponse: (response) {
        handled.add(handleNotificationResponse(response,
            service: service, navigate: (_) {}));
      });
      await Future.wait(handled);

      final snoozeId = ritualSnoozeNotificationId(planning);
      expect(handled, hasLength(1));
      expect(center.scheduled.keys, [snoozeId]);
      expect([for (final r in await service.pendingRitualNotifications()) r.id],
          [snoozeId]);
    });

    test('a clean-up that fails still passes the presses on', () async {
      center
        ..launchPress = 'focus'
        ..failNextListing = true;

      await expectLater(start(), completes);

      expect([for (final r in responses) r.payload], ['focus']);
    });

    test('after a failed start, stopping a Sprint still works', () async {
      center.startFails = true;
      await start();

      await expectLater(service.cancelSprintNotifications(), completes);
      await expectLater(service.cancelReminder(700), completes);
      await expectLater(service.cancelAll(), completes);
      expect((await service.dueDateNotificationsOnDevice()).pending, isEmpty);
      expect(await service.pendingRitualNotifications(), isEmpty);
      expect(await service.deliveredRitualNotifications(), isEmpty);
    });
  });

  group('presses', () {
    test('a click and each button arrive as on the other platforms', () async {
      await start();

      center
        ..press('focus')
        ..press(windowsToastButtonArguments(
            kNotificationActionSnooze, 'nudge:daily|at=1'))
        ..press(windowsToastButtonArguments(kNotificationActionOpen, ''));

      expect([for (final r in responses) (r.actionId, r.payload)], [
        (null, 'focus'),
        (kNotificationActionSnooze, 'nudge:daily|at=1'),
        (kNotificationActionOpen, ''),
      ]);
    });

    test('presses made while starting arrive afterwards, in order, once each',
        () async {
      center
        ..launchPress = windowsToastButtonArguments(
            kNotificationActionHabitCheckIn, 'habit:a')
        ..duringStart = () {
          center.press('focus');
          expect(responses, isEmpty, reason: 'still starting');
        };

      await start();
      // As `main()` does after starting.
      final launch = await NotificationService.instance.getLaunchDetails();

      expect(launch, isNull);
      expect([for (final r in responses) (r.actionId, r.payload)], [
        (kNotificationActionHabitCheckIn, 'habit:a'),
        (null, 'focus'),
      ]);
    });
  });
}
