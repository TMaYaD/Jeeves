/// Events from iCalendar (RFC 5545) text, as a calendar store hands it out.
///
/// Pure: no store, no bus. Nothing here prints or rethrows: an error message
/// can carry an event's fields. An event that cannot be understood is left out.
library;

import 'package:meta/meta.dart';
import 'package:rrule/rrule.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../models/place_time_zone.dart';
import 'calendar_types.dart';

/// An event with more occurrences than this in the range read is left out.
const _occurrenceLimit = 100;

/// A series whose rules give more occurrences than this around the range read
/// is left out.
const _expansionLimit = 1000;

/// An event with a longer `UID` is left out: each occurrence's id carries it.
const _uidLengthLimit = 1000;

/// The most events one read returns.
const _eventLimit = 500;

/// Time zone ids in [texts] that the tz database does not know.
Set<String> unknownTimeZoneIds(Iterable<String> texts) => {
      for (final event in _eventsIn(texts))
        for (final property in event.properties)
          if (property.parameters['TZID'] case final id?)
            if (_tzLocation(id) == null) id,
    };

/// The events in [texts] that overlap [from]..[to], in local time.
///
/// Each text is a bare `VEVENT` or a `VCALENDAR` with several. A repeating
/// event is expanded. Cancelled events and occurrences are left out, as are
/// those the attendee with [ownEmail] declined. [timeZoneTexts] holds the
/// `VTIMEZONE` text of each zone id the tz database does not know. No more
/// than 500 events are returned, the earliest first. An event is left out if it
/// has more than 100 occurrences in the range, if its rules give more than
/// 1,000 while they are expanded, or if its `UID` is longer than 1,000
/// characters.
///
/// Expanding a rule can take arbitrarily long: the app calls this through
/// `IcalIsolate`, which can be stopped.
List<CalendarEvent> icalEventsWithin(
  Iterable<String> texts, {
  required DateTime from,
  required DateTime to,
  required String calendarId,
  String? ownEmail,
  Map<String, String> timeZoneTexts = const {},
}) {
  final zones = _Zones(timeZoneTexts);
  final events = <_Event>[];
  for (final component in _eventsIn(texts)) {
    try {
      events.add(_Event.read(component, zones));
    } on Object {
      // Not printed or rethrown: it may hold an event field.
      continue;
    }
  }

  // The occurrences of a series that an event of their own replaces.
  final replaced = <String, Set<DateTime>>{};
  for (final event in events) {
    if (event.replaces case final occurrence?) {
      (replaced[event.uid] ??= {}).add(occurrence);
    }
  }

  // By series and the occurrence it is of, so that one handed over twice is one
  // event, and one moved to the time of another leaves both. An id repeats the
  // `UID`, so it is written only for the events returned.
  final found = <(String, DateTime),
      (DateTime start, DateTime end, String title, bool isAllDay)>{};
  for (final event in events) {
    final uid = event.uid;
    if (uid.length > _uidLengthLimit) continue;
    if (event.isCancelled || event.isDeclinedBy(ownEmail)) continue;
    try {
      final title = event.title;
      final occurrences = <DateTime, DateTime>{};
      for (final (start, end) in event.occurrences(
        from: from,
        to: to,
        replaced: replaced[uid] ?? const {},
      )) {
        if (!_overlaps(start, end, from, to)) continue;
        occurrences[start] = end;
        if (occurrences.length > _occurrenceLimit) break;
      }
      if (occurrences.length > _occurrenceLimit) continue;
      occurrences.forEach((start, end) => found[(uid, event.replaces ?? start)] =
          (start, end, title, event.start.isDate));
    } on Object {
      continue;
    }
  }
  final earliest = found.entries.toList()
    ..sort((a, b) => a.value.$1.compareTo(b.value.$1));
  return [
    for (final MapEntry(
          key: (uid, occurrence),
          value: (start, end, title, isAllDay),
        ) in earliest.take(_eventLimit))
      CalendarEvent(
        // A moved occurrence may share its start with another, so its id names
        // the time it was moved from as well.
        id: [
          calendarId,
          uid,
          start.millisecondsSinceEpoch,
          if (occurrence != start) occurrence.millisecondsSinceEpoch,
        ].join(':'),
        title: title,
        start: start.toLocal(),
        end: end.toLocal(),
        isAllDay: isAllDay,
      ),
  ];
}

bool _overlaps(DateTime start, DateTime end, DateTime from, DateTime to) =>
    start.isBefore(to) &&
    (end.isAfter(from) || (start == end && !start.isBefore(from)));

