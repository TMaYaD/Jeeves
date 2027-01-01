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
  Map<String, String> timeZoneTexts = const {},
}) =>
    icalEventsWithin(
      texts,
      from: from ?? _from,
      to: to ?? _to,
      calendarId: 'work',
      ownEmail: ownEmail,
      timeZoneTexts: timeZoneTexts,
    );

/// The start of each event read over March and April 2030, in order.
List<DateTime> _starts(List<String> texts) => (_read(texts,
        from: DateTime(2030, 3, 1), to: DateTime(2030, 5, 1))
      ..sort((a, b) => a.start.compareTo(b.start)))
    .map((e) => e.start)
    .toList();

/// Local 09:00 on each of [days] of March 2030 (a day past 31 is in April).
List<DateTime> _nineOn(List<int> days) =>
    [for (final day in days) DateTime(2030, 3, day, 9)];

/// A repeating event at 09:00 local, first on [day] of March 2030.
String _repeating(int day, String rule, [List<String> more = const []]) =>
    _vevent([
      'DTSTART:203003${'$day'.padLeft(2, '0')}T090000',
      'DTEND:203003${'$day'.padLeft(2, '0')}T100000',
      'RRULE:$rule',
      ...more,
    ]);

/// The numbers below [count], as a `BY…` list.
String _upTo(int count) => List.generate(count, (i) => i).join(',');

