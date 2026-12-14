/// The estimate ledger's read: the counted Outcomes, and the periods they fall
/// in (issue #51).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/estimate_accuracy.dart';
import 'clock_provider.dart';
import 'database_provider.dart';

/// The counted Outcomes, read from the store.
///
/// Re-emitted whenever an Outcome is completed, trashed or estimated, or a
/// stint is logged against it — the four things a counted Outcome's standing
/// rests on.
///
/// The whole history, not the last sixty days: the empty state's first line
/// depends on whether the user *ever* had a counted Outcome.
final countedOutcomesProvider =
    StreamProvider.autoDispose<List<CountedOutcome>>((ref) {
      return ref.watch(databaseProvider).todoDao.watchCountedOutcomes();
    });

/// The whole ledger: both periods, read at the moment the surface opened.
///
/// The clock is read once per mount, so the periods end at the moment the
/// ledger was read; a period that rolls over is read again the next time the
/// surface is opened.
final estimatesSummaryProvider =
    Provider.autoDispose<AsyncValue<EstimatesSummary>>((ref) {
      final now = ref.watch(clockProvider)().toUtc();
      return ref
          .watch(countedOutcomesProvider)
          .whenData((all) => EstimatesSummary.from(all, now));
    });
