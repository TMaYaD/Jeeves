/// The Vacations the user has set, the silences they produce, and the actions
/// that write them.
///
/// A Vacation is one synced preference per Vacation (`vacation.<id>`), written
/// through [SyncedPreferencesNotifier], so it works with no server and travels
/// with the op log like every other preference. Past Vacations are kept: the
/// Habits story reads their days.
///
/// Start and end are never stored. They are worked out here, when read, from
/// the days, the current Daily Planning time and the phone's time zone.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/vacation.dart';
import '../services/vacation_silence_cache.dart';
import '../utils/uuid.dart';
import 'clock_provider.dart';
import 'focus_session_planning_settings_provider.dart';
import 'synced_preferences_provider.dart';
import 'time_context_provider.dart' show boundaryTimerDelay;

/// Every Vacation the store holds, past ones included, sorted by first day
/// then id. `null` while preferences load.
///
/// Reads the `vacation.` entries through one canonical string, so a write to
/// any other preference does not rebuild this — and does not re-run every
/// notification reconciler that depends on it.
final vacationsProvider = Provider<List<Vacation>?>((ref) {
  final canonical = ref.watch(syncedPreferencesProvider.select(_vacationRows));
  if (canonical == null) return null;
  final vacations = <Vacation>[];
  for (final row in jsonDecode(canonical) as List) {
    final pair = row as List;
    final key = pair[0] as String;
    final vacation = Vacation.fromStored(
      key.substring(vacationKeyPrefix.length),
      pair[1],
    );
    if (vacation != null) vacations.add(vacation);
  }
  vacations.sort((a, b) {
    final byFirstDay = a.firstDay.compareTo(b.firstDay);
    return byFirstDay != 0 ? byFirstDay : a.id.compareTo(b.id);
  });
  return vacations;
});

/// The days every Vacation ran, as local instants (see [vacationDaySpans]).
/// `null` while preferences load.
final vacationDaySpansProvider =
    Provider<List<({DateTime start, DateTime end})>?>((ref) {
  final vacations = ref.watch(vacationsProvider);
  return vacations == null ? null : vacationDaySpans(vacations);
});

/// One string standing for every `vacation.` row: the key and the value of
/// each, in key order. `null` while preferences load.
String? _vacationRows(AsyncValue<SyncedPreferences> async) {
  final prefs = async.asData?.value;
  if (prefs == null) return null;
  final rows = prefs.entries
      .where((e) => e.key.startsWith(vacationKeyPrefix))
      .toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  return jsonEncode([
    for (final row in rows) [row.key, row.value],
  ]);
}

