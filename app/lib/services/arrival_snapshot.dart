/// The device-local arrival snapshot — the Outcomes and Habits due at each
/// Place the user asked to hear about on arrival (issues #1092, #1095).
///
/// The arrival notification is raised while Jeeves is closed, and the
/// background code may not open the store. So the foreground app writes down
/// what the background code needs, and the background code reads that down
/// instead.
///
/// The snapshot is a **copy**, not the truth: it says what was due the last
/// time Jeeves was open. An Outcome finished on another device stays in it
/// until Jeeves next runs here. The store is the truth; this is the copy of it
/// that travels to the background.
///
/// A Habit travels as the facts the "is this Habit for this day" rule needs,
/// so the background code judges the day the arrival comes on — however many
/// days after the snapshot was written that is.
///
/// Two files, both in the app's private support directory, both never synced:
///
/// - `arrival_snapshot.json` — the Places and what is due at each.
/// - `arrival_visits.json` — what the phone remembers about the visits.
///
/// A file that is missing, empty or unreadable reads as empty: a phone that
/// has never been here has nothing to say, and a file that cannot be read is
/// no reason to crash the app that is running.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/habit_commitment.dart';
import '../models/habit_for_day.dart';
import 'arrival_visit_rule.dart';

/// The name of the file holding the snapshot.
const String arrivalSnapshotFileName = 'arrival_snapshot.json';

/// The name of the file holding the visit record.
const String arrivalVisitsFileName = 'arrival_visits.json';

/// The name of the file holding the areas Jeeves last registered with the OS.
const String arrivalGeofencesFileName = 'arrival_geofences.json';

/// The version of the format this build writes.
const int arrivalSnapshotFormatVersion = 2;

/// One Habit due at a Place, and the facts the "is this Habit for this day"
/// rule needs.
///
/// A day key is a local calendar day, `YYYY-MM-DD`. The arrival can come days
/// after Jeeves was last open, so the Habit carries the rule's inputs rather
/// than a list of days: the background code judges the arrival day itself.
typedef ArrivalHabit = ({String title, HabitForDayFacts rule});

/// One Place the user asked to hear about, and what is due there.
///
/// [dueCount] and [dueTitles] are the Outcomes due; [dueHabits] are the Habits.
typedef ArrivalPlace = ({
  String id,
  String name,
  int latitudeMicrodegrees,
  int longitudeMicrodegrees,
  int radiusMeters,
  int dueCount,
  List<String> dueTitles,
  List<ArrivalHabit> dueHabits,
});

/// The switched-on Places, and what is due at each of them.
typedef ArrivalSnapshot = ({List<ArrivalPlace> places});

/// The snapshot of a phone that has nothing switched on.
const ArrivalSnapshot emptyArrivalSnapshot = (places: <ArrivalPlace>[]);

/// How many titles the snapshot carries for one Place.
const int arrivalDueTitlesLimit = 3;

/// The encoded form of one Habit entry, as it stands in the snapshot file.
Map<String, Object?> encodeArrivalHabit(ArrivalHabit habit) => {
      'title': habit.title,
      'rule': _encodeHabitRule(habit.rule),
    };

/// The encoded form of the facts the "is this Habit for this day" rule needs.
Map<String, Object?> _encodeHabitRule(HabitForDayFacts facts) => {
      'todayKey': facts.todayKey,
      'openToday': facts.openToday,
      'periodCountToday': facts.periodCountToday,
      'commitments': [
        for (final commitment in facts.commitments) _encodeCommitment(commitment),
      ],
      'inactiveSpans': [
        for (final span in facts.inactiveSpans)
          {'startsOn': span.startsOn, 'endsBefore': span.endsBefore},
      ],
      'checkInDayKeys': (facts.checkInDayKeys.toList()..sort()),
      'vacationDayKeys': (facts.vacationDayKeys.toList()..sort()),
    };

