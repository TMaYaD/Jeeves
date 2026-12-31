/// Writing this device's records into its own segment files.
///
/// The folder is not encrypted and its files only grow, so a record with no byte
/// in the file is checked against what the device holds now before it is
/// written; when it is out of date the whole queue is signed again, so text
/// deleted or replaced while the record waited never reaches the folder.
///
/// Two halves, each safe to repeat. **Enqueue** turns host changes into signed
/// records in `folder_pending_appends`, in one transaction with the author state
/// that advances — so a redelivered change maps to the same op id and is skipped,
/// and a crash leaves either all of a batch or none of it. **Append** writes the
/// queue to the file in order, recording the length after each record; a record
/// leaves the queue only after its bytes are on disk.
///
/// The writer touches only `ops/<this member>/`, so every file has exactly one
/// writing device by construction.
library;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:uuid/uuid.dart';

import '../chain_verifier.dart';
import '../envelope.dart';
import '../hlc.dart';
import '../host/change.dart';
import '../sync_database.dart';
import 'folder_alarms.dart';
import 'folder_codec.dart';
import 'folder_metadata.dart';
import 'segment_folder.dart';
import 'segment_format.dart';

class FolderWriter {
  FolderWriter({
    required this.database,
    required this.folder,
    required this.signer,
    required this.folderId,
    required this.memberId,
    required this.alarms,
    required this.mintClock,
    required this.nowMs,
    required this.currentValues,
    this.rollBytes = segmentRollBytes,
    this.rollAge = segmentRollAge,
    this.mayProceed = _alwaysMayProceed,
  });

  final SyncDatabase database;
  final SegmentFolder folder;
  final EnvelopeSigner signer;
  final String folderId;
  final String memberId;
  final FolderAlarms alarms;
  final Hlc Function() mintClock;
  final int Function() nowMs;

  /// The changes as the device holds them now, in the same order
  /// ([SyncHost.currentValues]).
  final Future<List<Change>> Function(List<Change>) currentValues;
  final int rollBytes;
  final Duration rollAge;

  /// Asked before every operation that writes: false once the device is no
  /// longer allowed to use the folder, or the plugin has been stopped. A change
  /// of that kind during a long write must stop the writing at the next record,
  /// not at the next delivery.
  final Future<bool> Function() mayProceed;

  String get _ownDirectory => '$opsDirectoryName/$memberId';

  Future<FolderSyncBindingRow> _binding() => (database.select(database.folderSyncBindings)
        ..where((row) => row.folderId.equals(folderId)))
      .getSingle();

  // --- Enqueue ---------------------------------------------------------------

  /// Sign and queue every change above the last one already queued. Returns the
  /// highest host sequence now durably queued — what the plugin acknowledges.
  Future<int> enqueueDelivered(List<SequencedChange> changes) async {
    var acknowledged = 0;
    if (!await mayProceed()) return acknowledged;
    await database.transaction(() async {
      final state = await _AuthorState.load(this);
      acknowledged = state.lastEnqueuedSequence;
      for (final sequenced in changes) {
        if (sequenced.sequence <= state.lastEnqueuedSequence) continue;
        await _enqueue(state, sequenced.change, _opId('change:$memberId:${sequenced.sequence}'));
        state.lastEnqueuedSequence = sequenced.sequence;
        acknowledged = sequenced.sequence;
      }
      await state.save(this);
    });
    return acknowledged;
  }

