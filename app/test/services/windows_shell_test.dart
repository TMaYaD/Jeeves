/// What Jeeves asks of Windows itself: the notification setting, coming to the
/// front, and the settings page (issue #1474).
@TestOn('!browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../helpers/fake_action_center.dart';

const MethodChannel _shellChannel = MethodChannel('jeeves/windows_shell');

class _Launcher extends UrlLauncherPlatform {
  final opened = <String>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = NotificationService.instance;

  late List<MethodCall> calls;
  late Object? setting;

  setUp(() {
    calls = [];
    setting = 0;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    messenger.setMockMethodCallHandler(_shellChannel, (call) async {
      calls.add(call);
      final answer = setting;
      if (answer is PlatformException) throw answer;
      return call.method == 'notificationSetting' ? answer : null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_shellChannel, null);
  });

  test('only an enabled setting, or one that cannot be read, is allowed',
      () async {
    // Windows' NotificationSetting: enabled, then the four ways of being off.
    for (final (answer, allowed) in <(Object?, bool)>[
      (0, true),
      (1, false),
      (2, false),
      (3, false),
      (4, false),
      (null, true),
      (PlatformException(code: 'unreadable'), true),
    ]) {
      setting = answer;
      expect(await service.areNotificationsAllowed(), allowed,
          reason: '$answer');
    }
    expect(calls.first.arguments, 'loonyb.in.jeeves');
  });

  test('a runner without the channel does not claim notifications are off',
      () async {
    messenger.setMockMethodCallHandler(_shellChannel, null);

    expect(await service.areNotificationsAllowed(), isTrue);
    await expectLater(service.bringAppToFront(), completes);
  });

  test('an app Windows does not know yet shows a hidden toast at start',
      () async {
    const timezoneChannel = MethodChannel('flutter_timezone');
    messenger.setMockMethodCallHandler(timezoneChannel, (call) async => 'UTC');
    addTearDown(
        () => messenger.setMockMethodCallHandler(timezoneChannel, null));
    SharedPreferences.setMockInitialValues({});
    FlutterLocalNotificationsPlatform.instance = FakeActionCenter();

    // No setting is what Windows answers for an app that has shown no toast;
    // with one, even "off", the app is known.
    for (final (answer, registers) in <(Object?, bool)>[
      (null, true),
      (0, false),
      (1, false),
      (PlatformException(code: 'unreadable'), false),
    ]) {
      setting = answer;
      calls.clear();

      await NotificationService.initialize();

      expect(
        [
          for (final call in calls)
            if (call.method == 'showHiddenToast') call.arguments,
        ],
        registers ? ['loonyb.in.jeeves'] : isEmpty,
        reason: '$answer',
      );
    }
  });

  test('the system settings page is the notifications one', () async {
    final original = UrlLauncherPlatform.instance;
    final launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = original);

    expect(await service.openNotificationSettings(), isTrue);

    expect(launcher.opened, ['ms-settings:notifications']);
  });

  test('the window is asked to come forward on Windows only', () async {
    await service.bringAppToFront();
    expect([for (final call in calls) call.method], ['bringToFront']);

    calls.clear();
    for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
      debugDefaultTargetPlatformOverride = platform;
      await service.bringAppToFront();
    }
    expect(calls, isEmpty);
  });
}
