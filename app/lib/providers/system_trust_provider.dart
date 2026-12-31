/// System Trust signals (issue #52, Story A). No UI: later stories read these
/// to render the Weekly Review and Inbox nudges and the Settings section.
///
/// A signal is a fact about the system and whether it needs attention. The
/// signals never block anything; they are nudges.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/habit_commitment.dart' show habitDayKey;
import '../models/habit_vacation_days.dart' show habitVacationDayKeys;
import '../models/vacation.dart' show nextAnchorOutsideSilences;
import '../sync/collection_codecs.dart' show decodeInstant;
import 'bypassed_outcomes_provider.dart' show bypassedOutcomeCountProvider;
import 'clock_provider.dart';
import 'database_provider.dart';
import 'inbox_provider.dart' show inboxItemsProvider;
import 'nudge_clock_provider.dart' show nudgeBoundaryTickProvider;
import 'periodic_review_settings_provider.dart'
    show
        periodicReviewLastCompletedProvider,
        periodicReviewLastSessionFinishedProvider;
import 'vacation_provider.dart'
    show vacationSilencesProvider, vacationsProvider;

/// The Inbox is too full when it holds more than this many Captures.
const int kInboxTooFullCaptureLimit = 50;

const int _kWeeklyReviewCadenceDays = 7;

/// Baseline for a user who has never finished a Weekly Review: the review is
/// treated as last done at this instant. Currently the earliest Outcome or
/// Capture `created_at`; the single place to change if that decision changes.
/// Null when the user has no items at all.
final neverReviewedBaselineProvider = StreamProvider<DateTime?>((ref) {
  final db = ref.watch(databaseProvider);
  // created_at is stored as ISO-8601 TEXT (UTC), so MIN() is chronological.
  return db.customSelect(
    'SELECT MIN(created_at) AS earliest FROM ('
    'SELECT created_at FROM captures UNION ALL SELECT created_at FROM todos)',
    readsFrom: {db.captures, db.todos},
  ).watch().map((rows) => decodeInstant(rows.first.data['earliest']));
});

/// The later of the completion stamp and the session-finished stamp, or null
/// if neither exists (a never-reviewed user).
final weeklyReviewLastReviewedAtProvider = Provider<DateTime?>((ref) {
  final completed = ref.watch(periodicReviewLastCompletedProvider);
  final sessionFinished = ref.watch(periodicReviewLastSessionFinishedProvider);
  if (completed == null) return sessionFinished;
  if (sessionFinished == null) return completed;
  return sessionFinished.isAfter(completed) ? sessionFinished : completed;
});

/// The instant the Weekly Review falls due: seven days after the last review,
/// or after the never-reviewed baseline, moved on by whole weeks when a
/// Vacation covers it. Null when there is neither, and while the Vacations are
/// still loading.
final weeklyReviewDueAtProvider = Provider<DateTime?>((ref) {
  final silences = ref.watch(vacationSilencesProvider);
  final from = ref.watch(weeklyReviewLastReviewedAtProvider) ??
      ref.watch(neverReviewedBaselineProvider).asData?.value;
  if (silences == null || from == null) return null;
  const period = Duration(days: _kWeeklyReviewCadenceDays);
  return nextAnchorOutsideSilences(
    from.add(period),
    period: period,
    silences: silences,
  );
});

/// Local calendar days from the due day to today, less the Vacation days after
/// the due day up to today: 0 on the due day, null before it (or when nothing
/// is due).
final weeklyReviewDaysLateProvider = Provider<int?>((ref) {
  final due = ref.watch(weeklyReviewDueAtProvider);
  if (due == null) return null;
  // Re-evaluate at the due instant and at every local midnight.
  ref.watch(nudgeBoundaryTickProvider);
  final now = ref.watch(clockProvider)();
  if (now.isBefore(due)) return null;
  // Dates built as UTC so a DST change cannot shift the whole-day difference.
  final dueLocal = due.toLocal();
  final nowLocal = now.toLocal();
  final today = DateTime.utc(nowLocal.year, nowLocal.month, nowLocal.day);
  final dueDay = DateTime.utc(dueLocal.year, dueLocal.month, dueLocal.day);
  // Day keys sort as text. The list is loaded here: the due date waits for it.
  final dueKey = habitDayKey(dueDay);
  final todayKey = habitDayKey(today);
  final daysAway =
      habitVacationDayKeys(ref.watch(vacationsProvider) ?? const [])
          .where((key) =>
              key.compareTo(dueKey) > 0 && key.compareTo(todayKey) <= 0)
          .length;
  return today.difference(dueDay).inDays - daysAway;
});

/// Count of Captures with `clarified_at IS NULL`. Zero until the stream loads.
final unprocessedCaptureCountProvider = Provider<int>((ref) {
  return ref.watch(inboxItemsProvider).asData?.value.length ?? 0;
});

/// True while the Inbox holds more than [kInboxTooFullCaptureLimit] Captures.
final inboxTooFullProvider = Provider<bool>(
  (ref) => ref.watch(unprocessedCaptureCountProvider) > kInboxTooFullCaptureLimit,
);

enum TrustSignalKind { inbox, weeklyReview, bypassed }

/// One System Trust signal: its fact and whether it needs attention.
class TrustSignal {
  const TrustSignal({
    required this.kind,
    required this.needsAttention,
    this.captureCount,
    this.daysLate,
    this.lastReviewedAt,
  });

  final TrustSignalKind kind;
  final bool needsAttention;

  /// Inbox signal: the number of unprocessed Captures.
  final int? captureCount;

  /// Weekly Review signal: days late, null before the due day.
  final int? daysLate;

  /// Weekly Review signal: the last review, null if never reviewed.
  final DateTime? lastReviewedAt;
}

class SystemTrust {
  const SystemTrust(this.signals);

  final List<TrustSignal> signals;

  bool get needsAttention => signals.any((s) => s.needsAttention);
  bool get allGood => !needsAttention;
}

final systemTrustProvider = Provider<SystemTrust>((ref) {
  return SystemTrust([
    TrustSignal(
      kind: TrustSignalKind.inbox,
      needsAttention: ref.watch(inboxTooFullProvider),
      captureCount: ref.watch(unprocessedCaptureCountProvider),
    ),
    TrustSignal(
      kind: TrustSignalKind.weeklyReview,
      needsAttention: ref.watch(weeklyReviewDaysLateProvider) != null,
      daysLate: ref.watch(weeklyReviewDaysLateProvider),
      lastReviewedAt: ref.watch(weeklyReviewLastReviewedAtProvider),
    ),
    TrustSignal(
      kind: TrustSignalKind.bypassed,
      // `.value` keeps the last answer while the query restarts.
      needsAttention: (ref.watch(bypassedOutcomeCountProvider).value ?? 0) > 0,
    ),
  ]);
});