/// The `UID` of the series [text] belongs to, null for an event that happens
/// once.
String? seriesUid(String text) {
  for (final event in _eventsIn([text])) {
    if (const ['RRULE', 'RDATE', 'RECURRENCE-ID']
        .any((name) => event.property(name) != null)) {
      return event.property('UID')?.value;
    }
  }
  return null;
}

// Content lines and components.

class _Property {
  _Property(this.name, this.parameters, this.value);

  final String name;
  final Map<String, String> parameters;
  final String value;
}

class _Component {
  _Component(this.name);

  final String name;
  final List<_Property> properties = [];
  final List<_Component> children = [];

  /// Every value of the properties called [name], lists taken apart.
  List<String> values(String name) => [
        for (final property in properties)
          if (property.name == name)
            ...name == 'RRULE' ? [property.value] : property.value.split(','),
      ];

  _Property? property(String name) {
    for (final property in properties) {
      if (property.name == name) return property;
    }
    return null;
  }
}

final _foldedLineBreak = RegExp(r'\r?\n[ \t]');
final _lineBreak = RegExp(r'\r?\n');

/// Null for a line that is not a content line.
_Property? _parseLine(String line) {
  // A quoted parameter value may hold the separators themselves.
  final parts = <String>[];
  var quoted = false;
  var partStart = 0;
  for (var i = 0; i < line.length; i++) {
    final char = line[i];
    if (char == '"') quoted = !quoted;
    if (quoted || (char != ';' && char != ':')) continue;
    parts.add(line.substring(partStart, i));
    partStart = i + 1;
    if (char == ':') {
      final parameters = <String, String>{};
      for (final part in parts.skip(1)) {
        final equals = part.indexOf('=');
        if (equals < 0) continue;
        parameters[part.substring(0, equals).toUpperCase()] =
            part.substring(equals + 1).replaceAll('"', '');
      }
      return _Property(
          parts.first.toUpperCase(), parameters, line.substring(partStart));
    }
  }
  return null;
}

/// The top-level components of [text].
List<_Component> _parse(String text) {
  final roots = <_Component>[];
  final open = <_Component>[];
  for (final line
      in text.replaceAll(_foldedLineBreak, '').split(_lineBreak)) {
    final property = _parseLine(line);
    if (property == null) continue;
    if (property.name == 'BEGIN') {
      final component = _Component(property.value.toUpperCase());
      (open.isEmpty ? roots : open.last.children).add(component);
      open.add(component);
    } else if (property.name == 'END') {
      if (open.isNotEmpty) open.removeLast();
    } else if (open.isNotEmpty) {
      open.last.properties.add(property);
    }
  }
  return roots;
}

Iterable<_Component> _eventsIn(Iterable<String> texts) sync* {
  for (final text in texts) {
    for (final root in _parse(text)) {
      if (root.name == 'VEVENT') yield root;
      if (root.name == 'VCALENDAR') {
        yield* root.children.where((child) => child.name == 'VEVENT');
      }
    }
  }
}

// Time zones. A wall-clock time is a UTC `DateTime` whose fields are what the
// zone's clock shows.

abstract class _Zone {
  DateTime instantOf(DateTime wall);
  DateTime wallOf(DateTime instant);
}

class _FixedZone implements _Zone {
  const _FixedZone(this.offset);

  final Duration offset;

  @override
  DateTime instantOf(DateTime wall) => wall.subtract(offset);

  @override
  DateTime wallOf(DateTime instant) => instant.add(offset);
}

const _utcZone = _FixedZone(Duration.zero);

class _LocalZone implements _Zone {
  const _LocalZone();

  @override
  DateTime instantOf(DateTime wall) => DateTime(wall.year, wall.month,
          wall.day, wall.hour, wall.minute, wall.second)
      .toUtc();

  @override
  DateTime wallOf(DateTime instant) {
    final local = instant.toLocal();
    return DateTime.utc(local.year, local.month, local.day, local.hour,
        local.minute, local.second);
  }
}

class _DatabaseZone implements _Zone {
  _DatabaseZone(this.location);

  final tz.Location location;

  @override
  DateTime instantOf(DateTime wall) => DateTime.fromMillisecondsSinceEpoch(
        tz.TZDateTime(location, wall.year, wall.month, wall.day, wall.hour,
                wall.minute, wall.second)
            .millisecondsSinceEpoch,
        isUtc: true,
      );

  @override
  DateTime wallOf(DateTime instant) {
    final there = tz.TZDateTime.from(instant, location);
    return DateTime.utc(there.year, there.month, there.day, there.hour,
        there.minute, there.second);
  }
}

