/// Which folder platform a build gets. The conditional export picks the `io` or
/// the stub half; the `io` half offers folders on Android and the Mac.
@TestOn('!browser')
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/folder_sync_provider.dart';
import 'package:jeeves/sync/folder/android_segment_folder.dart';
import 'package:jeeves/sync/folder/folder_platform_io.dart' as io;
import 'package:jeeves/sync/folder/folder_platform_stub.dart' as stub;
import 'package:jeeves/sync/folder/mac_segment_folder.dart';

class _FakePicker extends FilePickerPlatform {
  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => Uri.directory('/Users/someone/Synced', windows: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('on the Mac the platform picks and opens a folder', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final systemPicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _FakePicker();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('jeeves/mac_folder');
    messenger.setMockMethodCallHandler(channel, (call) async => {
          'path': '/Users/someone/Synced',
          'bookmark': Uint8List.fromList([1]),
        });
    try {
      final platform = io.createFolderPlatform();

      expect(platform.isAvailable, isTrue);
      final location = await platform.pickFolder();
      expect(platform.open(location!), isA<MacSegmentFolder>());
    } finally {
      debugDefaultTargetPlatformOverride = null;
      FilePickerPlatform.instance = systemPicker;
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  test('on Linux and Windows there is no folder platform', () {
    try {
      for (final target in [TargetPlatform.linux, TargetPlatform.windows]) {
        debugDefaultTargetPlatformOverride = target;
        expect(io.createFolderPlatform().isAvailable, isFalse, reason: '$target');
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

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
