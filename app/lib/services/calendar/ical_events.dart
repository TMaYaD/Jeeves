/// Events from iCalendar (RFC 5545) text, as a calendar store hands it out.
///
/// Pure: no store, no bus. Nothing here prints or rethrows: an error message
/// can carry an event's fields. An event that cannot be understood is left out.
library;

import 'package:timezone/timezone.dart' as tz;

import '../../models/place_time_zone.dart';
import 'calendar_types.dart';

/// Time zone ids in [texts] that the tz database does not know.
Set<String> unknownTimeZoneIds(Iterable<String> texts) => {
      for (final event in _eventsIn(texts))
        for (final property in event.properties)
          if (property.parameters['TZID'] case final id?)
            if (_tzLocation(id) == null) id,
    };

/// The events in [texts] that overlap [from]..[to], in local time.
///
/// Each text is a bare `VEVENT` or a `VCALENDAR` with several. Cancelled
/// events are left out, as are those the attendee with [ownEmail] declined.
List<CalendarEvent> icalEventsWithin(
  Iterable<String> texts, {
  required DateTime from,
  required DateTime to,
  required String calendarId,
  String? ownEmail,
}) {
  final found = <CalendarEvent>[];
  for (final component in _eventsIn(texts)) {
    try {
      final event = _Event.read(component);
      if (event.isCancelled || event.isDeclinedBy(ownEmail)) continue;
      final start = event.start.instant;
      final end = event.endFor(event.start);
      if (!_overlaps(start, end, from, to)) continue;
      found.add(CalendarEvent(
        id: '$calendarId:${event.uid}:${start.millisecondsSinceEpoch}',
        title: event.title,
        start: start.toLocal(),
        end: end.toLocal(),
        isAllDay: event.start.isDate,
      ));
    } on Object {
      // Not printed or rethrown: it may hold an event field.
      continue;
    }
  }
  return found;
}

bool _overlaps(DateTime start, DateTime end, DateTime from, DateTime to) =>
    start.isBefore(to) &&
    (end.isAfter(from) || (start == end && !start.isBefore(from)));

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
}

class _UtcZone implements _Zone {
  const _UtcZone();

  @override
  DateTime instantOf(DateTime wall) => wall;
}

class _LocalZone implements _Zone {
  const _LocalZone();

  @override
  DateTime instantOf(DateTime wall) => DateTime(wall.year, wall.month,
          wall.day, wall.hour, wall.minute, wall.second)
      .toUtc();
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

_Time _readTime(String value, String? zoneId) {
  final match = _dateTimePattern.firstMatch(value.trim());
  if (match == null) throw const FormatException('Not a date or time');
  int field(int group) => int.parse(match.group(group) ?? '0');
  final wall = DateTime.utc(
      field(1), field(2), field(3), field(4), field(5), field(6));
  final isDate = match.group(4) == null;
  final _Zone zone;
  if (match.group(7) != null) {
    zone = const _UtcZone();
  } else if (isDate || zoneId == null) {
    zone = const _LocalZone();
  } else {
    final location = _tzLocation(zoneId);
    if (location == null) throw const FormatException('Unknown time zone');
    zone = _DatabaseZone(location);
  }
  return _Time(wall, zone, isDate: isDate);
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
  _Event._(this.component, this.start, this.length);

  factory _Event.read(_Component component) {
    _Time time(_Property property) =>
        _readTime(property.value, property.parameters['TZID']);

    final startProperty = component.property('DTSTART');
    if (startProperty == null) throw const FormatException('No start');
    final start = time(startProperty);

    final _Length length;
    final endProperty = component.property('DTEND');
    final durationProperty = component.property('DURATION');
    if (endProperty != null) {
      final end = time(endProperty);
      // Whole days between dates, so a clock change does not move the end.
      length = start.isDate
          ? _Length(days: end.wall.difference(start.wall).inDays)
          : _Length(exact: end.instant.difference(start.instant));
    } else if (durationProperty != null) {
      length = _Length.parse(durationProperty.value);
    } else {
      length = _Length(days: start.isDate ? 1 : 0);
    }
    return _Event._(component, start, length);
  }

  final _Component component;
  final _Time start;
  final _Length length;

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

  /// The end of the occurrence that starts at [occurrence], in UTC.
  DateTime endFor(_Time occurrence) => length.after(occurrence);
}
