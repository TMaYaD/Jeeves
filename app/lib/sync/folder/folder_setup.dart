/// Choosing a folder, and pairing with the devices found in it.
///
/// Setup is the only place that creates `folder.json` and this device's
/// `member.json`, and the only place that mints this device's signing seed for a
/// folder. The seed stays behind [DeviceKeyStore]; nothing here writes it, logs it
/// or puts it next to the folder.
///
/// The no-downgrade rule: a device that is signed in, has ever set up sync with
/// an account, or is running another plugin never binds or attaches a folder, so
/// a folder never holds a plaintext copy of data that is encrypted under a
/// Workspace key.
library;

import 'dart:math';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../device_key_store.dart';
import '../envelope.dart';
import '../sync_database.dart';
import 'folder_metadata.dart';
import 'folder_refusal.dart';
import 'op_log_folder_plugin.dart' show FolderEligibility;
import 'segment_folder.dart';
import 'segment_format.dart' show firstSegmentNumber;

/// A member directory found in the folder, as the pairing screen shows it.
class FolderMemberCandidate {
  const FolderMemberCandidate({
    required this.memberId,
    required this.deviceLabel,
    required this.fingerprint,
    required this.isPaired,
    this.signPublicKey,
    this.problem,
  });

  final String memberId;
  final String deviceLabel;

  /// Empty when [problem] is set.
  final String fingerprint;

  /// The key [fingerprint] was computed from; null when [problem] is set. Pairing
  /// pins exactly this key, so the person pairs what they compared.
  final Uint8List? signPublicKey;
  final bool isPaired;

  /// Why this member cannot be paired, or null.
  final String? problem;
}

class FolderSyncSetup {
  FolderSyncSetup({
    required this.database,
    required this.folder,
    required this.keyStore,
    required this.isEligible,
    required this.nowMs,
    Random? random,
  }) : _random = random ?? Random.secure();

  final SyncDatabase database;
  final SegmentFolder folder;
  final DeviceKeyStore keyStore;
  /// Whether this device may use a folder at all: signed out, never enrolled,
  /// and not running another plugin.
  final FolderEligibility isEligible;
  final int Function() nowMs;
  final Random _random;

  /// Bind this device to [folder]: read `folder.json`, or create the folder's
  /// metadata when the folder is empty; write this device's `member.json`; mint its
  /// signing key. Idempotent for a device that is already bound to the same folder.
  /// While one folder is on, any other is refused before anything is written to it.
  ///
  /// [folderLocation] is what the app stores to find the folder again.
  Future<String> bind({
    required String folderLocation,
    required String deviceNodeIdHex,
    required String deviceLabel,
  }) async {
    if (!await isEligible()) throw const FolderSyncRefusal(ineligibleRefusalMessage);
    if (deviceLabel.isEmpty || deviceLabel.length > maxDeviceLabelLength) {
      throw const FolderSyncRefusal('Give this device a short name.');
    }
    final memberId = memberUuidFromNodeId(deviceNodeIdHex);
    final active = await (database.select(database.folderSyncBindings)
          ..where((row) => row.isActive.equals(true))
          ..limit(1))
        .getSingleOrNull();
    final folderId = await _readOrCreateFolderFile(onlyFolderId: active?.folderId);

    final existing = await (database.select(database.folderSyncBindings)
          ..where((row) => row.folderId.equals(folderId)))
        .getSingleOrNull();
    if (existing != null) {
      if (existing.memberId != memberId) {
        throw const FolderSyncRefusal('This device is already set up in this folder.');
      }
      if ((await readFolderKeys(keyStore, folderId)) == null) {
        throw const FolderSyncRefusal(
            'This device has lost its key for this folder, so it cannot continue '
            'its changes there. Choose a new folder.');
      }
      if (!await isEligible()) throw const FolderSyncRefusal(ineligibleRefusalMessage);
      await (database.update(database.folderSyncBindings)
            ..where((row) => row.folderId.equals(folderId)))
          .write(FolderSyncBindingsCompanion(
        isActive: const Value(true),
        // Changes made while it was off never reached the plugin, so the next
        // start uploads the merged state again; a receiver merges it as a no-op.
        snapshotEnqueued: const Value(false),
        folderLocation: Value(folderLocation),
        deviceLabel: Value(deviceLabel),
      ));
      return folderId;
    }

    final ownDirectory = '$opsDirectoryName/$memberId';
    final memberPath = '$ownDirectory/$memberFileName';
    final ownFiles = await folder.listFiles(ownDirectory);

    // A key with no binding is an earlier setup that was interrupted before its
    // binding was saved (a binding is never deleted, and it holds the chain), so
    // the key is reused rather than replaced.
    final storedSigner = await readFolderSigner(keyStore, folderId);
    final signer =
        storedSigner ?? await createFolderSigner(keyStore, folderId, memberId, random: _random);
    final memberBytes = MemberFile(
      folderId: folderId,
      memberId: memberId,
      signPublicKey: signer.signPublicKey,
      deviceLabel: deviceLabel,
    ).encode();

    if (ownFiles.isEmpty) {
      if (!await folder.createIfAbsent(memberPath, memberBytes)) {
        if (storedSigner == null) await clearFolderKeys(keyStore, folderId);
        throw const FolderSyncRefusal(
            'This folder already holds files for this device. Choose a new folder.');
      }
    } else if (!await _finishInterruptedMemberFile(
        ownFiles, memberPath, memberBytes, folderId, memberId, signer.signPublicKey)) {
      if (storedSigner == null) await clearFolderKeys(keyStore, folderId);
      throw const FolderSyncRefusal(
          'This folder already holds changes written by this device that this '
          'device cannot continue. Choose a new folder.');
    }
    if (!await isEligible()) throw const FolderSyncRefusal(ineligibleRefusalMessage);
    await database.into(database.folderSyncBindings).insert(
          FolderSyncBindingsCompanion.insert(
            folderId: folderId,
            folderLocation: folderLocation,
            memberId: memberId,
            deviceLabel: deviceLabel,
            isActive: true,
            snapshotEnqueued: false,
            nextAuthorSeq: 1,
            segmentNumber: firstSegmentNumber,
            segmentLengthBytes: 0,
            lastEnqueuedSequence: 0,
          ),
        );
    return folderId;
  }

