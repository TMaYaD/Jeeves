/// What Dart makes of an item another Linux app sent (issue #1500).
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/linux_shared_items.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:path/path.dart' as p;

final Uint8List _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

/// UTF-16, little-endian, as Firefox writes `text/x-moz-url`.
Uint8List _mozUrl(String value) => Uint8List.fromList(
    [for (final unit in value.codeUnits) ...[unit & 0xff, unit >> 8]]);

void main() {
  late Directory files;
  late Directory sources;

  setUp(() async {
    files = await Directory.systemTemp.createTemp('queue');
    sources = await Directory.systemTemp.createTemp('sources');
  });
  tearDown(() async {
    await files.delete(recursive: true);
    await sources.delete(recursive: true);
  });

  File source(String name, List<int> bytes) =>
      File(p.join(sources.path, name))..writeAsBytesSync(bytes);

  String address(File file) => Uri.file(file.path).toString();

  List<PendingShare> queued() {
    final inbox = Directory(p.join(files.path, 'share_inbox'));
    if (!inbox.existsSync()) return [];
    return [
      for (final file in inbox.listSync().whereType<File>())
        PendingShare.fromJson(jsonDecode(file.readAsStringSync())),
    ];
  }

  List<int> attachmentOf(PendingShare share) =>
      File(p.join(files.path, share.attachmentRelativePath))
          .readAsBytesSync();

  Future<({int added, int refused})> queue(Map<Object?, Object?> item) =>
      queueLinuxItem(item, files);

  test('text', () async {
    expect(await queue({'text': 'Call Sam'}), (added: 1, refused: 0));

    expect(queued().single.text, 'Call Sam');
  });

  test('links become one item each', () async {
    final result = await queue({
      'uris': ['https://example.com/a?b=1&c=2#d', 'https://example.org/'],
      'text': 'https://example.com/a?b=1&c=2#d',
    });

    expect(result, (added: 2, refused: 0));
    expect(queued().map((s) => s.text).toSet(),
        {'https://example.com/a?b=1&c=2#d', 'https://example.org/'});
  });

  test('a Firefox link keeps its page title', () async {
    await queue({'mozUrl': _mozUrl('https://example.com/\nThe page – title')});

    expect(queued().single.text, 'https://example.com/');
    expect(queued().single.subject, 'The page – title');
  });

  test('a title that is empty or the address again is dropped', () async {
    await queue({'mozUrl': _mozUrl('https://a.test/\n')});
    await queue({'mozUrl': _mozUrl('https://b.test/\nhttps://b.test/')});

    expect(queued().map((s) => s.subject), [null, null]);
  });

  test('a link offered both ways keeps its title', () async {
    final result = await queue({
      'uris': ['https://example.com/'],
      'mozUrl': _mozUrl('https://example.com/\nExample'),
    });

    expect(result, (added: 1, refused: 0));
    expect(queued().single.subject, 'Example');
  });

  test("another address's title is not borrowed", () async {
    await queue({
      'uris': ['https://example.com/'],
      'mozUrl': _mozUrl('https://example.org/\nOther'),
    });

    expect(queued().single.subject, isNull);
  });

  test('image bytes win over the link they came from', () async {
    final result = await queue({
      'uris': ['https://example.com/cat.png'],
      'image': _png,
    });

    expect(result, (added: 1, refused: 0));
    expect(queued().single.attachmentMimeType, 'image/png');
    expect(attachmentOf(queued().single), _png);
  });

  test('a file wins over the image bytes sent beside it', () async {
    final file = File('${files.path}/first.txt')
      ..writeAsStringSync('Buy stamps');

    await queueLinuxItem({
      'uris': [file.uri.toString()],
      'image': _png,
    }, files);

    expect(queued().single.text, 'Buy stamps');
    expect(queued().single.hasAttachment, isFalse);
  });

  test('bytes that are not an image fall through to the link', () async {
    await queue({
      'uris': ['https://example.com/page'],
      'image': Uint8List.fromList(utf8.encode('<html></html>')),
    });

    expect(queued().single.text, 'https://example.com/page');
    expect(queued().single.hasAttachment, isFalse);
  });

  test('two files give two items: an image copied, a text file read',
      () async {
    final picture = source('été photo.png', _png);
    final note = source('a note.txt', utf8.encode('Buy é stamps'));

    final result = await queue({
      'uris': [address(picture), address(note)],
    });

    expect(result, (added: 2, refused: 0));
    final shares = queued();
    final image = shares.singleWhere((s) => s.hasAttachment);
    expect(image.attachmentMimeType, 'image/png');
    expect(attachmentOf(image), _png);
    expect(shares.singleWhere((s) => !s.hasAttachment).text, 'Buy é stamps');
    expect(picture.existsSync(), isTrue);
    expect(note.existsSync(), isTrue);
  });

  test('files and a link sent together are all taken', () async {
    final note = source('note.txt', utf8.encode('Note'));

    final result = await queue({
      'uris': [address(note), 'https://example.com/'],
    });

    expect(result, (added: 2, refused: 0));
  });

  test('an image is recognised by its content whatever its name', () async {
    await queue({
      'uris': [address(source('download', _png))],
    });

    expect(queued().single.attachmentMimeType, 'image/png');
  });

  test('a symbolic link is followed to its file', () async {
    final note = source('note.txt', utf8.encode('Linked'));
    final link = Link(p.join(sources.path, 'link.txt'))..createSync(note.path);

    await queue({
      'uris': [Uri.file(link.path).toString()],
    });

    expect(queued().single.text, 'Linked');
  });

  final refused = <String, String Function()>{
    'a text file over 1 MiB': () => address(
        source('big.txt', List.filled(linuxSharedTextFileMaxBytes + 1, 0x61))),
    'a binary file': () => address(source('data.bin', [0x61, 0, 0x62])),
    'a file that is not UTF-8': () =>
        address(source('latin1.txt', [0x63, 0xe9])),
    'a blank file': () => address(source('blank.txt', utf8.encode(' \n'))),
    'a folder': () => Uri.directory(sources.path).toString(),
    'a device': () => 'file:///dev/null',
    'a missing file': () =>
        Uri.file(p.join(sources.path, 'gone.txt')).toString(),
    'a file on another machine': () => 'file://elsewhere/etc/hostname',
  };

  for (final entry in refused.entries) {
    test('${entry.key} is refused', () async {
      final result = await queue({
        'uris': [entry.value()],
      });

      expect(result, (added: 0, refused: 1));
      expect(queued(), isEmpty);
    });
  }

  test('a good file beside a bad one is added', () async {
    final note = source('note.txt', utf8.encode('Good'));

    final result = await queue({
      'uris': [Uri.directory(sources.path).toString(), address(note)],
    });

    expect(result, (added: 1, refused: 1));
    expect(queued().single.text, 'Good');
  });

  test('an item with nothing in it is refused', () async {
    expect(await queue({'text': '  '}), (added: 0, refused: 1));
    expect(queued(), isEmpty);
  });
}