/// A zone as Outlook writes it: its own name, rules starting in 1601.
const _outlookZone = 'W. Europe Standard Time';
const _outlookZoneText = 'BEGIN:VTIMEZONE\r\n'
    'TZID:$_outlookZone\r\n'
    'BEGIN:STANDARD\r\n'
    'DTSTART:16010101T030000\r\n'
    'TZOFFSETFROM:+0200\r\n'
    'TZOFFSETTO:+0100\r\n'
    'RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10\r\n'
    'END:STANDARD\r\n'
    'BEGIN:DAYLIGHT\r\n'
    'DTSTART:16010101T020000\r\n'
    'TZOFFSETFROM:+0100\r\n'
    'TZOFFSETTO:+0200\r\n'
    'RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=3\r\n'
    'END:DAYLIGHT\r\n'
    'END:VTIMEZONE\r\n';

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

  group('repeating events', () {
    test('daily, up to its COUNT', () {
      expect(
        _starts([_repeating(15, 'FREQ=DAILY;COUNT=3')]),
        _nineOn([15, 16, 17]),
      );
    });

    test('weekly on two days', () {
      expect(
        _starts([_repeating(11, 'FREQ=WEEKLY;BYDAY=MO,TH;COUNT=4')]),
        _nineOn([11, 14, 18, 21]),
      );
    });

    test('monthly on the second Tuesday', () {
      expect(
        _starts([_repeating(12, 'FREQ=MONTHLY;BYDAY=2TU')]),
        _nineOn([12, 40]),
      );
    });

    test('the start counts even where the rule does not give it', () {
      expect(
        _starts([_repeating(15, 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20300320')]),
        _nineOn([15, 18]),
      );
    });

    test('a UTC UNTIL still gives the last day in a zone ahead of UTC', () {
      final text = _vevent([
        'DTSTART;TZID=Pacific/Auckland:20300315T090000',
        'RRULE:FREQ=DAILY;UNTIL=20300316T200000Z',
      ]);

      // 09:00 on the 17th in Auckland (UTC+13) is 20:00 UTC on the 16th.
      expect(_starts([text]), [_utc(14, 20), _utc(15, 20), _utc(16, 20)]);
    });

    test('a meeting keeps its time of day across a clock change', () {
      final text = _vevent([
        'DTSTART;TZID=Europe/Berlin:20300322T090000',
        'RRULE:FREQ=WEEKLY;COUNT=3',
      ]);

      expect(_starts([text]), [
        _utc(22, 8),
        _utc(29, 8),
        DateTime.utc(2030, 4, 5, 7).toLocal(),
      ]);
    });

    test('a series that began years ago is read today', () {
      final text = _vevent([
        'DTSTART:20200103T090000',
        'RRULE:FREQ=WEEKLY',
      ]);

      expect(
        _read([text], from: DateTime(2030, 3, 15), to: DateTime(2030, 3, 16))
            .single
            .start,
        DateTime(2030, 3, 15, 9),
      );
    });

    test('an all-day series covers each day', () {
      final events = _read([
        _vevent([
          'DTSTART;VALUE=DATE:20300315',
          'RRULE:FREQ=DAILY;UNTIL=20300316',
        ]),
      ]);

      expect(events.map((e) => (e.start, e.end, e.isAllDay)), [
        (DateTime(2030, 3, 15), DateTime(2030, 3, 16), true),
        (DateTime(2030, 3, 16), DateTime(2030, 3, 17), true),
      ]);
    });

    test('EXDATE removes occurrences, RDATE adds them', () {
      final text = _repeating(15, 'FREQ=DAILY;COUNT=4', [
        'EXDATE:20300316T090000,20300317T090000',
        'RDATE:20300325T090000',
      ]);

      expect(_starts([text]), _nineOn([15, 18, 25]));
    });

    String changed(String recurrenceId, List<String> lines) =>
        _vevent(['RECURRENCE-ID:$recurrenceId', ...lines]);

    test('an occurrence moved into the range is there, one moved out is not',
        () {
      final texts = [
        _repeating(14, 'FREQ=DAILY;COUNT=3'),
        // The 14th moves to the 20th, the 20th is not otherwise in the series.
        changed('20300314T090000', ['DTSTART:20300320T120000']),
      ];

      expect(
        _read(texts, from: DateTime(2030, 3, 14), to: DateTime(2030, 3, 15)),
        isEmpty,
      );
      expect(
        _read(texts, from: DateTime(2030, 3, 20), to: DateTime(2030, 3, 21))
            .single
            .start,
        DateTime(2030, 3, 20, 12),
      );
    });

    test('a cancelled or declined occurrence is left out', () {
      final texts = [
        _repeating(14, 'FREQ=DAILY;COUNT=3'),
        changed('20300314T090000',
            ['DTSTART:20300314T090000', 'STATUS:CANCELLED']),
        changed('20300315T090000', [
          'DTSTART:20300315T090000',
          'ATTENDEE;PARTSTAT=DECLINED:mailto:me@example.org',
        ]),
      ];

      expect(
        _read(texts, ownEmail: 'me@example.org').map((e) => e.start),
        _nineOn([16]),
      );
    });

    test('an occurrence moved to the time of another leaves both', () {
      final events = _read([
        _repeating(14, 'FREQ=DAILY;COUNT=2'),
        // The 14th moves to where the 15th is, and lasts longer.
        changed('20300314T090000', [
          'DTSTART:20300315T090000',
          'DTEND:20300315T120000',
        ]),
      ]);

      expect(events.map((e) => e.start), _nineOn([15, 15]));
      expect(
        events.map((e) => e.end),
        unorderedEquals(
            [DateTime(2030, 3, 15, 10), DateTime(2030, 3, 15, 12)]),
      );
      // The timeline keys its blocks by id.
      expect(events.map((e) => e.id).toSet(), hasLength(2));
    });

    test('an occurrence handed over twice is one event', () {
      final override = changed('20300314T090000', ['DTSTART:20300314T110000']);

      expect(_read([override, override]), hasLength(1));
    });

    test('a week that starts on Sunday does not lose the series', () {
      expect(
        _starts([_repeating(15, 'FREQ=WEEKLY;WKST=SU;COUNT=2')]),
        _nineOn([15, 22]),
      );
    });

    test('a rule that cannot be understood does not hide other events', () {
      final events = _read([
        _repeating(15, 'FREQ=SOMETIMES'),
        _vevent(uid: 'good', ['DTSTART:20300315T090000']),
      ]);

      expect(events.map((e) => e.id.split(':')[1]), ['good']);
    });
  });

  group('a zone the store has to describe', () {
    CalendarEvent read(String start) => _read(
          [
            _vevent(['DTSTART;TZID=$_outlookZone:$start']),
          ],
          from: DateTime(2030),
          to: DateTime(2031),
          timeZoneTexts: {_outlookZone: _outlookZoneText},
        ).single;

    test('is read in summer', () {
      expect(read('20300715T090000').start,
          DateTime.utc(2030, 7, 15, 7).toLocal());
    });

    test('is read in winter', () {
      expect(read('20300115T090000').start,
          DateTime.utc(2030, 1, 15, 8).toLocal());
      expect(read('20301115T090000').start,
          DateTime.utc(2030, 11, 15, 8).toLocal());
    });

    test('keeps a series on its clock', () {
      final events = _read(
        [
          _vevent([
            'DTSTART;TZID=$_outlookZone:20300329T090000',
            'RRULE:FREQ=WEEKLY;UNTIL=20300405T070000Z',
          ]),
        ],
        from: DateTime(2030, 3, 1),
        to: DateTime(2030, 5, 1),
        timeZoneTexts: {_outlookZone: _outlookZoneText},
      );

      expect(events.map((e) => e.start), [
        _utc(29, 8),
        DateTime.utc(2030, 4, 5, 7).toLocal(),
      ]);
    });
  });

  test('only daily, weekly, monthly and yearly rules that move forward are '
      'expanded', () {
    for (final rule in [
      'FREQ=DAILY',
      'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO',
      'freq=monthly;interval=1',
      'FREQ=YEARLY;COUNT=3',
    ]) {
      expect(isExpandableRule(rule), isTrue, reason: rule);
    }
    for (final rule in [
      'FREQ=SECONDLY',
      'FREQ=MINUTELY',
      'FREQ=HOURLY;INTERVAL=24;BYHOUR=5',
      'FREQ=DAILY;INTERVAL=0',
      'FREQ=DAILY;interval=0',
      'FREQ=DAILY;INTERVAL=+0',
      'FREQ=DAILY;INTERVAL=-1',
      'FREQ=DAILY;INTERVAL=',
      'FREQ=DAILY;INTERVAL=1;INTERVAL=0',
      'FREQ=DAILY;FREQ=SECONDLY',
    ]) {
      expect(isExpandableRule(rule), isFalse, reason: rule);
    }
  });

  test('an event with more than 100 occurrences in the range is left out', () {
    String daily(int count, String uid) => _vevent([
          'DTSTART:20300301T090000',
          'DURATION:PT1H',
          'RRULE:FREQ=DAILY;COUNT=$count',
        ], uid: uid);
    final read = _read(
      [daily(100, 'kept'), daily(101, 'dropped')],
      from: DateTime(2030, 3, 1),
      to: DateTime(2030, 8, 1),
    );

    expect(read, hasLength(100));
    expect(read.map((e) => e.id), everyElement(startsWith('work:kept:')));
  });

  test('a series whose expansion passes 1,000 occurrences is given up on', () {
    // One occurrence in the minute read, thousands in the days around it.
    final everyMinute = 'FREQ=DAILY;BYHOUR=${_upTo(24)};BYMINUTE=${_upTo(60)}';
    final read = _read(
      [
        _vevent(['DTSTART:20300301T000000', 'RRULE:$everyMinute'],
            uid: 'dropped'),
        _vevent(['DTSTART:20300315T120000'], uid: 'kept'),
      ],
      from: DateTime(2030, 3, 15, 12),
      to: DateTime(2030, 3, 15, 12, 1),
    );

    expect(read.map((e) => e.id), [startsWith('work:kept:')]);
  });

  test('an event with a UID longer than 1,000 characters is left out', () {
    final read = _read([
      _vevent(['DTSTART:20300315T090000'], uid: 'k' * 1000),
      _vevent(['DTSTART:20300315T100000'], uid: 'd' * 1001),
    ]);

    expect(read.map((e) => e.start), [DateTime(2030, 3, 15, 9)]);
  });

  test('a rule that repeats a value in a list is left out', () {
    String zeros(int count) => List.filled(count, '0').join(',');
    final read = _read([
      for (final (name, size) in [
        ('BYHOUR', 25),
        ('BYMINUTE', 61),
        ('BYSECOND', 61),
      ])
        _vevent(
          ['DTSTART:20300315T090000', 'RRULE:FREQ=DAILY;$name=${zeros(size)}'],
          uid: name,
        ),
      _vevent(['DTSTART:20300315T100000'], uid: 'kept'),
    ]);

    expect(read.map((e) => e.id), [startsWith('work:kept:')]);
  });

  test('a zone rule that ended long ago still gives its last onset', () {
    // The yearly part last began in 2000, after the other part's one onset;
    // its own start is before it.
    const zone = 'BEGIN:VTIMEZONE\r\n'
        'TZID:Somewhere\r\n'
        'BEGIN:STANDARD\r\n'
        'DTSTART:19600101T000000\r\n'
        'TZOFFSETFROM:+0000\r\n'
        'TZOFFSETTO:+0500\r\n'
        'RRULE:FREQ=YEARLY;UNTIL=20000101T000000Z\r\n'
        'END:STANDARD\r\n'
        'BEGIN:DAYLIGHT\r\n'
        'DTSTART:19700101T000000\r\n'
        'TZOFFSETFROM:+0000\r\n'
        'TZOFFSETTO:+0100\r\n'
        'END:DAYLIGHT\r\n'
        'END:VTIMEZONE\r\n';
    final read = _read(
      [
        _vevent(['DTSTART;TZID=Somewhere:20300315T140000']),
      ],
      timeZoneTexts: {'Somewhere': zone},
    );

    expect(read.single.start, _utc(15, 9));
  });

  test('no more than 500 events are returned, the earliest first', () {
    final read = _read([
      for (var i = 599; i >= 0; i--)
        _vevent([
          'DTSTART:20300315T${'${i ~/ 60}'.padLeft(2, '0')}'
              '${'${i % 60}'.padLeft(2, '0')}00',
          'DURATION:PT1M',
        ], uid: '$i'),
    ]);

    expect(read, hasLength(500));
    expect(read.first.start, DateTime(2030, 3, 15));
    expect(read.last.start, DateTime(2030, 3, 15, 8, 19));
  });
}