/// The encoded form of one commitment.
Map<String, Object?> _encodeCommitment(HabitCommitment commitment) => {
      'id': commitment.id,
      'habitId': commitment.habitId,
      'chosenOn': commitment.chosenOn,
      'createdAtUtc': commitment.createdAt.toUtc().toIso8601String(),
      'repeatKind': commitment.repeatKind.storedValue,
      'chosenWeekdays': commitment.chosenWeekdays,
      'timesPerPeriod': commitment.timesPerPeriod,
      'intervalDays': commitment.intervalDays,
      'preferredDays': commitment.preferredDays,
      'unitLabel': commitment.unitLabel,
      'dailyTargetAmount': commitment.dailyTargetAmount,
      'startsOn': commitment.startsOn,
    };

/// The facts the rule needs, or null when the text does not hold them.
///
/// A Habit whose facts cannot be read is skipped whole: a commitment list
/// that lost one of its commitments could pick the wrong commitment in force.
HabitForDayFacts? _decodeHabitRule(Object? value) {
  if (value is! Map) return null;
  final todayKey = value['todayKey'];
  if (todayKey is! String) return null;
  final openToday = value['openToday'];
  if (openToday is! bool) return null;

  final rawCommitments = value['commitments'];
  if (rawCommitments is! List) return null;
  final commitments = <HabitCommitment>[];
  for (final entry in rawCommitments) {
    final commitment = _decodeCommitment(entry);
    if (commitment == null) return null;
    commitments.add(commitment);
  }

  final rawSpans = value['inactiveSpans'];
  if (rawSpans is! List) return null;
  final spans = <HabitInactiveSpan>[];
  for (final entry in rawSpans) {
    if (entry is! Map) return null;
    final startsOn = entry['startsOn'];
    if (startsOn is! String) return null;
    final endsBefore = entry['endsBefore'];
    if (endsBefore != null && endsBefore is! String) return null;
    spans.add((startsOn: startsOn, endsBefore: endsBefore as String?));
  }

  try {
    return HabitForDayFacts(
      todayKey: todayKey,
      openToday: openToday,
      periodCountToday: _readNullableInt(value['periodCountToday']),
      commitments: commitments,
      inactiveSpans: spans,
      checkInDayKeys: _readStringSet(value['checkInDayKeys']),
      vacationDayKeys: _readStringSet(value['vacationDayKeys']),
    );
  } on ArgumentError {
    return null;
  }
}

/// The commitment the text holds, or null when it does not hold one.
HabitCommitment? _decodeCommitment(Object? value) {
  if (value is! Map) return null;
  final id = value['id'];
  final habitId = value['habitId'];
  final chosenOn = value['chosenOn'];
  final createdAtText = value['createdAtUtc'];
  final repeatKindText = value['repeatKind'];
  if (id is! String ||
      habitId is! String ||
      chosenOn is! String ||
      createdAtText is! String ||
      repeatKindText is! String) {
    return null;
  }
  final repeatKind = HabitRepeatKind.tryParse(repeatKindText);
  if (repeatKind == null) return null;
  final createdAt = DateTime.tryParse(createdAtText);
  if (createdAt == null) return null;
  try {
    return HabitCommitment(
      id: id,
      habitId: habitId,
      chosenOn: chosenOn,
      createdAt: createdAt.toUtc(),
      repeatKind: repeatKind,
      chosenWeekdays: _readIntList(value['chosenWeekdays']),
      timesPerPeriod: _readNullableInt(value['timesPerPeriod']),
      intervalDays: _readNullableInt(value['intervalDays']),
      preferredDays: _readIntList(value['preferredDays']),
      unitLabel: value['unitLabel'] is String ? value['unitLabel'] as String : null,
      dailyTargetAmount: _readNullableDouble(value['dailyTargetAmount']),
      startsOn: value['startsOn'] is String ? value['startsOn'] as String : null,
    );
  } on ArgumentError {
    return null;
  }
}

/// Encodes a snapshot as the text of `arrival_snapshot.json`.
String encodeArrivalSnapshot(ArrivalSnapshot snapshot) => jsonEncode({
      'version': arrivalSnapshotFormatVersion,
      'places': [
        for (final place in snapshot.places)
          {
            'id': place.id,
            'name': place.name,
            'latitudeMicrodegrees': place.latitudeMicrodegrees,
            'longitudeMicrodegrees': place.longitudeMicrodegrees,
            'radiusMeters': place.radiusMeters,
            'dueCount': place.dueCount,
            'dueTitles': place.dueTitles,
            'dueHabits': [
              for (final habit in place.dueHabits) encodeArrivalHabit(habit),
            ],
          },
      ],
    });

