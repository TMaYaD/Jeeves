/// The vault over the Android folder: a page left only as a backup.
///
/// Real stores, the real [AndroidVaultFolder], and a `jeeves/folder` handler
/// over a real temporary directory in place of the Kotlin, whose own tests are
/// `FolderDocumentsTest`. A desktop folder never makes a backup, so the pages
/// are made with one and then set aside as the Android write would.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/vault/android_vault_folder.dart';
import 'package:jeeves/sync/vault/vault_folder.dart';
import 'package:jeeves/sync/vault/vault_folder_io.dart';
import 'package:jeeves/sync/vault/vault_health.dart';
import 'package:jeeves/sync/vault/vault_plugin.dart';

import '../host/host_harness.dart';

const String _userId = 'vault-user';
const String _outcomeId = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
const String _otherOutcomeId = '8a1b2c3d-4e5f-6a7b-8c9d-0e1f2a3b4c5d';

const String _page = 'Outcomes/call-sam.md';
const String _backup = '$_page.jeeves-bak';

const MethodChannel _channel = MethodChannel('jeeves/folder');

/// The other half of the `jeeves/folder` channel, over [root].
class _ChannelFolder {
  _ChannelFolder(this.root);

  final Directory root;

  /// Whether every restore fails, as a provider that refuses the rename would.
  bool failRestore = false;

  final List<MethodCall> calls = [];

  /// The paths [method] was called with.
  List<String> pathsOf(String method) => [
        for (final call in calls)
          if (call.method == method) call.arguments['path'] as String,
      ];

  File file(String path) => File('${root.path}/$path');

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final path = call.arguments['path'] as String;
    switch (call.method) {
      case 'listFiles':
        return _names<File>(path);
      case 'listDirectories':
        return _names<Directory>(path);
      case 'readAll':
        return file(path).existsSync() ? file(path).readAsBytesSync() : null;
      case 'writeAtomically':
        // As the Kotlin does: a lone backup is put back, and then replaced.
        _restore(path);
        final backup = file('$path.jeeves-bak');
        if (backup.existsSync()) backup.deleteSync();
        file(path)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(call.arguments['bytes'] as Uint8List);
        return null;
      case 'remove':
        if (file(path).existsSync()) file(path).deleteSync();
        return null;
      case 'restoreBackup':
        if (failRestore) throw PlatformException(code: 'io_error');
        return _restore(path);
    }
    throw MissingPluginException(call.method);
  }

  List<String> _names<T extends FileSystemEntity>(String path) {
    final directory = Directory('${root.path}/$path');
    if (!directory.existsSync()) return [];
    return [
      for (final entry in directory.listSync())
        if (entry is T) entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    ];
  }

  bool _restore(String path) {
    final backup = file('$path.jeeves-bak');
    if (file(path).existsSync() || !backup.existsSync()) return false;
    backup.renameSync(file(path).path);
    return true;
  }
}

Future<List<String>> _titles(HostDevice device) async {
  final rows = await device.domain
      .customSelect('SELECT title FROM todos ORDER BY title')
      .get();
  return [for (final row in rows) row.read<String>('title')];
}

