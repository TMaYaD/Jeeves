/// The vault over a real NTFS folder (issue #1471): a page another program
/// holds open, and a page renamed only in letter case.
///
/// The holder is `infra/ci/windows-hold-file.ps1`, a real process, so what is
/// refused here is what Windows refuses.
/// Skipped elsewhere by the group below, not by `@TestOn`: a test bundle does
/// not read a file's annotations.
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/vault/vault_folder_io.dart';
import 'package:jeeves/sync/vault/vault_health.dart';
import 'package:jeeves/sync/vault/vault_plugin.dart';

import '../host/host_harness.dart';

const String _userId = 'vault-user';
const String _outcomeId = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';

/// Another program with a file open, until [release].
class _Holder {
  _Holder._(this._process, this._releaseFile);

  final Process _process;
  final File _releaseFile;

  static Future<_Holder> open(
    String path, {
    required Directory scratch,
    String share = 'ReadWrite',
    String? from,
    String? to,
  }) async {
    final releaseFile = File('${scratch.path}\\release');
    if (releaseFile.existsSync()) releaseFile.deleteSync();
    final process = await Process.start('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      '..\\infra\\ci\\windows-hold-file.ps1',
      '-Path',
      path,
      '-ReleaseFile',
      releaseFile.path,
      '-Share',
      share,
      if (from != null) ...['-From', from, '-To', to!],
    ]);
    final errors = process.stderr.transform(utf8.decoder).join();
    final held = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .any((line) => line == 'HELD');
    if (!held) throw StateError('$path was not held: ${await errors}');
    return _Holder._(process, releaseFile);
  }

  Future<void> release() async {
    _releaseFile.writeAsStringSync('');
    await _process.exitCode;
  }
}

void main() {
  group('the vault folder on Windows',
      skip: Platform.isWindows ? false : 'needs real Windows file locking', () {
    late Directory root;
    late Directory vault;
    late HostDevice device;
    late VaultPlugin plugin;
    late DirectoryVaultFolder folder;
    late Future<void> Function() deliver;
    late Future<Object?> Function() recordedStem;
    late List<VaultHealth> health;
    late String path;
    _Holder? holder;

    setUp(() async {
      root = Directory.systemTemp.createTempSync('vault-windows');
      vault = Directory('${root.path}\\vault')..createSync();
      device = HostDevice.open('a');
      final host = await device.startHost();
      deliver = () async => host.deliverAll();
      recordedStem = () async => (await host.mergedEntity(
              vaultOutcomePageNamesCollection, _outcomeId))
          .fields['file_stem']
          ?.value;
      folder = DirectoryVaultFolder(vault);
      plugin = VaultPlugin(folder: folder, sync: device.sync);
      await host.attach(plugin);
      health = [];
      plugin.health.listen(health.add);

      await device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
      await deliver();
      await plugin.rescan();
      path = (await folder.listMarkdownFiles('Outcomes')).single;
    });

    tearDown(() async {
      await holder?.release();
      holder = null;
      await device.close();
      root.deleteSync(recursive: true);
    });

    File page() => File('${vault.path}\\${path.replaceAll('/', '\\')}');

    // The health report arrives on a later turn than the pass that made it.
    Future<void> rescan() async {
      await plugin.rescan();
      await pumpEventQueue();
    }

    Future<String> title() async => (await device.domain.customSelect(
          'SELECT title FROM todos WHERE id = ?',
          variables: [Variable<String>(_outcomeId)],
        ).getSingle())
            .read<String>('title');

    Iterable<String> temporaries() => vault
        .listSync(recursive: true)
        .map((entity) => entity.path)
        .where((name) => name.contains('.jeeves-tmp-'));

    test('a held page gives up its edit and is written once it is released',
        () async {
      holder = await _Holder.open(page().path,
          scratch: root, from: 'title: Plan', to: 'title: From an editor');

      await rescan();
      expect(await title(), 'From an editor');

      final held = page().readAsStringSync();
      await device.domain.todoDao
          .updateFields(_outcomeId, title: 'Renamed here');
      await deliver();
      await rescan();
      expect(page().readAsStringSync(), held, reason: 'the write was refused');
      expect(temporaries(), isEmpty);
      expect(health.last.owedWriteBackCount, 1);
      await expectLater(folder.writeAtomically(path, 'x'),
          throwsA(isA<FileSystemException>()));
      expect(temporaries(), isEmpty);

      await holder!.release();
      holder = null;
      await rescan();

      expect(page().readAsStringSync(), contains('title: Renamed here'));
      expect(health.last.owedWriteBackCount, 0);
    });

    test('a page nobody else may read is counted, and its edit arrives later',
        () async {
      holder = await _Holder.open(page().path,
          scratch: root,
          share: 'None',
          from: 'title: Plan',
          to: 'title: From an editor');

      await rescan();
      expect(health.last.unreadablePageCount, 1);
      expect(await title(), 'Plan');

      await holder!.release();
      holder = null;
      await rescan();

      expect(await title(), 'From an editor');
      expect(health.last.unreadablePageCount, 0);
    });

    test('a page renamed only in letter case stays one page and keeps its name',
        () async {
      final name = path.substring(path.lastIndexOf('/') + 1);
      final stem = await recordedStem();
      // The extension stays: only a `.md` file is listed as a page.
      final renamed =
          '${name.substring(0, name.length - '.md'.length).toUpperCase()}.md';
      page().renameSync('${vault.path}\\Outcomes\\$renamed');

      await rescan();
      await rescan();

      expect(await folder.listMarkdownFiles('Outcomes'), hasLength(1));
      await device.domain.todoDao
          .updateFields(_outcomeId, title: 'Renamed here');
      await deliver();
      await rescan();

      final pages = await folder.listMarkdownFiles('Outcomes');
      expect(pages.single.toLowerCase(), path.toLowerCase());
      expect(await recordedStem(), stem, reason: 'the recorded name is kept');
      expect(page().readAsStringSync(), contains('title: Renamed here'));
    });
  });
}
