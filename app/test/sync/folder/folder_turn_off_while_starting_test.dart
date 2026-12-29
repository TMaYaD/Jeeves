/// Turning folder sync off before its plugin exists or while it is still
/// starting: nothing is written to the folder, nothing is read from it, and the
/// cut-short start reports no error.
///
/// Two real devices — both stores, real DAOs, real host — sharing one real
/// temporary directory. Device B's start is held at an eligibility answer, or at
/// a read in its first scan, and Turn Off lands there.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';

import '../host/host_harness.dart';
import 'folder_harness.dart';

const String _userId = 'folder-turn-off-user';
const String _outcomeA = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
const String _outcomeB = '4a3e2d5f-6b7c-4d9e-8f01-2b3c4d5e6f70';

Future<List<String>> _todoIds(HostDevice device) async {
  final rows = await device.domain.customSelect('SELECT id FROM todos ORDER BY id').get();
  return [for (final row in rows) row.data['id']! as String];
}

typedef _Gate = ({Completer<void> reached, Completer<void> release});

_Gate _gate() => (reached: Completer<void>(), release: Completer<void>());

/// A folder whose first read of a segment under [heldPrefix] waits until
/// [release], so a test can act while a scan is running.
class _HeldFolder implements SegmentFolder {
  _HeldFolder(this._inner, this.heldPrefix);

  final SegmentFolder _inner;
  final String heldPrefix;
  final Completer<void> reached = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<List<String>> listDirectories(String directory) => _inner.listDirectories(directory);

  @override
  Future<List<String>> listFiles(String directory) => _inner.listFiles(directory);

  @override
  Future<int?> length(String path) => _inner.length(path);

  @override
  Future<Uint8List> read(String path, {required int offset, required int maxBytes}) async {
    if (!reached.isCompleted && path.startsWith(heldPrefix) && path.endsWith('.log')) {
      reached.complete();
      await release.future;
    }
    return _inner.read(path, offset: offset, maxBytes: maxBytes);
  }

  @override
  Future<void> append(String path, Uint8List bytes) => _inner.append(path, bytes);

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) => _inner.createIfAbsent(path, bytes);
}

class _Rig {
  _Rig(this.directory, this.a, this.b, this.before);

  final Directory directory;
  final FolderDevice a;
  final FolderDevice b;

  /// B's files in the folder before B starts.
  final Map<String, Uint8List> before;

  void expectNothingWrittenOrRead() {
    final after = snapshotOps(directory, member: b.memberId);
    expect(after.keys.toSet(), before.keys.toSet(), reason: 'B wrote no new file');
    for (final path in before.keys) {
      expect(after[path], before[path], reason: '$path is unchanged');
    }
  }

  Future<void> expectAOutcomeNotTakenIn() async =>
      expect(await _todoIds(b.device), isNot(contains(_outcomeA)));
}

/// A has written its snapshot to the folder; B is paired and has its own outcome
/// but has not started.
Future<_Rig> _setUp() async {
  final directory = Directory.systemTemp.createTempSync('folder-turn-off-');
  addTearDown(() => directory.deleteSync(recursive: true));
  final a = await FolderDevice.open('a', directory);
  addTearDown(a.close);
  final b = await FolderDevice.open('b', directory);
  addTearDown(b.close);
  await a.bind();
  await b.bind();
  await a.pairWith(b);
  await b.pairWith(a);
  await a.attach();
  await a.device.domain.todoDao.insertOutcome(id: _outcomeA, title: 'From A', userId: _userId);
  await a.host.deliverAll();
  await b.device.domain.todoDao.insertOutcome(id: _outcomeB, title: 'From B', userId: _userId);
  return _Rig(directory, a, b, snapshotOps(directory, member: b.memberId));
}