/// Decodes the text of `arrival_snapshot.json`.
///
/// A text that cannot be read — not JSON, not the shape this build writes —
/// reads as an empty snapshot rather than raising: the arrival path must never
/// be the reason the app falls over. A single unreadable Place is skipped,
/// and the rest of the snapshot stands.
ArrivalSnapshot decodeArrivalSnapshot(String source) {
  final decoded = _decodeObject(source);
  if (decoded == null) return emptyArrivalSnapshot;
  final rawPlaces = decoded['places'];
  if (rawPlaces is! List) return emptyArrivalSnapshot;

  final places = <ArrivalPlace>[];
  for (final entry in rawPlaces) {
    if (entry is! Map) continue;
    final id = entry['id'];
    if (id is! String || id.isEmpty) continue;
    places.add((
      id: id,
      name: _readString(entry['name']),
      latitudeMicrodegrees: _readInt(entry['latitudeMicrodegrees']),
      longitudeMicrodegrees: _readInt(entry['longitudeMicrodegrees']),
      radiusMeters: _readInt(entry['radiusMeters']),
      dueCount: _readInt(entry['dueCount']),
      dueTitles: _readStringList(entry['dueTitles']),
      dueHabits: _readHabits(entry['dueHabits']),
    ));
  }
  if (places.isEmpty) return emptyArrivalSnapshot;
  return (places: places);
}

/// Encodes the visit record as the text of `arrival_visits.json`.
String encodeVisitRecord(Map<String, PlaceVisit> visits) => jsonEncode({
      'version': arrivalSnapshotFormatVersion,
      'visits': {
        for (final entry in visits.entries)
          entry.key: {
            'inside': entry.value.inside,
            'lastExitAtUtc': entry.value.lastExitAtUtc?.toUtc().toIso8601String(),
            'notifiedThisVisit': entry.value.notifiedThisVisit,
          },
      },
    });

/// Decodes the text of `arrival_visits.json`.
///
/// As with the snapshot, a text that cannot be read reads as no visits at
/// all: the phone then treats the next arrival as the first of a new visit,
/// which is the safe way to be wrong.
Map<String, PlaceVisit> decodeVisitRecord(String source) {
  final decoded = _decodeObject(source);
  if (decoded == null) return <String, PlaceVisit>{};
  final rawVisits = decoded['visits'];
  if (rawVisits is! Map) return <String, PlaceVisit>{};

  final visits = <String, PlaceVisit>{};
  for (final entry in rawVisits.entries) {
    if (entry.key is! String || entry.key.isEmpty) continue;
    if (entry.value is! Map) continue;
    final visit = entry.value as Map;
    visits[entry.key as String] = (
      inside: visit['inside'] == true,
      lastExitAtUtc: _readInstant(visit['lastExitAtUtc']),
      notifiedThisVisit: visit['notifiedThisVisit'] == true,
    );
  }
  return visits;
}

/// The two files the arrival path reads and writes on this device.
class ArrivalFiles {
  ArrivalFiles(this.directory);

  /// The files where they live in the running app: the app's own private
  /// support directory.
  static Future<ArrivalFiles> inApplicationSupport() async =>
      ArrivalFiles(await getApplicationSupportDirectory());

  /// The directory the two files live in.
  final Directory directory;

  /// The file holding the snapshot.
  File get snapshotFile => File(p.join(directory.path, arrivalSnapshotFileName));

  /// The file holding the visit record.
  File get visitsFile => File(p.join(directory.path, arrivalVisitsFileName));

  /// The file holding the areas last registered with the OS, by Place id.
  /// Only the foreground app reads it.
  File get geofencesFile => File(p.join(directory.path, arrivalGeofencesFileName));

  /// Reads the snapshot. A file that is missing or unreadable reads as empty.
  Future<ArrivalSnapshot> readSnapshot() async {
    try {
      final source = await snapshotFile.readAsString();
      return decodeArrivalSnapshot(source);
    } on Object {
      return emptyArrivalSnapshot;
    }
  }

