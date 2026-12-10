/// The arrival snapshot journey (issue #1092), over a real store and the
/// real providers.
///
/// The background arrival code may not open the store, so the foreground app
/// writes down what is due at each Place the user asked to hear about. This
/// journey proves that the snapshot says what it should: the Outcomes due at
/// a switched-on Place, and nothing else.
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:jeeves/database/daos/habit_dao.dart' show HabitCommitmentDraft;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart'
    show HabitRepeatKind, habitDayKey;
import 'package:jeeves/models/habit_for_day.dart' show isHabitForDay;
import 'package:jeeves/models/habit_progress.dart' show HabitHistory;
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/models/place_area.dart';
import 'package:jeeves/providers/arrival_notification_settings.dart';
import 'package:jeeves/providers/arrival_snapshot_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/habit_progress_provider.dart'
    show habitHistoriesProvider;
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/services/location_source.dart';
import 'package:jeeves/services/arrival_snapshot.dart';
import 'package:jeeves/services/arrival_visit_rule.dart';
import 'package:jeeves/services/geofence_registrar.dart'
    show arrivalAreaSignature;

import '../helpers/fake_geofence_registrar.dart';
import '../helpers/fake_location_source.dart';
import '../helpers/fake_preferences_store.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The lookup of where the files are, held until the test lets it answer.
///
/// It says when a write has asked for the files, so a journey closes the app
/// only once a write is really waiting on the lookup.
///
/// [answer] and [fail] say how the lookup ends; [isAnswered] tells whether it
/// has ended yet, so a journey can end it whatever happens.
class HeldFilesLookup implements Future<ArrivalFiles> {
  HeldFilesLookup();

  final Completer<ArrivalFiles> _answer = Completer<ArrivalFiles>();

  bool _wasAsked = false;

  /// Whether a write has asked for the files.
  bool get wasAsked => _wasAsked;

  /// Whether the lookup has ended.
  bool get isAnswered => _answer.isCompleted;

  /// Says where the files are.
  void answer(ArrivalFiles files) => _answer.complete(files);

  /// Says the lookup failed.
  void fail(Object error) => _answer.completeError(error);

  @override
  Future<R> then<R>(
    FutureOr<R> Function(ArrivalFiles value) onValue, {
    Function? onError,
  }) {
    _wasAsked = true;
    return _answer.future.then(onValue, onError: onError);
  }

  @override
  Future<ArrivalFiles> catchError(
    Function onError, {
    bool Function(Object error)? test,
  }) =>
      _answer.future.catchError(onError, test: test);

  @override
  Future<ArrivalFiles> whenComplete(FutureOr<void> Function() action) =>
      _answer.future.whenComplete(action);

  @override
  Stream<ArrivalFiles> asStream() => _answer.future.asStream();

  @override
  Future<ArrivalFiles> timeout(
    Duration timeLimit, {
    FutureOr<ArrivalFiles> Function()? onTimeout,
  }) =>
      _answer.future.timeout(timeLimit, onTimeout: onTimeout);
}

/// The point of the Place named "Hardware store".
const double _storeLatitude = 52.3702;
const double _storeLongitude = 4.8952;

/// The point of the Place named "Corner shop".
const double _shopLatitude = 52.3710;
const double _shopLongitude = 4.8960;

/// The point of the one-time pin.
const double _pinLatitude = 52.3720;
const double _pinLongitude = 4.8970;

