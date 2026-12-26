// bundle: alone — sets the process's time zone, which nothing puts back.
/// What [NotificationService] hands the notification plugin on a Mac
/// (issue #1441).
///
/// The plugin is the real one, on a real method channel with the platform
/// mocked underneath, so what is checked is what macOS would be given.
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

const MethodChannel _notificationsChannel =
    MethodChannel('dexterous.com/flutter/local_notifications');
const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');

/// The buttons that must bring Jeeves forward: the Open buttons of Daily
/// Planning and Evening Shutdown, Start Review and Start Focus.
const _foregroundActions = {
  kNotificationActionOpen,
  kShutdownNotificationActionOpen,
  kPeriodicReviewActionOpen,
  kNotificationActionHabitStartFocus,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> pluginCalls;

  /// What the mocked OS reports as delivered and still in Notification Center.
  late List<Map<String, Object?>> delivered;

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = NotificationService.instance;

  setUpAll(() {
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() async {
    pluginCalls = [];
    delivered = [];
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    FlutterLocalNotificationsPlatform.instance =
        MacOSFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(_notificationsChannel, (call) async {
      pluginCalls.add(call);
      return switch (call.method) {
        'pendingNotificationRequests' => <Object?>[],
        'getActiveNotifications' => delivered,
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    await NotificationService.initialize();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_notificationsChannel, null);
    messenger.setMockMethodCallHandler(_timezoneChannel, null);
  });

  tearDownAll(() {
    final original = originalPlatform;
    if (original != null) {
      FlutterLocalNotificationsPlatform.instance = original;
    }
  });

  Map<Object?, Object?> argumentsOf(String method) => pluginCalls
      .singleWhere((call) => call.method == method)
      .arguments as Map<Object?, Object?>;

  /// The macOS details of the one notification scheduled.
  Map<Object?, Object?> scheduledDetails() =>
      argumentsOf('zonedSchedule')['platformSpecifics']!
          as Map<Object?, Object?>;

  test('initialising registers every button and asks for no permission', () {
    expect(pluginCalls.map((call) => call.method), ['initialize']);

    final settings = argumentsOf('initialize');
    expect(settings['requestAlertPermission'], isFalse);
    expect(settings['requestSoundPermission'], isFalse);
    expect(settings['requestBadgePermission'], isFalse);
    expect(settings['requestProvisionalPermission'], isFalse);

    final categories = [
      for (final category in settings['notificationCategories']! as List)
        category as Map,
    ];
    expect(categories.map((category) => category['identifier']), [
      'daily_planning',
      'evening_shutdown',
      'periodic_review',
      kNotificationActionHabitCheckIn,
      kNotificationActionHabitStartFocus,
    ]);
    final foreground = <Object?>{
      for (final category in categories)
        for (final action in category['actions'] as List)
          if (((action as Map)['options'] as List)
              .contains(DarwinNotificationActionOption.foreground.value))
            action['identifier'],
    };
    expect(foreground, _foregroundActions);
  });

  final ritualCategories = {
    RitualId.dailyPlanning: 'daily_planning',
    RitualId.eveningShutdown: 'evening_shutdown',
    RitualId.weeklyReview: 'periodic_review',
  };

  for (final ritual in RitualId.values) {
    test('a ${ritual.name} notification carries its own buttons', () async {
      final fireAt = DateTime.now().add(const Duration(hours: 1));

      await service.scheduleRitualNotification(
        id: 1,
        ritual: ritual,
        fireAt: fireAt,
        payload: ritualNotificationPayload(
          ritual,
          edge: fireAt,
          snoozeMinutes: 10,
          fireAt: fireAt,
        ),
      );

      expect(
          scheduledDetails()['categoryIdentifier'], ritualCategories[ritual]);
    });
  }

  for (final action in HabitNotificationAction.values) {
    test('a Habit notification with the ${action.name} action carries its '
        'button', () async {
      await service.scheduleHabitNotification(
        id: 1,
        title: 'Meditate',
        body: 'Time for it.',
        fireAt: DateTime.now().add(const Duration(hours: 1)),
        payload: '${kHabitNotificationPayloadPrefix}h1',
        action: action,
      );

      expect(scheduledDetails()['categoryIdentifier'],
          habitNotificationButton(action)?.actionId);
    });
  }

  test('a due-date and a follow-up notification are scheduled with details',
      () async {
    final scheduledAt = DateTime.now().add(const Duration(hours: 1));

    await service.scheduleReminder(
        id: 1, title: 'Report', body: 'Due today', scheduledAt: scheduledAt);
    await service.scheduleFollowUpNotification(
        id: 2,
        title: 'Reply',
        body: 'Follow up today',
        scheduledAt: scheduledAt);

    final scheduled = [
      for (final call in pluginCalls)
        if (call.method == 'zonedSchedule') call.arguments as Map,
    ];
    expect(scheduled, hasLength(2));
    for (final arguments in scheduled) {
      expect(arguments['platformSpecifics'], isNotEmpty);
    }
  });

  test('a delivered notification is recognised by its payload', () async {
    delivered = [
      {'id': 11, 'payload': dueDateNotificationPayload('o1')},
      {'id': 12, 'payload': followUpNotificationPayload('o2')},
      {'id': 13, 'payload': '${kHabitNotificationPayloadPrefix}h1'},
      {'id': 14, 'payload': 'focus'},
    ];

    expect((await service.dueDateNotificationsOnDevice()).delivered, {11});
    expect((await service.followUpNotificationsOnDevice()).delivered, {12});
    expect((await service.habitNotificationsOnDevice()).delivered, {13});
  });

  test('only a Mac has a notification settings page to open', () async {
    pluginCalls.clear();
    await service.openNotificationSettings();
    expect(pluginCalls.map((call) => call.method),
        ['openAppNotificationSettings']);

    pluginCalls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(await service.openNotificationSettings(), isFalse);
    expect(pluginCalls, isEmpty);
  });

  test('Android still recognises a delivered notification by its channel',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FlutterLocalNotificationsPlatform.instance =
        AndroidFlutterLocalNotificationsPlugin();
    delivered = [
      {'id': 11, 'channelId': 'due_dates'},
      {'id': 12, 'channelId': 'follow_ups'},
      {'id': 13, 'channelId': 'habit_notifications'},
    ];

    expect((await service.dueDateNotificationsOnDevice()).delivered, {11});
    expect((await service.followUpNotificationsOnDevice()).delivered, {12});
    expect((await service.habitNotificationsOnDevice()).delivered, {13});
  });
}
