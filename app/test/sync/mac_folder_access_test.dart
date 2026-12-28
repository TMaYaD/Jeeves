import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/mac_folder_access.dart';

class _FakePicker extends FilePickerPlatform {
  /// What the folder dialog answers: the chosen folder, or null to cancel.
  Uri? answer;

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => answer;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('jeeves/mac_folder');
  final calls = <MethodCall>[];
  late Future<Object?> Function(MethodCall call) native;
  late FilePickerPlatform systemPicker;
  late _FakePicker picker;

  setUp(() {
    calls.clear();
    systemPicker = FilePickerPlatform.instance;
    picker = _FakePicker();
    FilePickerPlatform.instance = picker;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
          calls.add(call);
          return native(call);
        });
  });
  tearDown(() {
    FilePickerPlatform.instance = systemPicker;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('the reference survives spaces, accents and # in the path', () async {
    const path = '/Users/someone/Mes Notes/Été #1';
    final bookmark = Uint8List.fromList([0, 1, 2, 254, 255]);
    picker.answer = Uri.directory(path, windows: false);
    native = (call) async => call.method == 'createBookmark'
        ? {'path': path, 'bookmark': bookmark}
        : null;

    final reference = await pickMacFolder();

    expect(reference, startsWith(macFolderScheme));
    expect(calls.single.arguments, {'path': '$path/'});
    calls.clear();
    expect(await openMacFolder(reference!), path);
    expect(calls.single.method, 'openFolder');
    expect(calls.single.arguments, {'path': path, 'bookmark': bookmark});
  });

  test('cancelling returns null and makes no bookmark', () async {
    native = (call) async => fail('the channel was called');

    expect(await pickMacFolder(), isNull);
    expect(calls, isEmpty);
  });

  test('a channel error reaches the caller', () async {
    picker.answer = Uri.directory('/Users/someone/notes', windows: false);
    native = (call) async =>
        throw PlatformException(code: 'folder_unavailable');

    await expectLater(pickMacFolder(), throwsA(isA<PlatformException>()));
    final reference =
        '$macFolderScheme${jsonEncode({'path': '/x', 'bookmark': 'AAE='})}';
    await expectLater(
      openMacFolder(reference),
      throwsA(isA<PlatformException>()),
    );
  });
}
