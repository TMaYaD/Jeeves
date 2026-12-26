import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:timezone/timezone.dart' as tz;

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/current_action_provider.dart';
import 'package:jeeves/providers/place_gate_provider.dart';
import 'package:jeeves/providers/place_hours_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';
import 'package:jeeves/services/habit_notifications.dart';
import 'package:jeeves/services/notification_service.dart';

/// Call once before any test that uses [NativeDatabase].
///
/// sqlite3 >=3.0 loads the native library via build hooks rather than
/// runtime [DynamicLibrary] overrides, so no manual path fixup is needed.
void configureSqliteForTests() {}

/// The host machine's time zone, as a `timezone` package location.
///
/// A test that reads wall-clock times runs in the host's zone, so the code
/// the phone runs in that zone is what the suite exercises. `TZ` names the
/// zone when the runner sets one; otherwise the machine's own zone is read
/// from the `/etc/localtime` symlink, which points into the zoneinfo
/// database on macOS and Linux.
///
/// The timezone database must be loaded before this is called
/// (`tz_data.initializeTimeZones()`), or there is no location to name.
tz.Location hostTimeZoneLocation() {
  if (!tz.timeZoneDatabase.isInitialized) {
    throw StateError(
      'The timezone database is not loaded: call '
      "tz_data.initializeTimeZones() before hostTimeZoneLocation().",
    );
  }
  final fromEnvironment = Platform.environment['TZ'];
  if (fromEnvironment != null && fromEnvironment.isNotEmpty) {
    final location = _knownLocation(fromEnvironment);
    if (location == null) {
      throw StateError(
        'TZ names the time zone "$fromEnvironment", which the timezone '
        'database does not know.',
      );
    }
    return location;
  }
  final fromSystem = _systemTimeZoneName();
  if (fromSystem != null) {
    final location = _knownLocation(fromSystem);
    if (location != null) return location;
  }
  throw StateError(
    'The host time zone is not known: set TZ to a time zone name (for '
    'example TZ=UTC) when running the tests.',
  );
}

/// The location [name] names in the loaded database, or null when it names
/// none.
tz.Location? _knownLocation(String name) => tz.timeZoneDatabase.locations
        .containsKey(name)
    ? tz.getLocation(name)
    : null;

/// The zone the machine itself is set to, read from the `/etc/localtime`
/// symlink: the path it points at, after `zoneinfo/`.
String? _systemTimeZoneName() {
  String target;
  try {
    target = Link('/etc/localtime').targetSync();
  } on FileSystemException {
    // Not a symlink, or not there at all: the machine's zone is not readable
    // this way.
    return null;
  }
  const marker = 'zoneinfo/';
  final at = target.indexOf(marker);
  if (at < 0) return null;
  return target.substring(at + marker.length);
}

/// Seeds the `current` Action row carrying [text] for [outcomeId] — the only
/// grain the app reads or writes for "what is this Outcome's next move?"
/// (ADR-0001 story 3).
///
/// Any fixture that wants an Outcome to *have* a next action must call this.
/// There is no Outcome column to set instead — the `todos.next_action_text`
/// cursor was retired and then dropped. A blank or null
/// [text] seeds nothing, mirroring the blank → Actionless normalisation
/// `setCurrentActionText` applies.
///
/// [id] defaults to `action-<outcomeId>`; pass it when a test needs a second
/// row on the same Outcome or a specific winner-rule ordering.
Future<void> seedCurrentAction(
  GtdDatabase db, {
  required String outcomeId,
  required String? text,
  required String userId,
  String? id,
  DateTime? createdAt,
}) async {
  final normalized = text?.trim() ?? '';
  if (normalized.isEmpty) return;
  await db.into(db.actions).insert(ActionsCompanion(
        id: Value(id ?? 'action-$outcomeId'),
        outcomeId: Value(outcomeId),
        userId: Value(userId),
        actionText: Value(normalized),
        role: const Value('current'),
        createdAt: Value(createdAt ?? DateTime.now()),
      ));
}

