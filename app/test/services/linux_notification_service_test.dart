// bundle: alone — sets the process's time zone, which nothing puts back.
/// What [NotificationService] does on Linux (issue #1467): it holds each
/// reminder itself and shows it over D-Bus, here to a test server on a real
/// bus.
@TestOn('!browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/follow_up_notifications.dart';
import 'package:jeeves/services/habit_notifications.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_notification_server.dart';

const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');

/// Far enough ahead to be in the future when it is read, close enough to wait.
const _soon = Duration(milliseconds: 400);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestNotificationServer server;
  late String timezone;

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = NotificationService.instance;
  final responses = <NotificationResponse>[];

  Future<void> start() => NotificationService.initialize(
      onNotificationResponse: responses.add);

  setUpAll(() {
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() async {
    responses.clear();
    timezone = 'UTC';
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FlutterLocalNotificationsPlatform.instance =
        LinuxFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => timezone);
    SharedPreferences.setMockInitialValues({});
    server = await TestNotificationServer.start();
    await service.configureLinux(busAddress: server.address);
    await start();
  });

  tearDown(() async {
    await service.configureLinux();
    await server.close();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_timezoneChannel, null);
  });

  tearDownAll(() {
    final original = originalPlatform;
    if (original != null) {
      FlutterLocalNotificationsPlatform.instance = original;
    }
  });

  Future<void> until(bool Function() condition) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('never happened');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Schedules, then follows the one notification from pending to closed.
  Future<TestNotification> follow({
    required Future<void> Function(DateTime at) schedule,
    required Future<Set<int>> Function() pending,
    required Future<Set<int>> Function() delivered,
    required Future<void> Function(int id) cancel,
    required int id,
  }) async {
    await schedule(DateTime.now().add(_soon));
    expect(await pending(), {id});
    expect(await delivered(), isEmpty);
    expect(server.notifications, isEmpty);

    await until(() => server.open.isNotEmpty);
    expect(await pending(), isEmpty);
    expect(await delivered(), {id});
    final shown = server.notifications.single;

    await cancel(id);
    await until(() => server.open.isEmpty);
    expect(await delivered(), isEmpty);
    return shown;
  }

  test('a due-date reminder', () async {
    final shown = await follow(
      id: 11,
      schedule: (at) => service.scheduleReminder(
        id: 11,
        title: 'File the return',
        body: kDueDateNotificationBody,
        scheduledAt: at,
        payload: dueDateNotificationPayload('a', fireAt: at),
      ),
      pending: () async => (await service.dueDateNotificationsOnDevice()).pending,
      delivered: () async =>
          (await service.dueDateNotificationsOnDevice()).delivered,
      cancel: service.cancelReminder,
    );

    expect(shown.title, 'File the return');
    expect(shown.body, kDueDateNotificationBody);
    expect(shown.buttons, isEmpty);
  });

  test('one the user sends away is no longer delivered', () async {
    final at = DateTime.now().add(_soon);
    await service.scheduleReminder(
      id: 14,
      title: 'File the return',
      body: kDueDateNotificationBody,
      scheduledAt: at,
      payload: dueDateNotificationPayload('a', fireAt: at),
    );
    await until(() => server.open.isNotEmpty);
    expect(
        (await service.dueDateNotificationsOnDevice()).delivered, {14});

    await server.dismiss(server.open.single);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect((await service.dueDateNotificationsOnDevice()).delivered, isEmpty);
  });

  test('a follow-up reminder', () async {
    final shown = await follow(
      id: 12,
      schedule: (at) => service.scheduleFollowUpNotification(
        id: 12,
        title: 'The signed lease',
        body: 'Follow up today',
        scheduledAt: at,
        payload: followUpNotificationPayload('b', fireAt: at),
      ),
      pending: () async =>
          (await service.followUpNotificationsOnDevice()).pending,
      delivered: () async =>
          (await service.followUpNotificationsOnDevice()).delivered,
      cancel: service.cancelReminder,
    );

    expect(shown.title, 'The signed lease');
    expect(shown.buttons, isEmpty);
  });

  for (final (action, buttons) in [
    (
      HabitNotificationAction.checkIn,
      {kNotificationActionHabitCheckIn: 'Check in'}
    ),
    (
      HabitNotificationAction.startFocus,
      {kNotificationActionHabitStartFocus: 'Start Focus'}
    ),
    (HabitNotificationAction.none, <String, String>{}),
  ]) {
    test('a Habit reminder whose action is ${action.name}', () async {
      final shown = await follow(
        id: 13,
        schedule: (at) => service.scheduleHabitNotification(
          id: 13,
          title: 'Stretch',
          body: 'Now',
          fireAt: at,
          payload: '${kHabitNotificationPayloadPrefix}h',
          action: action,
        ),
        pending: () async => (await service.habitNotificationsOnDevice()).pending,
        delivered: () async =>
            (await service.habitNotificationsOnDevice()).delivered,
        cancel: service.cancelReminder,
      );

      expect(shown.buttons, buttons);
    });
  }

  for (final (ritual, buttons) in [
    (
      RitualId.dailyPlanning,
      {
        kNotificationActionOpen: 'Open',
        kNotificationActionSnooze: 'Snooze',
        kNotificationActionSkip: 'Skip today',
      }
    ),
    (
      RitualId.eveningShutdown,
      {
        kShutdownNotificationActionOpen: 'Open',
        kShutdownNotificationActionSnooze: 'Snooze',
        kShutdownNotificationActionSkip: 'Skip today',
      }
    ),
    (
      RitualId.weeklyReview,
      {
        kPeriodicReviewActionOpen: 'Start Review',
        kPeriodicReviewActionSnooze: 'Snooze',
        kPeriodicReviewActionSkip: 'Skip this week',
      }
    ),
  ]) {
    test('a ${ritual.name} reminder', () async {
      final shown = await follow(
        id: 14,
        schedule: (at) => service.scheduleRitualNotification(
          id: 14,
          ritual: ritual,
          fireAt: at,
          payload: ritualNotificationPayload(ritual,
              edge: at, snoozeMinutes: 10, fireAt: at),
        ),
        pending: () async => {
          for (final held in await service.pendingRitualNotifications()) held.id,
        },
        delivered: () async => {
          for (final held in await service.deliveredRitualNotifications())
            held.id,
        },
        cancel: service.cancelReminder,
      );

      expect(shown.buttons, buttons);
      expect(shown.hints.keys, isNot(contains('sound-name')));
    });
  }

  test('the Sprint and Break ends ring, and are taken back', () async {
    final endTime = DateTime.now().add(_soon);
    await service.scheduleSprintEndNotification(
        endTime: endTime, taskTitle: 'Fix <b>');
    await service.scheduleBreakEndNotification(
        endTime: endTime, durationMinutes: 5);
    await until(() => server.open.length == 2);

    expect(server.notifications.map((sent) => sent.title),
        ['Sprint complete!', 'Break over — back to it!']);
    expect(server.notifications.first.body, contains('Fix &lt;b&gt;'));
    for (final sent in server.notifications) {
      expect(sent.hints['sound-name']!.asString(), 'complete');
      expect(sent.buttons, isEmpty);
    }

    await service.cancelSprintNotifications();
    await until(() => server.open.isEmpty);
  });

  test('the ongoing Focus notification is never sent', () async {
    await service.showFocusNotification(title: 'Focus', body: 'Write');
    await service.cancelFocusNotification();
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(server.notifications, isEmpty);
  });

  test('cancelling everything closes what is shown', () async {
    await service.scheduleReminder(
        id: 1,
        title: 'One',
        body: 'b',
        scheduledAt: DateTime.now().add(_soon));
    await until(() => server.open.isNotEmpty);

    await service.cancelAll();

    await until(() => server.open.isEmpty);
  });

  test('a click and a button reach the app as responses', () async {
    final at = DateTime.now().add(_soon);
    final payload = ritualNotificationPayload(RitualId.dailyPlanning,
        edge: at, snoozeMinutes: 10, fireAt: at);
    await service.scheduleRitualNotification(
        id: 14,
        ritual: RitualId.dailyPlanning,
        fireAt: at,
        payload: payload);
    await until(() => server.open.isNotEmpty);

    await server.click(server.open.single);
    await until(() => responses.length == 1);
    expect(responses.last.notificationResponseType,
        NotificationResponseType.selectedNotification);
    expect(responses.last.actionId, isNull);
    expect(responses.last.id, 14);
    expect(responses.last.payload, payload);

    await service.scheduleReminder(
        id: 15,
        title: 'Two',
        body: 'b',
        scheduledAt: DateTime.now().add(_soon),
        payload: payload);
    await until(() => server.open.isNotEmpty);
    await server.press(server.open.single, kNotificationActionSnooze);
    await until(() => responses.length == 2);
    expect(responses.last.notificationResponseType,
        NotificationResponseType.selectedNotificationAction);
    expect(responses.last.actionId, kNotificationActionSnooze);
  });

  test('a notification never starts the app, and is never refused', () async {
    expect(await service.getLaunchDetails(), isNull);
    expect(await service.areNotificationsAllowed(), isTrue);
  });

  test('an unknown time zone does not stop the start', () async {
    timezone = 'Etc/Unknown';

    await start();
    expect(await service.refreshLocalTimezone(), isFalse);
  });

  test('with no bus, the app starts and cancelling completes', () async {
    await service.configureLinux(busAddress: 'unix:path=/nonexistent/bus');

    await start();

    await service.cancelSprintNotifications();
    await service.scheduleReminder(
        id: 1,
        title: 'One',
        body: 'b',
        scheduledAt: DateTime.now().add(_soon));
    expect((await service.dueDateNotificationsOnDevice()).pending, isEmpty);
    await Future<void>.delayed(_soon * 2);
  });
}
