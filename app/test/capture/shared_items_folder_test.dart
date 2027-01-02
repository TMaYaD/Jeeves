@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/linux_share_intake.dart';
import 'package:jeeves/capture/share_inbox_host.dart';
import 'package:jeeves/capture/shared_items_folder.dart';

const MethodChannel _channel = MethodChannel('jeeves/shared_items');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Answers the channel with [answer] and returns the calls it was given.
  List<MethodCall> standInForTheNativeSide(Object? answer) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return answer;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    return calls;
  }

  /// What is logged while the test runs.
  List<String> captureLog() {
    final log = <String>[];
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => log.add(message ?? '');
    addTearDown(() => debugPrint = original);
    return log;
  }

  test('collecting hands the native side the app folder', () async {
    final calls = standInForTheNativeSide(<String>[]);
    final log = captureLog();

    await collectSharedItems(to: Directory('/app/support'));

    expect(calls.single.method, 'collect');
    expect(calls.single.arguments, {'into': '/app/support'});
    expect(log, isEmpty);
  });

  test('what the native side left behind is logged', () async {
    standInForTheNativeSide(<String>[
      'share_inbox/bad.json: not a share',
      'share_inbox/big.json: too large',
    ]);
    final log = captureLog();

    await collectSharedItems(to: Directory('/app/support'));

    expect(log, [
      'shared items: share_inbox/bad.json: not a share',
      'shared items: share_inbox/big.json: too large',
    ]);
  });

  test('the folder is the one the native side names', () async {
    final calls = standInForTheNativeSide('/home/shared');

    final folder = await macSharedItemsFolder();

    expect(folder.path, '/home/shared');
    expect(calls.single.method, 'getFolderPath');
  });

  group('the host each platform gets', () {
    const child = SizedBox.shrink();

    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('Android drains what its share receiver queued', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      final host = shareInboxHostFor(child: child);

      expect(host, isA<ShareInboxHost>());
      expect((host as ShareInboxHost).sharedItemsFolderLoader, isNull);
    });

    test('a Mac also collects from the shared folder', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;

      final host = shareInboxHostFor(child: child);

      expect((host as ShareInboxHost).sharedItemsFolderLoader,
          macSharedItemsFolder);
    });

    test('Linux drains what its intake queued, and says how that went', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      final host = shareInboxHostFor(child: child) as ShareInboxHost;

      expect(host.sharedItemsFolderLoader, isNull);
      expect(host.notice, same(LinuxShareIntake.instance.notice));
    });

    test('Windows drains what jeeves.exe queued', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;

      final host = shareInboxHostFor(child: child) as ShareInboxHost;

      expect(host.sharedItemsFolderLoader, isNull);
      expect(host.notice, isNull);
    });

    test('elsewhere there is no host', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      expect(shareInboxHostFor(child: child), same(child));
    });
  });
}
