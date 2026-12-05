/// A device-local copy of the Vacations' silences, for the two things that run
/// with no database: an arrival, and a tap on Snooze.
///
/// Both run in a background isolate that may not open the store, so the
/// foreground app leaves them the silences here, in `SharedPreferences`. It is
/// never synced — each device writes its own copy from its own store.
///
/// This file imports neither Riverpod nor the database: both callers run in a
/// background isolate.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/vacation.dart';

/// The `SharedPreferences` key holding the cached silences: a JSON list of
/// `[start, end]` pairs in epoch milliseconds.
const vacationSilenceCacheKey = 'vacation_silence_cache';

/// Writes [silences] to the device-local cache, replacing what was there.
Future<void> writeVacationSilenceCache(List<VacationSilence> silences) async {
  final prefs = await SharedPreferences.getInstance();
  final written = await prefs.setString(
    vacationSilenceCacheKey,
    jsonEncode([
      for (final silence in silences)
        [silence.start.millisecondsSinceEpoch, silence.end.millisecondsSinceEpoch],
    ]),
  );
  if (!written) {
    throw StateError('the preferences store refused the silence cache');
  }
}

/// Whether [instant] falls inside a cached silence: start included, end
/// excluded.
///
/// The preferences are reloaded first: a background isolate can hold a copy
/// taken before the foreground app wrote a Vacation. A missing or unreadable
/// value means "not silenced" — a cache that cannot be read must never silence
/// Jeeves for good.
///
/// Every failure to reach or read the cache answers "not silenced", the way
/// the snapshot files an arrival reads answer with an empty snapshot. Both
/// callers run with no database and with nothing to fall back on: an error
/// here would stop an arrival being recorded, or leave a recorded snooze
/// without its alarm.
Future<bool> isSilencedByVacation(DateTime instant) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(vacationSilenceCacheKey);
    if (raw == null) return false;
    final decoded = jsonDecode(raw);
    if (decoded is! List) return false;
    final millis = instant.millisecondsSinceEpoch;
    for (final entry in decoded) {
      if (entry is! List || entry.length < 2) continue;
      final start = entry[0];
      final end = entry[1];
      if (start is! int || end is! int) continue;
      if (millis >= start && millis < end) return true;
    }
    return false;
  } catch (_) {
    return false;
  }
}
