/// [VaultFolder] over the Android storage-access channel.
///
/// The vault reaches a shared folder the way the person chose it: the system
/// folder picker (`ACTION_OPEN_DOCUMENT_TREE`), whose tree URI is persisted by
/// the platform. Jeeves asks for no broad storage permission — the picker
/// grants access to the one folder the person picked.
///
/// **The channel is the op-log folder plugin's** (`jeeves/folder`, the one
/// #917's in-app Kotlin document-tree channel provides). This file adds no
/// second channel and no second picker: it is a second *client* of the one
/// channel, over the same operations plus the ones the vault needs and the op
/// log does not — read-a-page-whole, write-and-rename, remove and
/// restore-a-backup.
///
/// Nothing in CI runs this half — there is no on-device tier — so it is kept to a
/// thin pass-through; the same contract is exercised over `dart:io` instead.
library;

import 'dart:convert';

import 'package:flutter/services.dart';

import 'vault_folder.dart';

const MethodChannel _channel = MethodChannel('jeeves/folder');

/// Show the system folder picker; the tree URI, or null if cancelled.
///
/// The URI is what the vault setting stores: it is the person's folder, and it
/// is this device's own reference to it — another device reaches the same
/// folder through its own picker, or through whatever syncer carries it.
Future<String?> pickAndroidVaultFolder() =>
    _channel.invokeMethod<String>('pickFolder');

/// What `FolderDocuments.kt` adds to a page's name while it replaces the page.
const String _backupSuffix = '.jeeves-bak';

/// A [VaultFolder] over the folder the system picker returned.
class AndroidVaultFolder implements VaultFolder, VaultPageBackups {
  AndroidVaultFolder(this.treeUri);

  /// The persisted tree URI of the picked folder.
  final String treeUri;

  Map<String, Object?> _args(String path, [Map<String, Object?> more = const {}]) =>
      {'tree': treeUri, 'path': requireSafeVaultPath(path), ...more};

  @override
  Future<List<String>> listMarkdownFiles(String subfolder) async =>
      (await listPagesAndBackups(subfolder)).pages;

  @override
  Future<({List<String> pages, List<String> onlyBackedUp})> listPagesAndBackups(
      String subfolder) async {
    final pages = <String>[];
    final onlyBackedUp = <String>[];
    await _walk(requireSafeVaultPath(subfolder), pages, onlyBackedUp);
    pages.sort();
    onlyBackedUp.sort();
    return (pages: pages, onlyBackedUp: onlyBackedUp);
  }

  /// The channel lists one directory at a time, so the walk is driven from here
  /// rather than asking the platform for a recursive listing it does not have.
  Future<void> _walk(String directory, List<String> pages,
      List<String> onlyBackedUp) async {
    final files = await _channel.invokeListMethod<String>(
          'listFiles',
          _args(directory),
        ) ??
        const <String>[];
    String pathOf(String name) =>
        directory.isEmpty ? name : '$directory/$name';
    final names = files.toSet();
    for (final file in files) {
      if (file.endsWith('.md')) {
        pages.add(pathOf(file));
      } else if (file.endsWith('.md$_backupSuffix')) {
        final page = file.substring(0, file.length - _backupSuffix.length);
        if (!names.contains(page)) onlyBackedUp.add(pathOf(page));
      }
    }
    final directories = await _channel.invokeListMethod<String>(
          'listDirectories',
          _args(directory),
        ) ??
        const <String>[];
    for (final child in directories) {
      await _walk(pathOf(child), pages, onlyBackedUp);
    }
  }

  @override
  Future<String?> read(
    String relativePath, {
    bool allowRememberedId = false,
  }) async {
    // The page is read whole, and the channel answers null only when the
    // document is not there. The size is not asked for: a provider may answer
    // a question about a document's size with nothing, and a page of an
    // unknown size is a page, not a missing one.
    final bytes = await _channel.invokeMethod<Uint8List>(
      'readAll',
      _args(relativePath, {'allowRememberedId': allowRememberedId}),
    );
    if (bytes == null) return null;
    return utf8.decode(bytes);
  }

  @override
  Future<String?> readBackup(String pagePath) =>
      read('$pagePath$_backupSuffix');

  @override
  Future<bool> restoreBackup(String pagePath) async =>
      await _channel.invokeMethod<bool>('restoreBackup', _args(pagePath)) ??
      false;

  @override
  Future<void> writeAtomically(String relativePath, String text) =>
      _channel.invokeMethod<void>(
        'writeAtomically',
        _args(relativePath, {'bytes': utf8.encode(text)}),
      );

  @override
  Future<void> remove(String relativePath) =>
      _channel.invokeMethod<void>('remove', _args(relativePath));
}
