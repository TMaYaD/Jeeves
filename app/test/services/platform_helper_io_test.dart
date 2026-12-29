/// How the app closes itself at the end of Close Day, per platform (issue
/// #1472). Flutter's Windows engine ignores `SystemNavigator.pop`, so Windows
/// has to ask the engine to exit.
///
/// The test binding answers an exit request itself, before the platform
/// channel: it refuses a `required` one and lets a `cancelable` one pass, so
/// its refusal is how the Windows request is seen. Android is not here: it
/// calls `exit(0)`, which would end the test process.
@TestOn('!browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/platform_helper_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> platformCalls;

  setUp(() {
    platformCalls = [];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platformCalls.add(call);
      return null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('Windows asks the engine for an exit it cannot refuse', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;

    await expectLater(
        closeApp(),
        throwsA(isA<FlutterError>().having((error) => error.message, 'message',
            contains('Unexpected application exit request'))));

    expect(platformCalls, isEmpty);
  });

  test('macOS still pops the navigator', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;

    await closeApp();

    expect(platformCalls.map((call) => call.method), ['SystemNavigator.pop']);
  });
}
