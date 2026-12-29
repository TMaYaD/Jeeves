import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../database/gtd_database.dart';
import 'pushed_capture.dart';

/// Longest `captures.title` the schema accepts.
const int captureTitleMaxLength = 500;

/// Title used for an image shared with no text and no subject.
const String sharedImageFallbackTitle = 'Shared image';

/// A share the native `ShareReceiverActivity` queued as
/// `filesDir/share_inbox/<shareId>.json`. The format is pinned by the fixtures
/// in `test/fixtures/share_inbox/`; the Kotlin writer names them as its contract.
class PendingShare {
  const PendingShare({
    required this.shareId,
    required this.receivedAtUtc,
    this.text,
    this.subject,
    this.attachmentRelativePath,
    this.attachmentMimeType,
  });

  final String shareId;
  final DateTime receivedAtUtc;
  final String? text;
  final String? subject;
  final String? attachmentRelativePath;
  final String? attachmentMimeType;

  bool get hasAttachment => attachmentRelativePath != null;

  /// Throws [FormatException] for anything that is not a version-1 share.
  factory PendingShare.fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      throw const FormatException('pending share is not a JSON object');
    }
    if (json['version'] != 1) {
      throw FormatException('unknown pending share version ${json['version']}');
    }
    final shareId = json['shareId'];
    final receivedAt = json['receivedAt'];
    if (shareId is! String || shareId.isEmpty || receivedAt is! String) {
      throw const FormatException('pending share lacks shareId or receivedAt');
    }
    final attachment = json['attachment'];
    String? path;
    String? mime;
    if (attachment != null) {
      if (attachment is! Map<String, Object?> ||
          attachment['relativePath'] is! String ||
          attachment['mimeType'] is! String) {
        throw const FormatException('pending share attachment is malformed');
      }
      path = attachment['relativePath'] as String;
      mime = attachment['mimeType'] as String;
    }
    final text = json['text'];
    final subject = json['subject'];
    if ((text != null && text is! String) ||
        (subject != null && subject is! String)) {
      throw const FormatException('pending share text/subject is not a string');
    }
    return PendingShare(
      shareId: shareId,
      receivedAtUtc: DateTime.parse(receivedAt).toUtc(),
      text: text as String?,
      subject: subject as String?,
      attachmentRelativePath: path,
      attachmentMimeType: mime,
    );
  }
}

final RegExp _httpUrl = RegExp(r'https?://\S+');

