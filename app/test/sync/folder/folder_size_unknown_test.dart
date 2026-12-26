/// A storage provider that cannot say how long a file is: folder sync stops with
/// one standing condition about the folder, writes nothing twice, and raises no
/// rollback alarm. Real devices over a real directory; the only stand-in is a
/// folder whose `length` fails the way such a provider's does.
@TestOn('!browser')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/folder_setup.dart';
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';
import 'package:jeeves/sync/folder/segment_format.dart';
import 'package:jeeves/sync/folder/size_watched_folder.dart';
import 'package:jeeves/sync/sync_database.dart';

import 'folder_harness.dart';

const String _userId = 'folder-size-user';
const String _outcomeA = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
const String _outcomeB = '4a3e2d5f-6b7c-4d9e-8f01-2b3c4d5e6f70';
const String _outcomeC = '5b4f3e60-7c8d-4eaf-9012-3c4d5e6f7081';

/// A folder whose files have no reported size: `length` is null for a missing
/// file and [FolderSizeUnknown] for one that exists. [hidesSizeOf] limits that
/// to some files.
class _SizelessFolder implements SegmentFolder {
  _SizelessFolder(this._inner, {bool Function(String path)? hidesSizeOf})
      : hidesSizeOf = hidesSizeOf ?? ((_) => true);

  final SegmentFolder _inner;
  bool Function(String path) hidesSizeOf;

  @override
  Future<int?> length(String path) async {
    final size = await _inner.length(path);
    if (size == null || !hidesSizeOf(path)) return size;
    throw FolderSizeUnknown(path);
  }

  @override
  Future<List<String>> listDirectories(String directory) => _inner.listDirectories(directory);

  @override
  Future<List<String>> listFiles(String directory) => _inner.listFiles(directory);

  @override
  Future<Uint8List> read(String path, {required int offset, required int maxBytes}) =>
      _inner.read(path, offset: offset, maxBytes: maxBytes);

  @override
  Future<void> append(String path, Uint8List bytes) => _inner.append(path, bytes);

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) =>
      _inner.createIfAbsent(path, bytes);
}

Future<List<IntegrityAlarmRow>> _alarms(FolderDevice device) =>
    device.device.sync.select(device.device.sync.integrityAlarms).get();

Future<int> _pendingCount(FolderDevice device) async =>
    (await device.device.sync.select(device.device.sync.folderPendingAppends).get()).length;

Future<void> _attachSizeless(FolderDevice device, {_SizelessFolder? folder}) async {
  device.plugin = OpLogFolderPlugin(
    database: device.device.sync,
    folder: folder ?? _SizelessFolder(device.files),
    keyStore: device.keyStore,
    folderId: device.folderId,
    isEligible: () async => true,
    nowMs: () => device.device.wall.nowMs,
  );
  await device.host.attach(device.plugin!);
}

Future<({Directory directory, FolderDevice a, FolderDevice b})> _boundPair() async {
  final directory = Directory.systemTemp.createTempSync('folder-size-');
  addTearDown(() => directory.deleteSync(recursive: true));
  final a = await FolderDevice.open('a', directory);
  final b = await FolderDevice.open('b', directory);
  addTearDown(a.close);
  addTearDown(b.close);
  await a.bind();
  await b.bind();
  await a.pairWith(b);
  await b.pairWith(a);
  return (directory: directory, a: a, b: b);
}