/// Saturday 28 November 2026, midday: the day every Habit test runs on, so
/// nothing here depends on the day the suite runs.
final DateTime _clockNow = DateTime(2026, 11, 28, 12);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Directory directory;
  late ArrivalFiles files;
  late ProviderContainer container;
  late FakeGeofenceRegistrar registrar;
  late FakeLocationSource location;

  /// The writer of a test that closed the app itself, so that the teardown
  /// below does not read a container that is already gone.
  ArrivalSnapshotWriter? writerOfAClosedApp;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    directory = Directory.systemTemp.createTempSync('jeeves-arrival-snapshot');
    files = ArrivalFiles(directory);
    registrar = FakeGeofenceRegistrar();
    location = FakeLocationSource()
      ..permissionState = LocationPermission.always;
    container = ProviderContainer(overrides: [
      geofenceRegistrarProvider.overrideWithValue(registrar),
      locationSourceProvider.overrideWithValue(location),
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => _clockNow),
      arrivalFilesProvider.overrideWith((ref) async => files),
    ]);
    // Nothing else reads the reconciler, so without this it would never run —
    // the same watch `main.dart` makes.
    container.listen(arrivalSnapshotReconcilerProvider, (_, _) {});
    writerOfAClosedApp = null;
  });

  tearDown(() async {
    // The writer may still be writing files into the folder deleted below, so
    // stop new writes, let the queued ones finish, then close and delete. A
    // test that closed the app itself hands its writer over.
    final closed = writerOfAClosedApp;
    final writer = closed ?? container.read(arrivalSnapshotWriterProvider);
    if (closed == null) container.dispose();
    await writer?.settled();
    await db.close();
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  /// Creates a named Place and returns its id.
  Future<String> createPlace(String name, double latitude, double longitude) async {
    final id = await db.placeDao.createNamedPlace(
      name: name,
      latitudeDegrees: latitude,
      longitudeDegrees: longitude,
      radiusMeters: 150,
      userId: _userId,
    );
    return id!;
  }

  /// Creates an Outcome with a current Action, and returns the Action's id.
  Future<String> createOutcome(String id, String title) async {
    final now = DateTime.now();
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(title),
          intent: const Value('next'),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
    await seedCurrentAction(db, outcomeId: id, text: 'work on $title', userId: _userId);
    return (await db.actionDao.getCurrentAction(id))!.id;
  }

  /// Puts the Outcome at a named Place.
  Future<void> putAtPlace(String outcomeId, String placeId) async {
    final actionId = (await db.actionDao.getCurrentAction(outcomeId))!.id;
    await db.actionDao.setNamedPlace(actionId, placeId);
  }

  /// Puts the Outcome at a one-time pin of its own.
  Future<void> putAtPin(String outcomeId) async {
    final actionId = (await db.actionDao.getCurrentAction(outcomeId))!.id;
    await db.actionDao.setPin(
      actionId,
      PlaceArea.create(
        latitudeDegrees: _pinLatitude,
        longitudeDegrees: _pinLongitude,
      )!,
    );
  }

  /// Gives the Outcome a time window that closed earlier today.
  Future<void> closeItsTimeWindow(String outcomeId) async {
    final windowId = await db.timeWindowDao.createTimeWindow(
      name: 'Early',
      // One minute after midnight, on every day: closed by the time the test
      // runs, whatever hour it is.
      hours: {
        for (var day = 1; day <= 7; day++)
          day: (startMinute: 1, endMinute: 2),
      },
      userId: _userId,
    );
    final actionId = (await db.actionDao.getCurrentAction(outcomeId))!.id;
    await db.actionDao.setTimeWindow(actionId, windowId);
  }

  /// Waits for the snapshot on disk to say what the test waits for.
  Future<ArrivalSnapshot> waitForSnapshot(
    bool Function(ArrivalSnapshot snapshot) done,
  ) async {
    ArrivalSnapshot last = emptyArrivalSnapshot;
    for (var attempt = 0; attempt < 800; attempt++) {
      last = await files.readSnapshot();
      if (done(last)) return last;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final raw = files.snapshotFile.existsSync()
        ? files.snapshotFile.readAsStringSync()
        : '(no file)';
    fail('the arrival snapshot never held what the test waited for.\n'
        'file: $raw');
  }

  /// Waits until the Habit histories the snapshot is built from satisfy
  /// [done], or fails with [what].
  Future<void> waitUntilHistoriesShow(
    bool Function(List<HabitHistory> histories) done,
    String what,
  ) async {
    for (var attempt = 0; attempt < 800; attempt++) {
      final histories = container.read(habitHistoriesProvider).value;
      if (histories != null && done(histories)) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('never happened: $what');
  }

  /// Waits for the visit record on disk to say what the test waits for.
  Future<Map<String, PlaceVisit>> waitForVisits(
    bool Function(Map<String, PlaceVisit> visits) done,
  ) async {
    for (var attempt = 0; attempt < 800; attempt++) {
      final visits = await files.readVisits();
      if (done(visits)) return visits;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('the visit record never held what the test waited for');
  }

  /// The Place with [id] in the snapshot, or null.
  ArrivalPlace? placeIn(ArrivalSnapshot snapshot, String id) {
    for (final place in snapshot.places) {
      if (place.id == id) return place;
    }
    return null;
  }

  /// The days the Habit is for, from [from] on, judged by the same rule the
  /// background arrival code uses.
  List<String> dayKeysFor(ArrivalHabit habit, DateTime from, int count) => [
        for (var offset = 0; offset < count; offset++)
          DateTime.utc(from.year, from.month, from.day + offset),
      ]
          .where((day) => isHabitForDay(habit.rule, day: day))
          .map(habitDayKey)
          .toList();

  test('the snapshot holds what is due at a switched-on Place, and nothing '
      'else', () async {
    final storeId = await createPlace('Hardware store', _storeLatitude, _storeLongitude);
    final shopId = await createPlace('Corner shop', _shopLatitude, _shopLongitude);

    // Two Outcomes at the hardware store: one plainly due, and one whose time
    // window closed earlier today. The time of day makes no difference to the
    // arrival notification — the user is at the Place, and the Outcome is
    // there.
    await createOutcome('o-screws', 'Buy screws');
    await putAtPlace('o-screws', storeId);
    await createOutcome('o-drill', 'Return the drill');
    await putAtPlace('o-drill', storeId);
    await closeItsTimeWindow('o-drill');

    // An Outcome at a one-time pin: a pin belongs to a single Action and is
    // never listed, so it is never a Place to arrive at.
    await createOutcome('o-pin', 'Find the shed');
    await putAtPin('o-pin');

    // An Outcome at a Place the user did not switch on.
    await createOutcome('o-shop', 'Milk');
    await putAtPlace('o-shop', shopId);

    // The user asked to hear about the hardware store only.
    await container
        .read(arrivalPlaceIdsProvider.notifier)
        .turnOn(storeId);

    final snapshot = await waitForSnapshot(
      (snapshot) => (placeIn(snapshot, storeId)?.dueCount ?? 0) == 2,
    );

    final store = placeIn(snapshot, storeId)!;
    expect(store.name, 'Hardware store');
    expect(store.dueCount, 2);
    expect(store.dueTitles, contains('Buy screws'));
    expect(store.dueTitles, contains('Return the drill'));
    expect(store.latitudeMicrodegrees, 52370200);
    expect(store.longitudeMicrodegrees, 4895200);
    expect(store.radiusMeters, 150);

    // The Place with the switch off is not in the snapshot, and neither is
    // the pin: the snapshot holds the switched-on Place and nothing else.
    expect(placeIn(snapshot, shopId), isNull);
    expect(snapshot.places, hasLength(1));
  });

  test('finishing an Outcome takes it out of the snapshot', () async {
    final storeId = await createPlace('Hardware store', _storeLatitude, _storeLongitude);
    await createOutcome('o-screws', 'Buy screws');
    await putAtPlace('o-screws', storeId);
    await container
        .read(arrivalPlaceIdsProvider.notifier)
        .turnOn(storeId);

    await waitForSnapshot(
      (snapshot) => (placeIn(snapshot, storeId)?.dueCount ?? 0) == 1,
    );

    // The user finishes it.
    await db.todoDao.markDone('o-screws');

    final snapshot = await waitForSnapshot(
      (snapshot) => placeIn(snapshot, storeId)?.dueCount == 0,
    );
    expect(placeIn(snapshot, storeId)!.dueTitles, isEmpty);
  });

  test('switching a Place off takes it and its visit out', () async {
    final storeId = await createPlace('Hardware store', _storeLatitude, _storeLongitude);
    await createOutcome('o-screws', 'Buy screws');
    await putAtPlace('o-screws', storeId);
    await container
        .read(arrivalPlaceIdsProvider.notifier)
        .turnOn(storeId);

    await waitForSnapshot(
      (snapshot) => placeIn(snapshot, storeId) != null,
    );

    // The phone remembers a visit at that Place.
    await files.writeVisits({
      storeId: (
        inside: false,
        lastExitAtUtc: DateTime.utc(2026, 11, 26, 9, 30),
        notifiedThisVisit: true,
      ),
    });

    // The user switches the Place off.
    await container
        .read(arrivalPlaceIdsProvider.notifier)
        .turnOff(storeId);

    final snapshot = await waitForSnapshot(
      (snapshot) => placeIn(snapshot, storeId) == null,
    );
    expect(snapshot.places, isEmpty);

    // The visit at a Place Jeeves no longer watches is gone too.
    final visits = await waitForVisits((visits) => !visits.containsKey(storeId));
    expect(visits, isEmpty);
  });

  test('a switch-off the phone refuses keeps the Place and its visit',
      () async {
    final storeId = await createPlace('Hardware store', _storeLatitude, _storeLongitude);
    await createOutcome('o-screws', 'Buy screws');
    await putAtPlace('o-screws', storeId);
    await container
        .read(arrivalPlaceIdsProvider.notifier)
        .turnOn(storeId);

    await waitForSnapshot(
      (snapshot) => placeIn(snapshot, storeId) != null,
    );

    // The phone remembers a visit at that Place.
    await files.writeVisits({
      storeId: (
        inside: false,
        lastExitAtUtc: DateTime.utc(2026, 11, 26, 9, 30),
        notifiedThisVisit: true,
      ),
    });

    // From here on the phone refuses to keep the record. The phone answers
    // in a turn of the event loop, as a phone's storage does.
    SharedPreferencesStorePlatform.instance = RefusingPreferencesStore(
      refusedKeySuffix: arrivalNotificationPlaceIdsKey,
      delay: const Duration(milliseconds: 50),
    );

    // The user turns the switch off, and the phone refuses.
    await expectLater(
      container.read(arrivalPlaceIdsProvider.notifier).turnOff(storeId),
      throwsA(isA<ArrivalPreferenceWriteFailed>()),
    );

    // Let every write the refusal set off settle.
    for (var attempt = 0; attempt < 20; attempt++) {
      await container.read(arrivalSnapshotWriterProvider)!.settled();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    // The switch is still on — the phone refused to turn it off — so Jeeves
    // still watches the Place, and the visit at it is still there. A visit
    // that was lost would let the user be told about the same visit twice.
    final snapshot = await files.readSnapshot();
    expect(placeIn(snapshot, storeId), isNotNull);
    final visits = await files.readVisits();
    expect(visits.containsKey(storeId), isTrue);
  });

  group('the Habits due at a Place', () {
    const everyDay = HabitCommitmentDraft(repeatKind: HabitRepeatKind.everyDay);

    /// Creates a Habit and returns its id.
    Future<String> createHabit(
      String title, {
      HabitCommitmentDraft commitment = everyDay,
    }) =>
        db.habitDao.createHabit(
          userId: _userId,
          title: title,
          today: '2026-11-28',
          now: _clockNow,
          firstCommitment: commitment,
        );

    Future<void> switchOn(String placeId) =>
        container.read(arrivalPlaceIdsProvider.notifier).turnOn(placeId);

    /// Whether the histories hold the pause of [habitId] that starts on
    /// [from] and, when [until] is given, ends before that day.
    bool isPaused(
      List<HabitHistory> histories,
      String habitId, {
      required String from,
      String? until,
    }) {
      for (final history in histories) {
        if (history.habit.id != habitId) continue;
        return history.inactivePeriods.any((period) =>
            period.startsOn == from && period.endsBefore == until);
      }
      return false;
    }

    test('an every-day Habit is in the snapshot with every day of the week',
        () async {
      final gymId = await createPlace('Gym', _storeLatitude, _storeLongitude);
      final habitId = await createHabit('Workout');
      await db.habitDao.setNamedPlace(habitId, gymId, now: _clockNow);
      await switchOn(gymId);

      final snapshot = await waitForSnapshot(
        (snapshot) => (placeIn(snapshot, gymId)?.dueHabits ?? []).isNotEmpty,
      );

      final gym = placeIn(snapshot, gymId)!;
      expect(gym.dueCount, 0);
      expect(gym.dueHabits.single.title, 'Workout');
      expect(
          dayKeysFor(gym.dueHabits.single, DateTime.utc(2026, 11, 28), 7), [
        '2026-11-28',
        '2026-11-29',
        '2026-11-30',
        '2026-12-01',
        '2026-12-02',
        '2026-12-03',
        '2026-12-04',
      ]);
    });

    test('a Habit at a switched-off Place or at a pin is not in the snapshot',
        () async {
      final gymId = await createPlace('Gym', _storeLatitude, _storeLongitude);
      final shopId = await createPlace('Corner shop', _shopLatitude, _shopLongitude);
      final shopHabit = await createHabit('Buy bread');
      await db.habitDao.setNamedPlace(shopHabit, shopId, now: _clockNow);
      final pinHabit = await createHabit('Stretch');
      await db.habitDao.setPin(
        pinHabit,
        PlaceArea.create(
            latitudeDegrees: _pinLatitude, longitudeDegrees: _pinLongitude)!,
        now: _clockNow,
      );
      await switchOn(gymId);

      final snapshot = await waitForSnapshot((s) => placeIn(s, gymId) != null);
      await container.read(arrivalSnapshotWriterProvider)!.settled();

      expect(snapshot.places, hasLength(1));
      expect(placeIn(snapshot, gymId)!.dueHabits, isEmpty);
    });

    test('a Habit on chosen weekdays has only those days', () async {
      final gymId = await createPlace('Gym', _storeLatitude, _storeLongitude);
      // Monday and Wednesday.
      final habitId = await createHabit(
        'Swim',
        commitment: const HabitCommitmentDraft(
          repeatKind: HabitRepeatKind.chosenWeekdays,
          chosenWeekdays: [1, 3],
        ),
      );
      await db.habitDao.setNamedPlace(habitId, gymId, now: _clockNow);
      await switchOn(gymId);

      final snapshot = await waitForSnapshot(
        (snapshot) => (placeIn(snapshot, gymId)?.dueHabits ?? []).isNotEmpty,
      );

      expect(
          dayKeysFor(
              placeIn(snapshot, gymId)!.dueHabits.single,
              DateTime.utc(2026, 11, 28),
              7),
          ['2026-11-30', '2026-12-02']);
    });

    test('a Check-in today takes today out, and the file is rewritten',
        () async {
      final gymId = await createPlace('Gym', _storeLatitude, _storeLongitude);
      final habitId = await createHabit('Workout');
      await db.habitDao.setNamedPlace(habitId, gymId, now: _clockNow);
      await switchOn(gymId);
      await waitForSnapshot((s) {
        final habit = placeIn(s, gymId)?.dueHabits.singleOrNull;
        if (habit == null) return false;
        return dayKeysFor(habit, DateTime.utc(2026, 11, 28), 7).first ==
            '2026-11-28';
      });

      await db.habitDao.addCheckIn(
        habitId: habitId,
        userId: _userId,
        countsForDay: '2026-11-28',
        now: _clockNow,
      );

      final snapshot = await waitForSnapshot((s) {
        final habit = placeIn(s, gymId)?.dueHabits.singleOrNull;
        if (habit == null) return false;
        return dayKeysFor(habit, DateTime.utc(2026, 11, 28), 7).first ==
            '2026-11-29';
      });
      expect(
        dayKeysFor(
            placeIn(snapshot, gymId)!.dueHabits.single, DateTime.utc(2026, 11, 28), 7),
        hasLength(6),
      );
    });

    test('a pause leaves no day key in the paused days, and a Habit paused '
        'for the whole horizon is not in the snapshot', () async {
      final gymId = await createPlace('Gym', _storeLatitude, _storeLongitude);
      final pausedBriefly = await createHabit('Workout');
      await db.habitDao.setNamedPlace(pausedBriefly, gymId, now: _clockNow);
      await db.habitDao.pause(
        habitId: pausedBriefly,
        userId: _userId,
        today: '2026-11-29',
        now: _clockNow,
        resumesOn: '2026-12-02',
      );
      final pausedAlways = await createHabit('Swim');
      await db.habitDao.setNamedPlace(pausedAlways, gymId, now: _clockNow);
      await db.habitDao.pause(
        habitId: pausedAlways,
        userId: _userId,
        today: '2026-11-28',
        now: _clockNow,
      );

      // The snapshot is built from the Habit histories, and the stream that
      // feeds them re-reads after each write. Switching the Place on before
      // the stream has seen both pauses lets a snapshot built from older
      // histories reach the file first, and the test would inspect that one.
      // So the Place is switched on only once the stream shows both pauses:
      // every snapshot that holds the Gym from here on was built after them.
      await waitUntilHistoriesShow(
        (histories) =>
            isPaused(histories, pausedBriefly,
                from: '2026-11-29', until: '2026-12-02') &&
            isPaused(histories, pausedAlways, from: '2026-11-28'),
        'both pauses in the Habit histories',
      );
      await switchOn(gymId);

      final snapshot = await waitForSnapshot(
        (snapshot) => (placeIn(snapshot, gymId)?.dueHabits ?? []).isNotEmpty,
      );

      final habits = placeIn(snapshot, gymId)!.dueHabits;
      expect(habits, hasLength(1));
      expect(habits.single.title, 'Workout');
      expect(
          dayKeysFor(habits.single, DateTime.utc(2026, 11, 28), 7), [
        '2026-11-28',
        '2026-12-02',
        '2026-12-03',
        '2026-12-04',
      ]);
    });

    test('the snapshot carries the rule the background code judges the day '
        'with', () async {
      final gymId = await createPlace('Gym', _storeLatitude, _storeLongitude);
      final habitId = await createHabit('Workout');
      await db.habitDao.setNamedPlace(habitId, gymId, now: _clockNow);
      await switchOn(gymId);

      final snapshot = await waitForSnapshot(
        (snapshot) => (placeIn(snapshot, gymId)?.dueHabits ?? []).isNotEmpty,
      );

      final rule = placeIn(snapshot, gymId)!.dueHabits.single.rule;
      expect(rule.todayKey, '2026-11-28');
      expect(rule.openToday, isTrue);
      expect(rule.commitments, hasLength(1));
      expect(rule.commitments.single.repeatKind, HabitRepeatKind.everyDay);
    });

    test('an archived Habit is not in the snapshot', () async {
      final gymId = await createPlace('Gym', _storeLatitude, _storeLongitude);
      final habitId = await createHabit('Workout');
      await db.habitDao.setNamedPlace(habitId, gymId, now: _clockNow);
      await db.habitDao.archive(
        habitId: habitId,
        userId: _userId,
        today: '2026-11-28',
        now: _clockNow,
      );

      await waitUntilHistoriesShow(
        (histories) => histories.any((history) =>
            history.habit.id == habitId &&
            history.inactivePeriods.any((period) => period.kind == 'archived')),
        'the archive in the Habit histories',
      );
      await switchOn(gymId);

      final snapshot = await waitForSnapshot(
        (snapshot) => placeIn(snapshot, gymId) != null,
      );
      await container.read(arrivalSnapshotWriterProvider)!.settled();

      expect(placeIn(snapshot, gymId)!.dueHabits, isEmpty);
    });
  });

  /// Collects everything the app prints from here on, until the test ends.
  List<String> capturePrints() {
    final logged = <String>[];
    final printBefore = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) =>
        logged.add(message ?? '');
    addTearDown(() => debugPrint = printBefore);
    return logged;
  }

  /// Waits until [done] holds, or fails with [what].
  Future<void> waitUntil(bool Function() done, String what) async {
    for (var attempt = 0; attempt < 800; attempt++) {
      if (done()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('never happened: $what');
  }

  group('the OS watches exactly the switched-on Places', () {
    test('switching on registers the Place once, with its radius', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);

      await waitUntil(() => registrar.watched.containsKey(homeId), 'registered');
      await waitForSnapshot((s) => placeIn(s, homeId) != null);
      expect(registrar.registrations, hasLength(1));
      expect(registrar.registrations.single.radiusMeters, 150);
    });

    test('editing the area removes the Place and registers it again',
        () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await waitUntil(() => registrar.registrations.length == 1, 'first');

      await db.placeDao.updateNamedPlace(placeId: homeId, radiusMeters: 400);

      await waitUntil(() => registrar.registrations.length == 2, 'second');
      expect(registrar.removals, [homeId]);
      expect(registrar.watched[homeId]!.radiusMeters, 400);
    });

    test('an unrelated change does not register the Place again', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await waitUntil(() => registrar.registrations.length == 1, 'first');

      await createOutcome('o-a', 'Water the plants');
      await putAtPlace('o-a', homeId);
      await waitForSnapshot((s) => placeIn(s, homeId)?.dueCount == 1);

      expect(registrar.registrations, hasLength(1));
      expect(registrar.removals, isEmpty);
    });

    test('switching off removes the Place', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await waitUntil(() => registrar.watched.containsKey(homeId), 'registered');

      await container.read(arrivalPlaceIdsProvider.notifier).turnOff(homeId);

      await waitUntil(() => registrar.watched.isEmpty, 'removed');
    });

    test('deleting the Place removes it', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await waitUntil(() => registrar.watched.containsKey(homeId), 'registered');

      await db.placeDao.deletePlace(homeId);

      await waitUntil(() => registrar.watched.isEmpty, 'removed');
    });

    test('with location only while using, nothing is registered', () async {
      location.permissionState = LocationPermission.whileInUse;
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);

      await waitForSnapshot((s) => placeIn(s, homeId) != null);
      await container.read(arrivalSnapshotWriterProvider)!.settled();

      expect(registrar.registrations, isEmpty);
    });

    test('coming back to the app registers a Place the OS lost', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await waitUntil(() => registrar.registrations.length == 1, 'first');

      // The OS forgets the geofence while Jeeves is away.
      registrar.watched.clear();
      TestWidgetsFlutterBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      await waitUntil(() => registrar.watched.containsKey(homeId), 'again');
      expect(registrar.registrations, hasLength(2));
    });

    test('coming back to the app makes the geofence again, even when the OS '
        'still lists it', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await waitUntil(() => registrar.registrations.length == 1, 'first');

      // The OS can lose a geofence of its own accord — Android says so with
      // GEOFENCE_NOT_AVAILABLE, and the plugin logs it and stops without
      // telling the app — so the plugin's list still holds the Place and the
      // app would not know the geofence is gone. The geofences are made again
      // when the app comes back.
      TestWidgetsFlutterBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      await waitUntil(() => registrar.registrations.length == 2, 'again');
      expect(registrar.removals, [homeId]);
      expect(registrar.watched[homeId]!.radiusMeters, 150);
    });

    test('a refused registration is tried again in the same run', () async {
      // The phone refuses the first ask and takes the second.
      registrar.registerRefusals = 1;
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);

      // The Place is watched in the same run: a Place left unwatched sends
      // no arrival until the user does something else in the app.
      await waitUntil(() => registrar.watched.containsKey(homeId), 'registered');
    });

    test('a refused registration is tried again on the next run', () async {
      registrar.registerError = StateError('permission missing');
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await waitForSnapshot((s) => placeIn(s, homeId) != null);
      await container.read(arrivalSnapshotWriterProvider)!.settled();
      expect(registrar.watched, isEmpty);

      registrar.registerError = null;
      TestWidgetsFlutterBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      await waitUntil(() => registrar.watched.containsKey(homeId), 'retried');
    });
  });

  group('the app closing', () {
    test('a write in flight when the app closes stops quietly', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);

      // The OS takes its time answering the standing permission check, so the
      // write that follows the switch-on is still on its way when the app
      // closes.
      final gate = Completer<void>();
      location.permissionGate = gate;
      // The gate is opened whatever happens, so a wait that never comes true
      // fails the test instead of leaving the teardown waiting on a write
      // that is still held at the permission check.
      try {
        await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
        await waitUntil(() => location.calls.contains('permission'),
            'the write reached the permission check');

        final logged = capturePrints();

        final writer = container.read(arrivalSnapshotWriterProvider)!;
        container.dispose();
        writerOfAClosedApp = writer;
        gate.complete();

        // Nothing is said about a write the app cancelled, and nothing
        // reaches the OS after the app is gone.
        await writer.settled();
        expect(logged, isEmpty);
        expect(registrar.registrations, isEmpty);
      } finally {
        if (!gate.isCompleted) gate.complete();
      }
    });

    test('a write still queued when the app closes never starts', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);

      // The first write waits on the OS, so the write the second change
      // queued is still waiting its turn when the app closes.
      final gate = Completer<void>();
      location.permissionGate = gate;
      // The gate is opened whatever happens, so a wait that never comes true
      // fails the test instead of leaving the teardown waiting on a write
      // that is still held at the permission check.
      try {
        await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
        await waitUntil(() => location.calls.contains('permission'),
            'the first write reached the permission check');

        // The second change arrives while the first write is still on its
        // way, so the write it sets off is queued behind that one. The queue
        // is only certain once the reconciler has read the new radius and
        // written again: wait until the Place stream it reads shows the
        // radius, then let the reconciler rebuild before closing the app.
        await db.placeDao.updateNamedPlace(placeId: homeId, radiusMeters: 400);
        await waitUntil(
          () =>
              container.read(namedPlacesProvider).value?.any((place) =>
                  place.id == homeId && place.radiusMeters == 400) ??
              false,
          'the Place stream shows the new radius',
        );
        await container.pump();

        final logged = capturePrints();

        final writer = container.read(arrivalSnapshotWriterProvider)!;
        container.dispose();
        writerOfAClosedApp = writer;
        gate.complete();

        // The queued write never starts, so the OS is asked for the
        // permission once — by the write that was already on its way — and
        // says nothing about a write the app cancelled.
        await writer.settled();
        expect(logged, isEmpty);
        final permissionCalls =
            location.calls.where((call) => call == 'permission');
        expect(permissionCalls, hasLength(1));
        expect(registrar.registrations, isEmpty);
      } finally {
        if (!gate.isCompleted) gate.complete();
      }
    });

    test('nothing reaches the OS once the app closed while the OS was still '
        'listing its Places', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      // What the app wrote when it started is finished, and from here on the
      // OS is held up: every list it is asked for after this point waits at
      // the gate below.
      await container.read(arrivalSnapshotWriterProvider)!.settled();
      final listsBeforeTheGate =
          registrar.calls.where((call) => call == 'list').length;

      // The OS takes its time saying what it watches, so the write that
      // follows the switch-on is still on its way when the app closes.
      final gate = Completer<void>();
      registrar.listGate = gate;
      try {
        await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
        // A list the app asked for before the OS was held up does not count:
        // the app must not close until a write has really reached the held
        // OS, or the journey would pass without the OS being held up at all.
        await waitUntil(
            () =>
                registrar.calls.where((call) => call == 'list').length >
                    listsBeforeTheGate,
            'a write asked the held OS what it watches');

        final logged = capturePrints();

        final writer = container.read(arrivalSnapshotWriterProvider)!;
        container.dispose();
        writerOfAClosedApp = writer;
        gate.complete();

        // The app is gone, so nothing more is asked of the OS: the Place is
        // neither made nor removed, and nothing is said.
        await writer.settled();
        expect(logged, isEmpty);
        expect(registrar.registrations, isEmpty);
        expect(registrar.removals, isEmpty);
      } finally {
        if (!gate.isCompleted) gate.complete();
      }
    });

    test('nothing is said when the OS could not list its Places after the app '
        'closed', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      // What the app wrote when it started is finished, and from here on the
      // OS is held up: every list it is asked for after this point waits at
      // the gate below.
      await container.read(arrivalSnapshotWriterProvider)!.settled();
      final listsBeforeTheGate =
          registrar.calls.where((call) => call == 'list').length;

      // The OS takes its time saying what it watches, so the write that
      // follows the switch-on is still on its way when the app closes.
      final gate = Completer<void>();
      registrar.listGate = gate;
      try {
        await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
        // A list the app asked for before the OS was held up does not count:
        // the app must not close until a write has really reached the held
        // OS, or the journey would pass without the OS failing to list
        // anything at all.
        await waitUntil(
            () =>
                registrar.calls.where((call) => call == 'list').length >
                    listsBeforeTheGate,
            'a write asked the held OS what it watches');

        final logged = capturePrints();

        final writer = container.read(arrivalSnapshotWriterProvider)!;
        container.dispose();
        writerOfAClosedApp = writer;
        // The OS answers at last, and its answer is that it cannot say what
        // it watches.
        registrar.listError = StateError('the phone could not list its places');
        gate.complete();

        // The app is gone, so nothing is said about a list it never saw.
        await writer.settled();
        expect(logged, isEmpty);
        expect(registrar.registrations, isEmpty);
        expect(registrar.removals, isEmpty);
      } finally {
        if (!gate.isCompleted) gate.complete();
      }
    });

    test('nothing is said when a removal finishes after the app closed',
        () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      final shopId =
          await createPlace('Corner shop', _shopLatitude, _shopLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(shopId);
      await waitUntil(
          () => registrar.registrations.length == 2, 'both registered');
      await container.read(arrivalSnapshotWriterProvider)!.settled();

      // The user now allows the location only while using the app, and
      // switches one Place off: the OS takes its time dropping that geofence,
      // and the app closes while the removal is still on its way.
      location.permissionState = LocationPermission.whileInUse;
      final gate = Completer<void>();
      registrar.removeGate = gate;
      try {
        await container.read(arrivalPlaceIdsProvider.notifier).turnOff(shopId);
        await waitUntil(() => registrar.calls.contains('remove'),
            'the removal reached the OS');

        final logged = capturePrints();

        final writer = container.read(arrivalSnapshotWriterProvider)!;
        container.dispose();
        writerOfAClosedApp = writer;
        gate.complete();

        // The app is gone, so nothing is said about the Place it still wants
        // and cannot have watched.
        await writer.settled();
        expect(logged, isEmpty);
      } finally {
        if (!gate.isCompleted) gate.complete();
      }
    });

    test('nothing is said when the lookup of the files fails after the app '
        'closed', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      final namedPlaces = await db.placeDao.watchNamedPlaces().first;

      // The phone takes its time saying where its support directory is, so
      // the lookup of the files is still on its way when the app closes.
      final lookup = HeldFilesLookup();
      final writer = ArrivalSnapshotWriter(
        files: lookup,
        registrar: registrar,
        permission: () => location.permission(),
      );
      // The lookup is ended whatever happens, so a wait that never comes true
      // fails the test instead of leaving a write waiting on a lookup that is
      // never answered.
      try {
        writer.reconcile(
          switchedOnPlaceIds: {homeId},
          namedPlaces: namedPlaces,
          nextOutcomes: const [],
          currentPlaces: const {},
          habitHistories: const [],
          today: _clockNow,
        );
        await waitUntil(() => lookup.wasAsked,
            'the write asked where the files are');

        final logged = capturePrints();

        // The app closes, and only then does the phone say it cannot say
        // where the files are.
        writer.dispose();
        lookup.fail(
            StateError('the phone could not say where its files are'));

        // The app is gone, so nothing is said about a lookup it never saw.
        await writer.settled();
        expect(logged, isEmpty);
        expect(registrar.registrations, isEmpty);
      } finally {
        if (!lookup.isAnswered) lookup.answer(files);
      }
    });

    test('the areas the OS holds are written down when the app closes while '
        'they are being made', () async {
      final homeId = await createPlace('Home', _storeLatitude, _storeLongitude);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(homeId);
      await waitUntil(() => registrar.registrations.length == 1,
          'the first registration');

      // The user widens the area, and the OS takes its time making the new
      // geofence: the app closes while that is still on its way.
      final gate = Completer<void>();
      registrar.registerGate = gate;
      try {
        await db.placeDao.updateNamedPlace(placeId: homeId, radiusMeters: 400);
        await waitUntil(
          () => registrar.calls.where((call) => call == 'register').length == 2,
          'the second registration reached the OS',
        );

        final writer = container.read(arrivalSnapshotWriterProvider)!;
        container.dispose();
        writerOfAClosedApp = writer;
        gate.complete();
        await writer.settled();
      } finally {
        if (!gate.isCompleted) gate.complete();
      }

      // The OS holds the wider area, so that is what Jeeves must have written
      // down: a record that still says the old area would let the next write
      // believe the OS holds what it does not.
      expect(registrar.watched[homeId]!.radiusMeters, 400);
      expect(await files.readRegisteredAreas(),
          {homeId: arrivalAreaSignature(registrar.watched[homeId]!)});

      // The user puts the area back, and the writer that replaces the closed
      // one must not take the record's word for what the OS holds.
      await db.placeDao.updateNamedPlace(placeId: homeId, radiusMeters: 150);
      final namedPlaces = await db.placeDao.watchNamedPlaces().first;
      final next = ArrivalSnapshotWriter(
        files: Future.value(files),
        registrar: registrar,
        permission: () async => LocationPermission.always,
      );
      next.reconcile(
        switchedOnPlaceIds: {homeId},
        namedPlaces: namedPlaces,
        nextOutcomes: const [],
        currentPlaces: const {},
        habitHistories: const [],
        today: _clockNow,
      );
      await next.settled();
      expect(registrar.watched[homeId]!.radiusMeters, 150);
    });
  });
}
