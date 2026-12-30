/// [Change] ↔ the signed op a folder record carries.
///
/// One op per change. When every clock in a change is one clock this member
/// stamped — an ordinary local write — it is a class-1 op with that clock as the
/// op clock. Anything else (snapshot entries, seeded floor clocks, forwarded
/// changes) is the class-4 shape: an op clock minted for the op, every field
/// carrying its own clock, a tombstone carrying `tombstone_hlc`. Nothing is
/// re-stamped, so the receiver's merge state holds the sender's clocks byte for
/// byte.
///
/// Knows nothing of files, cursors or the database: bytes in, bytes out.
library;

import 'dart:typed_data';

import '../envelope.dart';
import '../hlc.dart';
import '../host/change.dart';
import '../op_payload.dart';

/// How far an op, field or tombstone clock may run ahead of this device's wall
/// clock before the op is refused.
const int folderFutureSkewBoundMs = 5 * 60 * 1000;

/// The payload and op class for [change], or null when it carries no clock at
/// all, or when its entity id is not a canonical UUID (the op format carries ids
/// as UUIDs and every receiver refuses any other, so one is never signed).
({OpPayload payload, int opClass})? payloadForChange(
  Change change, {
  required String memberIdHex,
  required Hlc Function() mintClock,
}) {
  if (!isCanonicalUuid(change.entityId)) return null;
  final clocks = <Hlc>{
    for (final field in change.fields.values) field.hlc,
    if (change.tombstone != null) change.tombstone!,
  };
  if (clocks.isEmpty) return null;
  if (clocks.length == 1 && clocks.single.memberIdHex == memberIdHex) {
    return (
      payload: OpPayload(
        collection: change.collection,
        entityId: change.entityId,
        hlc: clocks.single,
        fields: {
          for (final entry in change.fields.entries) entry.key: FieldWrite(entry.value.value),
        },
        tombstone: change.tombstone != null,
      ),
      opClass: opClassContent,
    );
  }
  return (
    payload: OpPayload(
      collection: change.collection,
      entityId: change.entityId,
      hlc: mintClock(),
      fields: {
        for (final entry in change.fields.entries)
          entry.key: FieldWrite(entry.value.value, hlc: entry.value.hlc),
      },
      tombstone: change.tombstone != null,
      tombstoneHlc: change.tombstone,
    ),
    opClass: opClassCompaction,
  );
}

/// The signed envelope for [change], or null when it is not carried (see
/// [payloadForChange]).
Future<Uint8List?> encodeChange(
  Change change, {
  required EnvelopeSigner signer,
  required String folderId,
  required String memberId,
  required String opId,
  required int authorSeq,
  required Uint8List? prevAuthorHash,
  required Hlc Function() mintClock,
}) async {
  final built = payloadForChange(
    change,
    memberIdHex: memberIdToHex(memberId),
    mintClock: mintClock,
  );
  if (built == null) return null;
  guardOpClassShape(built.payload, opClass: built.opClass);
  final header = OpHeader(
    workspaceId: folderId,
    opClass: built.opClass,
    opId: opId,
    authorMemberId: memberId,
    authorKeyId: signer.keyId,
    authorSeq: authorSeq,
    prevAuthorHash: prevAuthorHash,
  );
  return signer.buildEnvelope(header, frameBody(built.payload.encode()));
}

/// The change a chain-valid, signature-checked op carries, or a [SyncRejection]
/// naming why this device refuses it.
Change changeOfEnvelope(
  OpHeader header,
  Uint8List envelope, {
  required String folderId,
  required int nowMs,
}) {
  if (header.suite != suitePlaintextV1 || header.keyEpoch != 0) {
    throw SyncRejection(
      SyncRejectionReason.unsupportedSuite,
      'folder ops are plaintext at epoch 0; got suite ${header.suite} epoch ${header.keyEpoch}',
    );
  }
  if (header.opClass != opClassContent && header.opClass != opClassCompaction) {
    throw SyncRejection(
      SyncRejectionReason.unsupportedOpClass,
      'folder ops are content or compaction-shaped; got class ${header.opClass}',
    );
  }
  if (header.workspaceId != folderId) {
    throw const SyncRejection(
      SyncRejectionReason.workspaceMismatch,
      'record names another folder',
    );
  }
  final parts = splitEnvelope(envelope);
  final payload = OpPayload.decode(parseBody(parts.body));
  guardOpClassShape(payload, opClass: header.opClass);
  if (payload.hlc.memberIdHex != memberIdToHex(header.authorMemberId)) {
    throw SyncRejection(
      SyncRejectionReason.hlcMemberIsNotAuthor,
      'op clock member ${payload.hlc.memberIdHex} is not the author',
    );
  }
  // Every clock the merge uses is bounded, not only the op's own: a field or
  // tombstone clock far ahead would win last-writer-wins until wall time caught up.
  final clocks = [
    payload.hlc,
    for (final write in payload.fields.values)
      if (write.hlc != null) write.hlc!,
    if (payload.tombstoneHlc != null) payload.tombstoneHlc!,
  ];
  for (final clock in clocks) {
    if (clock.wallMs > nowMs + folderFutureSkewBoundMs) {
      throw SyncRejection(
        SyncRejectionReason.hlcInTheFuture,
        'clock wall_ms ${clock.wallMs} is beyond the skew bound',
      );
    }
  }
  return payload.toChange();
}

/// The change an op this device signed and has not written carries.
///
/// Not [changeOfEnvelope]: its refusals judge another device's record, and the
/// clock-skew one could stall this device's own queue.
Change changeOfOwnEnvelope(Uint8List envelope) =>
    OpPayload.decode(parseBody(splitEnvelope(envelope).body)).toChange();
