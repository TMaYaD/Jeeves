/// A schedule of notifications held by the running app, for a system that
/// shows one when asked but cannot hold one for later (Linux, issue #1467).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';

/// A button of a notification.
typedef HeldNotificationButton = ({String actionId, String label});

/// One notification the schedule holds.
class HeldNotification {
  const HeldNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.payload,
    required this.fireAt,
    this.buttons = const [],
    this.soundName,
  });

  final int id;
  final String title;
  final String body;
  final String? payload;
  final DateTime fireAt;
  final List<HeldNotificationButton> buttons;
  final String? soundName;
}

/// Sprint-end and Break-end alerts. Every other reminder is worked out again at
/// each start, so only these are also saved on disk.
const _savedPayload = 'focus';
const _preferencesKey = 'linux_focus_alerts';

/// The longest wait between two looks at the wall clock. A timer does not
/// count the time the computer sleeps, so one long timer would ring late.
const _longestWait = Duration(seconds: 30);

/// The longest the desktop may take over one request before the next goes.
const _desktopTimeLimit = Duration(seconds: 10);

class RunningAppNotificationSchedule {
  RunningAppNotificationSchedule({
    required Future<void> Function(HeldNotification) show,
    required Future<void> Function(int id) withdraw,
    DateTime Function()? now,
  })  : _show = show,
        _withdraw = withdraw,
        _now = now ?? DateTime.now;

  final Future<void> Function(HeldNotification) _show;
  final Future<void> Function(int id) _withdraw;
  final DateTime Function() _now;

  final _pending = <int, HeldNotification>{};
  final _shown = <int, HeldNotification>{};
  Timer? _timer;

  /// The requests to the desktop, one after another in the order asked.
  Future<void> _desktop = Future<void>.value();

  /// The writes of the saved alerts, one after another.
  Future<void> _saving = Future<void>.value();

  /// The notifications still to fire.
  List<HeldNotification> get pending => List.unmodifiable(_pending.values);

  /// The notifications that fired, and were neither cancelled nor closed on the
  /// desktop.
  List<HeldNotification> get shown => List.unmodifiable(_shown.values);

  /// Holds [notification] until its time, replacing a pending one with the same
  /// id. A shown one with that id stays shown until it is cancelled or the new
  /// one takes its place.
  Future<void> schedule(HeldNotification notification) {
    if (!notification.fireAt.isAfter(_now())) {
      throw ArgumentError.value(
          notification.fireAt, 'fireAt', 'Must be a date in the future');
    }
    final replaced = _pending[notification.id];
    _pending[notification.id] = notification;
    _setTimer();
    return _saveIfNeeded([replaced, notification]);
  }

  /// Takes back the notification [id], pending or shown, at once.
  Future<void> cancel(int id) {
    final pending = _pending.remove(id);
    if (_shown.remove(id) != null) _ask(() => _withdraw(id));
    _setTimer();
    return _saveIfNeeded([pending]);
  }

  /// The desktop closed [notification]. One that has since taken its id stays.
  void closed(HeldNotification notification) {
    if (identical(_shown[notification.id], notification)) {
      _shown.remove(notification.id);
    }
  }

  Future<void> cancelAll() => Future.wait([
        for (final id in {..._pending.keys, ..._shown.keys}) cancel(id),
      ]);

  /// Holds again the saved alerts whose time is still to come.
  Future<void> restore() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = preferences.getString(_preferencesKey);
      if (saved == null) return;
      for (final entry in jsonDecode(saved) as List<dynamic>) {
        final notification = _decode(entry as Map<String, dynamic>);
        if (notification.fireAt.isAfter(_now())) {
          _pending.putIfAbsent(notification.id, () => notification);
        }
      }
    } catch (error) {
      debugPrint('The saved Sprint alerts could not be read: $error');
    }
    _setTimer();
    await _save();
  }

  /// Stops the timer. What is pending is never shown by this instance.
  void dispose() => _timer?.cancel();

  void _setTimer() {
    _timer?.cancel();
    _timer = null;
    if (_pending.isEmpty) return;
    final next = _pending.values
        .map((held) => held.fireAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    var wait = next.difference(_now());
    if (wait > _longestWait) wait = _longestWait;
    _timer = Timer(wait.isNegative ? Duration.zero : wait, _releaseDue);
  }

  void _releaseDue() {
    final now = _now();
    final today = DateTime(now.year, now.month, now.day);
    final due = _pending.values
        .where((held) => !held.fireAt.isAfter(now))
        .toList()
      ..sort((a, b) => a.fireAt.compareTo(b.fireAt));
    for (final notification in due) {
      _pending.remove(notification.id);
      // One from an earlier day slept through: what it says is no longer true.
      if (notification.fireAt.toLocal().isBefore(today)) continue;
      _shown[notification.id] = notification;
      _ask(() => _show(notification));
    }
    _setTimer();
    if (due.isNotEmpty) unawaited(_saveIfNeeded(due));
  }

  void _ask(Future<void> Function() request) {
    _desktop = _desktop.then((_) async {
      try {
        await request().timeout(_desktopTimeLimit);
      } catch (error) {
        debugPrint('A desktop notification request failed: $error');
      }
    });
  }

  Future<void> _saveIfNeeded(List<HeldNotification?> changed) =>
      changed.any((held) => held?.payload == _savedPayload)
          ? _save()
          : Future<void>.value();

  Future<void> _save() {
    return _saving = _saving.then((_) async {
      try {
        final preferences = await SharedPreferences.getInstance();
        await preferences.setString(
          _preferencesKey,
          jsonEncode([
            for (final held in _pending.values)
              if (held.payload == _savedPayload) _encode(held),
          ]),
        );
      } catch (error) {
        debugPrint('The Sprint alerts could not be saved: $error');
      }
    });
  }

  static Map<String, Object?> _encode(HeldNotification held) => {
        'id': held.id,
        'title': held.title,
        'body': held.body,
        'payload': held.payload,
        'fireAt': held.fireAt.toUtc().toIso8601String(),
        'soundName': held.soundName,
      };

  // A saved alert is a Sprint's or a Break's, and neither has buttons.
  static HeldNotification _decode(Map<String, dynamic> saved) =>
      HeldNotification(
        id: saved['id'] as int,
        title: saved['title'] as String,
        body: saved['body'] as String,
        payload: saved['payload'] as String?,
        fireAt: DateTime.parse(saved['fireAt'] as String).toLocal(),
        soundName: saved['soundName'] as String?,
      );
}
