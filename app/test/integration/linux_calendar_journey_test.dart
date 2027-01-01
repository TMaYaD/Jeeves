/// The desktop's calendar on the day timeline on Linux (issue #1496): the real
/// source, over a real bus, to a store of the test's own.
///
/// Plain `test`: the bus needs real time. Drawing the events is
/// `calendar_timeline_journey_test.dart`'s.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/services/calendar/calendar_types.dart';
import 'package:jeeves/services/calendar/ical_isolate.dart';
import 'package:jeeves/services/calendar/linux_calendar_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_calendar_server.dart';

/// Short, so that a rule that runs too long does not hold the tests up.
const _shortTimeLimit = Duration(seconds: 3);

final _now = DateTime(2030, 3, 15, 9);
final _from = DateTime(2030, 3, 15);
final _to = DateTime(2030, 3, 16);

String _vevent(String uid, List<String> lines) =>
    ['BEGIN:VEVENT', 'UID:$uid', ...lines, 'END:VEVENT', ''].join('\r\n');

String _timed(String uid, String title, String start,
        [List<String> more = const []]) =>
    _vevent(uid, ['SUMMARY:$title', 'DTSTART:$start', 'DURATION:PT1H', ...more]);

/// A zone whose one rule is [rule].
String _zone(String rule) => [
      'BEGIN:VTIMEZONE',
      'TZID:Somewhere',
      'BEGIN:STANDARD',
      'DTSTART:19700101T000000',
      'TZOFFSETFROM:+0000',
      'TZOFFSETTO:+0000',
      'RRULE:$rule',
      'END:STANDARD',
      'END:VTIMEZONE',
      '',
    ].join('\r\n');

/// Repeating events that cannot be expanded in reasonable time or space, each
/// with the start of its series.
const _runawayRules = {
  'FREQ=SECONDLY': '20300314T100000',
  'FREQ=HOURLY;INTERVAL=24;BYHOUR=5': '20300314T100000',
  'FREQ=MINUTELY': '20000101T100000',
  'FREQ=DAILY;INTERVAL=0': '20300314T100000',
  'FREQ=DAILY;INTERVAL=2': '00010101T100000',
  'FREQ=DAILY;BYMONTH=2;BYMONTHDAY=30': '20300314T100000',
  'FREQ=DAILY;BYHOUR=$_hours;BYMINUTE=$_sixty;BYSECOND=$_sixty':
      '20300314T100000',
  _endlessRule: '00010101T100000',
};
/// A daily rule, so it is expanded, giving every second: as a time zone's rule
/// no machine finishes it.
const _endlessRule = 'FREQ=DAILY;INTERVAL=1;BYHOUR=$_hours;BYMINUTE=$_sixty;'
    'BYSECOND=$_sixty';

const _hours = '0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23';
const _sixty = '0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,'
    '24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,'
    '48,49,50,51,52,53,54,55,56,57,58,59';

/// A rule of 12 KB whose lists repeat one value, giving `rrule` billions of
/// times of day to build.
final _repeatedValuesRule = 'FREQ=DAILY;BYHOUR=$_zeros;BYMINUTE=$_zeros;'
    'BYSECOND=$_zeros;BYSETPOS=1';

final _zeros = List.filled(2000, '0').join(',');

/// A weekly meeting that began two weeks before today.
final _weekly = _timed(
    'weekly', 'Weekly review', '20300301T140000', ['RRULE:FREQ=WEEKLY']);

