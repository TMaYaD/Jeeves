/// Reading the paired devices' segment files and handing what they carry to the
/// host.
///
/// For each paired author, from the stored cursor, the reader takes the complete
/// records it can find and judges each one: signature against the pinned key,
/// author and key id, then the chain verdict. What passes is turned into changes
/// and handed to the host in batches; the cursor moves only after the host has
/// returned. Bytes that are not yet a whole, checksummed record are waited for, not
/// alarmed about: a file syncer delivers a file in pieces.
///
/// Everything read is untrusted; nothing here decides a value.
library;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../chain_verifier.dart';
import '../device_name_text.dart';
import '../envelope.dart';
import '../host/change.dart';
import '../host/sync_host.dart';
import '../sync_database.dart';
import 'folder_alarms.dart';
import 'folder_codec.dart';
import 'folder_metadata.dart';
import 'segment_folder.dart';
import 'segment_format.dart';

/// How many changes are handed to the host in one call.
const int folderApplyBatchSize = 200;

const int _firstReadChunkBytes = 1024 * 1024;
const int _lastSegmentNumber = 999999;

/// The alarms that stop an author's stream at the cursor. A verified record read
/// from there ends all of them.
const Set<IntegrityAlarmKind> _alarmsThatStopAnAuthor = {
  IntegrityAlarmKind.signatureInvalid,
  IntegrityAlarmKind.authorChainGap,
  IntegrityAlarmKind.prevAuthorHashMismatch,
  IntegrityAlarmKind.authorChainRewrite,
};

typedef ApplyRemote = Future<List<RefusedChange>> Function(List<Change> changes);

class FolderReader {
  FolderReader({
    required this.database,
    required this.folder,
    required this.folderId,
    required this.alarms,
    required this.nowMs,
    this.mayProceed = _alwaysMayProceed,
  });

  final SyncDatabase database;
  final SegmentFolder folder;
  final String folderId;
  final FolderAlarms alarms;
  final int Function() nowMs;

  /// Asked before each peer is read and before each batch is handed to the host:
  /// false once the device may no longer use the folder, or the plugin has been
  /// stopped. Nothing is applied and no cursor moves after that.
  final Future<bool> Function() mayProceed;

  /// Whether reading any peer threw in the last [scanPeers]. Narrower than its
  /// result, which is also false for a peer held by an alarm: that is not a
  /// failure of the folder.
  bool lastScanFailed = false;

  /// Read every paired peer once. Returns whether every peer could be read: a
  /// scan that could not read one is not a success.
  Future<bool> scanPeers(ApplyRemote applyRemote) async {
    lastScanFailed = false;
    final peers = await (database.select(database.folderPeers)
          ..where((row) => row.folderId.equals(folderId)))
        .get();
    var everyPeerRead = true;
    for (final peer in peers) {
      if (!await mayProceed()) return false;
      try {
        // A peer scan cut short by losing permission is not a success either:
        // its batch was not applied and its cursor stayed behind.
        // A stored label may not be in the one-line form yet.
        final named = peer.copyWith(
            deviceLabel: normaliseDeviceName(peer.deviceLabel) ?? 'Paired device');
        if (!await _scanPeer(named, applyRemote)) everyPeerRead = false;
      } on Object catch (error) {
        everyPeerRead = false;
        lastScanFailed = true;
        debugPrint('op-log folder: reading ${peer.memberId} failed — $error');
      }
    }
    return everyPeerRead;
  }

