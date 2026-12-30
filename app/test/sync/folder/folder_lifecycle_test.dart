/// Folder sync as the app runs it: turned on, resumed at launch, turned off, and
/// kept apart from the vault. Real stores, a real host, a real plugin over a real
/// directory; the only stand-ins are the platform's folder picker and a folder
/// that can be made to fail.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/auth/session_gate.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/folder_sync_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/sync_status_provider.dart';
import 'package:jeeves/providers/vault_sync_provider.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/folder_platform.dart';
import 'package:jeeves/sync/folder/folder_refusal.dart';
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';
import 'package:jeeves/sync/sync_database.dart';

import '../../test_helpers.dart';
import 'folder_harness.dart' show envelopesOf, recordingScanTimers, snapshotOps;

const String _userId = 'folder-lifecycle-user';
const String _outcomeA = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
const String _outcomeB = '4a3e2d5f-6b7c-4d9e-8f01-2b3c4d5e6f70';

class _TestPlatform implements FolderPlatform {
  _TestPlatform(this.directory);

  final Directory directory;

  /// Makes every folder operation fail while set: the folder is unreachable.
  bool unreachable = false;

  /// How often the folder has been opened: the controller opens it once for every
  /// attempt to start the plugin.
  int openCount = 0;

  /// Makes only appends fail while set: the folder can be read but not written.
  bool appendsRefused = false;

  /// Makes every operation on a path under this prefix fail while set.
  String? unreadablePrefix;

  /// Every directory whose sub-directories were asked for, in order.
  final List<String> listed = [];

  /// Holds the listing of a directory's sub-directories until completed: a
  /// storage provider that has stalled.
  final Map<String, Completer<void>> listingHolds = {};

  /// Holds every file length read until completed, counting those asked for.
  Completer<void>? lengthHold;
  int lengthsHeld = 0;

  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() async => directory.path;

  @override
  SegmentFolder open(String location) {
    openCount++;
    return _SwitchableFolder(this, DirectorySegmentFolder(Directory(location)));
  }
}

class _SwitchableFolder implements SegmentFolder {
  _SwitchableFolder(this._platform, this._inner);

  final _TestPlatform _platform;
  final SegmentFolder _inner;

  T _guard<T>(String path, T Function() action) {
    final prefix = _platform.unreadablePrefix;
    if (_platform.unreachable || (prefix != null && path.startsWith(prefix))) {
      throw const FileSystemException('the folder is not reachable');
    }
    return action();
  }

  @override
  Future<List<String>> listDirectories(String directory) async {
    _platform.listed.add(directory);
    await _platform.listingHolds[directory]?.future;
    return _guard(directory, () => _inner.listDirectories(directory));
  }

  @override
  Future<List<String>> listFiles(String directory) async =>
      _guard(directory, () => _inner.listFiles(directory));

  @override
  Future<int?> length(String path) async {
    final hold = _platform.lengthHold;
    if (hold != null) {
      _platform.lengthsHeld++;
      await hold.future;
    }
    return _guard(path, () => _inner.length(path));
  }

  @override
  Future<Uint8List> read(String path, {required int offset, required int maxBytes}) async =>
      _guard(path, () => _inner.read(path, offset: offset, maxBytes: maxBytes));

  @override
  Future<void> append(String path, Uint8List bytes) async => _guard(path, () {
        if (_platform.appendsRefused) throw const FileSystemException('the folder is read-only');
        return _inner.append(path, bytes);
      });

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) async =>
      _guard(path, () => _inner.createIfAbsent(path, bytes));
}

class _FakeVaultSetting implements VaultFolderSetting {
  String? reference;

  @override
  Future<String?> read() async => reference;

  @override
  Future<bool> save(String reference) async {
    this.reference = reference;
    return true;
  }

  @override
  Future<bool> clear() async {
    reference = null;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureSqliteForTests);

  late ProviderContainer container;
  late GtdDatabase db;
  late SyncDatabase syncDb;
  late Directory directory;
  late _TestPlatform platform;
  late _FakeVaultSetting vaultSetting;
  late InMemoryDeviceKeyStore keyStore;