/// The silences of every Vacation, at the current Daily Planning time. `null`
/// while preferences load.
///
/// Arms one [Timer] at the next start or end after now and re-arms on every
/// rebuild — the same shape as the Time context's boundary tick. A late timer
/// (the app was backgrounded) only delays the refresh; it never shows wrong
/// data, because every gate below reads the clock on each rebuild.
final vacationSilencesProvider = Provider<List<VacationSilence>?>((ref) {
  final vacations = ref.watch(vacationsProvider);
  if (vacations == null) return null;
  final planningTime = ref.watch(
      focusSessionPlanningSettingsProvider.select((s) => s.planningTime));
  final silences = <VacationSilence>[];
  for (final vacation in vacations) {
    final silence = vacation.silence(planningTime);
    if (silence != null) silences.add(silence);
  }

  final now = ref.watch(clockProvider)();
  DateTime? next;
  for (final silence in silences) {
    for (final edge in [silence.start, silence.end]) {
      if (edge.isAfter(now) && (next == null || edge.isBefore(next))) {
        next = edge;
      }
    }
  }
  if (next != null) {
    final timer = Timer(boundaryTimerDelay(now, next), ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  return silences;
});

/// Whether a Vacation is silencing Jeeves right now. `null` while preferences
/// load — "not known yet", never "no".
final onVacationProvider = Provider<bool?>((ref) {
  final silences = ref.watch(vacationSilencesProvider);
  if (silences == null) return null;
  final now = ref.watch(clockProvider)();
  return silences.any((silence) => silence.covers(now));
});

/// The Vacation that is running or comes next: the earliest silence whose end
/// is after now, or null.
final currentVacationProvider = Provider<VacationSilence?>((ref) {
  final silences = ref.watch(vacationSilencesProvider);
  if (silences == null) return null;
  final now = ref.watch(clockProvider)();
  VacationSilence? current;
  for (final silence in silences) {
    if (!silence.end.isAfter(now)) continue;
    if (current == null || silence.start.isBefore(current.start)) {
      current = silence;
    }
  }
  return current;
});

/// Keeps the device-local silence cache in step with the silences, so an
/// arrival and a tap on Snooze — both of which run with no database — know a
/// Vacation is on. Watched from `JeevesApp.build`; nothing else reads it.
///
/// The silences are watched, not listened to: a provider nothing watches is not
/// kept fresh, and this one must stay fresh for the whole app.
final vacationSilenceCacheWriterProvider = Provider<void>((ref) {
  final silences = ref.watch(vacationSilencesProvider);
  if (silences == null) return;

  // The phone's preferences can fail a write. An early end leaves no later
  // boundary that would write again, so retry this exact, latest list a
  // bounded number of times. A rebuild disposes this provider and cancels its
  // pending retry, so an older list can never overwrite a newer one.
  var attempts = 0;
  var disposed = false;
  Timer? retry;
  Future<void> write() async {
    try {
      await writeVacationSilenceCache(silences);
    } catch (error, stack) {
      attempts++;
      if (disposed) return;
      if (attempts < _vacationSilenceCacheWriteAttempts) {
        retry = Timer(_vacationSilenceCacheRetryDelay, write);
        return;
      }
      debugPrint('Vacation silence cache write failed: $error\n$stack');
    }
  }

  ref.onDispose(() {
    disposed = true;
    retry?.cancel();
  });
  unawaited(write());
});

const _vacationSilenceCacheWriteAttempts = 3;
const _vacationSilenceCacheRetryDelay = Duration(milliseconds: 100);

/// What happened when a user asked to move a Vacation to new days.
enum VacationDaysChangeResult {
  /// The days were stored.
  changed,

  /// The Vacation has started, so its days can no longer be changed.
  alreadyStarted,

  /// Another device cancelled the Vacation while the picker was open.
  cancelled,
}

/// The writes a user can make to a Vacation.
final vacationActionsProvider = Provider<VacationActions>(VacationActions.new);

/// Writes Vacations through the synced preference store.
class VacationActions {
  VacationActions(this._ref);

  final Ref _ref;

  /// Stores a new Vacation with a new id.
  Future<void> setVacation(DateTime firstDay, DateTime lastDay) async {
    final id = uuid.v4();
    final vacation = Vacation(
      id: id,
      firstDay: _calendarDay(firstDay),
      lastDay: _calendarDay(lastDay),
    );
    await syncedPrefs(_ref).set(vacationKey(id), vacation.toStored());
  }

  /// Moves [vacation] to new days. Writes nothing when the stored Vacation
  /// has started (a running Vacation can only be ended) or no longer exists
  /// because another device cancelled it.
  Future<VacationDaysChangeResult> changeDays(
    Vacation vacation,
    DateTime firstDay,
    DateTime lastDay,
  ) async {
    // The dialog holds a snapshot. Read the stored record again so an edit or
    // cancellation from another device while it was open is honoured.
    final current = _stored(vacation.id);
    if (current == null) return VacationDaysChangeResult.cancelled;
    if (_hasStarted(current)) {
      return VacationDaysChangeResult.alreadyStarted;
    }
    final next = current.copyWith(
      firstDay: _calendarDay(firstDay),
      lastDay: _calendarDay(lastDay),
    );
    await syncedPrefs(_ref).set(vacationKey(current.id), next.toStored());
    return VacationDaysChangeResult.changed;
  }

  /// Cancels [vacation] before it starts, or ends it early once it is running.
  ///
  /// One method decides by the clock, so a dialog left open across the start
  /// still does the right thing: it ends the Vacation instead of deleting it.
  Future<void> cancelOrEnd(Vacation vacation) async {
    final current = _stored(vacation.id);
    if (current == null) return;
    if (_hasStarted(current)) {
      final ended = current.copyWith(
        endedEarlyAt: _ref.read(clockProvider)().toUtc(),
      );
      await syncedPrefs(_ref).set(vacationKey(current.id), ended.toStored());
      return;
    }
    await syncedPrefs(_ref).remove(vacationKey(current.id));
  }

  /// The Vacation now stored under [id], or null when another device removed
  /// it (or preferences have not loaded).
  Vacation? _stored(String id) {
    final vacations = _ref.read(vacationsProvider);
    if (vacations == null) return null;
    for (final vacation in vacations) {
      if (vacation.id == id) return vacation;
    }
    return null;
  }

  /// Whether [vacation]'s silence has begun.
  bool _hasStarted(Vacation vacation) {
    final planningTime = _ref
        .read(focusSessionPlanningSettingsProvider)
        .planningTime;
    final silence = vacation.silence(planningTime);
    if (silence == null) return false;
    return !_ref.read(clockProvider)().isBefore(silence.start);
  }
}

/// The UTC calendar day with the same year, month and day as [date].
DateTime _calendarDay(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);
