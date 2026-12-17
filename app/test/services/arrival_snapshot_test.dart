/// The arrival snapshot codec (issue #1092).
///
/// The snapshot is what the background arrival code reads while Jeeves is
/// closed. It has to survive a round trip through a file, and a file that
/// cannot be read must never be the reason the app falls over.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/models/habit_for_day.dart';
import 'package:jeeves/services/arrival_snapshot.dart';
import 'package:jeeves/services/arrival_visit_rule.dart';

/// The JSON of a readable rule, with the parts a test wants to break.
String _ruleJson({
  String todayKey = '2026-11-28',
  List<Map<String, Object?>>? commitments,
}) =>
    jsonEncode({
      'todayKey': todayKey,
      'openToday': true,
      'periodCountToday': null,
      'commitments': commitments ?? [
        {
          'id': 'c-1',
          'habitId': 'h-1',
          'chosenOn': '2026-11-02',
          'createdAtUtc': '2026-11-02T09:00:00.000Z',
          'repeatKind': 'every_day',
        },
      ],
      'inactiveSpans': <Object>[],
      'checkInDayKeys': <Object>[],
      'vacationDayKeys': <Object>[],
    });

/// A Habit with the facts the rule needs, for the tests below.
HabitForDayFacts _facts({
  String todayKey = '2026-11-28',
  bool openToday = true,
  HabitRepeatKind repeatKind = HabitRepeatKind.everyDay,
  int? timesPerPeriod,
  List<int>? chosenWeekdays,
  String id = 'c-1',
  String? startsOn,
}) =>
    HabitForDayFacts(
      todayKey: todayKey,
      openToday: openToday,
      periodCountToday: null,
      commitments: [
        HabitCommitment(
          id: id,
          habitId: 'h-1',
          chosenOn: '2026-11-02',
          createdAt: DateTime.utc(2026, 11, 2, 9),
          repeatKind: repeatKind,
          chosenWeekdays: chosenWeekdays,
          timesPerPeriod: timesPerPeriod,
          startsOn: startsOn,
        ),
      ],
      inactiveSpans: const [],
      checkInDayKeys: const {},
      vacationDayKeys: const {},
    );

/// The facts of a measurable Habit: a per-week rule with a target, a pause
/// span, a Check-in day and a Vacation day.
HabitForDayFacts _measurableFacts() => HabitForDayFacts(
      todayKey: '2026-11-28',
      openToday: true,
      periodCountToday: 1,
      commitments: [
        HabitCommitment(
          id: 'c-measurable',
          habitId: 'h-2',
          chosenOn: '2026-11-02',
          createdAt: DateTime.utc(2026, 11, 2, 9),
          repeatKind: HabitRepeatKind.timesPerWeek,
          timesPerPeriod: 3,
          preferredDays: const [1, 3],
          unitLabel: 'pages',
          dailyTargetAmount: 30,
        ),
      ],
      inactiveSpans: const [
        (startsOn: '2026-11-28', endsBefore: '2026-12-05'),
      ],
      checkInDayKeys: const {'2026-11-29'},
      vacationDayKeys: const {'2026-12-10'},
    );

/// Whether two snapshots say the same thing.
///
/// A record compares its lists by identity, so the Places are compared one by
/// one instead.
bool sameSnapshot(ArrivalSnapshot a, ArrivalSnapshot b) {
  if (a.places.length != b.places.length) return false;
  for (var index = 0; index < a.places.length; index++) {
    final first = a.places[index];
    final second = b.places[index];
    if (first.id != second.id) return false;
    if (first.name != second.name) return false;
    if (first.latitudeMicrodegrees != second.latitudeMicrodegrees) return false;
    if (first.longitudeMicrodegrees != second.longitudeMicrodegrees) return false;
    if (first.radiusMeters != second.radiusMeters) return false;
    if (first.dueCount != second.dueCount) return false;
    if (first.dueTitles.length != second.dueTitles.length) return false;
    for (var title = 0; title < first.dueTitles.length; title++) {
      if (first.dueTitles[title] != second.dueTitles[title]) return false;
    }
    if (first.dueHabits.length != second.dueHabits.length) return false;
    for (var habit = 0; habit < first.dueHabits.length; habit++) {
      final a = first.dueHabits[habit];
      final b = second.dueHabits[habit];
      if (jsonEncode(encodeArrivalHabit(a)) !=
          jsonEncode(encodeArrivalHabit(b))) {
        return false;
      }
    }
  }
  return true;
}

/// Whether two visit records say the same thing.
bool sameVisits(Map<String, PlaceVisit> a, Map<String, PlaceVisit> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null) return false;
    if (other.inside != entry.value.inside) return false;
    if (other.notifiedThisVisit != entry.value.notifiedThisVisit) return false;
    if (other.lastExitAtUtc != entry.value.lastExitAtUtc) return false;
  }
  return true;
}

