import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/calendar/calendar_types.dart';
import 'package:jeeves/services/calendar/ical_events.dart';

/// Wide enough that no zone the test machine is in moves an event out of it.
final _from = DateTime(2030, 3, 14);
final _to = DateTime(2030, 3, 18);

String _vevent(List<String> lines, {String uid = 'a'}) =>
    ['BEGIN:VEVENT', 'UID:$uid', ...lines, 'END:VEVENT', ''].join('\r\n');

List<CalendarEvent> _read(
  List<String> texts, {
  DateTime? from,
  DateTime? to,
  String? ownEmail,
}) =>
    icalEventsWithin(
      texts,
      from: from ?? _from,
      to: to ?? _to,
      calendarId: 'work',
      ownEmail: ownEmail,
    );

CalendarEvent _single(List<String> lines) => _read([_vevent(lines)]).single;

DateTime _utc(int day, int hour, [int minute = 0]) =>
    DateTime.utc(2030, 3, day, hour, minute).toLocal();

void main() {
  test('a UTC time is read as that instant, in local time', () {
    final event = _single([
      'SUMMARY:Standup',
      'DTSTART:20300315T090000Z',
      'DTEND:20300315T093000Z',
    ]);

    expect(event.title, 'Standup');
    expect(event.start, _utc(15, 9));
    expect(event.start.isUtc, isFalse);
    expect(event.end, _utc(15, 9, 30));
    expect(event.isAllDay, isFalse);
    expect(event.id, 'work:a:${_utc(15, 9).millisecondsSinceEpoch}');
  });

  test("a time with no zone is the device's local time", () {
    final event = _single([
      'DTSTART:20300315T090000',
      'DTEND:20300315T100000',
    ]);

    expect(event.start, DateTime(2030, 3, 15, 9));
    expect(event.end, DateTime(2030, 3, 15, 10));
    expect(event.title, '');
  });

  test('a TZID time is read in that zone', () {
    final event = _single([
      'DTSTART;TZID=Europe/Berlin:20300315T090000',
      'DTEND;TZID=America/New_York:20300315T050000',
    ]);

    expect(event.start, _utc(15, 8));
    expect(event.end, _utc(15, 9));
  });

  test("the store's long form of a zone id is understood", () {
    const id = '/freeassociation.sourceforge.net/Europe/Berlin';
    final text = _vevent([
      'DTSTART;TZID=$id:20300315T090000',
      'DTEND;TZID="$id":20300315T100000',
    ]);

    expect(_read([text]).single.start, _utc(15, 8));
    expect(unknownTimeZoneIds([text]), isEmpty);
  });

  test('an all-day event covers its days, the end date excluded', () {
    final event = _single([
      'DTSTART;VALUE=DATE:20300315',
      'DTEND;VALUE=DATE:20300317',
    ]);

    expect(event.isAllDay, isTrue);
    expect(event.start, DateTime(2030, 3, 15));
    expect(event.end, DateTime(2030, 3, 17));
  });

  test('an all-day event with no end lasts one day', () {
    final event = _single(['DTSTART;VALUE=DATE:20300315']);

    expect(event.end, DateTime(2030, 3, 16));
  });

  test('a duration gives the end', () {
    final event = _single([
      'DTSTART:20300315T090000Z',
      'DURATION:P1DT1H15M',
    ]);

    expect(event.end, _utc(16, 10, 15));
  });

  test('a timed event with no end has no length', () {
    final event = _single(['DTSTART:20300315T090000Z']);

    expect(event.end, event.start);
  });

  test('folded lines are joined and titles are unescaped', () {
    final event = _single([
      r'SUMMARY;LANGUAGE="en:GB":Plan\, review\; and a very',
      r'  long title\\with a\nsecond line',
      'DTSTART:2030031',
      '\t5T090000Z',
    ]);

    expect(event.title,
        'Plan, review; and a very long title\\with a\nsecond line');
    expect(event.start, _utc(15, 9));
  });

  test('only events that overlap the range are returned', () {
    final events = _read(
      [
        _vevent(uid: 'before', [
          'DTSTART:20300314T220000',
          'DTEND:20300315T000000',
        ]),
        _vevent(uid: 'across', [
          'DTSTART:20300314T230000',
          'DTEND:20300315T010000',
        ]),
        _vevent(uid: 'after', [
          'DTSTART:20300316T000000',
          'DTEND:20300316T010000',
        ]),
      ],
      from: DateTime(2030, 3, 15),
      to: DateTime(2030, 3, 16),
    );

    expect(events.map((e) => e.id.split(':')[1]), ['across']);
    expect(events.single.start, DateTime(2030, 3, 14, 23));
  });

  test('a calendar with several events is read, an alarm inside ignored', () {
    final events = _read([
      'BEGIN:VCALENDAR\r\n'
          '${_vevent(uid: 'a', [
            'SUMMARY:First',
            'DTSTART:20300315T090000Z',
            'BEGIN:VALARM',
            'SUMMARY:Alarm text',
            'END:VALARM',
          ])}'
          '${_vevent(uid: 'b', ['SUMMARY:Second', 'DTSTART:20300315T100000Z'])}'
          'END:VCALENDAR\r\n',
    ]);

    expect(events.map((e) => e.title), ['First', 'Second']);
  });

  test('a cancelled event is left out', () {
    expect(
      _read([
        _vevent(['DTSTART:20300315T090000Z', 'STATUS:CANCELLED']),
      ]),
      isEmpty,
    );
  });

  test('an event the user declined is left out, one another person declined '
      'is kept', () {
    final texts = [
      _vevent(uid: 'mine', [
        'DTSTART:20300315T090000Z',
        'ATTENDEE;PARTSTAT=DECLINED:mailto:Me@Example.org',
      ]),
      _vevent(uid: 'theirs', [
        'DTSTART:20300315T100000Z',
        'ATTENDEE;PARTSTAT=ACCEPTED:mailto:me@example.org',
        'ATTENDEE;CN="Them; there";PARTSTAT=DECLINED:mailto:them@example.org',
      ]),
    ];

    final events = _read(texts, ownEmail: 'me@example.org');

    expect(events.map((e) => e.id.split(':')[1]), ['theirs']);
    expect(_read(texts), hasLength(2));
    expect(_read(texts, ownEmail: ''), hasLength(2));
  });

  test('an event that cannot be understood is left out, the others stay', () {
    final events = _read([
      _vevent(uid: 'broken', ['DTSTART:tomorrow']),
      _vevent(uid: 'no-start', ['SUMMARY:No start']),
      'not iCalendar at all',
      _vevent(uid: 'good', ['DTSTART:20300315T090000Z']),
    ]);

    expect(events.map((e) => e.id.split(':')[1]), ['good']);
  });

  test('a zone the tz database does not know is reported, and its event is '
      'left out', () {
    final texts = [
      _vevent(['DTSTART;TZID=W. Europe Standard Time:20300315T090000']),
    ];

    expect(unknownTimeZoneIds(texts), {'W. Europe Standard Time'});
    expect(_read(texts), isEmpty);
  });
}