/// One `STANDARD` or `DAYLIGHT` part of a `VTIMEZONE`: from each of its
/// onsets, the zone's clock is [offsetTo] ahead of UTC.
class _Observance {
  _Observance._(
      this.start, this.offsetFrom, this.offsetTo, this.rule, this.dates);

  factory _Observance.read(_Component part) {
    DateTime wall(String value) => _readWall(value).$1;

    final offsetFrom = _readOffset(part.property('TZOFFSETFROM')!.value);
    final ruleValue = part.property('RRULE')?.value;
    return _Observance._(
      wall(part.property('DTSTART')!.value),
      offsetFrom,
      _readOffset(part.property('TZOFFSETTO')!.value),
      ruleValue == null
          ? null
          : _readRule(ruleValue, _FixedZone(offsetFrom), isDate: false),
      [for (final value in part.values('RDATE')) wall(value)],
    );
  }

  final DateTime start;
  final Duration offsetFrom;
  final Duration offsetTo;
  final RecurrenceRule? rule;
  final List<DateTime> dates;

  /// The latest onset at or before [wall], null when there is none.
  DateTime? onsetAtOrBefore(DateTime wall) {
    if (wall.isBefore(start)) return null;
    var latest = start;
    // One at a time, never collected: a rule can give millions of onsets.
    // Whether there was any.
    bool take(Iterable<DateTime> onsets) {
      var any = false;
      for (final onset in onsets) {
        any = true;
        if (!onset.isAfter(wall) && onset.isAfter(latest)) latest = onset;
      }
      return any;
    }

    take(dates);
    if (rule case final rule?) {
      Iterable<DateTime> onsets(DateTime? after) => rule.getInstances(
            start: start,
            after: after != null && after.isAfter(start) ? after : null,
            before: wall,
            includeBefore: true,
          );
      // Rules often start centuries back: look at the last two years first.
      if (!take(onsets(wall.subtract(const Duration(days: 731))))) {
        take(onsets(null));
      }
    }
    return latest;
  }
}

/// A zone as the store describes it, for an id the tz database does not know.
class _DescribedZone implements _Zone {
  _DescribedZone(this.observances);

  final List<_Observance> observances;

  Duration _offsetAt(DateTime wall) {
    DateTime? latest;
    Duration? offset;
    for (final observance in observances) {
      final onset = observance.onsetAtOrBefore(wall);
      if (onset != null && (latest == null || onset.isAfter(latest))) {
        latest = onset;
        offset = observance.offsetTo;
      }
    }
    return offset ??
        observances
            .reduce((a, b) => a.start.isBefore(b.start) ? a : b)
            .offsetFrom;
  }

  @override
  DateTime instantOf(DateTime wall) => wall.subtract(_offsetAt(wall));

  @override
  DateTime wallOf(DateTime instant) =>
      instant.add(_offsetAt(instant.add(_offsetAt(instant))));
}

/// The tz database's zone for [id], which may carry a prefix of its own, as in
/// `/freeassociation.sourceforge.net/Europe/Berlin`.
tz.Location? _tzLocation(String id) {
  final parts = id.split('/');
  return placeTimeZoneLocation(id) ??
      [3, 2, 1]
          .where((count) => count < parts.length)
          .map((count) => placeTimeZoneLocation(
              parts.sublist(parts.length - count).join('/')))
          .nonNulls
          .firstOrNull;
}

/// The zones of one read.
class _Zones {
  _Zones(this.texts);

  final Map<String, String> texts;
  final Map<String, _Zone> _known = {};

  _Zone zone(String id) => _known[id] ??= _find(id);

  _Zone _find(String id) {
    final location = _tzLocation(id);
    if (location != null) return _DatabaseZone(location);
    final observances = [
      for (final root in _parse(texts[id] ?? ''))
        for (final zone in [root, ...root.children])
          if (zone.name == 'VTIMEZONE')
            for (final part in zone.children) _Observance.read(part),
    ];
    if (observances.isEmpty) throw const FormatException('Unknown time zone');
    return _DescribedZone(observances);
  }
}

// Values.

/// A `DATE` or `DATE-TIME` value.
class _Time {
  const _Time(this.wall, this.zone, {required this.isDate});

  final DateTime wall;
  final _Zone zone;
  final bool isDate;

  /// In UTC.
  DateTime get instant => zone.instantOf(wall);
}

final _dateTimePattern =
    RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z)?)?$');