  /// Writes the snapshot, so that a reader never sees half of one.
  Future<void> writeSnapshot(ArrivalSnapshot snapshot) =>
      _writeAtomically(snapshotFile, encodeArrivalSnapshot(snapshot));

  /// Reads the visit record. A file that is missing or unreadable reads as
  /// empty.
  Future<Map<String, PlaceVisit>> readVisits() async {
    try {
      final source = await visitsFile.readAsString();
      return decodeVisitRecord(source);
    } on Object {
      return <String, PlaceVisit>{};
    }
  }

  /// Writes the visit record, so that a reader never sees half of one.
  Future<void> writeVisits(Map<String, PlaceVisit> visits) =>
      _writeAtomically(visitsFile, encodeVisitRecord(visits));

  /// Reads the areas last registered with the OS, by Place id. A file that is
  /// missing or unreadable reads as none: every Place is then registered
  /// again, which is the safe way to be wrong.
  Future<Map<String, String>> readRegisteredAreas() async {
    try {
      final decoded = _decodeObject(await geofencesFile.readAsString());
      final areas = decoded?['areas'];
      if (areas is! Map) return <String, String>{};
      return {
        for (final entry in areas.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } on Object {
      return <String, String>{};
    }
  }

  /// Writes the areas last registered with the OS.
  Future<void> writeRegisteredAreas(Map<String, String> areas) =>
      _writeAtomically(
        geofencesFile,
        jsonEncode({'version': arrivalSnapshotFormatVersion, 'areas': areas}),
      );

  /// Writes [text] to [file] through a temporary file, so that a reader — the
  /// background arrival code — sees either the old file or the new one, never
  /// half of the new one.
  Future<void> _writeAtomically(File file, String text) async {
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(text, flush: true);
    await temporary.rename(file.path);
  }
}

/// The JSON object [source] holds, or null when it holds no object.
Map<String, Object?>? _decodeObject(String source) {
  try {
    final decoded = jsonDecode(source);
    if (decoded is! Map) return null;
    return decoded.cast<String, Object?>();
  } on FormatException {
    return null;
  }
}

/// The string [value] holds, or the empty string.
String _readString(Object? value) => value is String ? value : '';

/// The int [value] holds, or zero.
int _readInt(Object? value) => value is int ? value : 0;

/// The strings [value] holds, or none.
List<String> _readStringList(Object? value) {
  if (value is! List) return const <String>[];
  return [
    for (final entry in value)
      if (entry is String) entry,
  ];
}

/// The strings [value] holds as a set, or none.
Set<String> _readStringSet(Object? value) =>
    _readStringList(value).toSet();

/// The int [value] holds, or null.
int? _readNullableInt(Object? value) => value is int ? value : null;

/// The double [value] holds, or null.
///
/// A whole number is read as a double: a target written as `30` by another
/// writer is still a target.
double? _readNullableDouble(Object? value) =>
    value is num ? value.toDouble() : null;

/// The ints [value] holds, or null.
List<int>? _readIntList(Object? value) {
  if (value is! List) return null;
  final days = <int>[];
  for (final entry in value) {
    if (entry is! int) return null;
    days.add(entry);
  }
  return List<int>.unmodifiable(days);
}

/// The Habits [value] holds. A missing field, or an entry without a title,
/// reads as no Habit; a day that is not a string is skipped, and so is a
/// Habit whose rule cannot be read.
List<ArrivalHabit> _readHabits(Object? value) {
  if (value is! List) return const <ArrivalHabit>[];
  final habits = <ArrivalHabit>[];
  for (final entry in value) {
    if (entry is! Map) continue;
    final title = entry['title'];
    if (title is! String || title.isEmpty) continue;
    final rule = _decodeHabitRule(entry['rule']);
    if (rule == null) continue;
    habits.add((
      title: title,
      rule: rule,
    ));
  }
  return habits;
}

/// The instant [value] holds, or null.
DateTime? _readInstant(Object? value) {
  if (value is! String) return null;
  final parsed = DateTime.tryParse(value);
  return parsed?.toUtc();
}
