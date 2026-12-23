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
    'Folder sync is only for a signed-out device that has never set up sync with '
    'an account and is not syncing through a folder of pages.';
