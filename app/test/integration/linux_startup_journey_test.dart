// bundle: alone — sets the process's time zone, which nothing puts back.
/// The app's startup on Linux, and every feature it must leave alone there
/// (issues #1465 and #1467).
///
/// The notification plugin's platform channel is mocked underneath the real
/// startup path: a call that reaches it is one Jeeves makes itself on Linux,
/// over D-Bus, here to a test server on a real bus.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/linux_share_intake.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/services/calendar/calendar_source.dart';
import 'package:jeeves/services/calendar/linux_calendar_source.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/services/geofence_registrar.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_notification_server.dart';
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
  late TestNotificationServer server;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    configureSqliteForTests();
    directory = Directory.systemTemp.createTempSync('jeeves_linux_startup_');
    pluginCalls = [];

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    // What the plugin registers on a real Linux: shared code looks it up.
    FlutterLocalNotificationsPlatform.instance =
        LinuxFlutterLocalNotificationsPlugin();

    messenger.setMockMethodCallHandler(_notificationsChannel, (call) async {
      pluginCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);

    SharedPreferences.setMockInitialValues({});
    // A bus of the test's own: never the session's.
    server = await TestNotificationServer.start();
    await NotificationService.instance
        .configureLinux(busAddress: server.address);
  });

  tearDown(() async {
    await NotificationService.instance.configureLinux();
    await server.close();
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

  test('it asks the runner for what other apps sent', () async {
    const share = MethodChannel('jeeves/linux_share');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(share, (call) async {
      calls.add(call.method);
      return <Object?>[];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(share, null));

    await prepareStartup();
    await LinuxShareIntake.instance.idle;

    expect(calls, ['take']);
  });

  test('the ongoing Focus notification is never sent', () async {
    await prepareStartup();
    final service = NotificationService.instance;

    await service.showFocusNotification(
        title: 'Focus', body: 'Write the report');
    await service.cancelFocusNotification();

    expect(server.notifications, isEmpty);
    expect(pluginCalls, isEmpty);
    expect(await service.areNotificationsAllowed(), isTrue);
  });

  test("the calendar is the desktop's store, where there is one", () async {
    expect(createPlatformCalendarSource(), isA<LinuxCalendarSource>());
    // The test's bus has no calendar store.
    expect(
      await LinuxCalendarSource(busAddress: server.address).isAvailable(),
      isFalse,
    );
  });

  test('there is no location, address lookup or arrival', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(locationSourceProvider).supportsPermissionPrompt,
        isFalse);
    expect(container.read(addressGeocoderProvider).supportsAddressLookup,
        isFalse);
    expect(arrivalNotificationsSupported, isFalse);
  });
}