/// Seeds a `planned` Action row for [outcomeId] — one entry of the Outcome's
/// planned queue (ADR-0004 story 5).
///
/// Unlike a call to `ActionDao.addPlannedAction`, this bypasses the stamping
/// primitive so a fixture can control `created_at`/`updated_at` — pass an
/// explicit earlier [now] to prove that a later promotion moves
/// `last_clarified_at` strictly forward rather than merely leaving it non-null.
/// [id] and [position] let a fixture seed a deterministic queue order.
Future<void> seedPlannedAction(
  GtdDatabase db, {
  required String outcomeId,
  required String text,
  required String userId,
  required String id,
  required int position,
  String? energyLevel,
  int? timeEstimate,
  DateTime? now,
}) async {
  final ts = now ?? DateTime.now();
  await db.into(db.actions).insert(ActionsCompanion(
        id: Value(id),
        outcomeId: Value(outcomeId),
        userId: Value(userId),
        actionText: Value(text),
        role: const Value('planned'),
        position: Value(position),
        energyLevel: Value(energyLevel),
        timeEstimate: Value(timeEstimate),
        createdAt: Value(ts),
        updatedAt: Value(ts),
      ));
}

/// The overrides a clarify host reads besides the Outcome itself: the
/// Outcome's current Action, and the Place and time catalogues.
///
/// A live drift watch leaves a pending timer behind on dispose
/// (docs/TESTING.md), so every one of these answers with a static stream.
/// The current Action is read once; a test that changes the Action while the
/// host is up passes its own [currentActionStream], so the change lands on
/// demand.
List<Override> clarifyHostOverrides(
  GtdDatabase db,
  String outcomeId, {
  Stream<Action?>? currentActionStream,
}) {
  return [
    currentActionProvider(outcomeId).overrideWith((ref) {
      final stream = currentActionStream;
      if (stream != null) return stream;
      return db.actionDao.getCurrentAction(outcomeId).asStream();
    }),
    // The Place and the time chips read the Outcome's Place, its named
    // window and the hours of both through live drift row streams. Stubbed
    // like the stream above, for the same reason: a live `watch()` here
    // schedules a close timer that outlives the test.
    currentPlacesProvider.overrideWith((_) => Stream.value(const {})),
    currentTimeWindowsProvider.overrideWith((_) => Stream.value(const {})),
    placeHoursProvider.overrideWith((_) => Stream.value(const {})),
    // The hours read the current Actions to drop a replaced Action's.
    currentActionsProvider.overrideWith((_) => Stream.value(const {})),
  ];
}

/// Stands in for the OS notification plugin: records what the Nudge
/// notification scheduler and the notification action handler ask of it, and
/// answers the "what is pending / delivered" queries from that record. Unit,
/// widget and journey tests wire it in via
/// `notificationServiceProvider.overrideWithValue(...)` so they never touch a
/// real plugin.
class RecordingNotificationService extends NotificationService {
  RecordingNotificationService() : super.forTesting();

  /// Alarms the OS would hold, by notification id.
  final pending = <int, RecordedRitualAlarm>{};

  /// Ritual notifications sitting in the tray.
  final delivered = <({int id, RitualId ritual})>[];

  /// Every id passed to [cancelReminder], in order.
  final cancelledIds = <int>[];

  /// Every schedule call, in order, for tests asserting on churn.
  final scheduleCalls = <int>[];

  /// What the OS reports for notification permission.
  bool notificationsAllowed = true;

  /// What the OS reports for exact-alarm permission.
  bool exactAlarmsAllowed = false;

  /// How many times a permission request was made.
  int permissionRequests = 0;

  @override
  Future<bool> areNotificationsAllowed() async => notificationsAllowed;

  @override
  Future<bool> requestPermissions() async {
    permissionRequests++;
    return notificationsAllowed;
  }

  /// How many times the system's notification settings were opened.
  int settingsOpenings = 0;

  @override
  Future<bool> openNotificationSettings() async {
    settingsOpenings++;
    return true;
  }

  @override
  Future<bool> canScheduleExactRitualNotifications() async => exactAlarmsAllowed;

