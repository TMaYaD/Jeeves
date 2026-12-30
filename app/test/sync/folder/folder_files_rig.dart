/// An author writing into a folder with the real writer, and a reader's database
/// that has paired with it — the two halves of folder sync without a host, for
/// the writer, reader and alarm tests.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/folder/folder_alarms.dart';
import 'package:jeeves/sync/folder/folder_reader.dart';
import 'package:jeeves/sync/folder/folder_writer.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/sync_database.dart';

const String rigFolderId = '0b8f2c1e-7a44-4d3e-9f10-5a6b7c8d9e0f';
const String rigAuthorId = '7c1d9a52-3e0b-4f6a-8d21-94b0c5e7f1a3';
const String rigReaderId = '2d6e8f10-4b3a-4c5d-9e7f-1a2b3c4d5e6f';
const List<String> rigEntities = [
  'aaaaaaaa-bbbb-4ccc-8ddd-000000000001',
  'aaaaaaaa-bbbb-4ccc-8ddd-000000000002',
  'aaaaaaaa-bbbb-4ccc-8ddd-000000000003',
  'aaaaaaaa-bbbb-4ccc-8ddd-000000000004',
];

class FilesRig {
  FilesRig._(this.directory, this.authorDatabase, this.readerDatabase, this.authorSigner);

  final Directory directory;
  final SyncDatabase authorDatabase;
  final SyncDatabase readerDatabase;
  final EnvelopeSigner authorSigner;

  /// The one wall clock both sides read.
  int wall = 1000000;

  /// What the reader's host was handed, call by call.
  final List<List<Change>> applied = [];

  /// Set to make the next calls to the host throw.
  bool hostFails = false;

  static Future<FilesRig> open() async {
    final directory = Directory.systemTemp.createTempSync('folder-files-rig-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final author = SyncDatabase(NativeDatabase.memory());
    final reader = SyncDatabase(NativeDatabase.memory());
    addTearDown(author.close);
    addTearDown(reader.close);
    final signer = await EnvelopeSigner.fromSeed(Uint8List(32)..fillRange(0, 32, 9));
    final rig = FilesRig._(directory, author, reader, signer);
    await author.into(author.folderSyncBindings).insert(
          FolderSyncBindingsCompanion.insert(
            folderId: rigFolderId,
            folderLocation: directory.path,
            memberId: rigAuthorId,
            deviceLabel: 'Author',
            isActive: true,
            snapshotEnqueued: true,
            nextAuthorSeq: 1,
            segmentNumber: firstSegmentNumber,
            segmentLengthBytes: 0,
            lastEnqueuedSequence: 0,
          ),
        );
    await reader.into(reader.folderPeers).insert(
          FolderPeersCompanion.insert(
            folderId: rigFolderId,
            memberId: rigAuthorId,
            signPublicKey: signer.signPublicKey,
            deviceLabel: 'Author',
            pairedAtMs: 0,
            cursorSegment: firstSegmentNumber,
            cursorOffsetBytes: 0,
            headAuthorSeq: 0,
          ),
        );
    return rig;
  }

  FolderWriter writer({int? rollBytes, Duration? rollAge, Future<bool> Function()? mayProceed}) =>
      FolderWriter(
        currentValues: (changes) async => changes,
        mayProceed: mayProceed ?? () async => true,
        database: authorDatabase,
        folder: DirectorySegmentFolder(directory),
        signer: authorSigner,
        folderId: rigFolderId,
        memberId: rigAuthorId,
        alarms: FolderAlarms(database: authorDatabase, folderId: rigFolderId, nowMs: () => wall),
        mintClock: () => Hlc(wall, 0, memberIdToHex(rigAuthorId)),
        nowMs: () => wall,
        rollBytes: rollBytes ?? segmentRollBytes,
        rollAge: rollAge ?? segmentRollAge,
      );

  FolderAlarms get readerAlarms =>
      FolderAlarms(database: readerDatabase, folderId: rigFolderId, nowMs: () => wall);

  FolderReader reader({Future<bool> Function()? mayProceed}) => FolderReader(
        mayProceed: mayProceed ?? () async => true,
        database: readerDatabase,
        folder: DirectorySegmentFolder(directory),
        folderId: rigFolderId,
        alarms: readerAlarms,
        nowMs: () => wall,
      );

  /// One scan of the reader; returns whether every peer was read.
  Future<bool> scan([FolderReader? reader]) => (reader ?? this.reader()).scanPeers((changes) async {
        if (hostFails) throw StateError('the host failed');
        applied.add(changes);
        return const [];
      });

  /// A change as the author's host would deliver it.
  SequencedChange change(int sequence,
          {int entity = 0, Object? value, int? clockWallMs, Hlc? clock}) =>
      SequencedChange(
        sequence,
        Change(
          collection: 'todos',
          entityId: rigEntities[entity],
          fields: {
            'title': ClockedValue(
              value ?? 'Title $sequence',
              clock ?? Hlc(clockWallMs ?? wall - 100 + sequence, 0, memberIdToHex(rigAuthorId)),
            ),
          },
        ),
      );

  /// The author writes [changes] and appends them to its file.
  Future<void> write(List<SequencedChange> changes, {FolderWriter? using}) async {
    final w = using ?? writer();
    await w.enqueueDelivered(changes);
    await w.appendPending();
  }

  File segment([int number = 1]) =>
      File('${directory.path}/ops/$rigAuthorId/${segmentFileName(number)}');

  Future<FolderPeerRow> peer() => readerDatabase.select(readerDatabase.folderPeers).getSingle();

  Future<List<IntegrityAlarmRow>> openAlarms() async => [
        for (final row in await readerDatabase.select(readerDatabase.integrityAlarms).get())
          if (row.resolvedAt == null) row,
      ];

  Future<List<QuarantineRow>> quarantined() =>
      readerDatabase.select(readerDatabase.quarantinedOps).get();

  List<Change> get appliedChanges => [for (final batch in applied) ...batch];
}
