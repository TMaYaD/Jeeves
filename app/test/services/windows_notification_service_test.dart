// bundle: alone — sets the process's time zone, which nothing puts back.
/// [NotificationService] on Windows, over a stand-in for its toast store
/// (issue #1474).
@TestOn('!browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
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
