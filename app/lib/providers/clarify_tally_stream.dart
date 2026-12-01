/// The clarified / skipped tally stream of a ceremony's inbox snapshot.
///
/// Shared by the two ceremonies' tally providers: both read the same snapshot
/// tally from the database, and both have to survive a read that fails.
library;

import 'dart:async';

import '../models/clarify_tally.dart';

/// [source], with a failed read reported as [ClarifyTally.unavailable].
///
/// The Clarify Inbox's last page waits for the count before it reports the
/// sitting. A stream error would leave it spinning for ever with nothing to
/// tell the user, so the failure is turned into an explicit "unavailable"
/// tally and the page says so.
Stream<ClarifyTally> clarifyTallyStream(Stream<ClarifyTally> source) =>
    source.transform(
      StreamTransformer<ClarifyTally, ClarifyTally>.fromHandlers(
        handleError: (
          Object error,
          StackTrace stackTrace,
          EventSink<ClarifyTally> sink,
        ) {
          sink.add(const ClarifyTally.unavailable());
        },
      ),
    );
