/// Reads the calendars of a Linux desktop from Evolution Data Server, the store
/// behind GNOME Calendar and Evolution, over the session bus. Read-only: only
/// calls that read are made.
///
/// Nothing is logged and no error is rethrown: a failure is mapped to a
/// [CalendarReadFailure] and its message dropped, because it can carry event
/// fields or calendar names.
library;

import 'dart:isolate';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'calendar_types.dart';
import 'ical_events.dart';
import 'ical_isolate.dart';

/// The store's two services. The number is the version of the interface: an
/// incompatible store has other names, and then there is no calendar here.
const _sourcesName = 'org.gnome.evolution.dataserver.Sources5';
const _calendarName = 'org.gnome.evolution.dataserver.Calendar8';

final _sourceManagerPath =
    DBusObjectPath('/org/gnome/evolution/dataserver/SourceManager');
final _factoryPath =
    DBusObjectPath('/org/gnome/evolution/dataserver/CalendarFactory');

const _sourceInterface = 'org.gnome.evolution.dataserver.Source';
const _factoryInterface = 'org.gnome.evolution.dataserver.CalendarFactory';
const _calendarInterface = 'org.gnome.evolution.dataserver.Calendar';

/// The longest the bus, the list of sources, or one calendar may take.
const _timeLimit = Duration(seconds: 10);

class LinuxCalendarSource implements CalendarSource {
  /// [busAddress] is the bus to use; without one it is the session bus.
  LinuxCalendarSource({
    String? busAddress,
    @visibleForTesting Duration calendarTimeLimit = _timeLimit,
    @visibleForTesting void Function(Isolate isolate)? onIsolate,
  })  : _busAddress = busAddress,
        _calendarTimeLimit = calendarTimeLimit,
        _onIsolate = onIsolate;

  final String? _busAddress;
  final Duration _calendarTimeLimit;
  final void Function(Isolate isolate)? _onIsolate;

  /// Whether the store is installed. Asking does not start it.
  @override
  Future<bool> isAvailable() async {
    try {
      return await _onBus(_hasStore);
    } on Object {
      return false;
    }
  }

  /// A desktop has no permission to ask for.
  @override
  Future<bool> requestPermission() => isAvailable();

  @override
  Future<CalendarReading> readEvents(DateTime from, DateTime to) async {
    var hasStore = false;
    try {
      return await _onBus((bus) async {
        hasStore = await _hasStore(bus);
        if (!hasStore) {
          return const CalendarReading.failed(
              CalendarReadFailure.notConnected);
        }
        final calendars = await _shownCalendars(bus).timeout(_timeLimit);
        final read = await Future.wait([
          for (final uid in calendars)
            _readWithinLimit(bus, uid, from, to),
        ]);
        // The events of the calendars that answered, unless none did.
        if (read.isNotEmpty && read.every((events) => events == null)) {
          return const CalendarReading.failed(CalendarReadFailure.unavailable);
        }
        return CalendarReading.events(
          [for (final events in read) ...?events]
            ..sort((a, b) => a.start.compareTo(b.start)),
        );
      });
    } on Object {
      return CalendarReading.failed(hasStore
          ? CalendarReadFailure.unavailable
          : CalendarReadFailure.notConnected);
    }
  }

  /// Runs [use] on a connection of its own. The store lets go of the calendars
  /// a connection opened when it closes.
  Future<T> _onBus<T>(Future<T> Function(DBusClient bus) use) async {
    final address = _busAddress;
    final bus = address == null
        ? DBusClient.session()
        : DBusClient(DBusAddress(address));
    try {
      await bus.ping().timeout(_timeLimit);
      return await use(bus);
    } finally {
      try {
        await bus.close();
      } on Object {
        // Nothing to do with a connection that will not close.
      }
    }
  }

  Future<bool> _hasStore(DBusClient bus) async {
    final names = {
      ...await bus.listActivatableNames().timeout(_timeLimit),
      ...await bus.listNames().timeout(_timeLimit),
    };
    return names.contains(_sourcesName) && names.contains(_calendarName);
  }

  /// The ids of the calendars that are switched on.
  Future<List<String>> _shownCalendars(DBusClient bus) async {
    final manager = DBusRemoteObject(bus,
        name: _sourcesName, path: _sourceManagerPath);
    final response = await manager.callMethod(
      'org.freedesktop.DBus.ObjectManager',
      'GetManagedObjects',
      [],
      replySignature: DBusSignature('a{oa{sa{sv}}}'),
    );
    final sources = <String, Map<String, Map<String, String>>>{};
    for (final object in response.values.first.asDict().values) {
      for (final MapEntry(:key, :value) in object.asDict().entries) {
        if (key.asString() != _sourceInterface) continue;
        final properties = value.asStringVariantDict();
        final uid = properties['UID']?.asString();
        final data = properties['Data']?.asString();
        if (uid != null && data != null) sources[uid] = _parseKeyFile(data);
      }
    }

    // A source is off when it or the account above it is.
    bool isEnabled(String uid) {
      final seen = <String>{};
      String? next = uid;
      while (next != null && next.isNotEmpty && seen.add(next)) {
        final settings = sources[next]?['Data Source'];
        if (settings?['Enabled'] == 'false') return false;
        next = settings?['Parent'];
      }
      return true;
    }

    return [
      for (final MapEntry(key: uid, value: source) in sources.entries)
        // A calendar with no `Selected` key is shown.
        if (source['Calendar'] case final calendar?
            when calendar['Selected'] != 'false' && isEnabled(uid))
          uid,
    ];
  }

