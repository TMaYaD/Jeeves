/// Folder sync and enrolment on one device: it is only for a device that has
/// never set up sync with an account, and its keys are kept apart from account
/// keys. Real enrolment, the app's own eligibility check, real stores and a real
/// directory; the sync server and the key stores are the harness's.
@TestOn('!browser')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/auth/session_gate.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/folder_sync_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/vault_sync_provider.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/folder/folder_alarms.dart';
import 'package:jeeves/sync/folder/folder_health.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/folder_platform.dart';
import 'package:jeeves/sync/folder/folder_refusal.dart';
import 'package:jeeves/sync/folder/folder_setup.dart';
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/sync_rejection.dart';

import '../../test_helpers.dart';
import '../harness/fake_sync_server.dart';
import '../harness/sim_device.dart' show FakeClock;
import '../harness/sim_workspace.dart' show simulationStartWallMs;
import '../harness/stack_phone.dart';

const _userId = 'account-user';
const _passphrase = 'correct horse battery staple orbit lantern';

class _Platform implements FolderPlatform {
  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() async => null;

  @override
  SegmentFolder open(String location) => DirectorySegmentFolder(Directory(location));
}

/// Every file in the folder with its bytes.
Map<String, List<int>> _files(Directory directory) => {
      for (final file in directory.listSync(recursive: true).whereType<File>())
        file.path: file.readAsBytesSync(),
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureSqliteForTests);

  late Directory directory;
  late FakeSyncServer server;
  late FakeClock clock;
  late StackPhone phone;

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('folder-enrolment-');
    addTearDown(() => directory.deleteSync(recursive: true));
    server = FakeSyncServer();
    clock = FakeClock(simulationStartWallMs);
    phone = await StackPhone.create(
        label: 'A', userId: _userId, server: server, clock: clock, hosted: true);
    addTearDown(phone.close);
    sessionGateNotifier.value = SessionGate.signedOut;
    addTearDown(() => sessionGateNotifier.value = SessionGate.checking);
  });

  /// The controller the app builds, over this phone's stores.
  Future<FolderSyncController> controller() async {
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(phone.domain),
      syncDatabaseProvider.overrideWith((ref) async => phone.syncStore),
      syncHostProvider.overrideWith((ref) async => phone.host!),
      deviceKeyStoreProvider.overrideWithValue(phone.keyStore),
      vaultFolderProvider.overrideWith((ref) async => null),
      folderPlatformProvider.overrideWithValue(_Platform()),
    ]);
    addTearDown(container.dispose);
    addTearDown(() => phone.host!.detach(opLogFolderPluginId));
    return container.read(folderSyncControllerProvider.future);
  }

  Future<void> addOutcome(String id, String title) async {
    await phone.domain.todoDao
        .insertOutcome(id: id, title: title, userId: _userId, now: clock.asDateTime);
    await phone.host!.deliverAll();
  }

  /// Enrol, sync some account data, and sign out again.
  Future<void> enrolThenSignOut() async {
    sessionGateNotifier.value = SessionGate.ready;
    await phone.stack.enrolment
        .enrolFirstDevice(passphrase: _passphrase, encryptFromGenesis: true);
    await phone.activate();
    clock.advance(1000);
    await addOutcome('55555555-5555-4555-8555-555555555555', 'Account title');
    await phone.lifecycle!.deactivate();
    sessionGateNotifier.value = SessionGate.signedOut;
  }

  group('a device that enrolled and signed out', () {
    test('cannot turn a folder on, and nothing is written to it', () async {
      final folderSync = await controller();
      await enrolThenSignOut();

      expect(await folderSync.isEligible(), isFalse);
      await expectLater(
        folderSync.turnOn(
            location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true),
        throwsA(isA<FolderSyncRefusal>()),
      );
      expect(directory.listSync(), isEmpty);
      expect(await folderSync.activeBinding(), isNull);
    });

    test('cannot attach to a folder that was on before', () async {
      final folderSync = await controller();
      await folderSync.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      final folderId = (await folderSync.activeBinding())!.folderId;
      // The process ends with folder sync on: the plugin goes, the binding stays.
      await phone.host!.detach(opLogFolderPluginId);
      await enrolThenSignOut();
      final before = _files(directory);

      await expectLater(
        phone.host!.attach(OpLogFolderPlugin(
          database: phone.syncStore,
          folder: DirectorySegmentFolder(directory),
          keyStore: phone.keyStore,
          folderId: folderId,
          isEligible: folderSync.isEligible,
          nowMs: () => clock.nowMs,
        )),
        throwsA(isA<FolderSyncRefusal>()),
      );
      await phone.host!.deliverAll();
      expect(_files(directory), before);
    });

    test('has a folder that was on before turned off at launch', () async {
      final folderSync = await controller();
      await folderSync.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      await phone.host!.detach(opLogFolderPluginId);
      await enrolThenSignOut();
      final before = _files(directory);

      await (await controller()).resume();
      await phone.host!.deliverAll();

      expect(await folderSync.activeBinding(), isNull);
      expect(await phone.host!.cursorOf(opLogFolderPluginId), isNull);
      expect(_files(directory), before);
    });
  });

  test('a device whose enrolment stopped half-way cannot turn a folder on', () async {
    final folderSync = await controller();
    sessionGateNotifier.value = SessionGate.signedInNotEnrolled;
    phone.link.failNextPullForWorkspaceId = defaultWorkspaceId(_userId);
    await expectLater(
      phone.stack.enrolment.enrolFirstDevice(passphrase: _passphrase),
      throwsA(anything),
    );
    sessionGateNotifier.value = SessionGate.signedOut;

    await expectLater(
      folderSync.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true),
      throwsA(isA<FolderSyncRefusal>()),
    );
    expect(directory.listSync(), isEmpty);
  });

  test('a folder\'s alarms stay the folder\'s after the device enrols', () async {
    final folderId = defaultWorkspaceId(_userId);
    File('${directory.path}/$folderFileName')
        .writeAsBytesSync(FolderFile(folderId: folderId).encode());
    final folderSync = await controller();
    await folderSync.turnOn(
        location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
    await addOutcome('33333333-3333-4333-8333-333333333333', 'First');
    final segment = directory
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((file) => file.path.endsWith('.log'));
    segment.writeAsBytesSync(const []);
    clock.advance(1000);
    await addOutcome('44444444-4444-4444-8444-444444444444', 'Second');
    final memberId = (await folderSync.activeBinding())!.memberId;
    await FolderAlarms(database: phone.syncStore, folderId: folderId, nowMs: () => clock.nowMs)
        .quarantine(
      memberId,
      1,
      SyncRejection(SyncRejectionReason.badSignature, 'refused from the folder'),
      Uint8List.fromList([1, 2, 3]),
    );

    Future<void> expectFolderRows() async {
      final rows = await readFolderSyncRows(phone.syncStore, folderId);
      expect([for (final alarm in rows.alarms) alarm.kind],
          [IntegrityAlarmKind.segmentRolledBack.code]);
      expect(rows.refusals, hasLength(1));
    }

    await expectFolderRows();
    await phone.host!.detach(opLogFolderPluginId);
    await enrolThenSignOut();

    final account = phone.stack.defaultClient;
    expect(await account.integrityAlarms(), isEmpty);
    expect(await account.quarantined(), isEmpty);
    final health = await account.health();
    expect(health.unresolvedAlarmCount, 0);
    expect(health.quarantineCount, 0);
    await expectFolderRows();
  });

  test('a folder\'s keys are kept apart from account keys', () async {
    const otherUser = 'other-user';
    final accountSlot = defaultWorkspaceId(otherUser);
    File('${directory.path}/$folderFileName')
        .writeAsBytesSync(FolderFile(folderId: accountSlot).encode());
    final setup = FolderSyncSetup(
      database: phone.syncStore,
      folder: DirectorySegmentFolder(directory),
      keyStore: phone.keyStore,
      isEligible: () async => true,
      nowMs: () => clock.nowMs,
    );

    final folderId = await setup.bind(
        folderLocation: directory.path,
        deviceNodeIdHex: phone.host!.deviceNodeId,
        deviceLabel: 'Phone');
    expect(folderId, accountSlot);
    expect(await phone.keyStore.read(accountSlot), isNull);
    final folderFingerprint = await setup.ownFingerprint(folderId);
    await setup.unbind(folderId);

    final account = await phone.addAccount(userId: otherUser, server: server);
    await account.stack.enrolment
        .enrolFirstDevice(passphrase: _passphrase, encryptFromGenesis: true);
    final accountKeys = (await phone.keyStore.read(accountSlot))!;
    expect(accountKeys.kexSeed, isNot(Uint8List(32)));
    expect(keyFingerprint(account.stack.identity.signPk), isNot(folderFingerprint));
    expect(await setup.ownFingerprint(folderId), folderFingerprint);
  });
}
