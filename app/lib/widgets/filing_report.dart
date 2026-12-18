import 'package:flutter/material.dart';

import '../database/daos/tag_dao.dart' show TagDao;

/// Shown when the Folder or Sublist the user chose no longer exists.
const filingDestinationGoneSnackBarKey = Key('filing_destination_gone');

/// Shown when the filing write threw.
const filingFailedSnackBarKey = Key('filing_failed');

/// Whether the Folder or Sublist [tagId] is still there.
///
/// Deleting one is terminal (the row goes and every link to it with it), so
/// reading it after the write answers the same as reading it inside the write.
Future<bool> filingDestinationIsLive(TagDao tagDao, String tagId) async =>
    (await tagDao.getTagsByIds({tagId})).isNotEmpty;

/// Says that the chosen Folder or Sublist has gone, so nothing was filed.
///
/// The one message every filing surface shows, so a Folder that vanished
/// reads the same on Outcome detail, in a bulk action and on the clarify
/// card.
///
/// A null messenger reports nowhere: the host can unmount while the write
/// runs.
void reportFilingDestinationGone(
  ScaffoldMessengerState? messenger,
  String destinationNoun,
) {
  messenger?.showSnackBar(SnackBar(
    key: filingDestinationGoneSnackBarKey,
    content: Text('Nothing was filed: that $destinationNoun no longer exists.'),
  ));
}

/// Runs one filing write and tells the user when the filing did not happen.
///
/// - The write threw: "Nothing moved". The filing writers run in one
///   transaction, so a throw leaves every Outcome where it was.
/// - [destinationIsLive] says the chosen Folder or Sublist has gone: nothing
///   was filed, and the Outcome stays where it was.
/// - Otherwise the filing holds, whether the write made it or the Outcome was
///   already there, and nothing is shown.
///
/// Returns whether the filing holds: `false` when the write threw or the
/// destination has gone, `true` otherwise.
///
/// [messenger] is read by the caller before the write: the host can unmount
/// while the write runs. A null messenger reports nowhere.
Future<bool> fileAndReport({
  required ScaffoldMessengerState? messenger,
  required String destinationNoun,
  required Future<Object?> Function() write,
  Future<bool> Function()? destinationIsLive,
}) async {
  try {
    await write();
  } catch (error, stackTrace) {
    debugPrint('Filing failed: $error\n$stackTrace');
    messenger?.showSnackBar(const SnackBar(
      key: filingFailedSnackBarKey,
      content: Text('Filing failed. Nothing moved.'),
    ));
    return false;
  }
  if (destinationIsLive != null && !await destinationIsLive()) {
    reportFilingDestinationGone(messenger, destinationNoun);
    return false;
  }
  return true;
}