/// The wall-clock fields of [value], whether it is a date, and whether it is
/// in UTC.
(DateTime, bool isDate, bool isUtc) _readWall(String value) {
  final match = _dateTimePattern.firstMatch(value.trim());
  if (match == null) throw const FormatException('Not a date or time');
  int field(int group) => int.parse(match.group(group) ?? '0');
  return (
    DateTime.utc(field(1), field(2), field(3), field(4), field(5), field(6)),
    match.group(4) == null,
    match.group(7) != null,
  );
}

_Time _readTime(String value, String? zoneId, _Zones zones) {
  final (wall, isDate, isUtc) = _readWall(value);
  final _Zone zone = isUtc
      ? _utcZone
      : isDate || zoneId == null
          ? const _LocalZone()
          : zones.zone(zoneId);
  return _Time(wall, zone, isDate: isDate);
}

final _offsetPattern = RegExp(r'^([+-])(\d{2})(\d{2})(\d{2})?$');

Duration _readOffset(String value) {
  final match = _offsetPattern.firstMatch(value.trim());
  if (match == null) throw const FormatException('Not a UTC offset');
  int field(int group) => int.parse(match.group(group) ?? '0');
  final offset =
      Duration(hours: field(2), minutes: field(3), seconds: field(4));
  return match[1] == '-' ? -offset : offset;
}

/// Whether the rule [value] may be handed to `rrule`: daily or slower, and
/// moving forward.
///
/// `rrule` can loop for ever on a shorter frequency, and on an interval below 1,
/// which it refuses only with an `assert` that a release build drops.
@visibleForTesting
bool isExpandableRule(String value) {
  for (final part in value.toUpperCase().split(';')) {
    final [name, ...rest] = part.split('=');
    final setting = rest.join('=');
    if (name == 'FREQ' &&
        !const ['DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'].contains(setting)) {
      return false;
    }
    if (name == 'INTERVAL' && (int.tryParse(setting) ?? 0) < 1) return false;
  }
  return true;
}

/// An `RRULE`, its `UNTIL` on the clock of [zone], as `rrule` compares it.
RecurrenceRule _readRule(String value, _Zone zone, {required bool isDate}) {
  if (!isExpandableRule(value)) {
    throw const FormatException('Unsupported repeat rule');
  }
  final parts = <String>[];
  for (var part in value.toUpperCase().split(';')) {
    // `rrule` knows only weeks that start on Monday.
    if (part.startsWith('WKST=') && part != 'WKST=MO') continue;
    if (part.startsWith('UNTIL=')) {
      var (until, untilIsDate, isUtc) = _readWall(part.substring(6));
      if (isUtc) until = zone.wallOf(until);
      // A date as the end of a timed series includes that day.
      if (untilIsDate && !isDate) {
        until = until.add(const Duration(hours: 23, minutes: 59, seconds: 59));
      }
      String two(int field) => '$field'.padLeft(2, '0');
      part = 'UNTIL=${'${until.year}'.padLeft(4, '0')}${two(until.month)}'
          '${two(until.day)}T${two(until.hour)}${two(until.minute)}'
          '${two(until.second)}';
    }
    parts.add(part);
  }
  final rule = RecurrenceRule.fromString('RRULE:${parts.join(';')}');
  // `rrule` keeps repeated values, and with `BYSETPOS` builds every
  // combination of these three lists before it gives the first occurrence.
  if (rule.byHours.length > 24 ||
      rule.byMinutes.length > 60 ||
      rule.bySeconds.length > 60) {
    throw const FormatException('Unsupported repeat rule');
  }
  return rule;
}

final _durationPattern = RegExp(
    r'^\+?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$');

/// A `DURATION`: days are counted on the zone's clock, the rest is exact.
class _Length {
  const _Length({this.days = 0, this.exact = Duration.zero});

  factory _Length.parse(String value) {
    final match = _durationPattern.firstMatch(value.trim());
    if (match == null) throw const FormatException('Not a duration');
    int field(int group) => int.parse(match.group(group) ?? '0');
    return _Length(
      days: field(1) * 7 + field(2),
      exact: Duration(hours: field(3), minutes: field(4), seconds: field(5)),
    );
  }

  /// Whole days between dates, so a clock change does not move the end.
  factory _Length.between(_Time start, _Time end) => start.isDate
      ? _Length(days: end.wall.difference(start.wall).inDays)
      : _Length(exact: end.instant.difference(start.instant));

  final int days;
  final Duration exact;

  /// The instant this long after [start], in UTC.
  DateTime after(_Time start) => start.zone
      .instantOf(start.wall.add(Duration(days: days)))
      .add(exact);
}