void main() {
  group('the plugin on its own', () {
    test('turning off after start-up has read the binding writes nothing and reads nothing',
        () async {
      final rig = await _setUp();
      final b = rig.b;
      final gate = _gate();
      // Call 0 is start()'s first eligibility answer, asked before the binding is read.
      b.armEligibilityHook((call) async {
        if (call != 0) return;
        gate.reached.complete();
        await gate.release.future;
      });

      final attaching = b.attach();
      await gate.reached.future;
      await b.host.detach(opLogFolderPluginId, forgetCursor: true);
      gate.release.complete();
      await attaching;
      await b.setup.unbind(b.folderId);

      rig.expectNothingWrittenOrRead();
      await rig.expectAOutcomeNotTakenIn();
    });

    test('turning off before start-up reads the binding ends the start quietly', () async {
      final rig = await _setUp();
      final b = rig.b;
      final gate = _gate();
      b.armEligibilityHook((call) async {
        if (call != 0) return;
        gate.reached.complete();
        await gate.release.future;
      });

      final attaching = b.attach();
      await gate.reached.future;
      // The whole Turn Off, in the controller's order: detach, then unbind.
      await b.host.detach(opLogFolderPluginId, forgetCursor: true);
      await b.setup.unbind(b.folderId);
      gate.release.complete();
      await expectLater(attaching, completes);

      expect(await b.host.cursorOf(opLogFolderPluginId), isNull);
      rig.expectNothingWrittenOrRead();
      await rig.expectAOutcomeNotTakenIn();
    });

    test('turning on normally still writes the snapshot and reads the paired device',
        () async {
      final rig = await _setUp();
      final b = rig.b;

      await b.attach();
      addTearDown(() => b.host.detach(opLogFolderPluginId));

      expect(snapshotOps(rig.directory, member: b.memberId).keys.toSet(),
          isNot(rig.before.keys.toSet()));
      expect(await _todoIds(b.device), contains(_outcomeA));
    });
  });

  group('through the controller', () {
    test('turning off while the launch attach is starting writes nothing and reports no error',
        () async {
      final rig = await _setUp();
      final b = rig.b;
      final gate = _gate();
      var eligibilityCalls = 0;
      // Call 0 is resume()'s own check and answers at once. Call 1 is the plugin's
      // first check inside start(), before its first pass: hold that one.
      Future<bool> gatedEligible() async {
        if (eligibilityCalls++ == 1) {
          gate.reached.complete();
          await gate.release.future;
        }
        return true;
      }

      final controller = FolderSyncController(
        host: b.host,
        database: b.device.sync,
        keyStore: b.keyStore,
        openFolder: (_) => b.files,
        isEligible: gatedEligible,
        nowMs: () => b.device.wall.nowMs,
      );

      final resuming = controller.resume();
      await gate.reached.future;
      final turningOff = controller.turnOff();
      gate.release.complete();
      await expectLater(resuming, completes);
      await turningOff;

      expect(await controller.activeBinding(), isNull);
      expect(await b.host.cursorOf(opLogFolderPluginId), isNull);
      rig.expectNothingWrittenOrRead();
      await rig.expectAOutcomeNotTakenIn();
    });

    test(
        'turning off while the launch resume is still checking eligibility starts no plugin, '
        'and a later Turn On works', () async {
      final rig = await _setUp();
      final b = rig.b;
      final gate = _gate();
      var eligibilityCalls = 0;
      // Call 0 is resume()'s own check, asked before any plugin exists: hold it.
      Future<bool> gatedEligible() async {
        if (eligibilityCalls++ == 0) {
          gate.reached.complete();
          await gate.release.future;
        }
        return true;
      }

      final controller = FolderSyncController(
        host: b.host,
        database: b.device.sync,
        keyStore: b.keyStore,
        openFolder: (_) => b.files,
        isEligible: gatedEligible,
        nowMs: () => b.device.wall.nowMs,
      );

      final resuming = controller.resume();
      await gate.reached.future;
      final turningOff = controller.turnOff();
      gate.release.complete();
      await expectLater(resuming, completes);
      await turningOff;

      expect(await controller.activeBinding(), isNull);
      expect(await b.host.cursorOf(opLogFolderPluginId), isNull);
      expect(controller.runState, FolderSyncRunState.notRunning);
      rig.expectNothingWrittenOrRead();
      await rig.expectAOutcomeNotTakenIn();

      addTearDown(() => b.host.detach(opLogFolderPluginId));
      await controller.turnOn(
        location: 'test',
        deviceLabel: 'b',
        acknowledgedUnencrypted: true,
      );

      expect(controller.runState, FolderSyncRunState.running);
      expect(snapshotOps(rig.directory, member: b.memberId).keys.toSet(),
          isNot(rig.before.keys.toSet()));
      expect(await _todoIds(b.device), contains(_outcomeA));
    });

    test(
        'turning off while a retry is still checking eligibility starts no plugin '
        'and reports no error', () async {
      final rig = await _setUp();
      final b = rig.b;
      final gate = _gate();
      var eligibilityCalls = 0;
      // Call 0 belongs to the resume that fails; call 1 is the retry's: hold it.
      Future<bool> gatedEligible() async {
        if (eligibilityCalls++ == 1) {
          gate.reached.complete();
          await gate.release.future;
        }
        return true;
      }

      var folderUsable = false;
      final controller = FolderSyncController(
        host: b.host,
        database: b.device.sync,
        keyStore: b.keyStore,
        openFolder: (_) =>
            folderUsable ? b.files : throw const FileSystemException('not mounted'),
        isEligible: gatedEligible,
        nowMs: () => b.device.wall.nowMs,
      );
      // The failed attach is what makes a retry owed.
      await expectLater(controller.resume(), throwsA(isA<FileSystemException>()));
      folderUsable = true;

      // The retry swallows errors, so its log is the only sign of one.
      final log = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) => log.add(message ?? '');
      addTearDown(() => debugPrint = originalDebugPrint);

      final retrying = controller.retryAttachIfNeeded();
      await gate.reached.future;
      final turningOff = controller.turnOff();
      gate.release.complete();
      await retrying;
      await turningOff;

      expect(log, isNot(contains(contains('attaching again failed'))));
      expect(await controller.activeBinding(), isNull);
      expect(await b.host.cursorOf(opLogFolderPluginId), isNull);
      expect(controller.runState, FolderSyncRunState.notRunning);
      rig.expectNothingWrittenOrRead();
      await rig.expectAOutcomeNotTakenIn();
    });

    test('turning off during the first scan leaves no scan timer', () async {
      final rig = await _setUp();
      final b = rig.b;
      // B reads A's segment only inside a scan, so the held read is the first one.
      final held = _HeldFolder(b.files, '$opsDirectoryName/${rig.a.memberId}/');
      final controller = FolderSyncController(
        host: b.host,
        database: b.device.sync,
        keyStore: b.keyStore,
        openFolder: (_) => held,
        isEligible: () async => true,
        nowMs: () => b.device.wall.nowMs,
      );
      final timers = <Timer>[];
      addTearDown(() {
        for (final timer in timers) {
          timer.cancel();
        }
      });

      final turningOn = recordingScanTimers(
        timers,
        () => controller.turnOn(
          location: 'test',
          deviceLabel: 'b',
          acknowledgedUnencrypted: true,
        ),
      );
      await held.reached.future;
      final turningOff = controller.turnOff();
      held.release.complete();
      await turningOn;
      await turningOff;

      expect(timers, isEmpty, reason: 'no scan timer was ever armed');
      expect(await controller.activeBinding(), isNull);
    });
  });
}
