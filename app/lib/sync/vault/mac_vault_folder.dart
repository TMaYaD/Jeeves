/// [VaultFolder] over a folder picked on the Mac.
library;

import '../mac_folder_access.dart';
import 'vault_folder.dart';
import 'vault_folder_impl.dart';

/// Access to the folder is started on first use; the file work is the plain
/// directory's.
///
/// A call that fails forgets the opened folder, so the next one opens it again:
/// that is how a reconnected disk recovers without help.
class MacVaultFolder implements VaultFolder {
  MacVaultFolder(this.reference);

  /// The path and bookmark, as [pickMacFolder] made them.
  final String reference;

  Future<VaultFolder>? _opened;

  Future<VaultFolder> _open() async =>
      openLocalVaultFolder(await openMacFolder(reference));

  Future<T> _onFolder<T>(Future<T> Function(VaultFolder folder) call) async {
    final opened = _opened ??= _open();
    try {
      return await call(await opened);
    } on Object {
      if (identical(_opened, opened)) _opened = null;
      rethrow;
    }
  }

  @override
  Future<List<String>> listMarkdownFiles(String subfolder) =>
      _onFolder((folder) => folder.listMarkdownFiles(subfolder));

  @override
  Future<String?> read(
    String relativePath, {
    bool allowRememberedId = false,
  }) => _onFolder(
    (folder) =>
        folder.read(relativePath, allowRememberedId: allowRememberedId),
  );

  @override
  Future<void> writeAtomically(String relativePath, String text) =>
      _onFolder((folder) => folder.writeAtomically(relativePath, text));

  @override
  Future<void> remove(String relativePath) =>
      _onFolder((folder) => folder.remove(relativePath));
}