final _textEscape = RegExp(r'\\(.)');

String _unescape(String text) => text.replaceAllMapped(_textEscape,
    (match) => match[1] == 'n' || match[1] == 'N' ? '\n' : match[1]!);

// Events.

class _Event {
  _Event._(this.component, this.start, this.length, this.zones);

  factory _Event.read(_Component component, _Zones zones) {
    _Time time(_Property property) =>
        _readTime(property.value, property.parameters['TZID'], zones);

    final startProperty = component.property('DTSTART');
    if (startProperty == null) throw const FormatException('No start');
    final start = time(startProperty);

    final _Length length;
    final endProperty = component.property('DTEND');
    final durationProperty = component.property('DURATION');
    if (endProperty != null) {
      length = _Length.between(start, time(endProperty));
    } else if (durationProperty != null) {
      length = _Length.parse(durationProperty.value);
    } else {
      length = _Length(days: start.isDate ? 1 : 0);
    }
    return _Event._(component, start, length, zones);
  }

  final _Component component;
  final _Time start;
  final _Length length;
  final _Zones zones;

  String get uid => component.property('UID')?.value ?? '';

  String get title => _unescape(component.property('SUMMARY')?.value ?? '');

  bool get isCancelled =>
      component.property('STATUS')?.value.toUpperCase() == 'CANCELLED';

  bool isDeclinedBy(String? email) {
    if (email == null || email.isEmpty) return false;
    final address = 'mailto:${email.toLowerCase()}';
    return component.properties.any((property) =>
        property.name == 'ATTENDEE' &&
        property.value.toLowerCase() == address &&
        property.parameters['PARTSTAT']?.toUpperCase() == 'DECLINED');
  }

  /// The instant of the occurrence of a series that this event stands in for,
  /// null when it stands in for none or that cannot be read.
  DateTime? get replaces {
    final property = component.property('RECURRENCE-ID');
    if (property == null) return null;
    try {
      return _readTime(property.value, property.parameters['TZID'], zones)
          .instant;
    } on Object {
      return null;
    }
  }

  /// When this event takes place, as start and end in UTC. A series gives the
  /// occurrences that can overlap [from]..[to], less those [replaced].
  Iterable<(DateTime, DateTime)> occurrences({
    required DateTime from,
    required DateTime to,
    required Set<DateTime> replaced,
  }) {
    final own = (start.instant, length.after(start));
    final rules = component.values('RRULE');
    final added = component.properties.where((p) => p.name == 'RDATE');
    // An event that stands in for an occurrence happens once, as written.
    if (component.property('RECURRENCE-ID') != null ||
        (rules.isEmpty && added.isEmpty)) {
      return [own];
    }

    final found = <DateTime, DateTime>{own.$1: own.$2};
    void add(_Time time, _Length length) =>
        found[time.instant] = length.after(time);

    for (final property in added) {
      final zoneId = property.parameters['TZID'];
      for (final value in property.value.split(',')) {
        // A period gives its own end, or how long it lasts.
        final period = value.split('/');
        final time = _readTime(period.first, zoneId, zones);
        add(
          time,
          period.length < 2
              ? length
              : period[1].contains('P')
                  ? _Length.parse(period[1])
                  : _Length.between(
                      time, _readTime(period[1], zoneId, zones)),
        );
      }
    }

    // `rrule` works on wall-clock times: expand on the event's own clock, with
    // room to spare on both sides, and convert each occurrence.
    const spare = Duration(days: 2);
    final after = start.zone
        .wallOf(from.toUtc())
        .subtract(Duration(days: length.days) + length.exact + spare);
    final before = start.zone.wallOf(to.toUtc()).add(spare);
    if (!before.isBefore(start.wall)) {
      for (final value in rules) {
        final rule = _readRule(value, start.zone, isDate: start.isDate);
        for (final wall in rule.getInstances(
          start: start.wall,
          after: after.isBefore(start.wall) ? null : after,
          before: before,
        )) {
          add(_Time(wall, start.zone, isDate: start.isDate), length);
          // Given up on here, before it fills the memory.
          if (found.length > _expansionLimit) {
            throw const FormatException('Too many occurrences');
          }
        }
      }
    }

    for (final property
        in component.properties.where((p) => p.name == 'EXDATE')) {
      for (final value in property.value.split(',')) {
        found.remove(
            _readTime(value, property.parameters['TZID'], zones).instant);
      }
    }
    replaced.forEach(found.remove);
    return [for (final MapEntry(:key, :value) in found.entries) (key, value)];
  }
}
