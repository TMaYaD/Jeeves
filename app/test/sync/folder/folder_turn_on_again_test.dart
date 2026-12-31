/// Text still waiting to be written when it is deleted or replaced never reaches
/// the folder, and a paired device sees an unbroken chain: both when the same
/// folder is turned on again after a deletion made while folder sync was off, and
/// when the folder is unreachable while folder sync stays on.
///
/// Two real devices — both stores, real DAOs, real host — sharing one real
/// temporary directory. Device A runs through the real controller, over a folder
/// that can be made to refuse an append or to tear one.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';
import 'package:jeeves/sync/sync_database.dart';

import '../harness/reduced_state.dart';
import '../host/host_harness.dart';
import 'folder_harness.dart';

const String _userId = 'folder-turn-on-again-user';
const String _onFileA = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
const String _onFileB = '4a3e2d5f-6b7c-4d9e-8f01-2b3c4d5e6f70';
const String _secret = '5b4f3e60-7c8d-4eaf-9012-3c4d5e6f7081';
const String _secondSecret = '6c504f71-8d9e-4fb0-a123-4d5e6f708192';
const String _kept = '7d615082-9eaf-40c1-b234-5e6f708192a3';

/// The real folder, except that an append can be refused or torn part way.
class _SegmentFolderWithFaults implements SegmentFolder {
  _SegmentFolderWithFaults(this._inner);

  final SegmentFolder _inner;

  /// While true, every append fails and writes nothing.
  bool refusing = false;

  /// When set, the next append writes only this many bytes and fails, and every
  /// one after it is refused.
  int? tearAfterBytes;

  /// What the torn append left in the file.
  Uint8List? torn;

  @override
  Future<void> append(String path, Uint8List bytes) async {
    final tear = tearAfterBytes;
    if (tear != null) {
      tearAfterBytes = null;
      refusing = true;
      torn = Uint8List.fromList(bytes.sublist(0, tear));
      await _inner.append(path, torn!);
      throw const FileSystemException('the append was interrupted');
    }
    if (refusing) throw const FileSystemException('the folder is read-only');
    return _inner.append(path, bytes);
  }

  @override
  Future<List<String>> listDirectories(String directory) => _inner.listDirectories(directory);

  @override
  Future<List<String>> listFiles(String directory) => _inner.listFiles(directory);

  @override
  Future<int?> length(String path) => _inner.length(path);

  @override
  Future<Uint8List> read(String path, {required int offset, required int maxBytes}) =>
      _inner.read(path, offset: offset, maxBytes: maxBytes);

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) => _inner.createIfAbsent(path, bytes);
}

/// Device A with folder sync on through the controller, and device B paired with
/// it.
class _Scene {
  _Scene._(this.directory, this.a, this.b, this.folder, this.controller);

  final Directory directory;
  final FolderDevice a;
  final FolderDevice b;
  final _SegmentFolderWithFaults folder;
  final FolderSyncController controller;

