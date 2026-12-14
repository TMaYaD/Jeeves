/// The estimate ledger's read: the counted Outcomes (issue #51).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/estimate_accuracy.dart';
import 'database_provider.dart';

/// The counted Outcomes, read from the store.
///
/// Re-emitted whenever an Outcome is completed, trashed or estimated, or a
/// stint is logged against it — the four things a counted Outcome's standing
/// rests on.
///
/// The whole history, not the last sixty days: the empty state's first line
/// depends on whether the user *ever* had a counted Outcome.
///
/// The ledger is read as it is; the periods it falls in are dated by the
/// surface that shows them, because "now" moves and each surface opens at a
/// moment of its own (#51 § 1, Live: recompute on each open).
final countedOutcomesProvider =
    StreamProvider.autoDispose<List<CountedOutcome>>((ref) {
      return ref.watch(databaseProvider).todoDao.watchCountedOutcomes();
    });