String? _nonBlank(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

String _clipTitle(String title) => title.length <= captureTitleMaxLength
    ? title
    : title.substring(0, captureTitleMaxLength);

/// Maps a share onto the raw Capture's `(title, notes)`.
///
/// * URL in the text → full text in notes; title is the subject, else the text
///   with the URL removed, else the URL itself.
/// * No URL → title is the text (clipped to the schema limit, with the full text
///   in notes when clipped). With an image and no text: the subject, else
///   [sharedImageFallbackTitle].
///
/// Returns null when the share carries nothing to capture (no text, no subject,
/// no attachment).
({String title, String? notes})? captureFieldsForShare(PendingShare share) {
  final text = _nonBlank(share.text);
  final subject = _nonBlank(share.subject);

  if (text != null) {
    final url = _httpUrl.firstMatch(text)?.group(0);
    if (url != null && !share.hasAttachment) {
      final withoutUrl = _nonBlank(text.replaceAll(_httpUrl, ' ').replaceAll(RegExp(r'\s+'), ' '));
      return (title: _clipTitle(subject ?? withoutUrl ?? url), notes: text);
    }
    return (
      title: _clipTitle(text),
      notes: text.length > captureTitleMaxLength ? text : null,
    );
  }
  if (subject != null) return (title: _clipTitle(subject), notes: null);
  if (share.hasAttachment) return (title: sharedImageFallbackTitle, notes: null);
  return null;
}

/// Directory, under the app files directory, the native side queues shares in.
const String shareInboxDirectoryName = 'share_inbox';

/// Databases with a drain queue of their own.
final Expando<_ShareInboxDrainQueue> _drainQueues =
    Expando<_ShareInboxDrainQueue>('share inbox drain queue');

/// The drains asked for against one database, one after the other.
///
/// A drain asked for while a pass is running is never dropped: it waits for a
/// pass that starts after the call, and calls that arrive together share that
/// one pass. So a burst of arrivals costs two passes, not one per arrival.
class _ShareInboxDrainQueue {
  /// The pass that is running now, if any.
  Future<int>? _running;

  /// The pass that will run next, shared by every caller that asked for a
  /// drain while a pass was running.
  Future<int>? _waiting;

  /// Asks for a drain. Returns the future of the pass this call gets.
  ///
  /// A caller that joins a waiting pass gets that pass's arguments (the
  /// first waiter's `filesDirectory` and `userId`), not its own.
  Future<int> request(Future<int> Function() pass) {
    final waiting = _waiting;
    if (waiting != null) return waiting;
    if (_running == null) return _start(pass);

    final completer = Completer<int>();
    _waiting = completer.future;
    _running!.then(
      (_) => _startWaiting(completer, pass),
      onError: (Object _) => _startWaiting(completer, pass),
    );
    return completer.future;
  }

  /// Runs a pass now and remembers it as the running one.
  Future<int> _start(Future<int> Function() pass) {
    final run = pass();
    _running = run;
    run.then(
      (_) => _clear(run),
      onError: (Object _) => _clear(run),
    );
    return run;
  }

  /// Runs the pass the waiting callers share.
  void _startWaiting(Completer<int> completer, Future<int> Function() pass) {
    _waiting = null;
    final run = _start(pass);
    run.then(
      (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      },
    );
  }

  void _clear(Future<int> run) {
    if (identical(_running, run)) _running = null;
  }
}

/// One queued file, already parsed. A version-1 share and a version-2 push
/// are different formats that happen to share a folder and a drain.
class _QueuedFile {
  _QueuedFile.share(this.file, this.share) : push = null;

  _QueuedFile.push(this.file, this.push) : share = null;

  final File file;
  final PendingShare? share;
  final PushedCapture? push;

  DateTime get receivedAtUtc =>
      share != null ? share!.receivedAtUtc : push!.receivedAtUtc;

  /// The Capture this file makes, whatever its format.
  String get captureId => share?.shareId ?? push!.captureId;
}

/// Turns every queued share into a raw Capture (plus attachment row) and
/// deletes its file once the database commit has happened.
///
/// Idempotent: a share whose Capture already exists (id = `shareId`) only has
/// its file deleted. A file that does not parse, or whose share carries nothing
/// to capture, is logged and left in place. Returns the number of Captures
/// created. A call made while a drain is running waits for a pass that starts
/// after it; calls that arrive together share that one pass.
///
/// Pushes (version 2) ride the same queue: the parser is picked by the file's
/// `version`, and a file of a version this build does not know is left in
/// place, so an older build never destroys a push a newer one understands.
Future<int> drainShareInbox({
  required GtdDatabase db,
  required Directory filesDirectory,
  required String userId,
}) {
  final queue = _drainQueues[db] ??= _ShareInboxDrainQueue();
  return queue.request(
    () => _drainOnce(
      db: db,
      filesDirectory: filesDirectory,
      userId: userId,
    ),
  );
}

/// One pass over the queue: turns every queued file into a Capture and
/// deletes the file once the database commit has happened.
Future<int> _drainOnce({
  required GtdDatabase db,
  required Directory filesDirectory,
  required String userId,
}) async {
  final inbox = Directory(p.join(filesDirectory.path, shareInboxDirectoryName));
  if (!await inbox.exists()) return 0;

  final queued = <_QueuedFile>[];
  await for (final entity in inbox.list()) {
    if (entity is! File || !entity.path.endsWith('.json')) continue;
    try {
      final json = jsonDecode(await entity.readAsString());
      queued.add(json is Map<String, Object?> && json['version'] == 2
          ? _QueuedFile.push(entity, PushedCapture.fromJson(json))
          : _QueuedFile.share(entity, PendingShare.fromJson(json)));
    } on Object catch (error) {
      // The file and the kind of error only, as in [collectSharedItems].
      debugPrint('share inbox: leaving unreadable ${entity.path} '
          '(${error.runtimeType})');
    }
  }
  queued.sort((a, b) => a.receivedAtUtc.compareTo(b.receivedAtUtc));

  var created = 0;
  for (final queuedFile in queued) {
    final file = queuedFile.file;
    try {
      final existing = await (db.select(db.captures)
            ..where((c) => c.id.equals(queuedFile.captureId)))
          .getSingleOrNull();
      if (existing == null) {
        final share = queuedFile.share;
        final push = queuedFile.push;
        if (share != null) {
          final fields = captureFieldsForShare(share);
          if (fields == null) {
            debugPrint('share inbox: leaving empty share ${file.path}');
            continue;
          }
          await db.captureDao.insertSharedCapture(
            CapturesCompanion(
              id: Value(share.shareId),
              title: Value(fields.title),
              notes: Value(fields.notes),
              captureSource: const Value('share_sheet'),
              userId: Value(userId),
              createdAt: Value(share.receivedAtUtc),
              updatedAt: Value(share.receivedAtUtc),
            ),
            attachment: share.hasAttachment
                ? CaptureAttachmentsCompanion(
                    captureId: Value(share.shareId),
                    relativePath: Value(share.attachmentRelativePath!),
                    mimeType: Value(share.attachmentMimeType!),
                    createdAt: Value(share.receivedAtUtc),
                    userId: Value(userId),
                  )
                : null,
          );
        } else {
          final fields = captureFieldsForPush(push!);
          await db.captureDao.insertPushedCapture(
            CapturesCompanion(
              id: Value(push.captureId),
              title: Value(fields.title),
              notes: Value(fields.notes),
              captureSource: const Value('app_push'),
              sourceAppName: Value(push.appName),
              sourceLink: Value(push.link),
              sourcePackage: Value(push.senderPackage),
              sourcePackageLabel: Value(push.senderLabel),
              userId: Value(userId),
              createdAt: Value(push.receivedAtUtc),
              updatedAt: Value(push.receivedAtUtc),
            ),
          );
        }
        created++;
      }
      await file.delete();
    } on Object catch (error) {
      debugPrint('share inbox: failed to drain ${file.path} '
          '(${error.runtimeType})');
    }
  }
  return created;
}