  /// Turn the merged state into ops once each time the folder is turned on, in
  /// one transaction with the marker that says it was done. [snapshot] is the
  /// host's upload read, so no value older than an entity's deletion is in it:
  /// the folder is not encrypted.
  ///
  /// Records still waiting from before are replaced by the snapshot, which
  /// covers them: one of them may hold text deleted while the folder was off.
  /// Only a record with bytes already in the file is kept, so it is finished and
  /// the chain stays whole. Nothing changes while that cannot be told.
  Future<void> enqueueSnapshotOnce(Stream<Change> Function() snapshot) async {
    if ((await _binding()).snapshotEnqueued) return;
    // Only the oldest can be in the file: each record leaves the queue before
    // the next one is appended.
    final oldest = await _oldestPending();
    var oldestIsInFile = false;
    if (oldest != null) {
      if (!await mayProceed()) return;
      final inFile = await _hasBytesInFile(oldest);
      if (inFile == null) return;
      oldestIsInFile = inFile;
    }
    final entries = await snapshot().toList();
    // Collecting the snapshot takes time; the device may have stopped being
    // eligible meanwhile.
    if (!await mayProceed()) return;
    await database.transaction(() async {
      final state = await _AuthorState.load(this);
      if (state.snapshotEnqueued) return;
      // In this transaction with the snapshot: a dropped change may exist
      // nowhere else on its way to the folder.
      if (oldest != null) {
        await _dropPending(state, keptId: oldestIsInFile ? oldest.id : null);
      }
      for (final change in entries) {
        await _enqueue(state, change, _opId('snapshot:$memberId:${state.nextAuthorSeq}'));
      }
      state.snapshotEnqueued = true;
      await state.save(this);
    });
  }

  Future<FolderPendingAppendRow?> _oldestPending() => (database.select(database.folderPendingAppends)
        ..where((row) => row.folderId.equals(folderId))
        ..orderBy([(row) => OrderingTerm(expression: row.id)])
        ..limit(1))
      .getSingleOrNull();

  /// Whether any byte of [pending] is in the current segment; null when that
  /// cannot be told (an alarm has been raised where it is found).
  Future<bool?> _hasBytesInFile(FolderPendingAppendRow pending) async {
    final binding = await _binding();
    final path = '$_ownDirectory/${segmentFileName(binding.segmentNumber)}';
    final int actual;
    try {
      actual = await folder.length(path) ?? 0;
    } on FolderSizeUnknown {
      return null;
    }
    final tail = await _reconcileTail(path, binding.segmentNumber, binding.segmentLengthBytes,
        actual, Uint8List.fromList(pending.record));
    if (tail == null) return null;
    return tail.complete || tail.offset > 0;
  }

  /// Delete every queued record but [keptId], and wind the chain back to where
  /// the first deleted one stood, so its position is used again.
  Future<void> _dropPending(_AuthorState state, {required int? keptId}) async {
    final first = await (database.select(database.folderPendingAppends)
          ..where((row) =>
              row.folderId.equals(folderId) & row.id.isBiggerThanValue(keptId ?? 0))
          ..orderBy([(row) => OrderingTerm(expression: row.id)])
          ..limit(1))
        .getSingleOrNull();
    if (first == null) return;
    final envelope = readRecords(Uint8List.fromList(first.record)).single.envelope;
    state.nextAuthorSeq = first.authorSeq;
    // The first position in a chain has no predecessor; its header holds zeroes.
    state.lastEnvelopeHash =
        first.authorSeq == 1 ? null : OpHeader.parse(envelope).prevAuthorHash;
    await (database.delete(database.folderPendingAppends)
          ..where((row) =>
              row.folderId.equals(folderId) & row.id.isBiggerOrEqualValue(first.id)))
        .go();
  }

  String _opId(String opName) => const Uuid().v5(folderId, opName);

  Future<void> _enqueue(_AuthorState state, Change change, String opId) async {
    final envelope = await encodeChange(
      change,
      signer: signer,
      folderId: folderId,
      memberId: memberId,
      opId: opId,
      authorSeq: state.nextAuthorSeq,
      prevAuthorHash: state.lastEnvelopeHash,
      mintClock: mintClock,
    );
    if (envelope == null) {
      debugPrint('op-log folder: skipped ${change.collection}/${change.entityId} — '
          'it carries no clock or its id is not a canonical UUID');
      return;
    }
    if (envelope.length > maxEnvelopeBytes) {
      // Every reader would treat it as never arriving; signing it would stall the
      // chain, and throwing would wedge delivery of everything behind it.
      state.oversizeSkippedCount += 1;
      debugPrint('op-log folder: skipped ${change.collection}/${change.entityId} — '
          'its op is larger than $maxEnvelopeBytes bytes');
      return;
    }
    await database.into(database.folderPendingAppends).insert(
          FolderPendingAppendsCompanion.insert(
            folderId: folderId,
            opId: opId,
            authorSeq: state.nextAuthorSeq,
            record: encodeRecord(envelope),
          ),
        );
    state.nextAuthorSeq += 1;
    state.lastEnvelopeHash = envelopeHash(envelope);
  }

