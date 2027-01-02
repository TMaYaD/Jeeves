/// What the vault reports about itself.
///
/// The shared plugin health, plus the things only the vault knows: how many
/// pages in the folder the app could not use, how many it could not take, how
/// many it owes a write, and whether the folder could be reached at all. Only
/// the last reaches the screen: a folder that cannot be reached turns the
/// drawer indicator red. The counts are reported and logged, and stay quiet on
/// screen.
library;

import '../host/change.dart';

class VaultHealth extends PluginHealth {
  const VaultHealth({
    super.pendingChangeCount,
    super.lastSyncedAt,
    this.unreadablePageCount = 0,
    this.untakenPageCount = 0,
    this.owedWriteBackCount = 0,
    this.folderReachable = true,
    this.refusedLinkCount = 0,
  });

  /// Ids typed under `starts_after` since the last read pass that could not be
  /// links: no such Outcome in the same Project, or one that would close a
  /// loop. The page is written back without them.
  final int refusedLinkCount;

  /// Pages the last read pass could not read or parse, and left alone. A page
  /// the app cannot read is a person's data it has not seen: it is never
  /// written over, and it is counted here so the failure is news rather than
  /// silence.
  final int unreadablePageCount;

  /// Pages the last read pass could not take into the host, and left alone.
  /// The host refused what the page says, so the app does not have it: the
  /// page keeps its content, the next pass takes it again, and the count says
  /// so rather than leaving the app quietly behind the folder.
  final int untakenPageCount;

  /// Whether the folder could be reached. False means a folder could not be
  /// listed, so nothing in it could be carried either way. The other folders
  /// were still read.
  final bool folderReachable;

  /// Pages the app holds and the folder does not have yet, because a write
  /// failed or was not allowed. They are owed a write-back and are written on
  /// a later pass, so the count says the folder is behind the app rather than
  /// leaving the app quietly ahead of it.
  final int owedWriteBackCount;
}