  static Future<_Scene> open() async {
    final directory = Directory.systemTemp.createTempSync('folder-turn-on-again-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final a = await FolderDevice.open('a', directory);
    addTearDown(a.close);
    final b = await FolderDevice.open('b', directory);
    addTearDown(b.close);
    final folder = _SegmentFolderWithFaults(a.files);
    final controller = FolderSyncController(
      host: a.host,
      database: a.device.sync,
      keyStore: a.keyStore,
      openFolder: (_) => folder,
      isEligible: () async => true,
      nowMs: () => a.device.wall.nowMs,
    );
    final scene = _Scene._(directory, a, b, folder, controller);
    await scene.turnOn();
    addTearDown(controller.turnOff);
    await b.bind();
    await b.pairWith(a);
    await b.attach();
    return scene;
  }

  Future<void> turnOn() => controller.turnOn(location: 'test', acknowledgedUnencrypted: true);

  Future<List<FolderPendingAppendRow>> waiting() =>
      a.device.sync.select(a.device.sync.folderPendingAppends).get();

  Future<void> addOutcome(String id, String title, {String? notes}) async {
    await a.device.domain.todoDao
        .insertOutcome(id: id, title: title, notes: notes, userId: _userId);
    await a.host.deliverAll();
  }

  Future<void> deleteOutcome(String id) async {
    a.device.wall.advance();
    await a.device.domain.todoDao.deleteOutcome(id);
  }

  File get segment => File(
      '${directory.path}/$opsDirectoryName/${a.memberId}/${segmentFileName(firstSegmentNumber)}');

  /// Everything under `ops/`, as text that can be searched.
  String written() => snapshotOps(directory).values.map(latin1.decode).join();

  /// Every record of A's takes the next place in its chain.
  void expectNoGapInChain() {
    final sequences = [
      for (final envelope in envelopesOf(directory, a.memberId)) headerOf(envelope).authorSeq,
    ];
    expect(sequences, [for (var i = 1; i <= sequences.length; i++) i]);
  }

  /// B reads the folder, holds [titles] and no other Outcome, has converged with
  /// A, and neither device has an alarm standing.
  Future<void> expectConverged(Map<String, String> titles) async {
    await propagate(a, b);
    final rows = await b.device.domain.customSelect('SELECT id, title FROM todos').get();
    expect({for (final row in rows) row.data['id']: row.data['title']}, titles);
    expect(await _mergedState(b.device), await _mergedState(a.device));
    expect(await _openAlarms(a), isEmpty);
    expect(await _openAlarms(b), isEmpty);
  }
}

/// [device]'s merge state: every deletion, and every field of what is not
/// deleted. A deleted item's older values are left out, because the device that
/// deleted it keeps them hidden and the upload never sends them.
Future<Map<String, Object?>> _mergedState(HostDevice device) async {
  final state =
      jsonDecode(await canonicalReducedState(device.sync)) as Map<String, Object?>;
  final collections = state['collections']! as Map<String, Object?>;
  final tombstones = state['tombstones']! as Map<String, Object?>;
  for (final MapEntry(key: collection, value: deleted) in tombstones.entries) {
    final entities = collections[collection] as Map<String, Object?>?;
    entities?.removeWhere((id, _) => (deleted! as Map<String, Object?>).containsKey(id));
    if (entities != null && entities.isEmpty) collections.remove(collection);
  }
  return state;
}

Future<List<IntegrityAlarmRow>> _openAlarms(FolderDevice device) async => [
      for (final row in await device.device.sync.select(device.device.sync.integrityAlarms).get())
        if (row.resolvedAt == null) row,
    ];

void main() {
  test('text deleted while folder sync was off is not written when it is turned on again',
      () async {
    final scene = await _Scene.open();
    await scene.addOutcome(_onFileA, 'On file');
    await propagate(scene.a, scene.b);

    scene.folder.refusing = true;
    await scene.addOutcome(_secret, 'Pawn the heirloom', notes: 'combination 4471');
    await scene.addOutcome(_kept, 'Water the plants');
    await scene.controller.turnOff();
    await scene.deleteOutcome(_secret);
    scene.folder.refusing = false;
    await scene.turnOn();

    final written = scene.written();
    expect(written, isNot(contains('Pawn the heirloom')));
    expect(written, isNot(contains('combination 4471')));
    expect(written, contains(_secret), reason: 'the deletion itself is uploaded');
    scene.expectNoGapInChain();
    await scene.expectConverged({_onFileA: 'On file', _kept: 'Water the plants'});
    expect(await canonicalReducedState(scene.b.device.sync),
        isNot(contains('Pawn the heirloom')));
  });

  test('a record partly in the file is finished, and the other deleted text is not written',
      () async {
    final scene = await _Scene.open();
    await scene.addOutcome(_onFileA, 'On file');
    await propagate(scene.a, scene.b);

    scene.folder.tearAfterBytes = 10;
    await scene.addOutcome(_secret, 'Pawn the heirloom', notes: 'combination 4471');
    final torn = scene.segment.readAsBytesSync();
    await scene.addOutcome(_secondSecret, 'Sell the violin', notes: 'ask for 900');
    await scene.addOutcome(_kept, 'Water the plants');
    await scene.controller.turnOff();
    await scene.deleteOutcome(_secret);
    await scene.deleteOutcome(_secondSecret);
    scene.folder.refusing = false;
    await scene.turnOn();

    expect(scene.folder.torn, hasLength(10));
    expect(scene.segment.readAsBytesSync().sublist(0, torn.length), torn);
    final written = scene.written();
    expect(written, contains('Pawn the heirloom'), reason: 'its record was already begun');
    expect(written, isNot(contains('Sell the violin')));
    expect(written, isNot(contains('ask for 900')));
    scene.expectNoGapInChain();
    await scene.expectConverged({_onFileA: 'On file', _kept: 'Water the plants'});
    expect(await canonicalReducedState(scene.b.device.sync),
        isNot(contains('Sell the violin')));
  });

  test('a file rolled back while off is left alone until it is whole again', () async {
    final scene = await _Scene.open();
    await scene.addOutcome(_onFileA, 'On file');
    await scene.addOutcome(_onFileB, 'Also on file');
    await propagate(scene.a, scene.b);

    scene.folder.refusing = true;
    await scene.addOutcome(_secret, 'Pawn the heirloom', notes: 'combination 4471');
    await scene.addOutcome(_kept, 'Water the plants');
    await scene.controller.turnOff();
    await scene.deleteOutcome(_secret);
    scene.folder.refusing = false;

    final whole = scene.segment.readAsBytesSync();
    final records = readRecords(whole);
    expect(records.length, greaterThan(1));
    final rolledBack = Uint8List.sublistView(whole, 0, records.first.endOffset);
    scene.segment.writeAsBytesSync(rolledBack);
    await scene.turnOn();

    expect(scene.segment.readAsBytesSync(), rolledBack);

    scene.segment.writeAsBytesSync(whole);
    await scene.controller.scanNow();

    final written = scene.written();
    expect(written, isNot(contains('Pawn the heirloom')));
    expect(written, isNot(contains('combination 4471')));
    scene.expectNoGapInChain();
    await scene.expectConverged(
        {_onFileA: 'On file', _onFileB: 'Also on file', _kept: 'Water the plants'});
    expect(await canonicalReducedState(scene.b.device.sync),
        isNot(contains('Pawn the heirloom')));
  });

  group('deleted while the folder is unreachable and folder sync stays on', () {
    Future<_Scene> unreachable() async {
      final scene = await _Scene.open();
      await scene.addOutcome(_onFileA, 'On file');
      await propagate(scene.a, scene.b);
      scene.folder.refusing = true;
      return scene;
    }

    Future<void> expectSecretGone(_Scene scene) async {
      final written = scene.written();
      expect(written, isNot(contains('Pawn the heirloom')));
      expect(written, isNot(contains('combination 4471')));
      expect(written, contains(_secret), reason: 'the deletion itself is written');
      scene.expectNoGapInChain();
      await scene.expectConverged({_onFileA: 'On file', _kept: 'Water the plants'});
      expect(await canonicalReducedState(scene.b.device.sync),
          isNot(contains('Pawn the heirloom')));
    }

    test('its text is not written when the folder returns', () async {
      final scene = await unreachable();
      await scene.addOutcome(_secret, 'Pawn the heirloom', notes: 'combination 4471');
      await scene.addOutcome(_kept, 'Water the plants');
      await scene.deleteOutcome(_secret);
      await scene.a.host.deliverAll();
      scene.folder.refusing = false;
      await scene.controller.scanNow();

      await expectSecretGone(scene);
    });

    test('nor when the app restarted while the folder was away', () async {
      final scene = await unreachable();
      await scene.addOutcome(_secret, 'Pawn the heirloom', notes: 'combination 4471');
      await scene.addOutcome(_kept, 'Water the plants');
      await expectLater(scene.controller.resume(), throwsA(isA<FileSystemException>()));
      // No plugin is attached: the deletion reaches the queue only after the
      // records already waiting are written.
      await scene.deleteOutcome(_secret);
      scene.folder.refusing = false;
      await scene.controller.resume();
      await scene.a.host.deliverAll();

      await expectSecretGone(scene);
    });

    test('nor when an ordinary delivery writes what is waiting', () async {
      final scene = await unreachable();
      await scene.addOutcome(_secret, 'Pawn the heirloom', notes: 'combination 4471');
      await scene.addOutcome(_kept, 'Water the plants');
      scene.folder.refusing = false;
      await scene.deleteOutcome(_secret);
      // The delivery asks the host what it holds while the plugin's lock is held:
      // it must still complete.
      await scene.a.host.deliverAll().timeout(const Duration(seconds: 10));

      expect(await scene.waiting(), isEmpty);
      await expectSecretGone(scene);
    });

    test('a record already begun is finished, and the other deleted text is not written',
        () async {
      final scene = await unreachable();
      scene.folder.refusing = false;
      scene.folder.tearAfterBytes = 10;
      await scene.addOutcome(_secret, 'Pawn the heirloom', notes: 'combination 4471');
      final torn = scene.segment.readAsBytesSync();
      await scene.addOutcome(_secondSecret, 'Sell the violin', notes: 'ask for 900');
      await scene.addOutcome(_kept, 'Water the plants');
      await scene.deleteOutcome(_secret);
      await scene.deleteOutcome(_secondSecret);
      await scene.a.host.deliverAll();
      scene.folder.refusing = false;
      await scene.controller.scanNow();

      expect(scene.folder.torn, hasLength(10));
      expect(scene.segment.readAsBytesSync().sublist(0, torn.length), torn);
      final written = scene.written();
      expect(written, contains('Pawn the heirloom'), reason: 'its record was already begun');
      expect(written, isNot(contains('Sell the violin')));
      expect(written, isNot(contains('ask for 900')));
      scene.expectNoGapInChain();
      await scene.expectConverged({_onFileA: 'On file', _kept: 'Water the plants'});
      expect(await canonicalReducedState(scene.b.device.sync),
          isNot(contains('Sell the violin')));
    });

    test('text edited out is not written either', () async {
      final scene = await unreachable();
      await scene.addOutcome(_secret, 'Call the bank', notes: 'combination 4471');
      scene.a.device.wall.advance();
      await scene.a.device.domain.todoDao.updateFields(_secret, notes: 'ask at the desk');
      await scene.a.host.deliverAll();
      scene.folder.refusing = false;
      await scene.controller.scanNow();

      expect(scene.written(), isNot(contains('combination 4471')));
      scene.expectNoGapInChain();
      await scene.expectConverged({_onFileA: 'On file', _secret: 'Call the bank'});
      final notes = await scene.b.device.domain
          .customSelect("SELECT notes FROM todos WHERE id = '$_secret'")
          .getSingle();
      expect(notes.data['notes'], 'ask at the desk');
    });
  });
}