  // --- Bring up to date ------------------------------------------------------

  /// When [oldest] no longer says what the device holds, sign every waiting
  /// record again with current values, each under its own op id, and return
  /// true. None of them may have a byte in the file.
  ///
  /// [currentValues] is never asked inside a transaction: it merges the waiting
  /// local writes, which writes to this database.
  Future<bool> _refreshPending(FolderPendingAppendRow oldest) async {
    final signed = _changeOf(oldest);
    final [now] = await currentValues([signed]);
    if (_saysTheSame(signed, now)) return false;
    final waiting = await (database.select(database.folderPendingAppends)
          ..where((row) => row.folderId.equals(folderId))
          ..orderBy([(row) => OrderingTerm(expression: row.id)]))
        .get();
    final current = await currentValues([for (final row in waiting) _changeOf(row)]);
    await database.transaction(() async {
      final state = await _AuthorState.load(this);
      await _dropPending(state, keptId: null);
      for (final (index, change) in current.indexed) {
        await _enqueue(state, change, waiting[index].opId);
      }
      await state.save(this);
    });
    return true;
  }

  Change _changeOf(FolderPendingAppendRow pending) =>
      changeOfOwnEnvelope(readRecords(Uint8List.fromList(pending.record)).single.envelope);

  /// Compared by deletion clock, field names and field clocks. Not by value: two
  /// reads of one list are never `==`, and the queue would be signed for ever.
  static bool _saysTheSame(Change signed, Change now) =>
      signed.tombstone == now.tombstone &&
      signed.fields.length == now.fields.length &&
      signed.fields.entries.every((field) => now.fields[field.key]?.hlc == field.value.hlc);

  // --- Append ----------------------------------------------------------------

  /// Write pending records to the segment file, in order, recording the length
  /// after each. Stops, with an alarm, when the file is not what this device
  /// left. Writes nothing until [enqueueSnapshotOnce] has queued the snapshot:
  /// what is queued until then may hold text deleted meanwhile. A record is
  /// brought up to date before its first byte, and finished as signed after it.
  Future<void> appendPending() async {
    try {
      await _appendPendingRecords();
    } on FolderSizeUnknown {
      // The storage provider does not say how long a file is, so what this
      // device already wrote cannot be told. Every length is read before the
      // append in the same pass, so nothing was written and the queue is
      // untouched. The condition is raised where the length is read.
      return;
    }
  }

  Future<void> _appendPendingRecords() async {
    while (true) {
      if (!await mayProceed()) return;
      var binding = await _binding();
      if (!binding.snapshotEnqueued) return;
      final pending = await _oldestPending();
      if (pending == null) {
        // Nothing to write, but the file this device already wrote must still be
        // there: a rollback is found without waiting for another edit.
        await _checkOwnSegmentHoldsRecordedLength();
        return;
      }
      final now = nowMs();
      final record = Uint8List.fromList(pending.record);
      var segmentNumber = binding.segmentNumber;
      var path = '$_ownDirectory/${segmentFileName(segmentNumber)}';
      var recorded = binding.segmentLengthBytes;
      var actual = await folder.length(path) ?? 0;

      // The tail of the current segment is reconciled before anything else. A
      // crash between the write and the transaction that records the length
      // leaves bytes this device wrote but has not recorded; they belong to the
      // record being appended, so that record is finished here. Rolling first
      // would write the same record a second time, in the next segment.
      var tail = await _reconcileTail(path, segmentNumber, recorded, actual, record);
      if (tail == null) return;

      // A segment is rolled only when it holds exactly what this device recorded.
      if (!tail.complete &&
          actual == recorded &&
          recorded > 0 &&
          (recorded >= rollBytes ||
              (binding.segmentStartedAtMs != null &&
                  now - binding.segmentStartedAtMs! >= rollAge.inMilliseconds))) {
        segmentNumber = binding.segmentNumber + 1;
        path = '$_ownDirectory/${segmentFileName(segmentNumber)}';
        await (database.update(database.folderSyncBindings)
              ..where((row) => row.folderId.equals(folderId)))
            .write(FolderSyncBindingsCompanion(
          segmentNumber: Value(segmentNumber),
          segmentLengthBytes: const Value(0),
          segmentStartedAtMs: const Value(null),
        ));
        binding = await _binding();
        recorded = binding.segmentLengthBytes;
        actual = await folder.length(path) ?? 0;
        tail = await _reconcileTail(path, segmentNumber, recorded, actual, record);
        if (tail == null) return;
      }

      // A record with no byte in the file may still change. Nothing from here to
      // the append may wait for a delivery: one may be what is running this.
      if (!tail.complete && tail.offset == 0 && await _refreshPending(pending)) continue;

      if (!await mayProceed()) return;
      if (!tail.complete) {
        await folder.append(path, Uint8List.sublistView(record, tail.offset));
      }
      await database.transaction(() async {
        await (database.update(database.folderSyncBindings)
              ..where((row) => row.folderId.equals(folderId)))
            .write(FolderSyncBindingsCompanion(
          segmentLengthBytes: Value(recorded + record.length),
          segmentStartedAtMs: Value(binding.segmentStartedAtMs ?? now),
        ));
        await (database.delete(database.folderPendingAppends)
              ..where((row) => row.id.equals(pending.id)))
            .go();
      });
    }
  }

