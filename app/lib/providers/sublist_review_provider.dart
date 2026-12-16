/// How often a Sublist is reviewed in the Weekly Review (issue #1306).
///
/// A Sublist is reviewed every N weeks — 1 to 52 — or never. A week is the
/// default: a Sublist nobody has told otherwise waits in every Weekly Review,
/// like the default Someday/Maybe list. "Never" means the Sublist stays
/// browsable from the nav, and the Weekly Review leaves it out.
///
/// Two synced preferences per Sublist, one key each:
///
/// - `someday_sublist_review_every_weeks.<sublist id>` — how often;
/// - `someday_sublist_last_reviewed_at.<sublist id>` — when the last
///   completed Weekly Review held it.
///
/// One key per Sublist rather than one map of Sublists: the rows merge key by
/// key, so two devices that change two different Sublists both keep their
/// change. One map would let the later write drop the earlier one.
///
/// The last-review time is written by the review itself, not by the user, so
/// it says when the Sublist was *held* by a review — the review that held it
/// is the one that stamps it.
library;

import 'synced_preferences_provider.dart';
import 'time_context_provider.dart' show localDayOf;

/// The Sublist is never reviewed: it stays browsable, and the Weekly Review
/// leaves it out.
const int kSublistReviewNever = 0;

/// The Sublist is reviewed in every Weekly Review.
const int kSublistReviewWeekly = 1;

/// The longest interval a Sublist can be reviewed at: every 52 weeks.
const int kSublistReviewMaxWeeks = 52;

/// The prefix of the preference key holding a Sublist's review frequency.
const String sublistReviewEveryWeeksKeyPrefix =
    'someday_sublist_review_every_weeks.';

/// The prefix of the preference key holding a Sublist's last review time.
const String sublistLastReviewedAtKeyPrefix = 'someday_sublist_last_reviewed_at.';

/// The preference key holding how often [tagId]'s Sublist is reviewed.
String sublistReviewEveryWeeksKey(String tagId) =>
    '$sublistReviewEveryWeeksKeyPrefix$tagId';

/// The preference key holding when [tagId]'s Sublist was last reviewed.
String sublistLastReviewedAtKey(String tagId) =>
    '$sublistLastReviewedAtKeyPrefix$tagId';

/// How often [tagId]'s Sublist is reviewed: every N weeks, or never.
///
/// A Sublist with no stored frequency is reviewed in every Weekly Review, and
/// so is one whose stored value is out of range — an older build, or a
/// hand-edited preference, must not leave a Sublist out of every review
/// without saying so.
int sublistReviewEveryWeeks(SyncedPreferences prefs, String tagId) {
  final stored = prefs.get<int>(sublistReviewEveryWeeksKey(tagId));
  if (stored == null) return kSublistReviewWeekly;
  if (stored == kSublistReviewNever) return kSublistReviewNever;
  if (stored < kSublistReviewWeekly || stored > kSublistReviewMaxWeeks) {
    return kSublistReviewWeekly;
  }
  return stored;
}

/// When [tagId]'s Sublist was last reviewed: the instant of the last
/// completed Weekly Review that held it, in UTC, or null when it never was.
DateTime? sublistLastReviewedAtUtc(SyncedPreferences prefs, String tagId) {
  final stored = prefs.get<String>(sublistLastReviewedAtKey(tagId));
  if (stored == null) return null;
  return DateTime.tryParse(stored)?.toUtc();
}

/// Whether a Sublist reviewed every [everyWeeks] weeks is due on
/// [reviewDayLocal].
///
/// - never: never due;
/// - every week: due in every review, exactly like the default list;
/// - every N weeks: due when it was never reviewed, or when [reviewDayLocal]
///   falls on or after the local day of the last review plus 7×N days.
///
/// The days are calendar days, not instants: a review done on Sunday evening
/// and the next one four Sundays later in the morning is four weeks. So the
/// due day is counted with the calendar, and not by adding hours — across a
/// daylight-saving change a day is not always 24 hours long, and adding
/// hours would move the due day by an hour, so a Sublist could miss the
/// review it is due for, or come back an hour early.
bool isSublistReviewDue({
  required int everyWeeks,
  required DateTime? lastReviewedAtUtc,
  required DateTime reviewDayLocal,
}) {
  if (everyWeeks == kSublistReviewNever) return false;
  if (everyWeeks == kSublistReviewWeekly) return true;
  if (lastReviewedAtUtc == null) return true;
  final lastDay = localDayOf(lastReviewedAtUtc.toLocal());
  final dueDay =
      DateTime(lastDay.year, lastDay.month, lastDay.day + 7 * everyWeeks);
  return !reviewDayLocal.isBefore(dueDay);
}

/// The Sublists that are due for review on [reviewDayLocal], by Sublist id.
///
/// [sublistIds] are the Sublists the user has; [prefs] holds their
/// frequencies and last-review times.
Set<String> dueSublistIds({
  required Iterable<String> sublistIds,
  required SyncedPreferences prefs,
  required DateTime reviewDayLocal,
}) =>
    {
      for (final id in sublistIds)
        if (isSublistReviewDue(
          everyWeeks: sublistReviewEveryWeeks(prefs, id),
          lastReviewedAtUtc: sublistLastReviewedAtUtc(prefs, id),
          reviewDayLocal: reviewDayLocal,
        ))
          id,
    };

/// How a Sublist's frequency reads in the app.
///
/// The words the Settings list puts under a Sublist's name, so the user can
/// see how often a Sublist is reviewed without opening it.
String sublistReviewFrequencyLabel(int everyWeeks) {
  if (everyWeeks == kSublistReviewNever) return 'Never reviewed. Browse only.';
  if (everyWeeks == kSublistReviewWeekly) return 'Reviewed weekly';
  return 'Reviewed every $everyWeeks weeks';
}

/// Stores how often [tagId]'s Sublist is reviewed.
///
/// [everyWeeks] is 1 to 52, or [kSublistReviewNever]. Anything else throws
/// [ArgumentError]: a frequency out of range would leave the Sublist out of
/// every review, or in every one, with no way back.
Future<void> setSublistReviewEveryWeeks(
  SyncedPreferencesNotifier preferences,
  String tagId,
  int everyWeeks,
) async {
  if (everyWeeks != kSublistReviewNever &&
      (everyWeeks < kSublistReviewWeekly || everyWeeks > kSublistReviewMaxWeeks)) {
    throw ArgumentError.value(
      everyWeeks,
      'everyWeeks',
      'A Sublist is reviewed every 1 to $kSublistReviewMaxWeeks weeks, or never',
    );
  }
  await preferences.set(sublistReviewEveryWeeksKey(tagId), everyWeeks);
}

/// The last-review stamps for [tagIds], every one of them at [nowUtc].
///
/// The stamps are values, not a write: the review's completion and the
/// stamps of the Sublists it held belong in one write, so a Sublist is never
/// stamped as reviewed without the review being recorded as complete.
Map<String, String> sublistReviewStamps(
  Iterable<String> tagIds,
  DateTime nowUtc,
) {
  final stamp = nowUtc.toUtc().toIso8601String();
  return {
    for (final id in tagIds.toSet()) sublistLastReviewedAtKey(id): stamp,
  };
}