void main() {
  late TestCalendarServer server;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = await TestCalendarServer.start();
  });
  tearDown(() => server.close());

  LinuxCalendarSource source([TestCalendarServer? bus]) =>
      LinuxCalendarSource(busAddress: (bus ?? server).address);

  Future<TestCalendar> calendarWith(
    String uid,
    List<String> listed, {
    Map<String, String> objects = const {},
    String? parent,
    bool? selected,
    bool enabled = true,
  }) async =>
      await server.addCalendar(uid,
          parent: parent, selected: selected, enabled: enabled)
        ..listed = listed
        ..objects = objects;

  Future<CalendarReading> read() => source().readEvents(_from, _to);

  Future<List<String>> titles() async =>
      (await read()).events!.map((e) => e.title).toList();

  test("switching the calendar on brings today's single and repeating events",
      () async {
    final calendar = await calendarWith(
      'personal',
      [_timed('standup', 'Standup', '20300315T100000'), _weekly],
      objects: {'weekly': _weekly},
    );
    final container = ProviderContainer(overrides: [
      calendarSourceProvider.overrideWithValue(source()),
      clockProvider.overrideWithValue(() => _now),
    ]);
    addTearDown(container.dispose);
    container.listen(calendarTimelineProvider, (_, _) {});

    await container.read(calendarTimelineProvider.notifier).setSwitch(true);

    final state = container.read(calendarTimelineProvider);
    expect(state.status, CalendarTimelineStatus.ready);
    expect(state.events.map((e) => (e.title, e.start)), [
      ('Standup', DateTime(2030, 3, 15, 10)),
      ('Weekly review', DateTime(2030, 3, 15, 14)),
    ]);
    // The store is asked for a day more on each side, in UTC.
    expect(calendar.queries.single,
        matches(RegExp(r'^\(occur-in-time-range\? '
            r'\(make-time "203003(13|14)T\d{6}Z"\) '
            r'\(make-time "203003(16|17)T\d{6}Z"\)\)$')));
  });

  test('an occurrence moved to tomorrow is absent today', () async {
    final moved = _timed('weekly', 'Weekly review', '20300316T140000',
        ['RECURRENCE-ID:20300315T140000']);
    await calendarWith(
      'personal',
      [_weekly],
      objects: {
        'weekly': 'BEGIN:VCALENDAR\r\n$_weekly${moved}END:VCALENDAR\r\n',
      },
    );

    expect(await titles(), isEmpty);
  });

  test('a series that cannot be fetched whole is left out', () async {
    // The listing lacks the occurrence of today that was moved to tomorrow, so
    // on its own it would put the meeting back at its old time.
    (await calendarWith('personal', [
      _weekly,
      _timed('a', 'Lunch', '20300315T120000'),
    ]))
        .failingObjects = {'weekly'};

    expect(await titles(), ['Lunch']);
  });

  test("an invitation's own time zone is asked of the store, and a declined "
      'event is left out', () async {
    final calendar = await calendarWith('work', [
      _vevent('outlook', [
        'SUMMARY:Planning',
        'DTSTART;TZID=Somewhere:20300315T120000',
      ]),
      _timed('declined', 'Not going', '20300315T110000',
          ['ATTENDEE;PARTSTAT=DECLINED:mailto:me@example.org']),
    ]);
    calendar.email = 'me@example.org';
    calendar.timeZones['Somewhere'] = 'BEGIN:VTIMEZONE\r\n'
        'TZID:Somewhere\r\n'
        'BEGIN:STANDARD\r\n'
        'DTSTART:19700101T000000\r\n'
        'TZOFFSETFROM:+0000\r\n'
        'TZOFFSETTO:+0000\r\n'
        'END:STANDARD\r\n'
        'END:VTIMEZONE\r\n';

    final events = (await read()).events!;

    expect(events.single.title, 'Planning');
    expect(events.single.start, DateTime.utc(2030, 3, 15, 12).toLocal());
  });

  test('hidden and disabled calendars are not opened', () async {
    await server.addSource('account-off', '[Data Source]\nEnabled=false\n');
    await server.addSource('account-on', '[Data Source]\nEnabled=true\n');
    final event = [_timed('a', 'Shown', '20300315T100000')];
    final shown = await calendarWith('shown', event, parent: 'account-on');
    final hidden = await calendarWith('hidden', event, selected: false);
    final disabled = await calendarWith('disabled', event, enabled: false);
    final orphaned =
        await calendarWith('orphaned', event, parent: 'account-off');

    expect(await titles(), ['Shown']);
    expect(shown.openCount, 1);
    expect(
      [hidden, disabled, orphaned].map((c) => c.openCount),
      everyElement(0),
    );
  });

  test('one calendar that fails leaves the events of the others', () async {
    (await calendarWith('broken', [])).failure = 'no';
    await calendarWith('good', [_timed('a', 'Lunch', '20300315T120000')]);

    expect(await titles(), ['Lunch']);
  });

  test('when every calendar fails the calendar could not be read', () async {
    (await calendarWith('broken', [])).failure = 'no';

    expect((await read()).failure, CalendarReadFailure.unavailable);
  });

  test('with no calendar switched on there is nothing today', () async {
    expect(await titles(), isEmpty);
    expect(await source().isAvailable(), isTrue);
    expect(await source().requestPermission(), isTrue);
  });

  test('without the store there is no offer and nothing connected', () async {
    final bare = await TestCalendarServer.start(withService: false);
    addTearDown(bare.close);
    final container = ProviderContainer(overrides: [
      calendarSourceProvider.overrideWithValue(source(bare)),
    ]);
    addTearDown(container.dispose);
    container.listen(calendarOfferProvider, (_, _) {});

    expect(await container.read(calendarOfferProvider.future), isFalse);
    expect(await source(bare).requestPermission(), isFalse);
    expect((await source(bare).readEvents(_from, _to)).failure,
        CalendarReadFailure.notConnected);
  });

  test('with no bus there is no calendar either', () async {
    final nowhere =
        LinuxCalendarSource(busAddress: 'unix:path=/nonexistent/jeeves-bus');

    expect(await nowhere.isAvailable(), isFalse);
    expect((await nowhere.readEvents(_from, _to)).failure,
        CalendarReadFailure.notConnected);
  });

  test('nothing is printed when a call fails with an event title', () async {
    (await calendarWith('broken', [])).failure = 'Cannot open: Salary talk';
    final printed = <String>[];
    final debugPrintBefore = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add('$message');
    addTearDown(() => debugPrint = debugPrintBefore);

    final reading = await runZoned(
      read,
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => printed.add(line),
      ),
    );

    expect(reading.failure, CalendarReadFailure.unavailable);
    expect(printed, isEmpty);
  });

  group('a repeat rule that cannot be expanded', () {
    Future<List<String>> titlesBeside(
      String listed, {
      Map<String, String> timeZones = const {},
    }) async {
      (await calendarWith('runaway', [listed])).timeZones = timeZones;
      await calendarWith('good', [_timed('a', 'Lunch', '20300315T120000')]);
      final reading = await LinuxCalendarSource(
        busAddress: server.address,
        calendarTimeLimit: _shortTimeLimit,
      ).readEvents(_from, _to);
      return reading.events!.map((e) => e.title).toList();
    }

    for (final MapEntry(key: rule, value: start) in _runawayRules.entries) {
      test('leaves the other calendars: $rule from $start', () async {
        expect(
          await titlesBeside(
              _timed('r', 'Runaway', start, ['RRULE:$rule'])),
          ['Lunch'],
        );
      });
    }

    test('leaves the other calendars: in a time zone', () async {
      final event = _vevent('z', [
        'SUMMARY:Runaway',
        'DTSTART;TZID=Somewhere:20300315T100000',
      ]);

      expect(
        await titlesBeside(event,
            timeZones: {'Somewhere': _zone('FREQ=DAILY;INTERVAL=0')}),
        ['Lunch'],
      );
    });

    test('is left out well within the time limit, with repeated values',
        () async {
      await calendarWith('mixed', [
        _timed('r', 'Runaway', '20300314T100000',
            ['RRULE:$_repeatedValuesRule']),
        _timed('a', 'Lunch', '20300315T120000'),
      ]);
      final reading = await LinuxCalendarSource(
        busAddress: server.address,
        calendarTimeLimit: _shortTimeLimit,
      ).readEvents(_from, _to);

      expect(reading.events!.map((e) => e.title), ['Lunch']);
    });

    test('is left out well within the time limit, with repeated values in a '
        'time zone', () async {
      (await calendarWith('mixed', [
        _vevent('z', [
          'SUMMARY:Runaway',
          'DTSTART;TZID=Somewhere:20300315T100000',
        ]),
        _timed('a', 'Lunch', '20300315T120000'),
      ]))
          .timeZones = {'Somewhere': _zone(_repeatedValuesRule)};
      final reading = await LinuxCalendarSource(
        busAddress: server.address,
        calendarTimeLimit: _shortTimeLimit,
      ).readEvents(_from, _to);

      expect(reading.events!.map((e) => e.title), ['Lunch']);
    });

    for (final MapEntry(key: name, value: uid) in {
      'a long UID': 'r' * 100000,
      'an ordinary UID': 'r',
    }.entries) {
      test('is left out well within the time limit, with $name', () async {
        (await calendarWith('mixed', [
          _timed(uid, 'Runaway', '20300314T100000', ['RRULE:$_endlessRule']),
          _timed('a', 'Lunch', '20300315T120000'),
        ]));
        final reading = await LinuxCalendarSource(
          busAddress: server.address,
          calendarTimeLimit: _shortTimeLimit,
        ).readEvents(_from, _to);

        expect(reading.events!.map((e) => e.title), ['Lunch']);
      });
    }

    test('is stopped with its isolate when the time is up, and nothing is '
        'printed', () async {
      (await calendarWith('runaway', [
        _vevent('r', [
          'SUMMARY:Salary talk',
          'DTSTART;TZID=Somewhere:20300315T100000',
        ]),
      ]))
          .timeZones = {'Somewhere': _zone(_endlessRule)};
      final exits = <Future<Object?>>[];
      final errors = ReceivePort();
      addTearDown(errors.close);
      final reported = <Object?>[];
      errors.listen(reported.add);
      final printed = <String>[];
      final debugPrintBefore = debugPrint;
      debugPrint = (message, {wrapWidth}) => printed.add('$message');
      addTearDown(() => debugPrint = debugPrintBefore);

      final reading = await runZoned(
        () => LinuxCalendarSource(
          busAddress: server.address,
          calendarTimeLimit: _shortTimeLimit,
          onIsolate: (isolate) {
            final exit = ReceivePort();
            exits.add(exit.first);
            isolate
              ..addOnExitListener(exit.sendPort)
              ..addErrorListener(errors.sendPort);
          },
        ).readEvents(_from, _to),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => printed.add(line),
        ),
      );

      expect(reading.failure, CalendarReadFailure.unavailable);
      expect(exits, hasLength(1));
      await exits.single.timeout(const Duration(seconds: 5));
      expect(reported, isEmpty);
      expect(printed, isEmpty);
    });
  });

  group('the isolate', () {
    late IcalIsolate isolate;
    late List<Object?> reported;

    setUp(() {
      final errors = ReceivePort();
      addTearDown(errors.close);
      reported = [];
      errors.listen(reported.add);
      isolate = IcalIsolate(
          onSpawn: (spawned) => spawned.addErrorListener(errors.sendPort));
      addTearDown(isolate.close);
    });

    test('answers a failure with no text of the error', () async {
      await expectLater(
        isolate.run(_throwTitle, 'Salary talk'),
        throwsA(isA<IcalIsolateFailure>().having(
            (failure) => '$failure', 'text', isNot(contains('Salary')))),
      );
      // It still serves the next request.
      expect(await isolate.run(_length, 'four'), 4);
      expect(reported, isEmpty);
    });

    test('keeps an error nobody caught to itself', () async {
      expect(await isolate.run(_throwLater, 'Salary talk'), 11);
      expect(await isolate.run(_length, 'four'), 4);
      expect(reported, isEmpty);
    });

    test('ends the work in hand when it is closed', () async {
      final running = isolate.run(_forever, 'x');
      Timer(const Duration(milliseconds: 500), isolate.close);

      await expectLater(running, throwsA(isA<IcalIsolateFailure>()));
      await expectLater(
          isolate.run(_length, 'four'), throwsA(isA<IcalIsolateFailure>()));
    });
  });
}

int _length(String text) => text.length;

int _throwTitle(String title) => throw StateError(title);

int _throwLater(String title) {
  scheduleMicrotask(() => throw StateError(title));
  return title.length;
}

int _forever(String text) {
  while (text.isNotEmpty) {}
  return 0;
}