  /// Whether the only thing this device left in its member directory is its own
  /// `member.json`, possibly cut short by a write that failed or an app that died:
  /// then setup picks up where it stopped. Anything else — segments, or a member
  /// file naming another key — is a chain this device cannot continue.
  Future<bool> _finishInterruptedMemberFile(
    List<String> ownFiles,
    String memberPath,
    Uint8List memberBytes,
    String folderId,
    String memberId,
    Uint8List signPublicKey,
  ) async {
    if (ownFiles.length != 1 || ownFiles.single != memberFileName) return false;
    final length = await folder.length(memberPath);
    if (length == null || length > maxMetadataFileBytes) return false;
    final present = await folder.read(memberPath, offset: 0, maxBytes: maxMetadataFileBytes);
    // Fewer bytes than the file holds says nothing about where it was cut.
    if (present.length != length) return false;
    // The start of the very file this setup writes, or nothing at all: the write
    // was cut off, and the rest of it is added.
    if (present.length < memberBytes.length &&
        sameBytes(present, Uint8List.sublistView(memberBytes, 0, present.length))) {
      await folder.append(memberPath, Uint8List.sublistView(memberBytes, present.length));
      return true;
    }
    try {
      final found = MemberFile.parse(present);
      return found.folderId == folderId &&
          found.memberId == memberId &&
          sameBytes(found.signPublicKey, signPublicKey);
    } on FolderMetadataRefusal {
      return false;
    }
  }

  /// [onlyFolderId] is the folder that is on, if one is: nothing but that folder
  /// is accepted then, and no `folder.json` is created.
  Future<String> _readOrCreateFolderFile({String? onlyFolderId}) async {
    Future<String?> read() async {
      final length = await folder.length(folderFileName);
      if (length == null) return null;
      if (length > maxMetadataFileBytes) {
        throw const FolderSyncRefusal('folder.json is too large to be a Jeeves folder file.');
      }
      final bytes = await folder.read(folderFileName, offset: 0, maxBytes: maxMetadataFileBytes);
      try {
        return FolderFile.parse(bytes).folderId;
      } on FolderMetadataRefusal catch (refusal) {
        throw FolderSyncRefusal(refusal.message);
      }
    }

    final found = await read();
    if (onlyFolderId != null && found != onlyFolderId) {
      throw const FolderSyncRefusal(
          'Folder sync is already on with another folder. Turn it off first.');
    }
    if (found != null) return found;
    if ((await folder.listDirectories('')).contains(opsDirectoryName)) {
      throw const FolderSyncRefusal(
          'This folder is still syncing. Try again in a moment.');
    }
    final created = FolderFile(folderId: const Uuid().v4());
    if (!await folder.createIfAbsent(folderFileName, created.encode())) {
      return (await read()) ??
          (throw const FolderSyncRefusal('This folder is still syncing. Try again.'));
    }
    return created.folderId;
  }

  /// Turn the folder off for this device. Files already in the folder stay there
  /// (and on every device the file syncer copies them to); the author state is kept
  /// so turning the same folder back on continues the same chain.
  Future<void> unbind(String folderId) async {
    await (database.update(database.folderSyncBindings)
          ..where((row) => row.folderId.equals(folderId)))
        .write(const FolderSyncBindingsCompanion(isActive: Value(false)));
  }

