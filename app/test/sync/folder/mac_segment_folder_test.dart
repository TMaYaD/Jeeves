@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/mac_segment_folder.dart';
import 'package:jeeves/sync/folder/segment_folder_factory.dart';
import 'package:jeeves/sync/mac_folder_access.dart';

Uint8List _bytes(List<int> values) => Uint8List.fromList(values);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('jeeves/mac_folder');
  late Directory root;
  late String reference;
  late int opens;
  late bool refused;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mac_segment_folder_test');
    reference = encodeMacFolderReference(root.path, _bytes([1]));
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
    expect(openSegmentFolder(reference), isA<MacSegmentFolder>());
  });

  test('every method works on real files, opening once', () async {
    final folder = MacSegmentFolder(reference);

    expect(await folder.createIfAbsent('folder.json', _bytes([1])), isTrue);
    expect(await folder.createIfAbsent('folder.json', _bytes([2])), isFalse);
    await folder.append('ops/a/000001.log', _bytes([1, 2, 3]));
    expect(File('${root.path}/ops/a/000001.log').readAsBytesSync(), [1, 2, 3]);
    expect(await folder.length('ops/a/000001.log'), 3);
    expect(
      await folder.read('ops/a/000001.log', offset: 1, maxBytes: 10),
      [2, 3],
    );
    expect(await folder.listDirectories('ops'), ['a']);
    expect(await folder.listFiles('ops/a'), ['000001.log']);
    expect(opens, 1);
  });

  test('after a refused open the next call opens again', () async {
    final folder = MacSegmentFolder(reference);
    refused = true;
    await expectLater(
      folder.listFiles('ops'),
      throwsA(isA<PlatformException>()),
    );

    refused = false;
    expect(await folder.listFiles('ops'), isEmpty);
    expect(opens, 2);
  });

  test('after the folder went away and came back, it is opened again', () async {
    final folder = MacSegmentFolder(reference);
    await folder.append('f', _bytes([7]));
    final away = await root.rename('${root.path}-away');
    addTearDown(() async {
      if (await away.exists()) await away.delete(recursive: true);
    });
    await expectLater(
      folder.length('f'),
      throwsA(isA<FileSystemException>()),
    );

    await away.rename(root.path);
    expect(await folder.length('f'), 1);
    expect(opens, 2);
  });

  test('a malformed reference fails on use, not when it is made', () async {
    final folder = MacSegmentFolder('${macFolderScheme}not json');

    await expectLater(folder.listFiles('ops'), throwsFormatException);
    expect(opens, 0);
  });
}
