/// Which folder platform a build gets. The conditional export picks the `io` or
/// the stub half; the `io` half offers folders on Android only.
@TestOn('!browser')
library;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/folder_sync_provider.dart';
import 'package:jeeves/sync/folder/android_segment_folder.dart';
import 'package:jeeves/sync/folder/folder_platform_io.dart' as io;
import 'package:jeeves/sync/folder/folder_platform_stub.dart' as stub;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('off Android the provider offers no folder platform', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    // Flutter tests report Android as the target platform on any machine.
    expect(container.read(folderPlatformProvider).isAvailable, isFalse);
  });

  test('the stub offers no folder', () async {
    final platform = stub.createFolderPlatform();

    expect(platform.isAvailable, isFalse);
    expect(await platform.pickFolder(), isNull);
    expect(() => platform.open('x'), throwsUnsupportedError);
  });

  test('the Android platform picks and opens folders over the storage channel', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('jeeves/folder');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return 'content://picked';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const platform = io.AndroidFolderPlatform();

    expect(platform.isAvailable, isTrue);
    expect(await platform.pickFolder(), 'content://picked');
    expect(calls, ['pickFolder']);
    expect(platform.open('content://x'), isA<AndroidSegmentFolder>());
  });
}
