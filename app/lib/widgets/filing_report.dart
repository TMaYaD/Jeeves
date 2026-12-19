import 'package:flutter/material.dart';

import '../models/organising_outcome.dart';

/// Shown when the Folder or Sublist the user chose no longer exists.
const filingDestinationGoneSnackBarKey = Key('filing_destination_gone');

/// Shown when the filing write threw.
const filingFailedSnackBarKey = Key('filing_failed');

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
/// The write says what it did, and it says it from inside its own
/// transaction:
///
/// - [OrganisingOutcome.destinationGone]: the chosen Folder or Sublist has
///   gone, so nothing was filed and the Outcome stays where it was. The one
///   message every filing surface shows.
/// - [OrganisingOutcome.subjectGone]: the Outcome or Capture has gone, so
///   there is nobody left to tell. Silent.
/// - [OrganisingOutcome.organised]: the filing holds, whether the write made
///   it or the Outcome was already there. Silent.
/// - The write threw: "Nothing moved". The filing writers run in one
///   transaction, so a throw leaves every Outcome where it was.
///
/// Returns what the write did.
///
/// [messenger] is read by the caller before the write: the host can unmount
/// while the write runs. A null messenger reports nowhere.
Future<OrganisingOutcome> fileAndReport({
  required ScaffoldMessengerState? messenger,
  required String destinationNoun,
  required Future<OrganisingOutcome> Function() write,
}) async {
  try {
    final outcome = await write();
    if (outcome == OrganisingOutcome.destinationGone) {
      reportFilingDestinationGone(messenger, destinationNoun);
    }
    return outcome;
  } catch (error, stackTrace) {
    debugPrint('Filing failed: $error\n$stackTrace');
    messenger?.showSnackBar(const SnackBar(
      key: filingFailedSnackBarKey,
      content: Text('Filing failed. Nothing moved.'),
    ));
    return OrganisingOutcome.failed;
  }
}
