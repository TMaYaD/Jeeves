@TestOn('!browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:jeeves/capture/share_inbox_host.dart';
import 'package:jeeves/capture/shared_items_folder.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:path/path.dart' as p;

import '../test_helpers.dart';

const _imageId = '44444444-4444-4444-8444-444444444444';
const _textId = '11111111-1111-4111-8111-111111111111';
const _imagePath = 'capture_attachments/$_imageId.png';
const _imageBytes = [1, 2, 3, 4];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(configureSqliteForTests);

  late Directory root;
  late Directory from;
  late Directory to;
  late List<String> log;
  late DebugPrintCallback originalDebugPrint;

  setUp(() {
    root = Directory.systemTemp.createTempSync('shared_items');
    from = Directory(p.join(root.path, 'shared'))..createSync();
    to = Directory(p.join(root.path, 'support'))..createSync();
    log = [];
    originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => log.add(message ?? '');
  });

  tearDown(() {
    debugPrint = originalDebugPrint;
    root.deleteSync(recursive: true);
  });

  File inFrom(String relativePath) => File(p.join(from.path, relativePath));
  File inTo(String relativePath) => File(p.join(to.path, relativePath));

  File write(File file, String contents) {
    file.parent.createSync(recursive: true);
    return file..writeAsStringSync(contents);
  }

  File writeImage(File file) {
    file.parent.createSync(recursive: true);
    return file..writeAsBytesSync(_imageBytes);
  }

  String shareJson(String shareId, {String? text, String? attachmentPath}) =>
      jsonEncode({
        'version': 1,
        'shareId': shareId,
        'receivedAt': '2026-11-11T08:00:00Z',
        'text': text,
        'subject': null,
        'attachment': attachmentPath == null
            ? null
            : {'relativePath': attachmentPath, 'mimeType': 'image/png'},
      });

  File queueImage({String attachmentPath = _imagePath}) => write(
        inFrom('share_inbox/image.json'),
        shareJson(_imageId, attachmentPath: attachmentPath),
      );

  File queueText() => write(
        inFrom('share_inbox/text.json'),
        shareJson(_textId, text: 'Call the plumber'),
      );

  Future<void> collect() => collectSharedItems(from: from, to: to);

  /// Collects while another program makes its own change: [swap] runs on the
  /// real files, right after the collector has looked at what is at [path].
  Future<void> collectSwappingAfterCheckOf(String path, void Function() swap) {
    var swapped = false;
    return IOOverrides.runZoned(
      collect,
      fseGetType: (checked, followLinks) async {
        final type = await Zone.root.run(
          () => FileSystemEntity.type(checked, followLinks: followLinks),
        );
        if (!swapped && checked == path) {
          swapped = true;
          swap();
        }
        return type;
      },
    );
  }

  void replaceWithLink(File file, File target) {
    file.deleteSync();
    Link(file.path).createSync(target.path);
  }

  test('an item and its image move into the app folder', () async {
    queueImage();
    writeImage(inFrom(_imagePath));

    await collect();

    expect(inTo('share_inbox/image.json').existsSync(), isTrue);
    expect(inTo(_imagePath).readAsBytesSync(), _imageBytes);
    expect(inFrom('share_inbox/image.json').existsSync(), isFalse);
    expect(inFrom(_imagePath).existsSync(), isFalse);
    expect(log, isEmpty);
  });

  test('an image that moved before the app was killed is not lost', () async {
    queueImage();
    writeImage(inTo(_imagePath));

    await collect();

    expect(inTo('share_inbox/image.json').existsSync(), isTrue);
    expect(inTo(_imagePath).readAsBytesSync(), _imageBytes);
    expect(inFrom('share_inbox/image.json').existsSync(), isFalse);
  });

  test('an item whose image is nowhere waits', () async {
    final json = queueImage();

    await collect();

    expect(json.existsSync(), isTrue);
    expect(inTo('share_inbox/image.json').existsSync(), isFalse);
    expect(log, isNotEmpty);
  });

  test('a path that climbs out of the folder is refused', () async {
    final outside = write(File(p.join(root.path, 'secret.png')), 'secret');
    for (final path in [
      '../secret.png',
      'capture_attachments/../../secret.png',
      'capture_attachments/..',
      'capture_attachments/.',
      'capture_attachments/',
      'capture_attachments/nested/$_imageId.png',
      'share_inbox/$_imageId.png',
      outside.path,
    ]) {
      final json = queueImage(attachmentPath: path);
      writeImage(inFrom('capture_attachments/nested/$_imageId.png'));
      writeImage(inFrom('share_inbox/$_imageId.png'));

      await collect();

      expect(json.existsSync(), isTrue, reason: path);
      expect(inTo('share_inbox/image.json').existsSync(), isFalse,
          reason: path);
      expect(outside.readAsStringSync(), 'secret', reason: path);
    }
    expect(log, isNotEmpty);
  });

  test('an image that is a symbolic link is not followed', () async {
    final target = write(File(p.join(root.path, 'secret.png')), 'secret');
    final json = queueImage();
    Directory(p.join(from.path, 'capture_attachments')).createSync();
    Link(inFrom(_imagePath).path).createSync(target.path);

    await collect();

    expect(json.existsSync(), isTrue);
    expect(Link(inFrom(_imagePath).path).existsSync(), isTrue);
    expect(inTo(_imagePath).existsSync(), isFalse);
    expect(target.readAsStringSync(), 'secret');
    expect(log, isNotEmpty);
  });

  test('a queued file that is a symbolic link is not followed', () async {
    final target = write(
      File(p.join(root.path, 'elsewhere.json')),
      shareJson(_textId, text: 'Not mine'),
    );
    Directory(p.join(from.path, 'share_inbox')).createSync();
    final link = Link(inFrom('share_inbox/linked.json').path)
      ..createSync(target.path);

    await collect();

    expect(link.existsSync(), isTrue);
    expect(inTo('share_inbox/linked.json').existsSync(), isFalse);
    expect(log, isNotEmpty);
  });

  test('what was read is what arrives, whatever replaces the queued file',
      () async {
    final target = write(
      File(p.join(root.path, 'elsewhere.json')),
      shareJson(_textId, text: 'Not mine'),
    );
    final json = queueImage();
    final queued = json.readAsStringSync();
    writeImage(inFrom(_imagePath));

    // The image is looked at after the queued file has been read.
    await collectSwappingAfterCheckOf(
      inFrom(_imagePath).path,
      () => replaceWithLink(json, target),
    );

    final arrived = inTo('share_inbox/image.json').path;
    expect(FileSystemEntity.typeSync(arrived, followLinks: false),
        FileSystemEntityType.file);
    expect(File(arrived).readAsStringSync(), queued);
    expect(target.existsSync(), isTrue);
  });

  test('an image replaced by a link as it is taken does not come in', () async {
    final target = write(File(p.join(root.path, 'secret.png')), 'secret');
    final json = queueImage();
    final image = writeImage(inFrom(_imagePath));

    await collectSwappingAfterCheckOf(
      image.path,
      () => replaceWithLink(image, target),
    );

    expect(
      FileSystemEntity.typeSync(inTo(_imagePath).path, followLinks: false),
      FileSystemEntityType.notFound,
    );
    expect(json.existsSync(), isTrue);
    expect(inTo('share_inbox/image.json').existsSync(), isFalse);
    expect(target.readAsStringSync(), 'secret');
    expect(log, isNotEmpty);
  });

  test('nothing is collected from a queue folder that is a link', () async {
    final elsewhere = Directory(p.join(root.path, 'elsewhere'))..createSync();
    final json = write(
      File(p.join(elsewhere.path, 'text.json')),
      shareJson(_textId, text: 'Not mine'),
    );
    Link(p.join(from.path, 'share_inbox')).createSync(elsewhere.path);

    await collect();

    expect(json.existsSync(), isTrue);
    expect(inTo('share_inbox/text.json').existsSync(), isFalse);
    expect(log, isNotEmpty);
  });

  test('nothing is collected from an attachments folder that is a link',
      () async {
    final elsewhere = Directory(p.join(root.path, 'elsewhere'))..createSync();
    final image = writeImage(File(p.join(elsewhere.path, '$_imageId.png')));
    Link(p.join(from.path, 'capture_attachments')).createSync(elsewhere.path);
    final json = queueImage();
    queueText();

    await collect();

    expect(image.existsSync(), isTrue);
    expect(json.existsSync(), isTrue);
    expect(inTo(_imagePath).existsSync(), isFalse);
    expect(inTo('share_inbox/text.json').existsSync(), isTrue);
    expect(log, isNotEmpty);
  });

  test('a stored file is never overwritten', () async {
    final stored = write(inTo(_imagePath), 'already stored');
    final json = queueImage();
    writeImage(inFrom(_imagePath));

    await collect();

    expect(stored.readAsStringSync(), 'already stored');
    expect(json.existsSync(), isTrue);
    expect(inFrom(_imagePath).existsSync(), isTrue);
    expect(log, isNotEmpty);
  });

  test('an unreadable item stays and the good one beside it moves', () async {
    final bad = write(inFrom('share_inbox/bad.json'), '{not json');
    queueText();

    await collect();

    expect(bad.readAsStringSync(), '{not json');
    expect(inTo('share_inbox/text.json').existsSync(), isTrue);
    expect(log, isNotEmpty);
  });

  test('what was shared is not logged when its item cannot be read', () async {
    const shared = 'zebra-quartz-42';
    write(inFrom('share_inbox/bad.json'), '{"version":1,"text":"$shared" oops');
    queueText();

    await collect();

    expect(log, isNotEmpty);
    expect(log.join('\n'), isNot(contains(shared)));
    expect(inTo('share_inbox/text.json').existsSync(), isTrue);
  });

  group('what a Share extension stopped part way leaves behind', () {
    const orphanId = '66666666-6666-4666-8666-666666666666';

    Future<void> collectTwoDaysLater() => collectSharedItems(
          from: from,
          to: to,
          now: DateTime.now().add(const Duration(days: 2)),
        );

    test('is removed once it is a day old', () async {
      final image =
          writeImage(inFrom('capture_attachments/$orphanId.png'));
      final half =
          write(inFrom('share_inbox/$orphanId.json.tmp'), '{"version":1');

      await collectTwoDaysLater();

      expect(image.existsSync(), isFalse);
      expect(half.existsSync(), isFalse);
    });

    test('stays while it may still be on its way', () async {
      final image =
          writeImage(inFrom('capture_attachments/$orphanId.png'));
      final half =
          write(inFrom('share_inbox/$orphanId.json.tmp'), '{"version":1');

      await collect();

      expect(image.existsSync(), isTrue);
      expect(half.existsSync(), isTrue);
    });

    test('never includes the image of an item still queued', () async {
      // An item that cannot be taken: the app already holds its image name.
      write(inTo(_imagePath), 'already stored');
      final json = write(
        inFrom('share_inbox/$_imageId.json'),
        shareJson(_imageId, attachmentPath: _imagePath),
      );
      final image = writeImage(inFrom(_imagePath));

      await collectTwoDaysLater();

      expect(json.existsSync(), isTrue);
      expect(image.existsSync(), isTrue);
    });

    test('never includes a file the extension did not name', () async {
      final other = writeImage(inFrom('capture_attachments/holiday.png'));

      await collectTwoDaysLater();

      expect(other.existsSync(), isTrue);
    });
  });

  test('a folder with nothing in it yet is fine', () async {
    await collect();

    expect(log, isEmpty);
  });

  test('two passes at once make one Capture with its image', () async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    queueImage();
    writeImage(inFrom(_imagePath));

    Future<void> pass() async {
      await collectSharedItems(from: from, to: to);
      await drainShareInbox(db: db, filesDirectory: to, userId: 'local');
    }

    await Future.wait([pass(), pass()]);

    expect(await db.select(db.captures).get(), hasLength(1));
    final attachment = await db.select(db.captureAttachments).getSingle();
    expect(inTo(attachment.relativePath).readAsBytesSync(), _imageBytes);
    expect(log, isEmpty);
  });

  test('the folder is the one the native side names', () async {
    const channel = MethodChannel('jeeves/shared_items');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      return from.path;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final folder = await macSharedItemsFolder();

    expect(folder.path, from.path);
    expect(methods, ['getFolderPath']);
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

    test('elsewhere there is no host', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      expect(shareInboxHostFor(child: child), same(child));
    });
  });
}
