// bundle: alone — sets the process's time zone, which nothing puts back.
/// The app's startup on Windows, and every feature it must leave alone there
/// (issue #1472).
///
/// The notification plugin's platform channel is mocked underneath the real
/// startup path: a call that reaches it is a feature that was not turned off.
/// The plugin's own refusal to start without Windows settings is what stops the
/// app before its first frame.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/services/geofence_registrar.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

const MethodChannel _notificationsChannel =
    MethodChannel('dexterous.com/flutter/local_notifications');
const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late List<MethodCall> pluginCalls;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    configureSqliteForTests();
    directory = Directory.systemTemp.createTempSync('jeeves_windows_startup_');
    pluginCalls = [];

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;

    messenger.setMockMethodCallHandler(_notificationsChannel, (call) async {
      pluginCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);

    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_notificationsChannel, null);
    messenger.setMockMethodCallHandler(_timezoneChannel, null);
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    try {
      directory.deleteSync(recursive: true);
    } on FileSystemException {
      // best-effort
    }
  });

  test('the app starts, and never calls the notification plugin', () async {
    final versions = await prepareStartup();

    expect(versions.refusal, isNull);
    expect(pluginCalls, isEmpty);
  });

  test('Sprint, Break and Focus notifications are never sent', () async {
    final service = NotificationService.instance;
    final endTime = DateTime.now().add(const Duration(minutes: 25));

    await service.showFocusNotification(
        title: 'Focus', body: 'Write the report');
    await service.cancelFocusNotification();
    await service.scheduleSprintEndNotification(
        endTime: endTime, taskTitle: 'Write the report');
    await service.scheduleBreakEndNotification(
        endTime: endTime, durationMinutes: 5);
    await service.cancelBreakEndNotification();
    await service.cancelSprintNotifications();

    expect(pluginCalls, isEmpty);
    expect(await service.areNotificationsAllowed(), isFalse);
    expect(await service.requestPermissions(), isFalse);
  });

  test('there is no location, address lookup, calendar or arrival', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(locationSourceProvider).supportsPermissionPrompt,
        isFalse);
    expect(container.read(addressGeocoderProvider).supportsAddressLookup,
        isFalse);
    expect(container.read(calendarSourceProvider).isSupported, isFalse);
    expect(arrivalNotificationsSupported, isFalse);
  });
}
