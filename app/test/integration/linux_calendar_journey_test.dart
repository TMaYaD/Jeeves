/// The desktop's calendar on the day timeline on Linux (issue #1496): the real
/// source, over a real bus, to a store of the test's own.
///
/// Plain `test`: the bus needs real time. Drawing the events is
/// `calendar_timeline_journey_test.dart`'s.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/services/calendar/calendar_types.dart';
import 'package:jeeves/services/calendar/linux_calendar_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_calendar_server.dart';

final _now = DateTime(2030, 3, 15, 9);
final _from = DateTime(2030, 3, 15);
final _to = DateTime(2030, 3, 16);

String _vevent(String uid, List<String> lines) =>
    ['BEGIN:VEVENT', 'UID:$uid', ...lines, 'END:VEVENT', ''].join('\r\n');

String _timed(String uid, String title, String start,
        [List<String> more = const []]) =>
    _vevent(uid, ['SUMMARY:$title', 'DTSTART:$start', 'DURATION:PT1H', ...more]);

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
}
