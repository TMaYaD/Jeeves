// bundle: alone — sets the process's time zone, which nothing puts back.
/// The app's startup on Windows, and every feature it must leave alone there
/// (issues #1472 and #1474).
///
/// A stand-in for Windows' toast store sits underneath the real startup path.
/// The plugin's own refusal to start without Windows settings is what would
/// stop the app before its first frame.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/services/geofence_registrar.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_action_center.dart';
import '../test_helpers.dart';

const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late FakeActionCenter center;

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

  tearDownAll(() {
    final original = originalPlatform;
    if (original != null) {
      FlutterLocalNotificationsPlatform.instance = original;
    }
  });

  setUp(() {
    configureSqliteForTests();
    directory = Directory.systemTemp.createTempSync('jeeves_windows_startup_');
    center = FakeActionCenter();
    FlutterLocalNotificationsPlatform.instance = center;

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;

    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);

    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_timezoneChannel, null);
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    try {
      directory.deleteSync(recursive: true);
    } on FileSystemException {
      // best-effort
    }
  });

  test('the app starts, and starts the plugin once', () async {
    final versions = await prepareStartup();

    expect(versions.refusal, isNull);
    expect(center.starts, hasLength(1));
  });

  test('the Focus Session indicator is never shown', () async {
    await prepareStartup();
    final service = NotificationService.instance;

    await service.showFocusNotification(
        title: 'Focus', body: 'Write the report');
    await service.cancelFocusNotification();

    expect(center.showCount, 0);
    expect(center.scheduled, isEmpty);
    // Windows has no permission to ask for.
    expect(await service.requestPermissions(), isFalse);
  });

  test('there is no location, address lookup, calendar or arrival', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(locationSourceProvider).supportsPermissionPrompt,
        isFalse);
    expect(container.read(addressGeocoderProvider).supportsAddressLookup,
        isFalse);
    expect(await container.read(calendarSourceProvider).isAvailable(), isFalse);
    expect(arrivalNotificationsSupported, isFalse);
  });
}
