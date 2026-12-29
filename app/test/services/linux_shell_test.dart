// bundle: alone — sets the process's time zone, which nothing puts back.
/// Jeeves coming forward from a Linux notification (issue #1467), through the
/// callbacks `main()` registers.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_notification_server.dart';
import '../test_helpers.dart';

const MethodChannel _shellChannel = MethodChannel('jeeves/linux_shell');
const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestNotificationServer server;
  late Directory directory;
  late List<MethodCall> shellCalls;

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = NotificationService.instance;

  setUpAll(() {
    configureSqliteForTests();
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() async {
    shellCalls = [];
    directory = Directory.systemTemp.createTempSync('jeeves_linux_shell_');
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FlutterLocalNotificationsPlatform.instance =
        LinuxFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(_shellChannel, (call) async {
      shellCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);
    SharedPreferences.setMockInitialValues({});
    server = await TestNotificationServer.start();
    await service.configureLinux(busAddress: server.address);
    await prepareStartup();
  });

  tearDown(() async {
    await service.configureLinux();
    await server.close();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_shellChannel, null);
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

  Future<void> delivered() =>
      Future<void>.delayed(const Duration(milliseconds: 300));

  /// Shows a Daily Planning notification and returns its id on the desktop.
  Future<int> shownRitual() async {
    final at = DateTime.now().add(const Duration(milliseconds: 300));
    await service.scheduleRitualNotification(
      id: 0,
      ritual: RitualId.dailyPlanning,
      fireAt: at,
      payload: ritualNotificationPayload(RitualId.dailyPlanning,
          edge: at, snoozeMinutes: 10, fireAt: at),
    );
    await delivered();
    await delivered();
    return server.open.single;
  }

  test('a click that opens a screen sends its token, once', () async {
    await server.click(await shownRitual(), token: 'token-1');
    await delivered();

    expect(shellCalls.map((call) => (call.method, call.arguments)),
        [('bringToFront', 'token-1')]);

    await service.bringAppToFront();
    expect(shellCalls.last.arguments, isNull);
  });

  test('Snooze leaves the window where it is', () async {
    await server.press(await shownRitual(), kNotificationActionSnooze,
        token: 'token-1');
    await delivered();

    expect(shellCalls, isEmpty);
  });

  test('a Mac and Android send nothing', () async {
    for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
      debugDefaultTargetPlatformOverride = platform;
      await service.bringAppToFront();
    }

    expect(shellCalls, isEmpty);
  });

  test('with no runner under it, coming forward does nothing', () async {
    messenger.setMockMethodCallHandler(_shellChannel, null);

    await service.bringAppToFront();
  });
}