  /// Returns false when the scan was interrupted because the device may no longer
  /// use the folder; true otherwise.
  Future<bool> _scanPeer(FolderPeerRow peer, ApplyRemote applyRemote) async {
    final memberId = requireMemberDirectoryName(peer.memberId);
    final publicKey = Uint8List.fromList(peer.signPublicKey);
    var committedSegment = peer.cursorSegment;
    var committedOffset = peer.cursorOffsetBytes;
    var headSeq = peer.headAuthorSeq;
    var headHash =
        peer.headEnvelopeHash == null ? null : Uint8List.fromList(peer.headEnvelopeHash!);
    var frameHash =
        peer.cursorFrameHash == null ? null : Uint8List.fromList(peer.cursorFrameHash!);

    // A segment that is shorter than what was already read, or gone, has been
    // rolled back. Nothing more is read from this author until the file again
    // holds the record the cursor ended on.
    // A held peer was not read, so the scan is not a success.
    if (!await _segmentHoldsCursor(peer, memberId, frameHash ?? headHash)) return false;

    var readSegment = committedSegment;
    var readOffset = committedOffset;
    var halted = false;
    var chainedSinceCursorSaved = 0;
    final batch = <Change>[];
    // Where each change in [batch] came from, so a change the host refuses can
    // be recorded with the bytes that carried it. Keyed by identity: the host
    // hands back the very objects it was given.
    final batchSources = Map<Change, ({int authorSeq, Uint8List envelope})>.identity();
    final alarmsToRaise = <({IntegrityAlarmKind kind, String detail})>[];

    /// Hand the batch to the host, then — and only then — persist the cursor.
    Future<bool> flush() async {
      if (!await mayProceed()) return false;
      if (batch.isNotEmpty) {
        final refused = await applyRemote(List<Change>.of(batch));
        // The host took everything not in [refused]. A refused change is kept for
        // the person to inspect, under the reason the host refused it for; the
        // cursor moves past it like any other chain-valid refusal.
        for (final refusal in refused) {
          final source = batchSources[refusal.change];
          if (source == null) continue;
          await alarms.quarantine(
            memberId,
            source.authorSeq,
            refusal.rejection,
            source.envelope,
          );
        }
        batch.clear();
        batchSources.clear();
      }
      // One transaction: a cursor saved past the repaired record leaves nothing
      // to read that could clear the alarm later.
      await database.transaction(() async {
        await (database.update(database.folderPeers)
              ..where((row) => row.folderId.equals(folderId) & row.memberId.equals(memberId)))
            .write(FolderPeersCompanion(
          cursorSegment: Value(committedSegment),
          cursorOffsetBytes: Value(committedOffset),
          headAuthorSeq: Value(headSeq),
          headEnvelopeHash: Value(headHash),
          cursorFrameHash: Value(frameHash),
        ));
        if (chainedSinceCursorSaved > 0) {
          await alarms.resolveAll(_alarmsThatStopAnAuthor, memberId);
        }
      });
      chainedSinceCursorSaved = 0;
      return true;
    }

    while (!halted) {
      final path = '$opsDirectoryName/$memberId/${segmentFileName(readSegment)}';
      final length = await folder.length(path);
      var records = const <SegmentRecord>[];
      if (length != null && length > readOffset) {
        final wanted = length - readOffset;
        var bytes = await folder.read(path,
            offset: readOffset,
            maxBytes: wanted < _firstReadChunkBytes ? wanted : _firstReadChunkBytes);
        records = readRecords(bytes, startOffset: readOffset);
        if (records.isEmpty && wanted > bytes.length) {
          // One record larger than the first chunk: read as much as a record can be.
          bytes = await folder.read(path,
              offset: readOffset,
              maxBytes: wanted < maxEnvelopeBytes + 16 ? wanted : maxEnvelopeBytes + 16);
          records = readRecords(bytes, startOffset: readOffset);
        }
      }
      if (records.isEmpty) {
        // Nothing complete here. If the next segment exists, continue there: its
        // first record's chain link says whether anything is missing.
        final next = readSegment + 1;
        if (next <= _lastSegmentNumber &&
            await folder.length('$opsDirectoryName/$memberId/${segmentFileName(next)}') != null) {
          readSegment = next;
          readOffset = 0;
          continue;
        }
        // The next segment is absent. If a later one has arrived, the file syncer
        // delivered out of order: say so, and stay on the verified prefix.
        if (next <= _lastSegmentNumber && await _laterSegmentExists(memberId, readSegment)) {
          alarmsToRaise.add((
            kind: IntegrityAlarmKind.authorChainGap,
            detail: '${peer.deviceLabel}\'s ${segmentFileName(next)} has not arrived, '
                'but a later segment has.',
          ));
          halted = true;
        }
        break;
      }
      for (final record in records) {
        final outcome = await _judge(record, peer, publicKey, headSeq, headHash);
        if (outcome.alarm != null) {
          alarmsToRaise.add((kind: outcome.alarm!, detail: outcome.detail));
          halted = true;
          break;
        }
        if (outcome.change != null) {
          batch.add(outcome.change!);
          batchSources[outcome.change!] =
              (authorSeq: outcome.authorSeq!, envelope: record.envelope);
        }
        if (outcome.accepted) {
          chainedSinceCursorSaved += 1;
          headSeq = outcome.authorSeq!;
          headHash = envelopeHash(record.envelope);
        }
        frameHash = envelopeHash(record.envelope);
        committedSegment = readSegment;
        committedOffset = record.endOffset;
        readOffset = record.endOffset;
        if (batch.length >= folderApplyBatchSize && !await flush()) return false;
      }
    }

    if (!await flush()) return false;
    for (final alarm in alarmsToRaise) {
      await alarms.raise(alarm.kind, authorMemberId: memberId, detail: alarm.detail);
    }
    // An alarm that halted the scan leaves records unread: partial progress is
    // kept, but the scan is not a success. Nor is a later scan that finds nothing new
    // while the gap alarm from an earlier one still stands.
    return !halted && !await alarms.isRaised(IntegrityAlarmKind.authorChainGap, memberId);
  }

