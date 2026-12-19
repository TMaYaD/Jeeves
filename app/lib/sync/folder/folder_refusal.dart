/// A refusal the person can read: why folder sync will not do what was asked.
library;

class FolderSyncRefusal implements Exception {
  const FolderSyncRefusal(this.message);

  /// Plain words for the person; never an exception name or a path.
  final String message;

  @override
  String toString() => message;
}

/// Said when a signed-in or enrolled device is asked to use a folder, or is
/// found using one.
const String ineligibleRefusalMessage =
    'Folder sync is for devices that are not signed in. Sign out, or turn folder '
    'sync off, to use this.';