  /// Null when the calendar failed or took too long.
  Future<List<CalendarEvent>?> _readWithinLimit(
    DBusClient bus,
    String sourceUid,
    DateTime from,
    DateTime to,
  ) async {
    // Out here, so that it is stopped however the read ends.
    final ical = IcalIsolate(onSpawn: _onIsolate);
    try {
      return await _readCalendar(bus, ical, sourceUid, from, to)
          .timeout(_calendarTimeLimit);
    } on Object {
      return null;
    } finally {
      ical.close();
    }
  }

  /// The event text is read on [ical]: a rule can take any time to expand.
  Future<List<CalendarEvent>> _readCalendar(
    DBusClient bus,
    IcalIsolate ical,
    String sourceUid,
    DateTime from,
    DateTime to,
  ) async {
    final factory =
        DBusRemoteObject(bus, name: _calendarName, path: _factoryPath);
    final opened = await factory.callMethod(
        _factoryInterface, 'OpenCalendar', [DBusString(sourceUid)]);
    final calendar = DBusRemoteObject(
      bus,
      name: opened.values[1].asString(),
      path: DBusObjectPath(opened.values[0].asString()),
    );
    Future<DBusValue> call(String method, List<String> arguments) async =>
        (await calendar.callMethod(_calendarInterface, method,
                [for (final argument in arguments) DBusString(argument)]))
            .values
            .first;

    await calendar.callMethod(_calendarInterface, 'Open', []);
    String? ownEmail;
    try {
      ownEmail = (await calendar.getProperty(
              _calendarInterface, 'CalEmailAddress'))
          .asString();
    } on Object {
      // A calendar with no address of its own: no event was declined by it.
    }

    // A day wider on each side: the events are filtered exactly afterwards.
    const day = Duration(days: 1);
    final listed = (await call('GetObjectList', [
      '(occur-in-time-range? (make-time "${_queryTime(from.subtract(day))}") '
          '(make-time "${_queryTime(to.add(day))}"))',
    ]))
        .asStringArray()
        .toList();

    // The list holds a series once, and not an occurrence moved out of the
    // range: ask for each series with all its changed occurrences.
    final texts = <String>[];
    final series = <String>{};
    final uids = await ical.run(_seriesUids, listed);
    for (final (index, text) in listed.indexed) {
      final uid = uids[index];
      uid == null ? texts.add(text) : series.add(uid);
    }
    // A series that cannot be fetched whole is left out: from the listing alone
    // a moved occurrence would show at its old time.
    final whole = await Future.wait([
      for (final uid in series)
        call('GetObject', [uid, ''])
            .then<String?>((value) => value.asString(), onError: (Object _) => null),
    ]);
    texts.addAll(whole.nonNulls);

    final timeZoneTexts = <String, String>{};
    await Future.wait([
      for (final id in await ical.run(unknownTimeZoneIds, texts))
        call('GetTimezone', [id]).then<void>(
          (value) => timeZoneTexts[id] = value.asString(),
          // Its events are left out.
          onError: (Object _) {},
        ),
    ]);

    return ical.run(_eventsWithin, (
      texts: texts,
      from: from,
      to: to,
      calendarId: sourceUid,
      ownEmail: ownEmail,
      timeZoneTexts: timeZoneTexts,
    ));
  }
}

List<String?> _seriesUids(List<String> texts) =>
    [for (final text in texts) seriesUid(text)];

List<CalendarEvent> _eventsWithin(
  ({
    List<String> texts,
    DateTime from,
    DateTime to,
    String calendarId,
    String? ownEmail,
    Map<String, String> timeZoneTexts,
  }) request,
) =>
    icalEventsWithin(
      request.texts,
      from: request.from,
      to: request.to,
      calendarId: request.calendarId,
      ownEmail: request.ownEmail,
      timeZoneTexts: request.timeZoneTexts,
    );

/// `YYYYMMDDTHHMMSSZ`.
String _queryTime(DateTime time) {
  final utc = time.toUtc();
  String two(int field) => '$field'.padLeft(2, '0');
  return '${'${utc.year}'.padLeft(4, '0')}${two(utc.month)}${two(utc.day)}'
      'T${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
}

/// The groups of a source's settings, in the desktop's key-file format.
Map<String, Map<String, String>> _parseKeyFile(String text) {
  final groups = <String, Map<String, String>>{};
  Map<String, String>? group;
  for (final line in text.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      group = groups[trimmed.substring(1, trimmed.length - 1)] = {};
      continue;
    }
    final equals = trimmed.indexOf('=');
    if (group == null || equals <= 0 || trimmed.startsWith('#')) continue;
    group[trimmed.substring(0, equals).trim()] =
        trimmed.substring(equals + 1).trim();
  }
  return groups;
}