void main() {
  test('the writer stops without a rollback alarm or a second copy, and it resolves', () async {
    final (:directory, :a, :b) = await _boundPair();
    await a.device.domain.todoDao.insertOutcome(id: _outcomeA, title: 'One', userId: _userId);
    await a.device.domain.todoDao.insertOutcome(id: _outcomeB, title: 'Two', userId: _userId);

    await _attachSizeless(a);
    await a.host.deliverAll();

    final alarms = await _alarms(a);
    expect(alarms.map((row) => row.kind), ['folder_size_unknown']);
    expect(alarms.single.resolvedAt, isNull);
    expect(alarms.single.detail, contains('test'));
    final records = snapshotOps(directory, member: a.memberId).values
        .expand(readRecords)
        .toList();
    expect(records, hasLength(1), reason: 'the second record waits, the first is not repeated');
    expect(await _pendingCount(a), greaterThan(0));

    await a.host.detach(opLogFolderPluginId);
    await a.attach();
    await a.host.deliverAll();

    expect((await _alarms(a)).single.resolvedAt, isNotNull);
    expect(await _pendingCount(a), 0);
    await b.attach();
    await propagate(a, b);
    final titles = await b.device.domain
        .customSelect('SELECT title FROM todos ORDER BY title')
        .get();
    expect([for (final row in titles) row.data['title']], ['One', 'Two']);
  });

  test('the reader leaves its cursor and raises no rollback alarm', () async {
    final (:directory, :a, :b) = await _boundPair();
    await a.attach();
    await b.attach();
    await a.device.domain.todoDao.insertOutcome(id: _outcomeA, title: 'One', userId: _userId);
    await propagate(a, b);

    await b.host.detach(opLogFolderPluginId);
    await _attachSizeless(b);
    await a.device.domain.todoDao.insertOutcome(id: _outcomeC, title: 'Three', userId: _userId);
    await a.host.deliverAll();
    await b.plugin!.scan();

    final kinds = (await _alarms(b)).map((row) => row.kind).toSet();
    expect(kinds, contains('folder_size_unknown'));
    expect(kinds, isNot(contains('segment_rolled_back')));

    await b.host.detach(opLogFolderPluginId);
    await b.attach();
    await b.plugin!.scan();
    await b.host.deliverAll();
    final titles = await b.device.domain
        .customSelect('SELECT title FROM todos ORDER BY title')
        .get();
    expect([for (final row in titles) row.data['title']], ['One', 'Three']);
  });

  test('a size read from another device does not clear it', () async {
    final (directory: _, :a, :b) = await _boundPair();
    await b.attach();
    await b.device.domain.todoDao.insertOutcome(id: _outcomeC, title: 'Three', userId: _userId);
    await b.host.deliverAll();

    // Only this device's own segments have no size; the peer's files do.
    final folder = _SizelessFolder(
      a.files,
      hidesSizeOf: (path) => path.startsWith('ops/${a.memberId}/') && path.endsWith('.log'),
    );
    await a.device.domain.todoDao.insertOutcome(id: _outcomeA, title: 'One', userId: _userId);
    await a.device.domain.todoDao.insertOutcome(id: _outcomeB, title: 'Two', userId: _userId);
    await _attachSizeless(a, folder: folder);
    await a.host.deliverAll();
    await a.plugin!.scan();

    expect((await _alarms(a)).single.resolvedAt, isNull);
    expect(await _pendingCount(a), greaterThan(0));

    folder.hidesSizeOf = (_) => false;
    await a.plugin!.scan();

    expect((await _alarms(a)).single.resolvedAt, isNotNull);
    expect(await _pendingCount(a), 0);
  });

  test('a resolve that fails is tried again at the next size read', () async {
    final (directory: _, :a, b: _) = await _boundPair();
    final folder = _SizelessFolder(a.files);
    await a.device.domain.todoDao.insertOutcome(id: _outcomeA, title: 'One', userId: _userId);
    await a.device.domain.todoDao.insertOutcome(id: _outcomeB, title: 'Two', userId: _userId);
    await _attachSizeless(a, folder: folder);
    await a.host.deliverAll();
    expect((await _alarms(a)).single.resolvedAt, isNull);

    folder.hidesSizeOf = (_) => false;
    await a.device.sync.customStatement(
        'CREATE TRIGGER block_resolve BEFORE UPDATE OF resolved_at ON integrity_alarms '
        "BEGIN SELECT RAISE(ABORT, 'resolve blocked'); END");
    await expectLater(a.plugin!.scan(), throwsA(anything));
    await a.device.sync.customStatement('DROP TRIGGER block_resolve');
    await a.plugin!.scan();

    expect((await _alarms(a)).single.resolvedAt, isNotNull);
  });

  test('a file that has gone no longer holds the condition up', () async {
    final directory = Directory.systemTemp.createTempSync('folder-size-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final files = DirectorySegmentFolder(directory);
    await files.createIfAbsent('sizeless', Uint8List.fromList([1]));
    await files.createIfAbsent('sized', Uint8List.fromList([1]));
    var known = 0;
    final folder = SizeWatchedFolder(
      _SizelessFolder(files, hidesSizeOf: (path) => path == 'sizeless'),
      onSizeUnknown: (_) async {},
      onSizeKnown: () async => known += 1,
    );

    await expectLater(folder.length('sizeless'), throwsA(isA<FolderSizeUnknown>()));
    await folder.length('sized');
    // A file that was never there says nothing about the one without a size.
    expect(await folder.length('absent'), isNull);
    expect(known, 0);

    File('${directory.path}/sizeless').deleteSync();
    expect(await folder.length('sizeless'), isNull);
    expect(known, 1);
  });

  test('a resolve that fails after the file has gone is tried again', () async {
    final directory = Directory.systemTemp.createTempSync('folder-size-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final files = DirectorySegmentFolder(directory);
    await files.createIfAbsent('sizeless', Uint8List.fromList([1]));
    var attempts = 0;
    final folder = SizeWatchedFolder(
      _SizelessFolder(files),
      onSizeUnknown: (_) async {},
      onSizeKnown: () async {
        attempts += 1;
        if (attempts == 1) throw StateError('resolve blocked');
      },
    );
    await expectLater(folder.length('sizeless'), throwsA(isA<FolderSizeUnknown>()));

    File('${directory.path}/sizeless').deleteSync();
    await expectLater(folder.length('sizeless'), throwsStateError);
    await folder.recheckSizelessPaths(() async => true);

    expect(attempts, 2);
  });

  test('a file the reader no longer reaches stops holding the condition up', () async {
    final (:directory, :a, :b) = await _boundPair();
    await a.attach();
    await b.attach();
    await a.device.domain.todoDao.insertOutcome(id: _outcomeA, title: 'One', userId: _userId);
    await propagate(a, b);

    // The peer's next segment arrives without a size.
    final next = 'ops/${a.memberId}/${segmentFileName(2)}';
    await a.files.createIfAbsent(next, Uint8List.fromList([0]));
    final folder = _SizelessFolder(b.files, hidesSizeOf: (path) => path == next);
    await b.host.detach(opLogFolderPluginId);
    await _attachSizeless(b, folder: folder);
    expect((await _alarms(b)).single.resolvedAt, isNull);

    // The segment before it is then rolled back, so the reader stops short of it.
    File('${directory.path}/ops/${a.memberId}/${segmentFileName(1)}').writeAsBytesSync([]);
    folder.hidesSizeOf = (_) => false;
    await b.plugin!.scan();

    final alarms = {for (final row in await _alarms(b)) row.kind: row};
    expect(alarms['segment_rolled_back']!.resolvedAt, isNull);
    expect(alarms['folder_size_unknown']!.resolvedAt, isNotNull);
  });

  test('after a restart, a sizeless file that has gone no longer holds the condition up',
      () async {
    final (:directory, :a, :b) = await _boundPair();
    await a.attach();
    await a.device.domain.todoDao.insertOutcome(id: _outcomeA, title: 'One', userId: _userId);
    await a.host.deliverAll();

    // B has read nothing of A's yet, and writes nothing of its own.
    await _attachSizeless(b);
    expect((await _alarms(b)).single.resolvedAt, isNull);

    await b.host.detach(opLogFolderPluginId);
    File('${directory.path}/ops/${a.memberId}/${segmentFileName(1)}').deleteSync();
    await b.attach();

    expect((await _alarms(b)).single.resolvedAt, isNotNull);
  });

  test('after a restart, a peer that cannot be read keeps the condition up', () async {
    final (:directory, :a, :b) = await _boundPair();
    await a.attach();
    await b.attach();
    await a.device.domain.todoDao.insertOutcome(id: _outcomeA, title: 'One', userId: _userId);
    await propagate(a, b);

    final next = 'ops/${a.memberId}/${segmentFileName(2)}';
    await a.files.createIfAbsent(next, Uint8List.fromList([0]));
    final folder = _SizelessFolder(b.files, hidesSizeOf: (path) => path == next);
    await b.host.detach(opLogFolderPluginId);
    await _attachSizeless(b, folder: folder);

    // The reader stops short of the sizeless file, so its size is still unknown.
    await b.host.detach(opLogFolderPluginId);
    File('${directory.path}/ops/${a.memberId}/${segmentFileName(1)}').writeAsBytesSync([]);
    await _attachSizeless(b, folder: folder);

    final alarms = {for (final row in await _alarms(b)) row.kind: row};
    expect(alarms['folder_size_unknown']!.resolvedAt, isNull);
  });

  test("one peer's member file without a size leaves the other peers to pair", () async {
    final directory = Directory.systemTemp.createTempSync('folder-size-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final a = await FolderDevice.open('a', directory);
    final b = await FolderDevice.open('b', directory);
    final c = await FolderDevice.open('c', directory);
    for (final device in [a, b, c]) {
      addTearDown(device.close);
      await device.bind();
    }
    final setup = FolderSyncSetup(
      database: a.device.sync,
      folder: _SizelessFolder(
        a.files,
        hidesSizeOf: (path) => path == 'ops/${b.memberId}/member.json',
      ),
      keyStore: a.keyStore,
      isEligible: () async => true,
      nowMs: () => a.device.wall.nowMs,
    );

    final found = {
      for (final candidate in await setup.candidates(a.folderId)) candidate.memberId: candidate,
    };

    expect(found[b.memberId]!.problem, contains('size'));
    expect(found[b.memberId]!.signPublicKey, isNull);
    expect(found[c.memberId]!.problem, isNull);
    expect(found[c.memberId]!.signPublicKey, isNotNull);
  });
}
