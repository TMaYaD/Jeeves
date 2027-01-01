/// Whether Jeeves reads today's events from a real Evolution Data Server (issue
/// #1496).
///
/// It does not start the app or touch the Jeeves store. It adds made-up events
/// to the desktop's own calendar, so it runs only where that may be thrown
/// away: `infra/ci/linux-calendar-check.sh` runs it on the runner, with
/// `--dart-define=JEEVES_DISPOSABLE_STORE=true`. Without it the test stops
/// before it writes anything.
///
/// A failing call names its step and the kind of error, never the store's
/// message, which can carry an event or a calendar name.
library;

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/place_time_zone.dart';
import 'package:jeeves/services/calendar/calendar_source.dart';
import 'package:timezone/timezone.dart' as tz;

import 'desktop_app.dart';

const _interfacePrefix = 'org.gnome.evolution.dataserver';

Future<T> _orFail<T>(String step, Future<T> Function() call) async {
  try {
    return await call();
  } on DBusMethodResponseException catch (error) {
    fail('$step: ${error.response.errorName}');
  } on Exception catch (error) {
    fail('$step: ${error.runtimeType}');
  }
}

/// Whether a source with the settings [data] is a calendar kept on this
/// machine.
bool _isLocalCalendar(String data) {
  var group = '';
  for (final line in data.split('\n')) {
    if (line.startsWith('[')) group = line.trim();
    if (group == '[Calendar]' && line.trim() == 'BackendName=local') {
      return true;
    }
  }
  return false;
}

Future<String?> _localCalendarUid(DBusClient bus) async {
  final manager = DBusRemoteObject(
    bus,
    name: '$_interfacePrefix.Sources5',
    path: DBusObjectPath('/org/gnome/evolution/dataserver/SourceManager'),
  );
  final response = await _orFail(
    'list the sources',
    () => manager.callMethod(
        'org.freedesktop.DBus.ObjectManager', 'GetManagedObjects', []),
  );
  for (final object in response.values.first.asDict().values) {
    for (final interface in object.asDict().values) {
      final properties = interface.asStringVariantDict();
      final uid = properties['UID']?.asString();
      final data = properties['Data']?.asString();
      if (uid != null && data != null && _isLocalCalendar(data)) return uid;
    }
  }
  return null;
}

Future<void> _addToTheStore(DBusClient bus, List<String> events) async {
  String? uid;
  await waitUntil(
    () async => (uid = await _localCalendarUid(bus)) != null,
    reason: 'the store has no calendar of its own',
    timeout: const Duration(seconds: 30),
  );
  final factory = DBusRemoteObject(
    bus,
    name: '$_interfacePrefix.Calendar8',
    path: DBusObjectPath('/org/gnome/evolution/dataserver/CalendarFactory'),
  );
  final opened = await _orFail(
    'open the calendar',
    () => factory.callMethod('$_interfacePrefix.CalendarFactory',
        'OpenCalendar', [DBusString(uid!)]),
  );
  final calendar = DBusRemoteObject(
    bus,
    name: opened.values[1].asString(),
    path: DBusObjectPath(opened.values[0].asString()),
  );
  await _orFail('open the calendar backend',
      () => calendar.callMethod('$_interfacePrefix.Calendar', 'Open', []));
  await _orFail(
    'add the events',
    () => calendar.callMethod('$_interfacePrefix.Calendar', 'CreateObjects',
        [DBusArray.string(events), const DBusUint32(0)]),
  );
}

/// `YYYYMMDD`.
String _date(DateTime time) =>
    '${time.year}${'${time.month}'.padLeft(2, '0')}'
    '${'${time.day}'.padLeft(2, '0')}';

void main() {
  testOnDesktop('Jeeves reads the events of the real calendar store',
      (tester) async {
    requireDisposableStore();
    // The day is fixed once, so midnight cannot split the test.
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    final source = createPlatformCalendarSource();

    // Before anything has started the store.
    expect(await source.isAvailable(), isTrue);

    final meeting = DateTime(day.year, day.month, day.day, 10).toUtc();
    final began = DateTime(day.year, day.month, day.day - 14);
    final bus = DBusClient.session();
    addTearDown(bus.close);
    await _addToTheStore(bus, [
      [
        'BEGIN:VEVENT',
        'UID:jeeves-check-single',
        'DTSTAMP:${_date(began)}T000000Z',
        'SUMMARY:Made-up meeting',
        'DTSTART:${_date(meeting)}T'
            '${'${meeting.hour}'.padLeft(2, '0')}'
            '${'${meeting.minute}'.padLeft(2, '0')}00Z',
        'DURATION:PT30M',
        'END:VEVENT',
      ].join('\r\n'),
      [
        'BEGIN:VEVENT',
        'UID:jeeves-check-weekly',
        'DTSTAMP:${_date(began)}T000000Z',
        'SUMMARY:Made-up weekly review',
        'DTSTART;TZID=Europe/Berlin:${_date(began)}T140000',
        'DTEND;TZID=Europe/Berlin:${_date(began)}T150000',
        'RRULE:FREQ=WEEKLY',
        'END:VEVENT',
      ].join('\r\n'),
    ]);

    final reading = await source.readEvents(
        day, DateTime(day.year, day.month, day.day + 1));

    expect(reading.failure, isNull);
    final review = DateTime.fromMillisecondsSinceEpoch(tz.TZDateTime(
            placeTimeZoneLocation('Europe/Berlin')!,
            day.year,
            day.month,
            day.day,
            14)
        .millisecondsSinceEpoch);
    expect(
      reading.events!.map((e) => (e.title, e.start, e.end)),
      unorderedEquals([
        (
          'Made-up meeting',
          meeting.toLocal(),
          meeting.toLocal().add(const Duration(minutes: 30)),
        ),
        (
          'Made-up weekly review',
          review,
          review.add(const Duration(hours: 1)),
        ),
      ]),
    );
  });
}
