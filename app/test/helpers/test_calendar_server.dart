/// Evolution Data Server's calendars on a real D-Bus, inside the test process
/// (issue #1496).
library;

import 'dart:io';

import 'package:dbus/dbus.dart';

const _sourcesName = 'org.gnome.evolution.dataserver.Sources5';
const _calendarName = 'org.gnome.evolution.dataserver.Calendar8';
const _root = '/org/gnome/evolution/dataserver';

/// One calendar of the store.
class TestCalendar {
  TestCalendar._(this.uid);

  final String uid;

  /// What `GetObjectList` answers.
  List<String> listed = [];

  /// What `GetObject` answers, by event UID. For any other UID it answers with
  /// what [listed] holds of it, as the store does.
  Map<String, String> objects = {};

  /// The UIDs that `GetObject` fails for.
  Set<String> failingObjects = {};

  /// What `GetTimezone` answers, by zone id.
  Map<String, String> timeZones = {};

  /// The account's own address.
  String email = '';

  /// When set, the calendar cannot be opened, and this is the error's message.
  String? failure;

  /// How often it was asked for.
  int openCount = 0;

  /// The queries of `GetObjectList`.
  final List<String> queries = [];
}

class TestCalendarServer {
  TestCalendarServer._(this._directory, this._server, this.address);

  final Directory _directory;
  final DBusServer _server;

  /// Where the bus listens.
  final String address;

  late final DBusClient _client;
  final _calendars = <String, TestCalendar>{};
  var _sourceCount = 0;

  /// A bus, and on it the store unless [withService] is false.
  static Future<TestCalendarServer> start({bool withService = true}) async {
    final directory = Directory.systemTemp.createTempSync('jeeves_bus_');
    final server = DBusServer();
    final address =
        await server.listenAddress(DBusAddress.unix(dir: directory));
    final started = TestCalendarServer._(directory, server, address.value);
    started._client = DBusClient(address);
    if (withService) {
      final client = started._client;
      await client.registerObject(
          DBusObject(DBusObjectPath('$_root/SourceManager'),
              isObjectManager: true));
      await client.registerObject(_Factory(started));
      await client.requestName(_sourcesName);
      await client.requestName(_calendarName);
    }
    return started;
  }

  /// A source with the settings [data]: an account, or anything that is not
  /// read as a calendar.
  Future<void> addSource(String uid, String data) => _client
      .registerObject(_Source(++_sourceCount, uid, data));

  /// A calendar under the account [parent].
  Future<TestCalendar> addCalendar(
    String uid, {
    String? parent,
    bool? selected,
    bool enabled = true,
  }) async {
    final calendar = _calendars[uid] = TestCalendar._(uid);
    await _client.registerObject(_CalendarObject(calendar));
    await addSource(
      uid,
      [
        '[Data Source]',
        'DisplayName=$uid',
        'Enabled=$enabled',
        if (parent != null) 'Parent=$parent',
        '',
        '[Calendar]',
        'BackendName=local',
        if (selected != null) 'Selected=$selected',
        '',
      ].join('\n'),
    );
    return calendar;
  }

  Future<void> close() async {
    await _client.close();
    await _server.close();
    try {
      _directory.deleteSync(recursive: true);
    } on FileSystemException {
      // best-effort
    }
  }
}

class _Source extends DBusObject {
  _Source(int number, this.uid, this.data)
      : super(DBusObjectPath('$_root/SourceManager/Source_$number'));

  final String uid;
  final String data;

  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
        'org.gnome.evolution.dataserver.Source': {
          'UID': DBusString(uid),
          'Data': DBusString(data),
        },
      };
}

DBusObjectPath _calendarPath(String uid) => DBusObjectPath(
    '$_root/Subprocess/${uid.replaceAll(RegExp('[^A-Za-z0-9_]'), '_')}');

class _Factory extends DBusObject {
  _Factory(this.server) : super(DBusObjectPath('$_root/CalendarFactory'));

  final TestCalendarServer server;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.name != 'OpenCalendar') {
      return DBusMethodErrorResponse.unknownMethod();
    }
    final calendar = server._calendars[call.values.first.asString()]!;
    calendar.openCount++;
    final failure = calendar.failure;
    if (failure != null) return DBusMethodErrorResponse.failed(failure);
    return DBusMethodSuccessResponse([
      DBusString(_calendarPath(calendar.uid).value),
      const DBusString(_calendarName),
    ]);
  }
}

class _CalendarObject extends DBusObject {
  _CalendarObject(this.calendar) : super(_calendarPath(calendar.uid));

  final TestCalendar calendar;
  var _isOpen = false;

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async =>
      name == 'CalEmailAddress'
          ? DBusGetPropertyResponse(DBusString(calendar.email))
          : DBusMethodErrorResponse.unknownProperty();

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.name == 'Open') {
      _isOpen = true;
      return DBusMethodSuccessResponse([DBusArray.string(const [])]);
    }
    if (!_isOpen) return DBusMethodErrorResponse.failed('Not opened');
    switch (call.name) {
      case 'GetObjectList':
        calendar.queries.add(call.values.first.asString());
        return DBusMethodSuccessResponse([DBusArray.string(calendar.listed)]);
      case 'GetObject':
        final uid = call.values.first.asString();
        final text = calendar.objects[uid] ??
            calendar.listed
                .where((listed) => listed.contains('UID:$uid\r\n'))
                .join();
        return calendar.failingObjects.contains(uid) || text.isEmpty
            ? DBusMethodErrorResponse.failed('No such object')
            : DBusMethodSuccessResponse([DBusString(text)]);
      case 'GetTimezone':
        final text = calendar.timeZones[call.values.first.asString()];
        return text == null
            ? DBusMethodErrorResponse.failed('No such time zone')
            : DBusMethodSuccessResponse([DBusString(text)]);
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }
}