  @override
  Future<void> scheduleRitualNotification({
    required int id,
    required RitualId ritual,
    required DateTime fireAt,
    required String payload,
  }) async {
    scheduleCalls.add(id);
    pending[id] =
        RecordedRitualAlarm(ritual, fireAt, payload, exact: exactAlarmsAllowed);
  }

  @override
  Future<List<({int id, String? payload})>> pendingRitualNotifications() async =>
      [for (final e in pending.entries) (id: e.key, payload: e.value.payload)];

  @override
  Future<List<({int id, RitualId ritual})>> deliveredRitualNotifications() async =>
      List.of(delivered);

  @override
  Future<void> cancelReminder(int id) async {
    cancelledIds.add(id);
    pending.remove(id);
    delivered.removeWhere((d) => d.id == id);
  }

  /// The pending alarms of [ritual], soonest first.
  List<RecordedRitualAlarm> alarmsOf(RitualId ritual) => pending.values
      .where((a) => a.ritual == ritual)
      .toList()
    ..sort((a, b) => a.fireAt.compareTo(b.fireAt));
}

class RecordedRitualAlarm {
  const RecordedRitualAlarm(
      this.ritual, this.fireAt, this.payload, {this.exact = false});

  /// Whether the alarm was armed under exact-alarm permission.
  final bool exact;

  final RitualId ritual;
  final DateTime fireAt;
  final String payload;
}

/// A [RecordingNotificationService] for tests that only need the plugin kept
/// out of the way.
class StubNotificationService extends RecordingNotificationService {}

/// A `getNeedsReview` cutoff so far ahead that every stored
/// `last_clarified_at` is older than it — the Actionless freshness gate is
/// wide open. For tests about *which* Outcomes are Stale or Actionless that do
/// not exercise the time box itself.
final actionlessGateOpenCutoff = DateTime.utc(2100);


/// The OS, stood in for the habit notifications: keeps its pending set and
/// its tray in memory.
///
/// The pending set holds the payload of every alarm, so a test can read the
/// day and the wording a notification was armed with.
class FakeHabitNotifications extends NotificationService {
  FakeHabitNotifications() : super.forTesting();

  /// The alarms the OS holds, by notification id.
  final pending = <int, String>{};

  /// The notifications that already fired and sit in the tray.
  final delivered = <int>{};

  /// The titles the OS was given, by notification id.
  final titles = <int, String>{};

  /// The button the OS was given, by notification id.
  final actions = <int, HabitNotificationAction>{};

  /// The labels of the buttons the OS was given, by notification id. A
  /// notification with no button has no entry.
  final buttons = <int, String>{};

  /// The device's time zone, read on the next resume.
  String? deviceZone;

  @override
  Future<void> scheduleHabitNotification({
    required int id,
    required String title,
    required String body,
    required DateTime fireAt,
    required String payload,
    HabitNotificationAction action = HabitNotificationAction.none,
  }) async {
    pending[id] = payload;
    titles[id] = title;
    actions[id] = action;
    // The button is what the OS is given, so the fake asks the same mapping
    // the service uses rather than recording the action alone.
    final button = habitNotificationButton(action);
    if (button == null) {
      buttons.remove(id);
    } else {
      buttons[id] = button.label;
    }
  }

  @override
  Future<void> cancelReminder(int id) async {
    pending.remove(id);
    titles.remove(id);
    delivered.remove(id);
    buttons.remove(id);
  }

  @override
  Future<HabitNotificationsOnDevice> habitNotificationsOnDevice() async => (
        pending: pending.keys.toSet(),
        pendingPayloads: Map.of(pending),
        delivered: delivered.toSet(),
      );

  @override
  Future<bool> refreshLocalTimezone() async {
    final zone = deviceZone;
    if (zone == null || zone == tz.local.name) return false;
    tz.setLocalLocation(tz.getLocation(zone));
    return true;
  }

  /// The days the OS holds a notification for, soonest first.
  List<String> get days => [
        for (final payload in pending.values)
          parseHabitNotificationPayload(payload)!.day,
      ]..sort();
}
