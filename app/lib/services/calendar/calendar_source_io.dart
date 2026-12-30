import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';

import 'calendar_types.dart';
import 'linux_calendar_source.dart';

/// Handled by `CalendarPlugin.kt`. Named here so a test can script it.
const MethodChannel calendarChannel = MethodChannel('jeeves/calendar');

/// Reads the Android calendar provider through `CalendarPlugin.kt`.
///
/// Only Android has the handler, so it is available only there. A call that
/// finds no handler answers with [MissingPluginException], which means "no
/// calendar here".
///
/// Windows has no source: https://github.com/TMaYaD/Jeeves/issues/1497
///
/// Nothing is logged. A failure is mapped to a [CalendarReadFailure] and its
/// message dropped, because a platform error message can carry event fields.
class _ChannelCalendarSource implements CalendarSource {
  const _ChannelCalendarSource();

  @override
  Future<bool> isAvailable() async =>
      defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> requestPermission() async {
    try {
      return await calendarChannel.invokeMethod<bool>('requestPermission') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<CalendarReading> readEvents(DateTime from, DateTime to) async {
    try {
      final rows = await calendarChannel.invokeListMethod<Map<Object?, Object?>>(
        'readEvents',
        <String, Object?>{
          'fromMillis': from.millisecondsSinceEpoch,
          'toMillis': to.millisecondsSinceEpoch,
        },
      );
      return CalendarReading.events([
        for (final row in rows ?? const <Map<Object?, Object?>>[])
          CalendarEvent(
            id: '${row['id']}',
            title: (row['title'] as String?) ?? '',
            start: DateTime.fromMillisecondsSinceEpoch(row['startMillis'] as int),
            end: DateTime.fromMillisecondsSinceEpoch(row['endMillis'] as int),
            isAllDay: (row['allDay'] as bool?) ?? false,
          ),
      ]);
    } on MissingPluginException {
      return const CalendarReading.failed(CalendarReadFailure.notConnected);
    } on PlatformException catch (e) {
      return CalendarReading.failed(
        e.code == 'permission_denied'
            ? CalendarReadFailure.permissionRefused
            : CalendarReadFailure.unavailable,
      );
    } on Object {
      // A malformed row. Not rethrown or printed: it may hold an event field.
      return const CalendarReading.failed(CalendarReadFailure.unavailable);
    }
  }
}

/// A Linux desktop is read over D-Bus, Android through its channel.
CalendarSource createPlatformCalendarSource() =>
    defaultTargetPlatform == TargetPlatform.linux
        ? LinuxCalendarSource()
        : const _ChannelCalendarSource();
