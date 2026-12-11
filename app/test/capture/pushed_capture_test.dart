import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/pushed_capture.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:path/path.dart' as p;

import '../test_helpers.dart';

const String _fixtures = 'test/fixtures/share_inbox';

PushedCapture _push({
  String pushId = 'push-1',
  String senderPackage = 'com.example.mailwatcher',
  String? itemId = 'm-123',
  String text = 'Reply to Priya about the lease',
  String? notes,
  String? link,
  String? appName,
  String? senderLabel,
}) =>
    PushedCapture(
      pushId: pushId,
      receivedAtUtc: DateTime.utc(2026, 12, 5, 8),
      senderPackage: senderPackage,
      itemId: itemId,
      text: text,
      notes: notes,
      link: link,
      appName: appName,
      senderLabel: senderLabel,
    );

/// Writes [json] into a fresh queue directory under [filesDirectory] and
/// returns the file, so a test can assert on whether the drain kept it.
File _queue(Directory filesDirectory, String name, String json) {
  final inbox = Directory(p.join(filesDirectory.path, shareInboxDirectoryName))
    ..createSync(recursive: true);
  final file = File(p.join(inbox.path, name))..writeAsStringSync(json);
  return file;
}

String _pushJson({
  required String pushId,
  String senderPackage = 'com.example.mailwatcher',
  String? itemId = 'm-123',
  String text = 'Reply to Priya about the lease',
  String? notes,
  String? link,
  String? appName,
  String? senderLabel,
  String receivedAt = '2026-12-05T08:00:00Z',
}) =>
    jsonEncode({
      'version': 2,
      'pushId': pushId,
      'receivedAt': receivedAt,
      'senderPackage': senderPackage,
      'itemId': itemId,
      'text': text,
      'notes': notes,
      'link': link,
      'appName': appName,
      'senderLabel': senderLabel,
    });

/// A database interceptor that holds back the first read or write until the
/// test lets it go.
///
/// A drain lists the queue folder before it touches the database, so a call
/// that is held here is a call that happens after the listing. That lets a
/// test catch a drain between its listing and its work, and publish a file
/// that the running pass cannot see.
class _GatedQueries extends drift.QueryInterceptor {
  /// Completes when a call is held back.
  final Completer<void> blocked = Completer<void>();

  /// Completes when the held call may go.
  final Completer<void> release = Completer<void>();

  bool _held = false;

  Future<T> _gated<T>(Future<T> Function() call) async {
    if (!_held) {
      _held = true;
      if (!blocked.isCompleted) blocked.complete();
      await release.future;
    }
    return call();
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    drift.QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) =>
      _gated(() => executor.runSelect(statement, args));

  @override
  Future<int> runInsert(
    drift.QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) =>
      _gated(() => executor.runInsert(statement, args));
}

