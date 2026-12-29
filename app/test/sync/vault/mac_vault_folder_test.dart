import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/mac_folder_access.dart';
import 'package:jeeves/sync/vault/mac_vault_folder.dart';
import 'package:jeeves/sync/vault/vault_folder_factory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('jeeves/mac_folder');
  late Directory root;
  late String reference;
  late int opens;
  late bool refused;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mac_vault_folder_test');
    reference = encodeMacFolderReference(root.path, Uint8List.fromList([1]));
    opens = 0;
    refused = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          opens++;
          if (refused) throw PlatformException(code: 'folder_unavailable');
          return null;
        });
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('a mac-folder reference opens a Mac folder', () {
    expect(openVaultFolder(reference), isA<MacVaultFolder>());
  });

  test('reads, writes, lists and removes real files, opening once', () async {
    final folder = MacVaultFolder(reference);

    await folder.writeAtomically('Outcomes/a.md', 'hello\n');
    expect(File('${root.path}/Outcomes/a.md').readAsStringSync(), 'hello\n');
    expect(await folder.read('Outcomes/a.md'), 'hello\n');
    expect(await folder.listMarkdownFiles('Outcomes'), ['Outcomes/a.md']);
    await folder.remove('Outcomes/a.md');
    expect(await folder.read('Outcomes/a.md'), isNull);
    expect(opens, 1);
  });

  test('after a refused open the next call opens again', () async {
    final folder = MacVaultFolder(reference);
    refused = true;
    await expectLater(
      folder.listMarkdownFiles('Outcomes'),
      throwsA(isA<PlatformException>()),
    );

    refused = false;
    expect(await folder.listMarkdownFiles('Outcomes'), isEmpty);
    expect(opens, 2);
  });

  test('after a failed file call the next call opens again', () async {
    final folder = MacVaultFolder(reference);
    await folder.writeAtomically('Outcomes/a.md', 'a');
    final away = await root.rename('${root.path}-away');
    addTearDown(() async {
      if (await away.exists()) await away.delete(recursive: true);
    });
    await expectLater(
      folder.listMarkdownFiles('Outcomes'),
      throwsA(isA<FileSystemException>()),
    );

    await away.rename(root.path);
    expect(await folder.read('Outcomes/a.md'), 'a');
    expect(opens, 2);
  });

  test('a malformed reference fails on use, not when it is made', () async {
    for (final bad in [
      '${macFolderScheme}not json',
      '$macFolderScheme[]',
      '$macFolderScheme{"path":"/x"}',
      '$macFolderScheme{"path":"/x","bookmark":"%%%"}',
    ]) {
      final folder = MacVaultFolder(bad);
      await expectLater(
        folder.listMarkdownFiles('Outcomes'),
        throwsFormatException,
        reason: bad,
      );
    }
    expect(opens, 0);
  });
}
