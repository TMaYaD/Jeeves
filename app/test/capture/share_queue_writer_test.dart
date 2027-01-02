/// Writing into the share queue from Dart (issue #1500).
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:jeeves/capture/share_queue_writer.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory files;

  setUp(() async => files = await Directory.systemTemp.createTemp('queue'));
  tearDown(() async => files.delete(recursive: true));

  List<File> written(String folder) {
    final directory = Directory(p.join(files.path, folder));
    if (!directory.existsSync()) return [];
    return directory.listSync().whereType<File>().toList();
  }

  PendingShare onlyShare() => PendingShare.fromJson(
      jsonDecode(written('share_inbox').single.readAsStringSync()));

  test('writes one version-1 file the drain can read', () async {
    await queueShare(filesDirectory: files, text: 'Milk', subject: 'Shop');

    final file = written('share_inbox').single;
    final share = onlyShare();
    expect(p.basename(file.path), '${share.shareId}.json');
    expect(share.shareId, matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(share.receivedAtUtc.isUtc, isTrue);
    expect(share.text, 'Milk');
    expect(share.subject, 'Shop');
    expect(share.hasAttachment, isFalse);
  });

  test('an image is written beside its queue file', () async {
    await queueShare(
      filesDirectory: files,
      image: (bytes: [1, 2, 3], mimeType: 'image/png'),
    );

    final share = onlyShare();
    expect(share.attachmentRelativePath,
        'capture_attachments/${share.shareId}.png');
    expect(share.attachmentMimeType, 'image/png');
    expect(
      File(p.join(files.path, share.attachmentRelativePath)).readAsBytesSync(),
      [1, 2, 3],
    );
  });

  test('a type with no known extension is kept as .bin', () async {
    await queueShare(
      filesDirectory: files,
      image: (bytes: [1], mimeType: 'image/x-nobody-knows'),
    );

    expect(onlyShare().attachmentRelativePath, endsWith('.bin'));
  });

  test('a failed write of the queue file leaves nothing behind', () async {
    // A file where the queue folder belongs.
    File(p.join(files.path, 'share_inbox')).writeAsStringSync('in the way');

    await expectLater(
      queueShare(
        filesDirectory: files,
        image: (bytes: [1], mimeType: 'image/png'),
      ),
      throwsA(isA<FileSystemException>()),
    );

    expect(written('capture_attachments'), isEmpty);
  });
}