void main() {
  setUpAll(configureSqliteForTests);

  group('PushedCapture.fromJson', () {
    test('reads the pinned full fixture', () {
      final json = jsonDecode(File('$_fixtures/pushed_full.json').readAsStringSync());
      final push = PushedCapture.fromJson(json);
      expect(push.pushId, '55555555-5555-4555-8555-555555555555');
      expect(push.receivedAtUtc, DateTime.utc(2026, 12, 5, 8));
      expect(push.senderPackage, 'com.example.mailwatcher');
      expect(push.itemId, 'm-123');
      expect(push.text, 'Reply to Priya about the lease');
      expect(push.notes, 'She needs an answer by Friday');
      expect(push.link, 'https://mail.example.com/m/123');
      expect(push.appName, 'Mail Watcher');
      expect(push.senderLabel, isNull);
    });

    test('reads the name Android gave the sender from the pinned fixture', () {
      final json = jsonDecode(
          File('$_fixtures/pushed_with_sender_label.json').readAsStringSync());
      final push = PushedCapture.fromJson(json);
      expect(push.senderLabel, 'Mail');
      expect(push.appName, 'Mail Watcher');
    });

    test('a file written before senderLabel existed reads as no label', () {
      final json = jsonDecode(_pushJson(pushId: 'push-1'))
        ..remove('senderLabel');
      expect(PushedCapture.fromJson(json).senderLabel, isNull);
    });

    test('refuses a senderLabel that is not a string', () {
      final json = jsonDecode(_pushJson(pushId: 'push-1'));
      json['senderLabel'] = 42;
      expect(() => PushedCapture.fromJson(json), throwsFormatException);
    });

    test('reads the pinned text-only fixture, whose optional fields are null',
        () {
      final json =
          jsonDecode(File('$_fixtures/pushed_text_only.json').readAsStringSync());
      final push = PushedCapture.fromJson(json);
      expect(push.itemId, isNull);
      expect(push.notes, isNull);
      expect(push.link, isNull);
      expect(push.appName, isNull);
      expect(push.captureId, push.pushId,
          reason: 'with no item id, every send is its own Capture');
    });

    test('refuses a version-1 share', () {
      final json =
          jsonDecode(File('$_fixtures/text.json').readAsStringSync());
      expect(() => PushedCapture.fromJson(json), throwsFormatException);
    });

    test('refuses a version it does not know', () {
      expect(
        () => PushedCapture.fromJson({'version': 3}),
        throwsFormatException,
      );
    });

    test('refuses a file that is missing a key', () {
      final json = jsonDecode(_pushJson(pushId: 'push-1'))
        ..remove('link');
      expect(() => PushedCapture.fromJson(json), throwsFormatException);
    });

    test('refuses a field that is not a string', () {
      final json = jsonDecode(_pushJson(pushId: 'push-1'));
      json['notes'] = 42;
      expect(() => PushedCapture.fromJson(json), throwsFormatException);
    });

    test('refuses a malformed instant', () {
      final json = jsonDecode(_pushJson(pushId: 'push-1'));
      json['receivedAt'] = 'not a time';
      expect(() => PushedCapture.fromJson(json), throwsFormatException);
    });
  });

  group('captureFieldsForPush', () {
    test('the text is the title, and the sender\'s notes ride along', () {
      final fields = captureFieldsForPush(
        _push(notes: 'She needs an answer by Friday'),
      );
      expect(fields.title, 'Reply to Priya about the lease');
      expect(fields.notes, 'She needs an answer by Friday');
    });

    test('no notes: none on the Capture', () {
      expect(captureFieldsForPush(_push()).notes, isNull);
    });

    test('text over 500 characters: clipped title, full text in notes', () {
      final long = 'a' * 700;
      final fields = captureFieldsForPush(_push(text: long));
      expect(fields.title, hasLength(captureTitleMaxLength));
      expect(fields.notes, long);
    });

    test('text over 500 characters with notes: text, blank line, notes', () {
      final long = 'a' * 700;
      final fields =
          captureFieldsForPush(_push(text: long, notes: 'By Friday'));
      expect(fields.title, hasLength(captureTitleMaxLength));
      expect(fields.notes, '$long\n\nBy Friday');
    });

    test('text over 500 characters: the title is not cut inside a surrogate '
        'pair', () {
      // 499 letters, then an emoji whose two UTF-16 units straddle the cut.
      final long = '${'a' * 499}\u{1F600}${'b' * 10}';
      final fields = captureFieldsForPush(_push(text: long));

      expect(fields.title, 'a' * 499);
      expect(fields.title, hasLength(captureTitleMaxLength - 1));
      expect(fields.notes, long);
    });

    test('text over 500 characters: an emoji before the cut stays whole', () {
      final long = '${'a' * 498}\u{1F600}${'b' * 10}';
      final fields = captureFieldsForPush(_push(text: long));

      expect(fields.title, '${'a' * 498}\u{1F600}');
      expect(fields.title, hasLength(captureTitleMaxLength));
      expect(fields.notes, long);
    });

    test('a URL in the text is left alone: this is not the share sheet', () {
      final fields = captureFieldsForPush(
        _push(text: 'Read https://example.com/a tonight'),
      );
      expect(fields.title, 'Read https://example.com/a tonight');
      expect(fields.notes, isNull);
    });
  });

  group('drainShareInbox with pushes', () {
    late GtdDatabase db;
    late Directory filesDirectory;

    setUp(() async {
      db = GtdDatabase(NativeDatabase.memory());
      filesDirectory = await Directory.systemTemp.createTemp('pushed_capture');
    });

    tearDown(() async {
      await db.close();
      await filesDirectory.delete(recursive: true);
    });

    Future<int> drain() =>
        drainShareInbox(db: db, filesDirectory: filesDirectory, userId: 'local');

    test('a pushed Capture stores its link and the app name', () async {
      _queue(filesDirectory, 'push-com.example.mailwatcher-1.json',
          File('$_fixtures/pushed_full.json').readAsStringSync());

      expect(await drain(), 1);

      final capture = await db.select(db.captures).getSingle();
      expect(capture.id,
          pushedCaptureIdFor('com.example.mailwatcher', 'm-123'));
      expect(capture.title, 'Reply to Priya about the lease');
      expect(capture.notes, 'She needs an answer by Friday');
      expect(capture.captureSource, 'app_push');
      expect(capture.sourceAppName, 'Mail Watcher');
      expect(capture.sourceLink, 'https://mail.example.com/m/123');
      expect(capture.sourcePackage, 'com.example.mailwatcher');
      expect(capture.sourcePackageLabel, isNull);
      expect(capture.createdAt, DateTime.utc(2026, 12, 5, 8));
      expect(capture.clarifiedAt, isNull);
      expect(
        Directory(p.join(filesDirectory.path, shareInboxDirectoryName))
            .listSync(),
        isEmpty,
      );
    });

    test('a pushed Capture stores the name Android gave the sender', () async {
      _queue(filesDirectory, 'push-com.example.mailwatcher-1.json',
          File('$_fixtures/pushed_with_sender_label.json').readAsStringSync());

      expect(await drain(), 1);

      final capture = await db.select(db.captures).getSingle();
      expect(capture.sourcePackage, 'com.example.mailwatcher');
      expect(capture.sourcePackageLabel, 'Mail');
      // The sender's own claim is kept as it was, and is not the label.
      expect(capture.sourceAppName, 'Mail Watcher');
    });

    test('the same id queued twice before a drain makes one Capture, with the '
        'first text', () async {
      _queue(
        filesDirectory,
        'push-a.json',
        _pushJson(
          pushId: 'push-1',
          text: 'First wording',
          receivedAt: '2026-12-05T08:00:00Z',
        ),
      );
      _queue(
        filesDirectory,
        'push-b.json',
        _pushJson(
          pushId: 'push-2',
          text: 'Second wording',
          receivedAt: '2026-12-05T08:01:00Z',
        ),
      );

      expect(await drain(), 1);

      final capture = await db.select(db.captures).getSingle();
      expect(capture.title, 'First wording');
    });

    test('the same id from two apps makes two Captures', () async {
      _queue(filesDirectory, 'push-a.json', _pushJson(pushId: 'push-1'));
      _queue(
        filesDirectory,
        'push-b.json',
        _pushJson(pushId: 'push-2', senderPackage: 'com.example.chat'),
      );

      expect(await drain(), 2);
      expect(await db.select(db.captures).get(), hasLength(2));
    });

    test('no id, sent twice: two Captures', () async {
      _queue(filesDirectory, 'push-a.json',
          _pushJson(pushId: 'push-1', itemId: null));
      _queue(filesDirectory, 'push-b.json',
          _pushJson(pushId: 'push-2', itemId: null));

      expect(await drain(), 2);
      expect(await db.select(db.captures).get(), hasLength(2));
    });

    test('a push whose Capture already exists only deletes its file', () async {
      _queue(filesDirectory, 'push-a.json', _pushJson(pushId: 'push-1'));
      expect(await drain(), 1);
      final file = _queue(
        filesDirectory,
        'push-b.json',
        _pushJson(pushId: 'push-2', text: 'Later wording'),
      );

      expect(await drain(), 0);
      expect(file.existsSync(), isFalse);
      expect((await db.select(db.captures).getSingle()).title,
          'Reply to Priya about the lease');
    });

    test('a push whose Capture was clarified is not brought back', () async {
      _queue(filesDirectory, 'push-a.json', _pushJson(pushId: 'push-1'));
      await drain();
      final id = pushedCaptureIdFor('com.example.mailwatcher', 'm-123');
      await db.captureDao.stampClarified(id, at: DateTime.utc(2026, 12, 5, 9));

      _queue(filesDirectory, 'push-b.json', _pushJson(pushId: 'push-2'));
      expect(await drain(), 0);

      final capture = await db.captureDao.getCapture(id);
      expect(capture!.clarifiedAt, DateTime.utc(2026, 12, 5, 9));
      expect(await db.captureDao.watchInbox().first, isEmpty);
    });

    test('a malformed version-2 file is left in the queue', () async {
      final bad = _queue(filesDirectory, 'push-bad.json',
          '{"version":2,"pushId":"x"}');

      expect(await drain(), 0);
      expect(bad.existsSync(), isTrue);
      expect(await db.select(db.captures).get(), isEmpty);
    });

    test('a version this build does not know is left in the queue', () async {
      final future = _queue(filesDirectory, 'push-future.json',
          '{"version":3,"pushId":"x"}');

      expect(await drain(), 0);
      expect(future.existsSync(), isTrue);
      expect(await db.select(db.captures).get(), isEmpty);
    });

    test('a share and a push drain together, oldest first', () async {
      _queue(filesDirectory, 'share.json',
          File('$_fixtures/text.json').readAsStringSync());
      _queue(filesDirectory, 'push-a.json', _pushJson(pushId: 'push-1'));

      expect(await drain(), 2);
      final captures = await db.select(db.captures).get();
      expect(captures.map((c) => c.captureSource).toSet(),
          {'share_sheet', 'app_push'});
    });

    test('a drain asked for while one runs stores what arrived after the '
        'first one began', () async {
      await db.close();
      final gate = _GatedQueries();
      db = GtdDatabase(NativeDatabase.memory().interceptWith(gate));

      _queue(filesDirectory, 'push-a.json',
          File('$_fixtures/pushed_full.json').readAsStringSync());

      final first = drain();

      // The first pass has listed the queue and is now held at the database.
      await gate.blocked.future;

      // The second push lands after that listing, so the running pass cannot
      // see it and the follow-up pass has to.
      _queue(filesDirectory, 'push-b.json',
          File('$_fixtures/pushed_text_only.json').readAsStringSync());

      final second = drain();

      gate.release.complete();

      expect(await first, 1, reason: 'the running pass stores only push-a');
      expect(await second, 1, reason: 'the follow-up pass stores push-b');
      expect(identical(first, second), isFalse,
          reason: 'the follow-up pass is a pass of its own');
      expect(await db.select(db.captures).get(), hasLength(2));
    });

    test('drains asked for together share one follow-up pass', () async {
      _queue(filesDirectory, 'push-a.json',
          File('$_fixtures/pushed_full.json').readAsStringSync());
      _queue(filesDirectory, 'push-b.json',
          File('$_fixtures/pushed_text_only.json').readAsStringSync());

      final first = drain();
      final second = drain();
      final third = drain();

      expect(identical(second, third), isTrue,
          reason: 'calls that arrive together share one pass');

      await Future.wait([first, second, third]);

      expect(await db.select(db.captures).get(), hasLength(2));
    });
  });
}
