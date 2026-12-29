@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:path/path.dart' as p;

import '../test_helpers.dart';

PendingShare _share({String? text, String? subject, bool image = false}) =>
    PendingShare(
      shareId: 's',
      receivedAtUtc: DateTime.utc(2026, 11, 11),
      text: text,
      subject: subject,
      attachmentRelativePath: image ? 'capture_attachments/s.png' : null,
      attachmentMimeType: image ? 'image/png' : null,
    );

void main() {
  setUpAll(configureSqliteForTests);

  group('captureFieldsForShare', () {
    test('text only: the text is the title', () {
      final fields = captureFieldsForShare(_share(text: '  Buy milk  '))!;
      expect(fields.title, 'Buy milk');
      expect(fields.notes, isNull);
    });

    test('text over 500 characters: clipped title, full text in notes', () {
      final long = 'a' * 700;
      final fields = captureFieldsForShare(_share(text: long))!;
      expect(fields.title, hasLength(captureTitleMaxLength));
      expect(fields.notes, long);
    });

    test('URL plus subject: subject is the title, full text in notes', () {
      final fields = captureFieldsForShare(
        _share(text: 'https://example.com/a', subject: 'Page title'),
      )!;
      expect(fields.title, 'Page title');
      expect(fields.notes, 'https://example.com/a');
    });

    test('URL with surrounding text: the text minus the URL is the title', () {
      final fields = captureFieldsForShare(
        _share(text: 'Read this https://example.com/a tonight'),
      )!;
      expect(fields.title, 'Read this tonight');
      expect(fields.notes, 'Read this https://example.com/a tonight');
    });

    test('URL alone: the URL is the title', () {
      final fields =
          captureFieldsForShare(_share(text: 'https://example.com/a'))!;
      expect(fields.title, 'https://example.com/a');
    });

    test('image only: fixed fallback title', () {
      expect(captureFieldsForShare(_share(image: true))!.title,
          sharedImageFallbackTitle);
    });

    test('image with subject and no text: the subject', () {
      expect(captureFieldsForShare(_share(image: true, subject: 'Receipt'))!.title,
          'Receipt');
    });

    test('image with text: the text is the title', () {
      expect(captureFieldsForShare(_share(image: true, text: 'Whiteboard'))!.title,
          'Whiteboard');
    });

    test('whitespace-only text counts as no text', () {
      expect(captureFieldsForShare(_share(text: '   ', image: true))!.title,
          sharedImageFallbackTitle);
    });

    test('nothing to capture yields null', () {
      expect(captureFieldsForShare(_share(text: '  ')), isNull);
    });
  });

  group('PendingShare.fromJson', () {
    test('rejects an unknown version', () {
      expect(
        () => PendingShare.fromJson({'version': 2, 'shareId': 'x', 'receivedAt': '2026-11-11T00:00:00Z'}),
        throwsFormatException,
      );
    });
  });

  group('drainShareInbox log', () {
    const shared = 'zebra-quartz-42';

    late GtdDatabase db;
    late Directory filesDirectory;
    late Directory inbox;
    late List<String> log;
    late DebugPrintCallback originalDebugPrint;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      filesDirectory = Directory.systemTemp.createTempSync('share_inbox_log');
      inbox = Directory(p.join(filesDirectory.path, shareInboxDirectoryName))
        ..createSync();
      log = [];
      originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) => log.add(message ?? '');
    });

    tearDown(() async {
      debugPrint = originalDebugPrint;
      await db.close();
      filesDirectory.deleteSync(recursive: true);
    });

    File queue(String name, String contents) =>
        File(p.join(inbox.path, name))..writeAsStringSync(contents);

    String shareJson(String shareId) => jsonEncode({
          'version': 1,
          'shareId': shareId,
          'receivedAt': '2026-12-05T08:00:00Z',
          'text': shared,
        });

    Future<int> drain() => drainShareInbox(
          db: db,
          filesDirectory: filesDirectory,
          userId: 'user-1',
        );

    test('a file that does not parse is logged by name and kind of error only',
        () async {
      final bad = queue('bad.json', '{"version":1,"text":"$shared" oops');
      final good = queue('good.json', shareJson('good'));

      expect(await drain(), 1);
      expect(bad.existsSync(), isTrue);
      expect(good.existsSync(), isFalse);
      expect(log, hasLength(1));
      expect(log.single, contains('bad.json'));
      expect(log.single, contains('FormatException'));
      expect(log.single, isNot(contains(shared)));
    });

    test('an item the database refuses is logged by name and kind of error only',
        () async {
      await db.customStatement(
        'CREATE TRIGGER captures_insert_fails BEFORE INSERT ON captures '
        "BEGIN SELECT RAISE(ABORT, 'captures is unwritable'); END",
      );
      final share = queue('share.json', shareJson('share'));
      final push = queue(
        'push.json',
        jsonEncode({
          'version': 2,
          'pushId': 'push',
          'receivedAt': '2026-12-05T09:00:00Z',
          'senderPackage': 'com.example.mailwatcher',
          'itemId': null,
          'text': shared,
          'notes': null,
          'link': null,
          'appName': null,
        }),
      );

      expect(await drain(), 0);
      expect(share.existsSync(), isTrue);
      expect(push.existsSync(), isTrue);
      expect(log, hasLength(2));
      for (final name in ['share.json', 'push.json']) {
        expect(log.where((line) => line.contains(name)), hasLength(1));
      }
      for (final line in log) {
        expect(line, contains('SqliteException'));
        expect(line, isNot(contains(shared)));
      }
    });
  });
}