  setUp(() {
    sessionGateNotifier.value = SessionGate.signedOut;
    directory = Directory.systemTemp.createTempSync('folder-lifecycle-');
    platform = _TestPlatform(directory);
    vaultSetting = _FakeVaultSetting();
    syncDb = SyncDatabase(NativeDatabase.memory());
    keyStore = InMemoryDeviceKeyStore();
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWith((ref) => db),
      syncDatabaseProvider.overrideWith((ref) async => syncDb),
      deviceKeyStoreProvider.overrideWithValue(keyStore),
      folderPlatformProvider.overrideWithValue(platform),
      vaultFolderSettingProvider.overrideWithValue(vaultSetting),
    ]);
    db = GtdDatabase(
      NativeDatabase.memory(),
      opCapture: container.read(hostedDomainOpCaptureProvider),
    );
  });

  tearDown(() async {
    sessionGateNotifier.value = SessionGate.checking;
    try {
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);
    } on Object {
      // Nothing attached.
    }
    container.dispose();
    await db.close();
    await syncDb.close();
    directory.deleteSync(recursive: true);
  });

  Future<void> addOutcome(String id, String title) async {
    await db.todoDao.insertOutcome(id: id, title: title, userId: _userId);
    final host = await container.read(syncHostProvider.future);
    await host.deliverAll();
  }

  Future<bool> bindingActive() async {
    container.invalidate(folderBindingActiveProvider);
    return container.read(folderBindingActiveProvider.future);
  }

  Future<int?> cursor() async =>
      (await container.read(syncHostProvider.future)).cursorOf(opLogFolderPluginId);

  group('turning it on and off', () {
    test('turning it on binds the folder, attaches the plugin and writes this device\'s changes',
        () async {
      await addOutcome(_outcomeA, 'Before');
      final controller = await container.read(folderSyncControllerProvider.future);

      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);

      expect(await bindingActive(), isTrue);
      expect(await cursor(), isNotNull);
      await addOutcome(_outcomeB, 'After');
      expect(snapshotOps(directory).keys.where((path) => path.endsWith('.log')), hasLength(1));
      expect((await controller.summary())!.deviceLabel, 'Phone');
    });

    test('nothing is written until the person has acknowledged that the folder is not encrypted',
        () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await expectLater(
        controller.turnOn(location: directory.path, acknowledgedUnencrypted: false),
        throwsA(isA<FolderSyncRefusal>()),
      );
      expect(directory.listSync(), isEmpty);
      expect(await bindingActive(), isFalse);
    });

    test('the default label is this device\'s name when it has one, else "Device" and four hex',
        () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      final label = await controller.defaultDeviceLabel();
      expect(label, matches(RegExp(r'^Device [0-9a-f]{4}$')));
    });

    test('turning it off forgets the cursor and leaves the files', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      await addOutcome(_outcomeA, 'One');
      final before = snapshotOps(directory);

      await controller.turnOff();

      expect(await bindingActive(), isFalse);
      expect(await cursor(), isNull);
      expect(snapshotOps(directory).keys, unorderedEquals(before.keys));
      expect(await controller.summary(), isNull);
    });
  });

  group('a turn-off cut short', () {
    // Turning off writes twice: the binding goes off and the cursor is forgotten.
    // These refuse whichever write comes second, as if the app died between them.
    Future<void> dieBetweenTheTwoWrites() async {
      await syncDb.customStatement(
          'CREATE TRIGGER died_before_off BEFORE UPDATE OF is_active ON folder_sync_bindings '
          'WHEN NEW.is_active = 0 AND NOT EXISTS (SELECT 1 FROM plugin_cursors '
          "WHERE plugin_id = '$opLogFolderPluginId') "
          "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
      await syncDb.customStatement(
          'CREATE TRIGGER died_before_forget BEFORE DELETE ON plugin_cursors '
          "WHEN OLD.plugin_id = '$opLogFolderPluginId' AND NOT EXISTS "
          '(SELECT 1 FROM folder_sync_bindings WHERE is_active = 1) '
          "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
    }

    test('does not lose a change still owed to the folder', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      final memberId = snapshotOps(directory).keys.single.split('/')[1];
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId); // the app is closed; the cursor stays
      await db.todoDao.insertOutcome(id: _outcomeA, title: 'Still owed', userId: _userId);

      await dieBetweenTheTwoWrites();
      await expectLater(controller.turnOff(), throwsA(anything));
      await syncDb.customStatement('DROP TRIGGER died_before_off');
      await syncDb.customStatement('DROP TRIGGER died_before_forget');

      // The next launch.
      container.invalidate(folderSyncControllerProvider);
      final relaunched = await container.read(folderSyncControllerProvider.future);
      await relaunched.resume();
      // If it comes back off, the person turns the same folder on again.
      if (!await bindingActive()) {
        expect(await cursor(), isNull,
            reason: 'a cursor left behind would hold the change sequence back from pruning');
        await relaunched.turnOn(
            location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      }
      await host.deliverAll();

      final written = envelopesOf(directory, memberId).map(latin1.decode).join();
      expect(written, contains(_outcomeA));
    });
  });

  group('a turn-off that fails while the app stays open', () {
    Future<void> turnOn(FolderSyncController controller) => controller.turnOn(
        location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);

    Future<void> refuseForgettingTheCursor() => syncDb.customStatement(
        'CREATE TRIGGER cursor_kept BEFORE DELETE ON plugin_cursors '
        "WHEN OLD.plugin_id = '$opLogFolderPluginId' "
        "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");

    test('after the binding went off, what reads the binding is still told', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await turnOn(controller);
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);
      expect(await bindingActive(), isTrue);
      await refuseForgettingTheCursor();

      // The launch of a device that has signed in since.
      sessionGateNotifier.value = SessionGate.signedInNotEnrolled;
      await expectLater(controller.resume(), throwsA(anything));

      // Read without invalidating it here: the controller has to have done so.
      expect(await container.read(folderBindingActiveProvider.future), isFalse);
    });

    test('turning it off again forgets the cursor left behind', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await turnOn(controller);
      await refuseForgettingTheCursor();
      await expectLater(controller.turnOff(), throwsA(anything));
      await syncDb.customStatement('DROP TRIGGER cursor_kept');
      expect(await cursor(), isNotNull);

      await controller.turnOff();

      expect(await cursor(), isNull);
    });

    test('before the binding went off, the plugin is attached again', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await turnOn(controller);
      final memberId = snapshotOps(directory).keys.single.split('/')[1];
      await syncDb.customStatement(
          'CREATE TRIGGER binding_kept BEFORE UPDATE OF is_active ON folder_sync_bindings '
          "WHEN NEW.is_active = 0 BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
      await expectLater(controller.turnOff(), throwsA(anything));
      await syncDb.customStatement('DROP TRIGGER binding_kept');
      expect(await bindingActive(), isTrue);

      // The next tick.
      await controller.retryAttachIfNeeded();
      await addOutcome(_outcomeA, 'After the failed turn-off');

      final written = envelopesOf(directory, memberId).map(latin1.decode).join();
      expect(written, contains(_outcomeA));
    });
  });

  group('a folder turned on over a cursor a failed turn-off left behind', () {
    late Directory other;

    setUp(() => other = Directory.systemTemp.createTempSync('folder-lifecycle-other-'));
    tearDown(() => other.deleteSync(recursive: true));

    /// Turns folder sync on and off again with the cursor's deletion refused,
    /// then writes a text and deletes it while no folder is on.
    Future<FolderSyncController> leaveCursorThenDeleteText() async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      await syncDb.customStatement(
          'CREATE TRIGGER cursor_kept BEFORE DELETE ON plugin_cursors '
          "WHEN OLD.plugin_id = '$opLogFolderPluginId' "
          "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
      await expectLater(controller.turnOff(), throwsA(anything));
      expect(await cursor(), isNotNull);
      await addOutcome(_outcomeA, 'Sell the piano');
      await db.todoDao.deleteOutcome(_outcomeA);
      await (await container.read(syncHostProvider.future)).deliverAll();
      return controller;
    }

    test('nothing written and deleted while sync was off reaches the new folder', () async {
      final controller = await leaveCursorThenDeleteText();
      await syncDb.customStatement('DROP TRIGGER cursor_kept');

      await controller.turnOn(
          location: other.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      await (await container.read(syncHostProvider.future)).deliverAll();

      final written = snapshotOps(other).values.map(latin1.decode).join();
      expect(written, contains(_outcomeA), reason: 'the deletion itself is uploaded');
      expect(written, isNot(contains('Sell the piano')));
    });

    test('if the cursor still cannot be forgotten, the folder is not turned on', () async {
      final controller = await leaveCursorThenDeleteText();

      await expectLater(
          controller.turnOn(
              location: other.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true),
          throwsA(anything));

      expect(other.listSync(), isEmpty, reason: 'nothing is written to the folder');
      expect(await bindingActive(), isFalse);
    });
  });

  group('a change still waiting when the folder is turned on', () {
    // Refuses the merge of a local write: the write commits and waits to be
    // merged, as after a drain that failed or has not run yet.
    Future<void> stopMerging() async {
      final host = await container.read(syncHostProvider.future);
      await host.ensureMergeStateSeeded();
      await syncDb.customStatement('CREATE TRIGGER merge_refused BEFORE INSERT ON field_clocks '
          "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
    }

    Future<int> waiting() async =>
        (await db.customSelect('SELECT id FROM pending_changes').get()).length;

    test('a text and its deletion both waiting: the text never reaches the folder', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await stopMerging();
      await db.todoDao.insertOutcome(id: _outcomeA, title: 'Sell the piano', userId: _userId);
      await db.todoDao.deleteOutcome(_outcomeA);
      expect(await waiting(), greaterThan(1));
      await syncDb.customStatement('DROP TRIGGER merge_refused');

      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      await (await container.read(syncHostProvider.future)).deliverAll();

      final written = snapshotOps(directory).values.map(latin1.decode).join();
      expect(written, contains(_outcomeA), reason: 'the deletion itself is uploaded');
      expect(written, isNot(contains('Sell the piano')));
    });

    test('if it cannot be merged, the folder is not turned on', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await stopMerging();
      await db.todoDao.insertOutcome(id: _outcomeA, title: 'Waiting', userId: _userId);

      await expectLater(
          controller.turnOn(
              location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true),
          throwsA(anything));

      expect(directory.listSync(), isEmpty, reason: 'nothing is written to the folder');
      expect(await bindingActive(), isFalse);
      expect(await cursor(), isNull);
    });
  });

  group('one folder at a time', () {
    late Directory other;

    setUp(() => other = Directory.systemTemp.createTempSync('folder-lifecycle-other-'));
    tearDown(() => other.deleteSync(recursive: true));

    Future<List<FolderSyncBindingRow>> activeBindings() =>
        (syncDb.select(syncDb.folderSyncBindings)..where((row) => row.isActive.equals(true))).get();

    test('two overlapping turn-ons leave one folder on, named by the plugin and Settings',
        () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      Future<void> turnOn(Directory folder) => controller.turnOn(
          location: folder.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);

      final first = turnOn(directory);
      final refused = expectLater(turnOn(other), throwsA(isA<FolderSyncRefusal>()));
      await first;
      await refused;

      expect(other.listSync(), isEmpty, reason: 'nothing is written to the refused folder');
      final active = (await activeBindings()).single;
      expect(active.folderLocation, directory.path);
      expect((await controller.summary())!.folderId, active.folderId);
      await addOutcome(_outcomeA, 'One');
      expect(snapshotOps(directory).keys.where((path) => path.endsWith('.log')), hasLength(1));
      expect(snapshotOps(other), isEmpty);
    });

    test('a folder another device set up is refused too, with nothing written to it', () async {
      const otherFolderFile = '{"format":"jeeves-op-log-folder","version":1,'
          '"folder_id":"7c1e9a52-3b4d-4f6a-8c2b-1d0e9f8a7b6c"}';
      File('${other.path}/folder.json').writeAsStringSync(otherFolderFile);
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);

      await expectLater(
        controller.turnOn(
            location: other.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true),
        throwsA(isA<FolderSyncRefusal>()),
      );

      expect(other.listSync(recursive: true), hasLength(1));
      expect((await activeBindings()).single.folderLocation, directory.path);
    });

    test('turning the same folder on again still works, and so does another one after turning off',
        () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      Future<void> turnOn(Directory folder) => controller.turnOn(
          location: folder.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);

      await turnOn(directory);
      await turnOn(directory);
      expect((await activeBindings()).single.folderLocation, directory.path);

      await controller.turnOff();
      await turnOn(other);
      expect((await activeBindings()).single.folderLocation, other.path);
    });
  });

  group('a failed attach', () {
    test('keeps the cursor, so a change made while it could not start is delivered later',
        () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId); // the app is closed; the cursor stays
      expect(await cursor(), isNotNull);

      // This device cannot start the plugin (its key is not there to read), and a
      // change is made meanwhile.
      final binding = (await controller.activeBinding())!;
      final key = (await readFolderKeys(keyStore, binding.folderId))!;
      await clearFolderKeys(keyStore, binding.folderId);
      await db.todoDao.insertOutcome(id: _outcomeA, title: 'While away', userId: _userId);
      await expectLater(controller.resume(), throwsA(isA<FolderSyncRefusal>()));

      expect(await cursor(), isNotNull, reason: 'a failed attach does not forget the cursor');
      await host.deliverAll(); // nothing registered: nothing is taken, nothing breaks

      await keyStore.write(folderKeySlot(binding.folderId), key);
      await controller.resume();
      await host.deliverAll();

      final segments = snapshotOps(directory).entries.where((e) => e.key.endsWith('.log'));
      expect(segments.single.value, isNotEmpty, reason: 'the change reached the file');
    });

    test('a failed startup attach is tried again, and then delivers what is owed', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);
      final binding = (await controller.activeBinding())!;
      final key = (await readFolderKeys(keyStore, binding.folderId))!;
      await clearFolderKeys(keyStore, binding.folderId);
      await db.todoDao.insertOutcome(id: _outcomeA, title: 'While away', userId: _userId);
      await expectLater(controller.resume(), throwsA(isA<FolderSyncRefusal>()));

      // The folder (here, the key) comes back; the tick tries again by itself.
      await keyStore.write(folderKeySlot(binding.folderId), key);
      await controller.retryAttachIfNeeded();
      await host.deliverAll();

      final segments = snapshotOps(directory).entries.where((e) => e.key.endsWith('.log'));
      expect(segments.single.value, isNotEmpty);
    });
  });

  group('launch', () {
    test('an active binding is attached again', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);

      await container.read(folderSyncResumeProvider.future);

      expect(await bindingActive(), isTrue);
      await addOutcome(_outcomeA, 'After launch');
      expect(snapshotOps(directory).keys.where((path) => path.endsWith('.log')), hasLength(1));
    });

    test('a device that has signed in since has its binding turned off, with the cursor forgotten',
        () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);

      sessionGateNotifier.value = SessionGate.signedInNotEnrolled;
      await controller.resume();

      expect(await bindingActive(), isFalse);
      expect(await cursor(), isNull);
    });

    test('a device whose gate has not answered yet does nothing', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);

      sessionGateNotifier.value = SessionGate.checking;
      await container.read(folderSyncResumeProvider.future);

      expect(await bindingActive(), isTrue, reason: 'the binding is not judged until the gate answers');
      expect(await cursor(), isNotNull);
    });
  });

  group('a start that failed at launch, when the app returns to the foreground', () {
    late String memberId;

    String written() => envelopesOf(directory, memberId).map(latin1.decode).join();

    void returnToForeground() => TestWidgetsFlutterBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    Future<void> waitUntil(bool Function() done, String what) async {
      for (var attempt = 0; attempt < 800; attempt++) {
        if (done()) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('never happened: $what');
    }

    setUp(() async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      // This device has written to the folder, so an unreachable one fails the start.
      await addOutcome(_outcomeA, 'Before');
      memberId = (await controller.activeBinding())!.memberId;
      // The app is closed, and the next read builds a new controller, as a launch does.
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);
      container.invalidate(folderSyncControllerProvider);

      platform.unreachable = true;
      await db.todoDao.insertOutcome(id: _outcomeB, title: 'While away', userId: _userId);
      platform.openCount = 0;
      await container.read(folderSyncResumeProvider.future);
      expect(platform.openCount, 1);
      expect(written(), isNot(contains(_outcomeB)), reason: 'the start failed');
    });

    test('starts syncing once the folder is reachable, without a restart', () async {
      platform.unreachable = false;

      returnToForeground();

      await waitUntil(() => written().contains(_outcomeB), 'the owed change reached the folder');
      expect(platform.openCount, 2);
      // The start goes on delivering in the background: let it finish before the
      // stores are closed.
      await (await container.read(syncHostProvider.future)).deliverAll();
    });

    test('is tried once per return, and a retry that fails again keeps what is owed', () async {
      returnToForeground();
      await waitUntil(() => platform.openCount == 2, 'the start was tried again');

      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(platform.openCount, 2);
      expect(await bindingActive(), isTrue);
      expect(await cursor(), isNotNull);
    });
  });

  group('turning it off while it is attaching', () {
    late FolderSyncController controller;
    final scanTimers = <Timer>[];

    setUp(() async {
      scanTimers.clear();
      controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      // The app was closed: the binding and the cursor stay, the plugin does not.
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);
      addTearDown(() {
        for (final timer in scanTimers) {
          timer.cancel();
        }
      });
    });

    Future<int> changeSequenceCount() async {
      final rows = await syncDb.customSelect('SELECT COUNT(*) AS n FROM change_sequence').get();
      return rows.single.read<int>('n');
    }

    test(
        'turning it off before the launch attach registers the plugin leaves it stopped, '
        'with no error and no cursor', () async {
      // No await between the two calls: Turn Off is issued before the attach has
      // done anything, so before the host registers the plugin.
      final resuming = recordingScanTimers(scanTimers, () => controller.resume());
      final turningOff = controller.turnOff();

      await expectLater(resuming, completes);
      await expectLater(turningOff, completes);

      expect(await bindingActive(), isFalse);
      expect(await cursor(), isNull);
      expect(scanTimers.where((timer) => timer.isActive), isEmpty);

      // Nothing is running: a later change reaches neither the op log copy nor the folder.
      final sequenceCountBefore = await changeSequenceCount();
      final filesBefore = snapshotOps(directory);
      await addOutcome(_outcomeA, 'After turning off');
      expect(await changeSequenceCount(), sequenceCountBefore);
      expect(snapshotOps(directory), filesBefore);
    });

    test('resuming at launch with no Turn Off runs the plugin; turning off afterwards stops it',
        () async {
      await recordingScanTimers(scanTimers, () => controller.resume());
      expect(await cursor(), isNotNull);
      expect(scanTimers.where((timer) => timer.isActive), hasLength(1));

      await controller.turnOff();

      expect(await cursor(), isNull);
      expect(scanTimers.where((timer) => timer.isActive), isEmpty);
    });
  });

  group('whether folder sync is working', () {
    Future<void> turnOn(FolderSyncController controller) => controller.turnOn(
        location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);

    Future<FolderSyncController> turnedOn() async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await turnOn(controller);
      return controller;
    }

    /// Every state [controller] reports from now on, the current one first.
    List<FolderSyncRunState> record(FolderSyncController controller) {
      final states = <FolderSyncRunState>[];
      final subscription = controller.watchRunState().listen(states.add);
      addTearDown(subscription.cancel);
      return states;
    }

    Future<int> writtenBytes(FolderSyncController controller) async =>
        (await controller.activeBinding())!.segmentLengthBytes;

    test('turned on it is running, turned off it is not', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      expect(controller.runState, FolderSyncRunState.notRunning);

      await turnOn(controller);
      expect(controller.runState, FolderSyncRunState.running);

      await controller.turnOff();
      expect(controller.runState, FolderSyncRunState.notRunning);
    });

    test('a failed resume is failing, stays so through a failed retry, and clears on one that works',
        () async {
      final controller = await turnedOn();
      await addOutcome(_outcomeA, 'One');
      platform.unreachable = true;

      await expectLater(controller.resume(), throwsA(anything));
      expect(controller.runState, FolderSyncRunState.failing);

      final states = record(controller);
      await controller.retryAttachIfNeeded();
      await pumpEventQueue();
      expect(states, [FolderSyncRunState.failing], reason: 'a retry that fails does not flicker');

      platform.unreachable = false;
      await controller.retryAttachIfNeeded();
      await pumpEventQueue();
      expect(states, [FolderSyncRunState.failing, FolderSyncRunState.running]);
    });

    test('a folder never written to that throws: the start succeeds, and it is failing', () async {
      final controller = await turnedOn();
      expect(await writtenBytes(controller), 0);
      platform.unreachable = true;

      await controller.resume();
      expect(controller.runState, FolderSyncRunState.failing);

      platform.unreachable = false;
      await controller.scanNow();
      expect(controller.runState, FolderSyncRunState.running);
    });

    test('a folder never written to that looks empty is failing', () async {
      final controller = await turnedOn();
      expect(await writtenBytes(controller), 0);
      // What a card that is out can look like: nothing there, and no error.
      final aside = directory.renameSync('${directory.path}-aside');
      Directory(directory.path).createSync();

      await controller.resume();
      expect(controller.runState, FolderSyncRunState.failing);

      Directory(directory.path).deleteSync();
      aside.renameSync(directory.path);
      await controller.scanNow();
      expect(controller.runState, FolderSyncRunState.running);
    });

    test('a later scan finds a folder that stopped answering, and the one that finds it again',
        () async {
      final controller = await turnedOn();
      platform.unreachable = true;

      await controller.scanNow();
      expect(controller.runState, FolderSyncRunState.failing);

      platform.unreachable = false;
      await controller.scanNow();
      expect(controller.runState, FolderSyncRunState.running);
    });

    test('one paired device that cannot be read is enough to be failing', () async {
      const peer = '7c1d9a52-3e0b-4f6a-8d21-94b0c5e7f1a3';
      final controller = await turnedOn();
      final binding = (await controller.activeBinding())!;
      await syncDb.into(syncDb.folderPeers).insert(
            FolderPeersCompanion.insert(
              folderId: binding.folderId,
              memberId: peer,
              signPublicKey: Uint8List(32),
              deviceLabel: 'Tablet',
              pairedAtMs: 0,
              cursorSegment: firstSegmentNumber,
              cursorOffsetBytes: 0,
              headAuthorSeq: 0,
            ),
          );
      platform.unreadablePrefix = '$opsDirectoryName/$peer';

      await controller.scanNow();
      expect(controller.runState, FolderSyncRunState.failing);

      platform.unreadablePrefix = null;
      await controller.scanNow();
      expect(controller.runState, FolderSyncRunState.running);
    });

    test('a change that cannot be written is failing at once', () async {
      final controller = await turnedOn();
      platform.appendsRefused = true;

      await addOutcome(_outcomeA, 'Stuck');
      expect(controller.runState, FolderSyncRunState.failing);

      platform.appendsRefused = false;
      await controller.scanNow();
      expect(controller.runState, FolderSyncRunState.running);
    });

    test('a turn-on whose first write fails leaves it failing', () async {
      await addOutcome(_outcomeA, 'Before');
      final controller = await container.read(folderSyncControllerProvider.future);
      platform.appendsRefused = true;

      await expectLater(turnOn(controller), throwsA(anything));

      expect(await bindingActive(), isTrue);
      expect(controller.runState, FolderSyncRunState.failing);
    });

    test('a turn-off that could not save the binding as off leaves it failing', () async {
      final controller = await turnedOn();
      await syncDb.customStatement(
          'CREATE TRIGGER binding_kept BEFORE UPDATE OF is_active ON folder_sync_bindings '
          "WHEN NEW.is_active = 0 BEGIN SELECT RAISE(ABORT, 'interrupted'); END");

      await expectLater(controller.turnOff(), throwsA(anything));

      expect(controller.runState, FolderSyncRunState.failing);
    });

    test('turned off while it is starting, it ends as not running', () async {
      final controller = await turnedOn();

      final resuming = controller.resume();
      final turningOff = controller.turnOff();
      await resuming;
      await turningOff;

      expect(controller.runState, FolderSyncRunState.notRunning);
    });

    int rootListings() => platform.listed.where((directory) => directory.isEmpty).length;

    /// Returns once a pass has got as far as [reached].
    Future<void> waitFor(bool Function() reached) async {
      final waited = Stopwatch()..start();
      while (!reached()) {
        if (waited.elapsed > const Duration(seconds: 5)) fail('the pass did not get that far');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test('turning it off does not wait for a folder check the storage has stalled on', () async {
      final controller = await turnedOn();
      final hold = platform.listingHolds[''] = Completer<void>();
      addTearDown(() {
        if (!hold.isCompleted) hold.complete();
      });
      final listingsBefore = rootListings();
      final scanning = controller.scanNow();
      await waitFor(() => rootListings() > listingsBefore);

      await controller.turnOff().timeout(const Duration(seconds: 5));

      expect(await bindingActive(), isFalse);
      hold.complete();
      await scanning;
      expect(controller.runState, FolderSyncRunState.notRunning);
    });

    test('a pass under way when it is turned off does not go on to check the folder', () async {
      final controller = await turnedOn();
      // Something written, so that the pass reads the length of this device's file.
      await addOutcome(_outcomeA, 'One');
      final hold = platform.lengthHold = Completer<void>();
      final listingsBefore = rootListings();
      final scanning = controller.scanNow();
      await waitFor(() => platform.lengthsHeld > 0);

      final turningOff = controller.turnOff();
      await pumpEventQueue();
      platform.lengthHold = null;
      hold.complete();
      await turningOff;
      await scanning;

      expect(rootListings(), listingsBefore);
    });

    test('a listener added before a failing launch sees every step of it', () async {
      await turnedOn();
      await addOutcome(_outcomeA, 'One');
      // The next launch: a new controller, with nothing attached.
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);
      container.invalidate(folderSyncControllerProvider);
      final relaunched = await container.read(folderSyncControllerProvider.future);
      final states = record(relaunched);
      platform.unreachable = true;

      await expectLater(relaunched.resume(), throwsA(anything));
      await pumpEventQueue();

      expect(states, [
        FolderSyncRunState.notRunning,
        FolderSyncRunState.starting,
        FolderSyncRunState.failing,
      ]);
    });
  });

  group('the drawer indicator', () {
    /// Every status the indicator has shown, in order.
    late List<SyncStatus> shown;

    setUp(() => shown = <SyncStatus>[]);

    void watchIndicator() => container.listen<AsyncValue<SyncIndication>>(
          syncStatusProvider,
          (_, next) {
            final value = next.value;
            if (value != null) shown.add(value.status);
          },
          fireImmediately: true,
        );

    SyncStatus? current() => container.read(syncStatusProvider).value?.status;

    Future<void> shows(SyncStatus status) async {
      final waited = Stopwatch()..start();
      while (current() != status) {
        if (waited.elapsed > const Duration(seconds: 10)) {
          fail('the indicator never showed $status; it showed $shown');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    Future<FolderSyncController> turnedOn() async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      return controller;
    }

    /// The app is closed: the binding and the cursor stay, the plugin does not.
    Future<FolderSyncController> closeApp() async {
      final host = await container.read(syncHostProvider.future);
      await host.detach(opLogFolderPluginId);
      container.invalidate(folderSyncControllerProvider);
      return container.read(folderSyncControllerProvider.future);
    }

    test('a folder that went away shows as an error until it is chosen again', () async {
      final controller = await turnedOn();
      watchIndicator();
      await shows(SyncStatus.syncingThroughFolder);

      final original = directory.path;
      final moved = directory.renameSync('$original-moved');
      addTearDown(() async {
        final host = await container.read(syncHostProvider.future);
        await host.detach(opLogFolderPluginId);
        moved.deleteSync(recursive: true);
        Directory(original).createSync();
      });
      await controller.scanNow();
      await shows(SyncStatus.error);

      await controller.turnOn(
          location: moved.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      await shows(SyncStatus.syncingThroughFolder);
      expect(Directory(original).existsSync(), isFalse);
    });

    test('a failed resume shows as an error until a retry works, without a flicker', () async {
      await turnedOn();
      await addOutcome(_outcomeA, 'One');
      final controller = await closeApp();
      platform.unreachable = true;
      watchIndicator();
      // Attached to nothing: not a syncing status.
      await shows(SyncStatus.connecting);

      await container.read(folderSyncResumeProvider.future);
      await shows(SyncStatus.error);
      expect(shown, isNot(contains(SyncStatus.syncingThroughFolder)));
      expect(shown, isNot(contains(SyncStatus.syncing)));
      expect(shown, isNot(contains(SyncStatus.synced)));
      expect(shown, isNot(contains(SyncStatus.localOnly)));

      shown.clear();
      await controller.retryAttachIfNeeded();
      await pumpEventQueue();
      expect(current(), SyncStatus.error);
      expect(shown, everyElement(SyncStatus.error));

      platform.unreachable = false;
      await controller.retryAttachIfNeeded();
      await shows(SyncStatus.syncingThroughFolder);
    });

    test('a plugin that started over a folder it cannot read shows as an error', () async {
      await turnedOn();
      final controller = await closeApp();
      platform.unreachable = true;
      watchIndicator();

      await container.read(folderSyncResumeProvider.future);
      await shows(SyncStatus.error);

      platform.unreachable = false;
      controller.requestScan();
      await shows(SyncStatus.syncingThroughFolder);
    });

    test('folder sync turned off says local only', () async {
      final controller = await turnedOn();
      watchIndicator();
      await shows(SyncStatus.syncingThroughFolder);

      await controller.turnOff();

      await shows(SyncStatus.localOnly);
    });
  });

  group('one plugin at a time', () {
    test('a signed-in device cannot turn folder sync on', () async {
      sessionGateNotifier.value = SessionGate.signedInNotEnrolled;
      final controller = await container.read(folderSyncControllerProvider.future);
      await expectLater(
        controller.turnOn(location: directory.path, acknowledgedUnencrypted: true),
        throwsA(isA<FolderSyncRefusal>()),
      );
      expect(directory.listSync(), isEmpty);
    });

    test('a device running the vault cannot turn folder sync on', () async {
      vaultSetting.reference = 'vault-folder';
      final controller = await container.read(folderSyncControllerProvider.future);
      await expectLater(
        controller.turnOn(location: directory.path, acknowledgedUnencrypted: true),
        throwsA(isA<FolderSyncRefusal>()),
      );
    });

    test('the vault does not attach while a folder binding is active', () async {
      final controller = await container.read(folderSyncControllerProvider.future);
      await controller.turnOn(
          location: directory.path, deviceLabel: 'Phone', acknowledgedUnencrypted: true);
      vaultSetting.reference = 'vault-folder';
      container.invalidate(vaultFolderProvider);

      expect(await container.read(vaultPluginProvider.future), isNull);
      final host = await container.read(syncHostProvider.future);
      expect(await host.cursorOf('vault'), isNull);
    });
  });
}
