@TestOn('!browser')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_folder_factory.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';

Uint8List _bytes(List<int> values) => Uint8List.fromList(values);

void main() {
  late Directory root;
  late SegmentFolder folder;

  setUp(() {
    root = Directory.systemTemp.createTempSync('segment_folder_test');
    folder = DirectorySegmentFolder(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('append creates the file and its directory, and appends after that', () async {
    expect(await folder.length('ops/a/000001.log'), isNull);
    await folder.append('ops/a/000001.log', _bytes([1, 2, 3]));
    await folder.append('ops/a/000001.log', _bytes([4, 5]));
    expect(await folder.length('ops/a/000001.log'), 5);
    expect(await folder.read('ops/a/000001.log', offset: 0, maxBytes: 100), [1, 2, 3, 4, 5]);
  });

  test('read starts at an offset and stops at maxBytes or the end', () async {
    await folder.append('f', _bytes([0, 1, 2, 3, 4, 5]));
    expect(await folder.read('f', offset: 2, maxBytes: 2), [2, 3]);
    expect(await folder.read('f', offset: 4, maxBytes: 100), [4, 5]);
    expect(await folder.read('f', offset: 6, maxBytes: 10), isEmpty);
    expect(await folder.read('missing', offset: 0, maxBytes: 10), isEmpty);
  });

  test('createIfAbsent writes once and reports whether it did', () async {
    expect(await folder.createIfAbsent('folder.json', _bytes([1])), isTrue);
    expect(await folder.createIfAbsent('folder.json', _bytes([2])), isFalse);
    expect(await folder.read('folder.json', offset: 0, maxBytes: 10), [1]);
  });

  test('listings are sorted, and a missing directory is empty', () async {
    await folder.append('ops/b/000001.log', _bytes([1]));
    await folder.append('ops/a/000002.log', _bytes([1]));
    await folder.append('ops/a/000001.log', _bytes([1]));
    expect(await folder.listDirectories('ops'), ['a', 'b']);
    expect(await folder.listFiles('ops/a'), ['000001.log', '000002.log']);
    expect(await folder.listDirectories('nowhere'), isEmpty);
    expect(await folder.listFiles('nowhere'), isEmpty);
  });

  test('a path that is not made of safe components is refused', () async {
    for (final path in ['../x', 'a/../x', '/abs', 'a//b', 'a\\b', './x', 'a/\x00']) {
      await expectLater(folder.length(path), throwsArgumentError, reason: path);
      await expectLater(folder.append(path, _bytes([1])), throwsArgumentError, reason: path);
    }
  });

  test('a symbolic link that leaves the folder is refused for every operation', () async {
    final outside = Directory.systemTemp.createTempSync('segment_folder_outside');
    addTearDown(() => outside.deleteSync(recursive: true));
    File('${outside.path}/secret').writeAsBytesSync([9]);
    Link('${root.path}/ops').createSync(outside.path);
    await expectLater(folder.listDirectories('ops'), throwsArgumentError);
    await expectLater(folder.length('ops/secret'), throwsArgumentError);
    await expectLater(folder.read('ops/secret', offset: 0, maxBytes: 5), throwsArgumentError);
    await expectLater(folder.append('ops/x/000001.log', _bytes([1])), throwsArgumentError);
    expect(outside.listSync().map((e) => e.path.split('/').last), ['secret']);
    // A link to a file outside, inside an ordinary directory, is refused too.
    root.createSync();
    Directory('${root.path}/real').createSync();
    Link('${root.path}/real/leak').createSync('${outside.path}/secret');
    await expectLater(folder.read('real/leak', offset: 0, maxBytes: 5), throwsArgumentError);
  });

  test('a folder that is gone fails every call and is not created again', () async {
    root.deleteSync(recursive: true);
    addTearDown(() => root.createSync());

    for (final call in <Future<Object?> Function()>[
      () => folder.listDirectories('ops'),
      () => folder.listFiles('ops/a'),
      () => folder.length('folder.json'),
      () => folder.read('folder.json', offset: 0, maxBytes: 1),
      () => folder.append('ops/a/000001.log', _bytes([1])),
      () => folder.createIfAbsent('folder.json', _bytes([1])),
    ]) {
      await expectLater(call(), throwsA(isA<FileSystemException>()));
    }
    await expectLater(folder.length('../x'), throwsArgumentError);
    expect(root.existsSync(), isFalse);
  });

  group('member directory names', () {
    test('only canonical lowercase UUIDs are accepted', () {
      const ok = '0b8f2c1e-7a44-4d3e-9f10-5a6b7c8d9e0f';
      expect(requireMemberDirectoryName(ok), ok);
      for (final bad in [
        ok.toUpperCase(),
        '../$ok',
        ok.replaceAll('-', ''),
        '$ok/x',
        '',
        'member.json',
        '${ok}0',
      ]) {
        expect(isMemberDirectoryName(bad), isFalse, reason: bad);
        expect(() => requireMemberDirectoryName(bad), throwsArgumentError, reason: bad);
      }
    });
  });

  test('openSegmentFolder opens a path on this device', () async {
    final opened = openSegmentFolder(root.path);
    await opened.append('a', _bytes([1]));
    expect(File('${root.path}/a').readAsBytesSync(), [1]);
  });
}