  /// Whether the file at the cursor is still what the reader read. Raises
  /// `segment_rolled_back` when it is not, and resolves it when it is again.
  Future<bool> _segmentHoldsCursor(
    FolderPeerRow peer,
    String memberId,
    Uint8List? frameHash,
  ) async {
    final path = '$opsDirectoryName/$memberId/${segmentFileName(peer.cursorSegment)}';
    if (peer.cursorOffsetBytes > 0) {
      final length = await folder.length(path);
      if (length == null || length < peer.cursorOffsetBytes) {
        await alarms.raise(
          IntegrityAlarmKind.segmentRolledBack,
          authorMemberId: memberId,
          detail: '${peer.deviceLabel}\'s ${segmentFileName(peer.cursorSegment)} is '
              'shorter than the part already read.',
        );
        return false;
      }
      // With a rollback alarm standing, the file must again hold the very record
      // the cursor ended on before the reader trusts it. Without one, the cheap
      // length check above is all that is done and nothing is read.
      if (await alarms.isRaised(IntegrityAlarmKind.segmentRolledBack, memberId) &&
          !await _frameStillHolds(path, peer.cursorOffsetBytes, frameHash)) {
        await alarms.raise(
          IntegrityAlarmKind.segmentRolledBack,
          authorMemberId: memberId,
          detail: '${peer.deviceLabel}\'s ${segmentFileName(peer.cursorSegment)} no '
              'longer holds what was already read.',
        );
        return false;
      }
    }
    await alarms.resolve(IntegrityAlarmKind.segmentRolledBack, memberId);
    return true;
  }

  Future<bool> _frameStillHolds(String path, int cursorOffset, Uint8List? frameHash) async {
    if (frameHash == null) return false;
    final bytes = await folder.read(path, offset: 0, maxBytes: cursorOffset);
    for (final record in readRecords(bytes)) {
      if (record.endOffset == cursorOffset) {
        return sameBytes(envelopeHash(record.envelope), frameHash);
      }
    }
    return false;
  }

  /// Whether a segment beyond the one after [segment] is already in the folder.
  Future<bool> _laterSegmentExists(String memberId, int segment) async {
    for (final name in await folder.listFiles('$opsDirectoryName/$memberId')) {
      final number = parseSegmentFileName(name);
      if (number != null && number > segment + 1) return true;
    }
    return false;
  }

  /// Verify one record. Either an alarm (the author's stream stops here, cursor
  /// unmoved), a quarantine-and-skip, or an accepted change.
  Future<_Judgement> _judge(
    SegmentRecord record,
    FolderPeerRow peer,
    Uint8List publicKey,
    int headSeq,
    Uint8List? headHash,
  ) async {
    final envelope = record.envelope;
    final OpHeader header;
    try {
      header = OpHeader.parse(envelope);
    } on Object {
      // A header that cannot be read cannot be authenticated, so nothing about the
      // record is known: not its author, not its chain position. Skipping it would
      // move the cursor past bytes a genuine record may later replace. Stop this
      // author's stream on the verified prefix instead.
      return _Judgement.alarm(
        IntegrityAlarmKind.signatureInvalid,
        'A record in ${peer.deviceLabel}\'s files has a header that cannot be read.',
      );
    }
    if (header.authorMemberId != peer.memberId ||
        !sameBytes(header.authorKeyId, deriveKeyId(publicKey))) {
      return _Judgement.alarm(
        IntegrityAlarmKind.signatureInvalid,
        'A record in ${peer.deviceLabel}\'s files names a different author or key.',
      );
    }
    try {
      await verifyEnvelope(envelope, publicKey);
    } on SyncRejection {
      return _Judgement.alarm(
        IntegrityAlarmKind.signatureInvalid,
        'A record in ${peer.deviceLabel}\'s files is not signed by the key you paired.',
      );
    }
    final verdict = chainVerdict(
      header: header,
      envelope: envelope,
      head: headSeq == 0 || headHash == null
          ? null
          : (authorSeq: headSeq, envelopeHash: headHash),
    );
    if (verdict.isRefusal) {
      return _Judgement.alarm(verdict.alarm!, verdict.rejection!.message);
    }
    if (verdict.outcome != ChainOutcome.accept) return const _Judgement.skip();

    try {
      final change = changeOfEnvelope(header, envelope, folderId: folderId, nowMs: nowMs());
      return _Judgement.accept(header.authorSeq, change);
    } on SyncRejection catch (rejection) {
      await alarms.quarantine(peer.memberId, header.authorSeq, rejection, envelope);
      // Chain-valid but refused: the chain still advances past it.
      return _Judgement.refusedButChained(header.authorSeq);
    }
  }
}

class _Judgement {
  const _Judgement.skip()
      : alarm = null,
        detail = '',
        change = null,
        authorSeq = null,
        accepted = false;

  const _Judgement.alarm(IntegrityAlarmKind this.alarm, this.detail)
      : change = null,
        authorSeq = null,
        accepted = false;

  const _Judgement.accept(int this.authorSeq, Change this.change)
      : alarm = null,
        detail = '',
        accepted = true;

  const _Judgement.refusedButChained(int this.authorSeq)
      : alarm = null,
        detail = '',
        change = null,
        accepted = true;

  final IntegrityAlarmKind? alarm;
  final String detail;
  final Change? change;
  final int? authorSeq;

  /// The record extended the author's chain.
  final bool accepted;
}

Future<bool> _alwaysMayProceed() async => true;
