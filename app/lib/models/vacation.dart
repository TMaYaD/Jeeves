/// A Vacation: the days the user is away, and when Jeeves says nothing.
///
/// A Vacation is stored as **days**, never as instants: a first day and a last
/// day, both included, as UTC calendar days (`DateTime.utc(y, m, d)`) — the same
/// grain the Habits module uses, so a clock change cannot make a day 23 or 25
/// hours long or shift it to its neighbour. The silence it produces is worked
/// out when read, from the days, the current Daily Planning time and the
/// phone's time zone. It is not stored.
///
/// Vocabulary: `Vacation` in CONTEXT.md; the silence and what it quiets in
/// docs/CEREMONIES.md.
library;

import 'package:flutter/material.dart' show TimeOfDay;

import 'habit_commitment.dart' show habitDayKey;
import 'habit_days.dart' show parseHabitDay;

/// The preference-key family a Vacation is stored under: `vacation.<id>`.
///
/// One key per Vacation, so past Vacations survive the next one and the Habits
/// story can read their days.
const String vacationKeyPrefix = 'vacation.';

/// The preference key holding the Vacation with [id].
String vacationKey(String id) => '$vacationKeyPrefix$id';

/// The days a user is away.
class Vacation {
  const Vacation({
    required this.id,
    required this.firstDay,
    required this.lastDay,
    this.endedEarlyAt,
  });

  /// The Vacation's own id, and the suffix of the key it is stored under.
  final String id;

  /// The first day away, a UTC calendar day.
  final DateTime firstDay;

  /// The last day away, a UTC calendar day, included.
  final DateTime lastDay;

  /// The instant the user ended the Vacation early, or null.
  final DateTime? endedEarlyAt;

  /// The stored value of this Vacation: one JSON object, so a device can never
  /// end up with a start from one edit and an end from another.
  Map<String, dynamic> toStored() => {
        'first_day': habitDayKey(firstDay),
        'last_day': habitDayKey(lastDay),
        'ended_early_at': endedEarlyAt?.toUtc().toIso8601String(),
      };

  /// The Vacation stored under [id] as [value], or null when the value is not
  /// one.
  ///
  /// A read tolerates a row it does not understand: a malformed value, or one
  /// whose last day is before its first, reads as nothing rather than breaking
  /// every other Vacation.
  static Vacation? fromStored(String id, Object? value) {
    if (value is! Map) return null;
    final first = parseHabitDay(_stringOrNull(value['first_day']) ?? '');
    final last = parseHabitDay(_stringOrNull(value['last_day']) ?? '');
    if (first == null || last == null) return null;
    if (last.isBefore(first)) return null;
    final endedRaw = value['ended_early_at'];
    DateTime? endedEarlyAt;
    if (endedRaw != null) {
      final raw = _stringOrNull(endedRaw);
      if (raw == null) return null;
      endedEarlyAt = DateTime.tryParse(raw)?.toUtc();
      if (endedEarlyAt == null) return null;
    }
    return Vacation(
      id: id,
      firstDay: first,
      lastDay: last,
      endedEarlyAt: endedEarlyAt,
    );
  }

  /// The days this Vacation ran, both included, or null when it ran none.
  ///
  /// Ended early, the days stop the day before the local day it was ended on.
  ({DateTime firstDay, DateTime lastDay})? get daysRun {
    var last = lastDay;
    final early = endedEarlyAt?.toLocal();
    if (early != null) {
      final dayBefore = DateTime.utc(early.year, early.month, early.day - 1);
      if (dayBefore.isBefore(last)) last = dayBefore;
    }
    if (last.isBefore(firstDay)) return null;
    return (firstDay: firstDay, lastDay: last);
  }