Future<String?> _title(HostDevice device, String id) async {
  final rows = await device.domain.customSelect(
    'SELECT title FROM todos WHERE id = ?',
    variables: [Variable<String>(id)],
  ).get();
  return rows.isEmpty ? null : rows.single.read<String>('title');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory root;
  late Directory vault;
  late _ChannelFolder channel;
  final health = <VaultHealth>[];

  setUp(() {
    root = Directory.systemTemp.createTempSync('android-vault');
    vault = Directory('${root.path}/vault')..createSync();
    channel = _ChannelFolder(vault);
    health.clear();
    messenger.setMockMethodCallHandler(_channel, channel.handle);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    root.deleteSync(recursive: true);
  });

  /// A device with its host started, holding [outcomes] (id to title), and not
  /// yet attached to the vault.
  Future<HostDevice> device(
    String label, {
    Map<String, String> outcomes = const {},
  }) async {
    final opened = HostDevice.open(label, directory: root);
    addTearDown(opened.close);
    await opened.startHost();
    for (final entry in outcomes.entries) {
      await opened.domain.todoDao
          .insertOutcome(id: entry.key, title: entry.value, userId: _userId);
    }
    return opened;
  }

  Future<VaultPlugin> attach(HostDevice device, VaultFolder folder) async {
    final plugin = VaultPlugin(folder: folder, sync: device.sync);
    plugin.health.listen(health.add);
    await device.host!.attach(plugin);
    await device.host!.deliverAll();
    await plugin.rescan();
    return plugin;
  }

  Future<VaultPlugin> attachAndroid(HostDevice device) =>
      attach(device, AndroidVaultFolder('content://tree/vault'));

  /// Pages written by another installation, which is then gone.
  Future<void> writePages(Map<String, String> outcomes) async {
    final writer = await device('writer', outcomes: outcomes);
    await attach(writer, DirectoryVaultFolder(vault));
    await writer.host!.detach(VaultPlugin.pluginId);
  }

  /// Leave only the backup of the page, as an interrupted write does.
  void setAside() => channel.file(_page).renameSync(channel.file(_backup).path);

  String edited(String text) =>
      text.replaceFirst('title: Call Sam', 'title: Old hand edit');

  test('a page left only as a backup is shown after the vault starts',
      () async {
    await writePages({_outcomeId: 'Call Sam'});
    setAside();

    final reader = await device('reader');
    await attachAndroid(reader);

    expect(await _title(reader, _outcomeId), 'Call Sam');
    expect(channel.file(_page).existsSync(), isTrue);
    expect(channel.file(_backup).existsSync(), isFalse);
  });

  test('a failed restore keeps the backup and the other pages are read',
      () async {
    await writePages({_outcomeId: 'Call Sam', _otherOutcomeId: 'Buy milk'});
    setAside();
    final bytes = channel.file(_backup).readAsBytesSync();
    channel.failRestore = true;

    final reader = await device('reader');
    final plugin = await attachAndroid(reader);

    expect(channel.file(_backup).readAsBytesSync(), bytes);
    expect(await _titles(reader), ['Buy milk']);
    expect(health.last.unreadablePageCount, 1);

    channel.failRestore = false;
    await plugin.rescan();

    expect(await _titles(reader), ['Buy milk', 'Call Sam']);
    expect(health.last.unreadablePageCount, 0);
  });

  test('a backup beside its page never replaces it', () async {
    await writePages({_outcomeId: 'Call Sam'});
    channel
        .file(_backup)
        .writeAsStringSync(edited(channel.file(_page).readAsStringSync()));

    final reader = await device('reader');
    await attachAndroid(reader);

    expect(await _title(reader, _outcomeId), 'Call Sam');
    expect(channel.pathsOf('restoreBackup'), isEmpty);
  });

  test('the backup of a page that was renamed is not restored', () async {
    await writePages({_outcomeId: 'Call Sam'});
    final current = channel.file(_page).readAsStringSync();
    channel.file(_page).renameSync(channel.file('Outcomes/sam.md').path);
    channel.file(_backup).writeAsStringSync(edited(current));

    final reader = await device('reader');
    await attachAndroid(reader);

    expect(await _title(reader, _outcomeId), 'Call Sam');
    expect(channel.pathsOf('restoreBackup'), isEmpty);
  });

  test('a page the app has a record of is written, not restored', () async {
    final first = await device('a', outcomes: {_outcomeId: 'Call Sam'});
    await attachAndroid(first);
    final current = channel.file(_page).readAsStringSync();
    channel.file(_page).deleteSync();
    channel.file(_backup).writeAsStringSync(edited(current));
    await first.close();

    final again = await device('a');
    await attachAndroid(again);

    expect(await _title(again, _outcomeId), 'Call Sam');
    expect(channel.file(_page).readAsStringSync(), contains('title: Call Sam'));
    expect(channel.pathsOf('restoreBackup'), isEmpty);
  });

  test('a backup of a page the app took under another path is not restored',
      () async {
    final first = await device('a', outcomes: {_outcomeId: 'Call Sam'});
    await attachAndroid(first);
    final current = channel.file(_page).readAsStringSync();
    // A syncer leaves only an older backup of it, somewhere else.
    channel.file(_page).deleteSync();
    channel.file('Outcomes/archive/call-sam.md.jeeves-bak')
      ..parent.createSync()
      ..writeAsStringSync(edited(current));
    await first.close();

    final again = await device('a');
    await attachAndroid(again);

    expect(await _title(again, _outcomeId), 'Call Sam');
    expect(channel.file(_page).readAsStringSync(), contains('title: Call Sam'));
    expect(channel.pathsOf('restoreBackup'), isEmpty);
  });

  test('a backup that could not be restored is not written over', () async {
    await writePages({_outcomeId: 'Call Sam'});
    setAside();
    final bytes = channel.file(_backup).readAsBytesSync();
    channel.failRestore = true;

    final reader =
        await device('reader', outcomes: {_otherOutcomeId: 'Call Sam'});
    await attachAndroid(reader);

    expect(channel.file(_backup).readAsBytesSync(), bytes);
    expect(channel.pathsOf('writeAtomically'), isNot(contains(_page)));
    expect(health.last.owedWriteBackCount, 1);
  });

  test('a backup that does not parse stays and is counted', () async {
    await writePages({_otherOutcomeId: 'Buy milk'});
    channel.file(_backup).writeAsStringSync('not a page');

    final reader = await device('reader');
    await attachAndroid(reader);

    expect(channel.file(_backup).readAsStringSync(), 'not a page');
    expect(await _titles(reader), ['Buy milk']);
    expect(health.last.unreadablePageCount, 1);
    expect(channel.pathsOf('restoreBackup'), isEmpty);
  });
}