  Future<void> _checkOwnSegmentHoldsRecordedLength() async {
    final binding = await _binding();
    final path = '$_ownDirectory/${segmentFileName(binding.segmentNumber)}';
    if (binding.segmentLengthBytes == 0) {
      // Nothing was written here, so the file is looked at only for a standing
      // alarm about foreign bytes, which an empty file ends.
      if (await alarms.isRaised(IntegrityAlarmKind.authorChainRewrite, memberId) &&
          (await folder.length(path) ?? 0) == 0) {
        await alarms.resolve(IntegrityAlarmKind.authorChainRewrite, memberId);
      }
      return;
    }
    final actual = await folder.length(path) ?? 0;
    if (actual < binding.segmentLengthBytes) {
      await alarms.raise(
        IntegrityAlarmKind.segmentRolledBack,
        authorMemberId: memberId,
        detail: 'This device wrote ${binding.segmentLengthBytes} bytes to '
            '${segmentFileName(binding.segmentNumber)} but the file now holds $actual.',
      );
    } else {
      await alarms.resolve(IntegrityAlarmKind.segmentRolledBack, memberId);
      // Longer than recorded with nothing queued is left as it is.
      if (actual == binding.segmentLengthBytes) {
        await _foreignBytesAlarmIsOver(path, binding.segmentNumber, binding.segmentLengthBytes,
            () => binding.lastEnvelopeHash);
      }
    }
  }

  /// What the bytes past the recorded length say about the record being
  /// appended; null when writing must stop (an alarm has been raised).
  Future<_Tail?> _reconcileTail(
    String path,
    int segmentNumber,
    int recorded,
    int actual,
    Uint8List record,
  ) async {
    if (actual < recorded) {
      await alarms.raise(
        IntegrityAlarmKind.segmentRolledBack,
        authorMemberId: memberId,
        detail: 'This device wrote $recorded bytes to ${segmentFileName(segmentNumber)} '
            'but the file now holds $actual.',
      );
      return null;
    }
    await alarms.resolve(IntegrityAlarmKind.segmentRolledBack, memberId);
    // The queued record links to the last record written.
    Future<_Tail?> unlessAlarmStands(_Tail tail) async => await _foreignBytesAlarmIsOver(
            path,
            segmentNumber,
            recorded,
            () => OpHeader.parse(readRecords(record).single.envelope).prevAuthorHash)
        ? tail
        : null;
    if (actual == recorded) return unlessAlarmStands(const _Tail.appendAt(0));
    // A torn write from a crash: whatever is past the recorded length must be
    // the start (or all) of this very record.
    final extra = actual - recorded;
    final present = extra < record.length ? extra : record.length;
    final onDisk = await folder.read(path, offset: recorded, maxBytes: present);
    if (!sameBytes(onDisk, Uint8List.sublistView(record, 0, present))) {
      await _raiseForeignBytes(segmentNumber);
      return null;
    }
    if (extra > record.length) {
      await alarms.raise(
        IntegrityAlarmKind.authorChainRewrite,
        authorMemberId: memberId,
        detail: 'The file ${segmentFileName(segmentNumber)} holds bytes after '
            'the last record this device wrote.',
      );
      return null;
    }
    if (extra == record.length) return unlessAlarmStands(const _Tail.complete());
    return unlessAlarmStands(_Tail.appendAt(extra));
  }