  /// The stretch this Vacation silences Jeeves for, or null when it silences
  /// nothing.
  ///
  /// The silence runs from the Daily Planning time on [firstDay] (included) to
  /// the same time on the day after [lastDay] (excluded), or to
  /// [endedEarlyAt] when the user ended it early. The next day is built with
  /// the [DateTime] constructor rather than by adding 24 hours, so a clock
  /// change does not move the end.
  VacationSilence? silence(TimeOfDay planningTime) {
    final start = DateTime(firstDay.year, firstDay.month, firstDay.day,
        planningTime.hour, planningTime.minute);
    var end = DateTime(lastDay.year, lastDay.month, lastDay.day + 1,
        planningTime.hour, planningTime.minute);
    final early = endedEarlyAt;
    if (early != null && early.isBefore(end)) end = early;
    if (!end.isAfter(start)) return null;
    return VacationSilence(vacation: this, start: start, end: end);
  }

  Vacation copyWith({
    DateTime? firstDay,
    DateTime? lastDay,
    DateTime? endedEarlyAt,
  }) =>
      Vacation(
        id: id,
        firstDay: firstDay ?? this.firstDay,
        lastDay: lastDay ?? this.lastDay,
        endedEarlyAt: endedEarlyAt ?? this.endedEarlyAt,
      );

  @override
  bool operator ==(Object other) =>
      other is Vacation &&
      other.id == id &&
      other.firstDay == firstDay &&
      other.lastDay == lastDay &&
      other.endedEarlyAt == endedEarlyAt;

  @override
  int get hashCode => Object.hash(id, firstDay, lastDay, endedEarlyAt);

  @override
  String toString() =>
      'Vacation($id, ${habitDayKey(firstDay)}..${habitDayKey(lastDay)}'
      '${endedEarlyAt == null ? '' : ', ended early $endedEarlyAt'})';
}

/// The Vacation days of [vacations] as local instants: each span runs from
/// local midnight on the first day (included) to local midnight after the last
/// (excluded). Both ends are built with the [DateTime] constructor, so a clock
/// change does not move them.
List<({DateTime start, DateTime end})> vacationDaySpans(
  Iterable<Vacation> vacations,
) {
  final spans = <({DateTime start, DateTime end})>[];
  for (final vacation in vacations) {
    final days = vacation.daysRun;
    if (days == null) continue;
    final first = days.firstDay;
    final last = days.lastDay;
    spans.add((
      start: DateTime(first.year, first.month, first.day),
      end: DateTime(last.year, last.month, last.day + 1),
    ));
  }
  return spans;
}

/// The stretch one Vacation silences Jeeves for.
class VacationSilence {
  const VacationSilence({
    required this.vacation,
    required this.start,
    required this.end,
  });

  /// The Vacation this silence comes from.
  final Vacation vacation;

  /// The first instant of the silence, included.
  final DateTime start;

  /// The first instant after the silence, excluded.
  final DateTime end;

  /// Whether [instant] falls inside the silence: [start] included, [end]
  /// excluded.
  bool covers(DateTime instant) =>
      !instant.isBefore(start) && instant.isBefore(end);

  @override
  bool operator ==(Object other) =>
      other is VacationSilence &&
      other.vacation == vacation &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(vacation, start, end);

  @override
  String toString() => 'VacationSilence($start..$end)';
}

/// The silence covering [instant], or null when none does.
VacationSilence? silenceCovering(
  DateTime instant,
  List<VacationSilence> silences,
) {
  for (final silence in silences) {
    if (silence.covers(instant)) return silence;
  }
  return null;
}

/// The first of [anchor], [anchor] plus one [period], plus two, and so on that
/// no silence covers.
///
/// An anchor outside every silence is returned as it is. One inside a silence
/// moves to the first anchor at or after that silence's end, and moves again if
/// that one falls inside another.
DateTime nextAnchorOutsideSilences(
  DateTime anchor, {
  required Duration period,
  required List<VacationSilence> silences,
}) {
  var next = anchor;
  var silence = silenceCovering(next, silences);
  // A silence excludes its end, so every pass moves [next] forward.
  while (silence != null) {
    final gap = silence.end.difference(next).inMicroseconds;
    final step = period.inMicroseconds;
    // Whole periods, rounded up: the first anchor at or after the end.
    next = next.add(period * ((gap + step - 1) ~/ step));
    silence = silenceCovering(next, silences);
  }
  return next;
}

String? _stringOrNull(Object? value) => value is String ? value : null;
