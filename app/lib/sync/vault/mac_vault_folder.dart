/// [VaultFolder] over a folder picked on the Mac.
library;

import '../mac_folder_access.dart';
import 'vault_folder.dart';
import 'vault_folder_impl.dart';

/// The file work is the plain directory's; [MacFolderOpener] gives the access.
class MacVaultFolder implements VaultFolder {
  MacVaultFolder(this.reference);

  /// The path and bookmark, as [pickMacFolder] made them.
  final String reference;

  late final _opener = MacFolderOpener(reference, openLocalVaultFolder);

  Future<T> _onFolder<T>(Future<T> Function(VaultFolder folder) call) =>
      _opener.use(call);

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
