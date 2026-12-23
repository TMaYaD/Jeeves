/// The app's startup on a Mac, and every Android-only feature it must leave
/// alone there (issue #1439).
///
/// The notification plugin is the real one, on a real method channel with the
/// platform mocked underneath: it is the plugin that refuses to initialise
/// without macOS settings, so a stand-in for it would hide the one thing that
/// stops the app from starting.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/follow_up_notifications.dart';
import 'package:jeeves/services/geofence_registrar.dart';
import 'package:jeeves/services/habit_notifications.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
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
    configureSqliteForTests();
    directory = Directory.systemTemp.createTempSync('jeeves_mac_startup_');
    pluginCalls = [];

    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    FlutterLocalNotificationsPlatform.instance =
        MacOSFlutterLocalNotificationsPlugin();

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

  tearDownAll(() {
    final original = originalPlatform;
    if (original != null) {
      FlutterLocalNotificationsPlatform.instance = original;
    }
  });

  test('the app starts, and asks the notification plugin for nothing',
      () async {
    final versions = await prepareStartup();

    expect(versions.refusal, isNull);
    expect(pluginCalls, isEmpty);
  });

  test('no notification call the app makes reaches the plugin', () async {
    final service = NotificationService.instance;
    final endTime = DateTime.now().add(const Duration(minutes: 25));

    expect(await service.areNotificationsAllowed(), isFalse);
    expect(await service.requestPermissions(), isFalse);
    await service.scheduleSprintEndNotification(
        endTime: endTime, taskTitle: 'Write the report');
    await service.scheduleBreakEndNotification(
        endTime: endTime, durationMinutes: 5);
    await service.cancelSprintNotifications();
    await service.cancelBreakEndNotification();
    await service.showFocusNotification(
        title: 'Focus', body: 'Write the report');
    await service.cancelFocusNotification();

    expect(pluginCalls, isEmpty);
  });

  test('no notification reconciler runs', () {
    final database = GtdDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    var ritualFactsReads = 0;
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        nudgeNotificationFactsProvider.overrideWith((ref) {
          ritualFactsReads++;
          return null;
        }),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(dueDateNotificationReconcilerProvider), isNull);
    expect(container.read(followUpNotificationReconcilerProvider), isNull);
    expect(container.read(habitNotificationReconcilerProvider), isNull);
    container.read(nudgeNotificationSchedulerProvider);
    expect(ritualFactsReads, 0,
        reason: 'the Ritual scheduler must not even read its inputs');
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

  test('Android still has the calendar and arrivals', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(calendarSourceProvider).isSupported, isTrue);
    expect(arrivalNotificationsSupported, isTrue);
  });
}