void main() {
  group('the snapshot', () {
    final ArrivalSnapshot snapshot = (
      places: [
        (
          id: 'place-1',
          name: 'Hardware store',
          latitudeMicrodegrees: 52370200,
          longitudeMicrodegrees: 4895200,
          radiusMeters: 150,
          dueCount: 2,
          dueTitles: ['Buy screws', 'Return the drill'],
          dueHabits: [
            (
              title: 'Workout',
              rule: _facts(),
            ),
          ],
        ),
        (
          id: 'place-2',
          name: 'Corner shop',
          latitudeMicrodegrees: 52370300,
          longitudeMicrodegrees: 4895300,
          radiusMeters: 300,
          dueCount: 0,
          dueTitles: [],
          dueHabits: [],
        ),
      ],
    );

    test('survives a round trip through its encoded form', () {
      expect(sameSnapshot(decodeArrivalSnapshot(encodeArrivalSnapshot(snapshot)), snapshot),
          isTrue);
    });

    test('carries a measurable Habit, a pause span and a Vacation day '
        'through a round trip', () {
      final facts = _measurableFacts();
      final ArrivalSnapshot snapshot = (
        places: [
          (
            id: 'place-1',
            name: 'Gym',
            latitudeMicrodegrees: 52370200,
            longitudeMicrodegrees: 4895200,
            radiusMeters: 150,
            dueCount: 0,
            dueTitles: [],
            dueHabits: [
              (
                title: 'Read',
                rule: facts,
              ),
            ],
          ),
        ],
      );

      final decoded = decodeArrivalSnapshot(encodeArrivalSnapshot(snapshot));
      final rule = decoded.places.single.dueHabits.single.rule;

      expect(rule.todayKey, '2026-11-28');
      expect(rule.openToday, isTrue);
      expect(rule.periodCountToday, 1);
      expect(rule.commitments.single.timesPerPeriod, 3);
      expect(rule.commitments.single.preferredDays, [1, 3]);
      expect(rule.commitments.single.unitLabel, 'pages');
      expect(rule.commitments.single.dailyTargetAmount, 30);
      expect(rule.inactiveSpans,
          [(startsOn: '2026-11-28', endsBefore: '2026-12-05')]);
      expect(rule.checkInDayKeys, {'2026-11-29'});
      expect(rule.vacationDayKeys, {'2026-12-10'});

      // The rule answers the same on the days that follow.
      for (var offset = 0; offset < 60; offset++) {
        final day = DateTime.utc(2026, 11, 28 + offset);
        expect(isHabitForDay(rule, day: day), isHabitForDay(facts, day: day),
            reason: 'the day $day');
      }
    });

    test('carries the start date of a non-daily rule', () {
      final facts = _facts(
        repeatKind: HabitRepeatKind.timesPerWeek,
        timesPerPeriod: 3,
        startsOn: '2026-11-04',
      );

      final decoded = decodeArrivalSnapshot(encodeArrivalSnapshot((
        places: [
          (
            id: 'place-1',
            name: 'Gym',
            latitudeMicrodegrees: 52370200,
            longitudeMicrodegrees: 4895200,
            radiusMeters: 150,
            dueCount: 0,
            dueTitles: [],
            dueHabits: [
              (
                title: 'Read',
                rule: facts,
              ),
            ],
          ),
        ],
      )));

      expect(
        decoded.places.single.dueHabits.single.rule.commitments.single.startsOn,
        '2026-11-04',
      );
    });

    test('reads a snapshot written before the start date existed as having '
        'none', () {
      final decoded = decodeArrivalSnapshot(
        '{"places": [{"id": "place-1", "name": "Gym", "dueCount": 0, '
        '"dueTitles": [], "dueHabits": [{"title": "Read", "rule": '
        '${_ruleJson(commitments: [
          {'id': 'c-1', 'habitId': 'h-1', 'chosenOn': '2026-11-02',
           'createdAtUtc': '2026-11-02T09:00:00.000Z', 'repeatKind': 'every_day'},
        ])}}]}]}',
      );

      expect(
        decoded.places.single.dueHabits.single.rule.commitments.single.startsOn,
        isNull,
      );
    });

    test('reads as empty when the text is not a snapshot', () {
      expect(decodeArrivalSnapshot('this is not a snapshot'),
          emptyArrivalSnapshot);
      expect(decodeArrivalSnapshot('{"places": 7}'), emptyArrivalSnapshot);
    });

    test('reads a snapshot written before Habits as having no Habits', () {
      final decoded = decodeArrivalSnapshot(
        '{"version": 1, "places": [{"id": "place-1", "name": "Home", '
        '"dueCount": 1, "dueTitles": ["Buy screws"]}]}',
      );

      expect(decoded.places.single.dueHabits, isEmpty);
      expect(decoded.places.single.dueTitles, ['Buy screws']);
    });

    test('skips a Habit without a title and a day that is not a string', () {
      final decoded = decodeArrivalSnapshot(
        '{"places": [{"id": "place-1", "dueHabits": ['
        '{"title": "No rule"}, '
        '{"title": "Workout", "rule": ${_ruleJson()}}'
        ']}]}',
      );

      final habits = decoded.places.single.dueHabits;
      expect(habits, hasLength(1));
      expect(habits.single.title, 'Workout');
    });

    test('skips a Habit whose rule cannot be read, and keeps its sibling', () {
      final decoded = decodeArrivalSnapshot(
        '{"places": [{"id": "place-1", "dueCount": 1, "dueTitles": ["Screws"], '
        '"dueHabits": ['
        '{"title": "No rule"}, '
        '{"title": "Bad kind", "rule": ${_ruleJson(commitments: [
          {'id': 'c-1', 'habitId': 'h-1', 'chosenOn': '2026-11-02',
           'createdAtUtc': '2026-11-02T09:00:00.000Z', 'repeatKind': 'every_other_day'},
        ])}}, '
        '{"title": "Bad day", "rule": ${_ruleJson(todayKey: 'the 28th')}}, '
        '{"title": "Bad chosen day", "rule": ${_ruleJson(commitments: [
          {'id': 'c-1', 'habitId': 'h-1', 'chosenOn': 'the 2nd of November',
           'createdAtUtc': '2026-11-02T09:00:00.000Z', 'repeatKind': 'every_day'},
        ])}}, '
        '{"title": "Workout", "rule": ${_ruleJson()}}'
        ']}]}',
      );

      final place = decoded.places.single;
      expect(place.dueHabits.map((habit) => habit.title), ['Workout']);
      expect(place.dueTitles, ['Screws']);
    });

    test('reads a snapshot written before the Habit carried its rule as '
        'having no Habits', () {
      final decoded = decodeArrivalSnapshot(
        '{"version": 1, "places": [{"id": "place-1", "name": "Gym", '
        '"dueCount": 0, "dueTitles": [], '
        '"dueHabits": [{"title": "Workout", "forDayKeys": ["2026-11-28"]}]}]}',
      );

      expect(decoded.places.single.dueHabits, isEmpty);
    });

    test('skips a Place that cannot be read, and keeps the rest', () {
      final decoded = decodeArrivalSnapshot(
        '{"places": [{"name": "No id"}, {"id": "place-1", "name": "Home"}]}',
      );

      expect(decoded.places, hasLength(1));
      expect(decoded.places.single.id, 'place-1');
      expect(decoded.places.single.name, 'Home');
    });
  });

  group('the visit record', () {
    final visits = {
      'place-1': (
        inside: false,
        lastExitAtUtc: DateTime.utc(2026, 11, 26, 9, 30),
        notifiedThisVisit: true,
      ),
      'place-2': (
        inside: true,
        lastExitAtUtc: null,
        notifiedThisVisit: false,
      ),
    };

    test('survives a round trip through its encoded form', () {
      expect(sameVisits(decodeVisitRecord(encodeVisitRecord(visits)), visits),
          isTrue);
    });

    test('reads as empty when the text is not a visit record', () {
      expect(decodeVisitRecord('this is not a visit record'), isEmpty);
      expect(decodeVisitRecord('{"visits": 7}'), isEmpty);
    });
  });

  group('the files', () {
    late Directory directory;
    late ArrivalFiles files;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('jeeves-arrival-files');
      files = ArrivalFiles(directory);
    });

    tearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    test('a file that is not there reads as empty', () async {
      expect(await files.readSnapshot(), emptyArrivalSnapshot);
      expect(await files.readVisits(), isEmpty);
    });

    test('a file that cannot be read reads as empty', () async {
      await files.snapshotFile.writeAsString('this is not a snapshot');
      await files.visitsFile.writeAsString('this is not a visit record');

      expect(await files.readSnapshot(), emptyArrivalSnapshot);
      expect(await files.readVisits(), isEmpty);
    });

    test('a written snapshot is read back', () async {
      const ArrivalSnapshot snapshot = (
        places: [
          (
            id: 'place-1',
            name: 'Hardware store',
            latitudeMicrodegrees: 52370200,
            longitudeMicrodegrees: 4895200,
            radiusMeters: 150,
            dueCount: 1,
            dueTitles: ['Buy screws'],
            dueHabits: [],
          ),
        ],
      );

      await files.writeSnapshot(snapshot);

      expect(sameSnapshot(await files.readSnapshot(), snapshot), isTrue);
    });

    test('a written visit record is read back', () async {
      final visits = {
        'place-1': (
          inside: false,
          lastExitAtUtc: DateTime.utc(2026, 11, 26, 9, 30),
          notifiedThisVisit: true,
        ),
      };

      await files.writeVisits(visits);

      expect(sameVisits(await files.readVisits(), visits), isTrue);
    });
  });
}