  Future<void> _raiseForeignBytes(int segmentNumber) => alarms.raise(
        IntegrityAlarmKind.authorChainRewrite,
        authorMemberId: memberId,
        detail: 'The file ${segmentFileName(segmentNumber)} holds bytes this '
            'device did not write.',
      );

  /// Whether no alarm about foreign bytes holds this segment. A standing one
  /// ends only when the file is proved to hold this device's own records; the
  /// right length is not enough. [lastWrittenHash] is asked for only while an
  /// alarm stands: finding it can mean parsing a whole queued record.
  Future<bool> _foreignBytesAlarmIsOver(
    String path,
    int segmentNumber,
    int recorded,
    Uint8List? Function() lastWrittenHash,
  ) async {
    if (!await alarms.isRaised(IntegrityAlarmKind.authorChainRewrite, memberId)) return true;
    if (!await _holdsOnlyOwnRecords(path, recorded, lastWrittenHash())) {
      await _raiseForeignBytes(segmentNumber);
      return false;
    }
    await alarms.resolve(IntegrityAlarmKind.authorChainRewrite, memberId);
    return true;
  }

  /// Whether the first [recorded] bytes are records that chain back, one hash at
  /// a time, from [lastWrittenHash].
  Future<bool> _holdsOnlyOwnRecords(String path, int recorded, Uint8List? lastWrittenHash) async {
    if (recorded == 0) return true;
    final records = readRecords(await folder.read(path, offset: 0, maxBytes: recorded));
    if (records.isEmpty || records.last.endOffset != recorded) return false;
    var expected = lastWrittenHash;
    for (final record in records.reversed) {
      if (expected == null || !sameBytes(envelopeHash(record.envelope), expected)) return false;
      // Safe to parse: the hash has just shown that this device wrote it.
      expected = OpHeader.parse(record.envelope).prevAuthorHash;
    }
    return true;
  }
}

/// What the bytes past the recorded length of a segment say about the record
/// being appended to it.
class _Tail {
  const _Tail.appendAt(this.offset) : complete = false;

  /// The record is already whole on disk: it is not written again.
  const _Tail.complete()
      : offset = 0,
        complete = true;

  /// Where the record has to be written from.
  final int offset;
  final bool complete;
}

/// This device's author state in the folder, read and written in one transaction.
class _AuthorState {
  _AuthorState._(this.nextAuthorSeq, this.lastEnvelopeHash, this.lastEnqueuedSequence,
      this.snapshotEnqueued, this.oversizeSkippedCount);

  static Future<_AuthorState> load(FolderWriter writer) async {
    final row = await writer._binding();
    return _AuthorState._(
      row.nextAuthorSeq,
      row.lastEnvelopeHash == null ? null : Uint8List.fromList(row.lastEnvelopeHash!),
      row.lastEnqueuedSequence,
      row.snapshotEnqueued,
      row.oversizeSkippedCount,
    );
  }

  int nextAuthorSeq;
  Uint8List? lastEnvelopeHash;
  int lastEnqueuedSequence;
  bool snapshotEnqueued;
  int oversizeSkippedCount;

  Future<void> save(FolderWriter writer) async {
    await (writer.database.update(writer.database.folderSyncBindings)
          ..where((row) => row.folderId.equals(writer.folderId)))
        .write(FolderSyncBindingsCompanion(
      nextAuthorSeq: Value(nextAuthorSeq),
      lastEnvelopeHash: Value(lastEnvelopeHash),
      lastEnqueuedSequence: Value(lastEnqueuedSequence),
      snapshotEnqueued: Value(snapshotEnqueued),
      oversizeSkippedCount: Value(oversizeSkippedCount),
    ));
  }
}

Future<bool> _alwaysMayProceed() async => true;