  /// The members found in the folder besides this device, each with whether it is
  /// paired. Only each member's `member.json` is read.
  Future<List<FolderMemberCandidate>> candidates(String folderId) async {
    final binding = await _binding(folderId);
    final paired = {
      for (final peer in await (database.select(database.folderPeers)
                ..where((row) => row.folderId.equals(folderId)))
              .get())
        peer.memberId,
    };
    final result = <FolderMemberCandidate>[];
    for (final name in await folder.listDirectories(opsDirectoryName)) {
      if (!isCanonicalUuid(name) || name == binding.memberId) continue;
      try {
        final member = await _readMember(folderId, name);
        result.add(FolderMemberCandidate(
          memberId: name,
          deviceLabel: member.deviceLabel,
          fingerprint: keyFingerprint(member.signPublicKey),
          isPaired: paired.contains(name),
          signPublicKey: member.signPublicKey,
        ));
      } on FolderMetadataRefusal catch (refusal) {
        result.add(FolderMemberCandidate(
          memberId: name,
          deviceLabel: '',
          fingerprint: '',
          isPaired: paired.contains(name),
          problem: refusal.message,
        ));
      } on FolderSizeUnknown {
        // One file without a size must not hide the other devices.
        result.add(FolderMemberCandidate(
          memberId: name,
          deviceLabel: '',
          fingerprint: '',
          isPaired: paired.contains(name),
          problem: "The storage app does not report the size of this device's file.",
        ));
      }
    }
    return result;
  }

  /// Pin [memberId]'s key. The person has compared its fingerprint on both
  /// devices before calling this; nothing is read from a member until then.
  /// [expectedSignPublicKey] is the key whose fingerprint they compared: if the
  /// member's file holds another key now, nothing is pinned.
  Future<void> pair(
    String folderId,
    String memberId, {
    required Uint8List expectedSignPublicKey,
  }) async {
    if (!await isEligible()) throw const FolderSyncRefusal(ineligibleRefusalMessage);
    final binding = await _binding(folderId);
    if (!isCanonicalUuid(memberId) || memberId == binding.memberId) {
      throw const FolderSyncRefusal('That is not another device in this folder.');
    }
    final MemberFile member;
    try {
      member = await _readMember(folderId, memberId);
    } on FolderMetadataRefusal catch (refusal) {
      throw FolderSyncRefusal(refusal.message);
    }
    if (!sameBytes(expectedSignPublicKey, member.signPublicKey)) {
      throw const FolderSyncRefusal(
          "This device's file changed while you were checking it. Look at its "
          'fingerprint again.');
    }
    final existing = await (database.select(database.folderPeers)
          ..where((row) => row.folderId.equals(folderId) & row.memberId.equals(memberId)))
        .getSingleOrNull();
    if (existing != null) {
      if (!sameBytes(Uint8List.fromList(existing.signPublicKey), member.signPublicKey)) {
        throw const FolderSyncRefusal(
            "This device's key changed since you paired it. Jeeves will not trust "
            'the new key automatically.');
      }
      return;
    }
    if (!await isEligible()) throw const FolderSyncRefusal(ineligibleRefusalMessage);
    await database.into(database.folderPeers).insert(
          FolderPeersCompanion.insert(
            folderId: folderId,
            memberId: memberId,
            signPublicKey: member.signPublicKey,
            deviceLabel: member.deviceLabel,
            pairedAtMs: nowMs(),
            cursorSegment: firstSegmentNumber,
            cursorOffsetBytes: 0,
            headAuthorSeq: 0,
          ),
        );
  }

  /// This device's own key fingerprint in [folderId], for the person to compare.
  Future<String> ownFingerprint(String folderId) async {
    final keys = await readFolderKeys(keyStore, folderId);
    if (keys == null) {
      throw const FolderSyncRefusal('This device has no key for this folder.');
    }
    final signer = await EnvelopeSigner.fromSeed(keys.signSeed);
    return keyFingerprint(signer.signPublicKey);
  }

  Future<FolderSyncBindingRow> _binding(String folderId) async =>
      await (database.select(database.folderSyncBindings)
            ..where((row) => row.folderId.equals(folderId)))
          .getSingleOrNull() ??
      (throw const FolderSyncRefusal('This device is not set up in that folder.'));

  Future<MemberFile> _readMember(String folderId, String memberId) async {
    final path = '$opsDirectoryName/$memberId/$memberFileName';
    final length = await folder.length(path);
    if (length == null) {
      throw const FolderMetadataRefusal('This device has not finished writing its file yet.');
    }
    if (length > maxMetadataFileBytes) {
      throw const FolderMetadataRefusal('member.json is too large.');
    }
    final member = MemberFile.parse(
        await folder.read(path, offset: 0, maxBytes: maxMetadataFileBytes));
    if (member.folderId != folderId) {
      throw const FolderMetadataRefusal('This device belongs to a different folder.');
    }
    if (member.memberId != memberId) {
      throw const FolderMetadataRefusal('This device\'s file names a different device.');
    }
    return member;
  }
}
