/// The arrival notification journey (issue #1092), over a real store and the
/// real providers.
///
/// The user switched "Tell me when I arrive" on at the hardware store, where
/// "Buy screws" waits. The foreground app writes the arrival snapshot; the OS
/// then wakes the background path with enter and exit events. Only the
/// notification is stood in for, by a sink that records what the user would
/// see. A tap on the notification opens the place page at that Place.
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/daos/habit_dao.dart' show HabitCommitmentDraft;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart'
    show HabitRepeatKind, habitDayKey;
import 'package:jeeves/models/habit_days.dart' show parseHabitDay;
import 'package:jeeves/models/habit_progress.dart' show HabitHistory;
import 'package:jeeves/models/habit_for_day.dart' show isHabitForDay;
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/arrival_notification_settings.dart';
import 'package:jeeves/providers/arrival_snapshot_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/habit_progress_provider.dart'
    show habitHistoriesProvider;
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/screens/place_page/place_page_screen.dart';
import 'package:jeeves/services/arrival_notifications.dart';
import 'package:jeeves/services/arrival_snapshot.dart';
import 'package:jeeves/services/geofence_registrar.dart'
    show arrivalGeofenceIdPrefix;
import 'package:jeeves/services/habit_notification_response.dart';
import 'package:jeeves/services/location_source.dart';
import 'package:jeeves/models/vacation.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/vacation_silence_cache.dart';

import '../helpers/fake_geofence_registrar.dart';
import '../helpers/fake_location_source.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// Records what the user would have been told.
class _RecordingSink implements ArrivalNotificationSink {
  final shown = <({int id, String title, String body, String payload})>[];

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String payload,
  }) async {
    shown.add((id: id, title: title, body: body, payload: payload));
  }
}

/// A sink that takes a moment to post, so overlapping events can interleave.
class _SlowSink extends _RecordingSink {
  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String payload,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await super.show(id: id, title: title, body: body, payload: payload);
  }
}

/// A sink whose notification cannot be posted.
class _FailingSink implements ArrivalNotificationSink {
  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String payload,
  }) async {
    throw StateError('the phone refused the notification');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Directory directory;
  late ArrivalFiles files;
  late ProviderContainer container;
  late _RecordingSink sink;

  final start = DateTime.utc(2026, 11, 26, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    directory = Directory.systemTemp.createTempSync('jeeves-arrival-notify');
    files = ArrivalFiles(directory);
    sink = _RecordingSink();
    container = ProviderContainer(overrides: [
      geofenceRegistrarProvider.overrideWithValue(FakeGeofenceRegistrar()),
      locationSourceProvider.overrideWithValue(
          FakeLocationSource()..permissionState = LocationPermission.always),
      databaseProvider.overrideWithValue(db),
      // The foreground writes the snapshot for the day the events arrive on.
      clockProvider.overrideWithValue(() => start.toLocal()),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      arrivalFilesProvider.overrideWith((ref) async => files),
    ]);
    container.listen(arrivalSnapshotReconcilerProvider, (_, _) {});
  });

  tearDown(() async {
    // The writer may still be writing files into the folder deleted below, so
    // stop new writes, let the queued ones finish, then close and delete.
    final writer = container.read(arrivalSnapshotWriterProvider);
    container.dispose();
    await writer?.settled();
    await db.close();
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  Future<String> createPlace(String name, double latitude) async =>
      (await db.placeDao.createNamedPlace(
        name: name,
        latitudeDegrees: latitude,
        longitudeDegrees: 4.8952,
        radiusMeters: 150,
        userId: _userId,
      ))!;

  Future<void> createOutcomeAt(String id, String title, String placeId) async {
    final now = DateTime.now();
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(title),
          intent: const Value('next'),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
    await seedCurrentAction(db, outcomeId: id, text: 'do $title', userId: _userId);
    final actionId = (await db.actionDao.getCurrentAction(id))!.id;
    await db.actionDao.setNamedPlace(actionId, placeId);
  }

  /// Waits until the Habit histories hold what [done] looks for.
  Future<void> waitUntilHistoriesShow(
    bool Function(List<HabitHistory> histories) done,
    String what,
  ) async {
    for (var i = 0; i < 800; i++) {
      final histories =
          container.read(habitHistoriesProvider).asData?.value ??
              const <HabitHistory>[];
      if (done(histories)) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('the Habit histories never held $what');
  }

  Future<void> waitForSnapshot(bool Function(ArrivalSnapshot) done) async {
    for (var i = 0; i < 800; i++) {
      if (done(await files.readSnapshot())) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('the arrival snapshot never held what the test waited for');
  }

  Future<void> event(String placeId, {required bool enter, required int atMinute}) =>
      handleArrivalEvent(
        geofenceId: '$arrivalGeofenceIdPrefix$placeId',
        isEnter: enter,
        nowUtc: start.add(Duration(minutes: atMinute)),
        processingNowUtc: () => start.add(Duration(minutes: atMinute)),
        files: files,
        sink: sink,
      );

  Future<String> switchedOnStore() async {
    final storeId = await createPlace('Hardware store', 52.3702);
    await createOutcomeAt('o-screws', 'Buy screws', storeId);
    await container.read(arrivalPlaceIdsProvider.notifier).turnOn(storeId);
    await waitForSnapshot((s) => s.places.any((p) => p.dueCount == 1));
    return storeId;
  }

  test('arriving tells the user once per visit', () async {
    final storeId = await switchedOnStore();

    await event(storeId, enter: true, atMinute: 0);
    expect(sink.shown, hasLength(1));
    expect(sink.shown.single.title, 'Hardware store');
    expect(sink.shown.single.body, contains('Buy screws'));
    expect(sink.shown.single.payload, 'arrival:$storeId');

    // Out, and back within half an hour: the same visit, so no second one.
    await event(storeId, enter: false, atMinute: 5);
    await event(storeId, enter: true, atMinute: 15);
    expect(sink.shown, hasLength(1));

    // Out for 31 minutes: a new visit.
    await event(storeId, enter: false, atMinute: 20);
    await event(storeId, enter: true, atMinute: 51);
    expect(sink.shown, hasLength(2));
  });

  test('two enters that overlap tell the user once', () async {
    final storeId = await switchedOnStore();
    final slow = _SlowSink();
    Future<void> enter() => handleArrivalEvent(
          geofenceId: '$arrivalGeofenceIdPrefix$storeId',
          isEnter: true,
          nowUtc: start,
          files: files,
          sink: slow,
        );
    await Future.wait([enter(), enter()]);
    expect(slow.shown, hasLength(1));
  });

  test('a notification that could not be posted is tried again', () async {
    final storeId = await switchedOnStore();

    await expectLater(
      handleArrivalEvent(
        geofenceId: '$arrivalGeofenceIdPrefix$storeId',
        isEnter: true,
        nowUtc: start,
        files: files,
        sink: _FailingSink(),
      ),
      throwsStateError,
    );

    // The user was not told, so the next arrival event tells them.
    await event(storeId, enter: true, atMinute: 1);
    expect(sink.shown, hasLength(1));
  });

  test('a failed notification leaves the earlier visit not yet announced',
      () async {
    final storeId = await switchedOnStore();
    await event(storeId, enter: true, atMinute: 0);
    await event(storeId, enter: false, atMinute: 5);

    // A new visit, whose notification cannot be posted.
    await expectLater(
      handleArrivalEvent(
        geofenceId: '$arrivalGeofenceIdPrefix$storeId',
        isEnter: true,
        nowUtc: start.add(const Duration(minutes: 60)),
        files: files,
        sink: _FailingSink(),
      ),
      throwsStateError,
    );

    final visit = (await files.readVisits())[storeId]!;
    expect(visit.inside, isFalse);
    expect(visit.notifiedThisVisit, isFalse);
    expect(visit.lastExitAtUtc, start.add(const Duration(minutes: 5)));
  });

  test('the notification id fits the plugin\'s signed 32-bit range', () {
    for (var i = 0; i < 2000; i++) {
      final id = arrivalNotificationId('place-$i');
      expect(id, inInclusiveRange(-0x80000000, 0x7fffffff));
    }
  });

  test('two changes made before the record loads both survive', () async {
    SharedPreferences.setMockInitialValues({
      arrivalNotificationPlaceIdsKey: ['a'],
    });
    final fresh = ProviderContainer();
    addTearDown(fresh.dispose);
    final notifier = fresh.read(arrivalPlaceIdsProvider.notifier);
    final turnedOn = notifier.turnOn('b');
    final forgotten = notifier.forget('a');
    await Future.wait([turnedOn, forgotten]);
    expect(await fresh.read(arrivalPlaceIdsProvider.future), {'b'});
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(arrivalNotificationPlaceIdsKey), ['b']);
  });

  test('a Place switched off says nothing', () async {
    final storeId = await switchedOnStore();
    await container.read(arrivalPlaceIdsProvider.notifier).turnOff(storeId);
    await waitForSnapshot((s) => s.places.isEmpty);

    await event(storeId, enter: true, atMinute: 0);
    expect(sink.shown, isEmpty);
  });

  test('nothing due says nothing', () async {
    final storeId = await switchedOnStore();
    await db.todoDao.markDone('o-screws');
    await waitForSnapshot((s) => s.places.every((p) => p.dueCount == 0));

    await event(storeId, enter: false, atMinute: 0);
    await event(storeId, enter: true, atMinute: 31);
    expect(sink.shown, isEmpty);
  });

  group('Habits due at the Place', () {
    final todayKey = habitDayKey(start.toLocal());
    // The day the arrival comes on, as the background code reads it.
    final today = parseHabitDay(todayKey)!;

    Future<String> createHabitAt(
      String title,
      String placeId, {
      HabitCommitmentDraft commitment =
          const HabitCommitmentDraft(repeatKind: HabitRepeatKind.everyDay),
    }) async {
      final habitId = await db.habitDao.createHabit(
        userId: _userId,
        title: title,
        today: todayKey,
        now: start,
        firstCommitment: commitment,
      );
      await db.habitDao.setNamedPlace(habitId, placeId, now: start);
      return habitId;
    }

    Future<String> switchedOnGym() async {
      final gymId = await createPlace('Gym', 52.3702);
      return gymId;
    }

    test('the notification names the Habit with the Outcomes due', () async {
      final storeId = await createPlace('Hardware store', 52.3702);
      await createOutcomeAt('o-screws', 'Buy screws', storeId);
      await createHabitAt('Workout', storeId);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(storeId);
      await waitForSnapshot((s) =>
          s.places.any((p) => p.dueCount == 1 && p.dueHabits.isNotEmpty));

      await event(storeId, enter: true, atMinute: 0);

      expect(sink.shown, hasLength(1));
      expect(sink.shown.single.body, contains('One Habit and one Outcome await'));
      expect(sink.shown.single.body, contains('Workout, Buy screws'));
    });

    test('a Habit alone is enough, and the visit rule is unchanged', () async {
      final gymId = await switchedOnGym();
      await createHabitAt('Workout', gymId);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(gymId);
      await waitForSnapshot((s) => s.places.any((p) => p.dueHabits.isNotEmpty));

      await event(gymId, enter: true, atMinute: 0);
      expect(sink.shown, hasLength(1));
      expect(sink.shown.single.title, 'Gym');
      expect(sink.shown.single.body, contains('One Habit awaits'));
      expect(sink.shown.single.body, endsWith('Workout.'));

      // The same visit: out, and back within half an hour.
      await event(gymId, enter: false, atMinute: 5);
      await event(gymId, enter: true, atMinute: 15);
      expect(sink.shown, hasLength(1));
    });

    test('a Habit that is not for today says nothing', () async {
      final gymId = await switchedOnGym();
      // Chosen weekdays, none of them the day the user arrives on.
      final otherWeekday = start.toLocal().weekday % 7 + 1;
      await createHabitAt(
        'Swim',
        gymId,
        commitment: HabitCommitmentDraft(
          repeatKind: HabitRepeatKind.chosenWeekdays,
          chosenWeekdays: [otherWeekday],
        ),
      );
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(gymId);
      await waitForSnapshot((s) => s.places.any((p) => p.dueHabits.isNotEmpty));

      await event(gymId, enter: true, atMinute: 0);
      expect(sink.shown, isEmpty);
    });

    test('a Habit checked in today says nothing', () async {
      final gymId = await switchedOnGym();
      final habitId = await createHabitAt('Workout', gymId);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(gymId);
      await waitForSnapshot((s) => s.places.any(
          (p) => p.dueHabits.any((h) => isHabitForDay(h.rule, day: today))));

      await db.habitDao.addCheckIn(
        habitId: habitId,
        userId: _userId,
        countsForDay: todayKey,
        now: start,
      );
      await waitForSnapshot((s) => s.places.any(
          (p) => p.dueHabits.every((h) => !isHabitForDay(h.rule, day: today))));

      await event(gymId, enter: true, atMinute: 0);
      expect(sink.shown, isEmpty);
    });

    test('an arrival days later names the Habit with the Outcomes due',
        () async {
      final storeId = await createPlace('Hardware store', 52.3702);
      await createOutcomeAt('o-screws', 'Buy screws', storeId);
      await createHabitAt('Workout', storeId);
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(storeId);
      await waitForSnapshot((s) =>
          s.places.any((p) => p.dueCount == 1 && p.dueHabits.isNotEmpty));

      // Eight days after the snapshot was written.
      await event(storeId, enter: true, atMinute: 8 * 24 * 60);

      expect(sink.shown, hasLength(1));
      expect(sink.shown.single.body, contains('One Habit and one Outcome await'));
      expect(sink.shown.single.body, contains('Workout, Buy screws'));
    });

    test('a Habit per week is counted days later', () async {
      final gymId = await switchedOnGym();
      await createHabitAt(
        'Workout',
        gymId,
        commitment: const HabitCommitmentDraft(
          repeatKind: HabitRepeatKind.timesPerWeek,
          timesPerPeriod: 3,
        ),
      );
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(gymId);
      await waitForSnapshot((s) => s.places.any((p) => p.dueHabits.isNotEmpty));

      // Ten days after the snapshot was written.
      await event(gymId, enter: true, atMinute: 10 * 24 * 60);

      expect(sink.shown, hasLength(1));
      expect(sink.shown.single.body, contains('One Habit awaits'));
    });

    test('a Habit per month is counted while its period is open', () async {
      final gymId = await switchedOnGym();
      final habitId = await createHabitAt(
        'Workout',
        gymId,
        commitment: const HabitCommitmentDraft(
          repeatKind: HabitRepeatKind.timesPerMonth,
          timesPerPeriod: 2,
        ),
      );
      // Done twice this month, so the month is met.
      await db.habitDao.addCheckIn(
        habitId: habitId,
        userId: _userId,
        countsForDay: todayKey,
        now: start,
      );
      await db.habitDao.addCheckIn(
        habitId: habitId,
        userId: _userId,
        countsForDay: todayKey,
        now: start,
      );
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(gymId);
      await waitForSnapshot((s) => s.places.any((p) => p.dueHabits.isNotEmpty));

      // Two days later: still the same month, and the month is met.
      await event(gymId, enter: true, atMinute: 2 * 24 * 60);
      expect(sink.shown, isEmpty);

      // Out, and back in the next month: the month is open again.
      await event(gymId, enter: false, atMinute: 3 * 24 * 60);
      await event(gymId, enter: true, atMinute: 8 * 24 * 60);
      expect(sink.shown, hasLength(1));
      expect(sink.shown.single.body, contains('One Habit awaits'));
    });

    test('a Habit archived says nothing days later', () async {
      final gymId = await switchedOnGym();
      final habitId = await createHabitAt('Workout', gymId);
      await db.habitDao.archive(
        habitId: habitId,
        userId: _userId,
        today: todayKey,
        now: start,
      );
      await waitUntilHistoriesShow(
        (histories) => histories.any((history) =>
            history.habit.id == habitId &&
            history.inactivePeriods.any((period) => period.kind == 'archived')),
        'the archive in the Habit histories',
      );
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(gymId);
      await waitForSnapshot((s) => s.places.any((p) => p.id == gymId));

      await event(gymId, enter: true, atMinute: 9 * 24 * 60);
      expect(sink.shown, isEmpty);
    });

    test('a Habit paused until a later day says nothing while it is paused',
        () async {
      final gymId = await switchedOnGym();
      final habitId = await createHabitAt('Workout', gymId);
      final resumesOn = habitDayKey(
        DateTime.utc(today.year, today.month, today.day + 3),
      );
      await db.habitDao.pause(
        habitId: habitId,
        userId: _userId,
        today: todayKey,
        now: start,
        resumesOn: resumesOn,
      );
      await waitUntilHistoriesShow(
        (histories) => histories.any((history) =>
            history.habit.id == habitId &&
            history.inactivePeriods.any((period) =>
                period.startsOn == todayKey && period.endsBefore == resumesOn)),
        'the pause in the Habit histories',
      );
      await container.read(arrivalPlaceIdsProvider.notifier).turnOn(gymId);
      await waitForSnapshot((s) => s.places.any((p) => p.dueHabits.isNotEmpty));

      // The day after: the Habit is paused.
      await event(gymId, enter: true, atMinute: 24 * 60);
      expect(sink.shown, isEmpty);

      // Nine days later: the Habit is active again.
      await event(gymId, enter: false, atMinute: 2 * 24 * 60);
      await event(gymId, enter: true, atMinute: 9 * 24 * 60);
      expect(sink.shown, hasLength(1));
      expect(sink.shown.single.body, contains('One Habit awaits'));
    });
  });

  testWidgets('tapping the notification opens the place page at that Place',
      (tester) async {
    // The store, the files and the wait for the snapshot are real time, which
    // the widget test's clock does not advance by itself.
    final payload = (await tester.runAsync(() async {
      final alphaId = await createPlace('Alpha', 52.30);
      await createOutcomeAt('o-alpha', 'Water the plants', alphaId);
      final storeId = await switchedOnStore();
      await event(storeId, enter: true, atMinute: 0);
      return sink.shown.single.payload;
    }))!;

    final router = GoRouter(
      initialLocation: '/places',
      routes: [
        GoRoute(path: '/places', builder: PlacePageScreen.buildRoute),
      ],
    );
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    try {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump(const Duration(milliseconds: 150));
      }

      await handleNotificationResponse(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: payload,
        ),
        service: StubNotificationService(),
        navigate: router.go,
      );
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump(const Duration(milliseconds: 150));
      }

      final list = tester.getRect(find.byType(CustomScrollView));
      final header = find.text('Hardware store');
      expect(header, findsOneWidget);
      expect(tester.getRect(header).top - list.top, lessThan(50));
      expect(find.text('Alpha').evaluate().isEmpty ||
          !tester.getRect(find.text('Alpha')).overlaps(list), isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  group('a Vacation', () {
    /// Quiet from 08:00 to 18:00 on the day the events arrive on. Written as
    /// the foreground app writes it; the app is not run again in between.
    Future<void> vacationToday() => writeVacationSilenceCache([
          VacationSilence(
            vacation: Vacation(
              id: 'v',
              firstDay: DateTime.utc(2026, 11, 26),
              lastDay: DateTime.utc(2026, 11, 26),
            ),
            start: DateTime.utc(2026, 11, 26, 8),
            end: DateTime.utc(2026, 11, 26, 18),
          ),
        ]);

    test('an arrival processed after the Vacation starts shows nothing', () async {
      final storeId = await switchedOnStore();
      await vacationToday();

      await handleArrivalEvent(
        geofenceId: '$arrivalGeofenceIdPrefix$storeId',
        isEnter: true,
        // The geofence fired before the Vacation; Android delivered the
        // callback after it started.
        nowUtc: DateTime.utc(2026, 11, 26, 7, 55),
        processingNowUtc: () => DateTime.utc(2026, 11, 26, 8, 5),
        files: files,
        sink: sink,
      );

      expect(sink.shown, isEmpty);
      final visit = (await files.readVisits())[storeId]!;
      expect(visit.lastExitAtUtc, isNull,
          reason: 'the event time still decides which visit this is');
      expect(visit.notifiedThisVisit, isFalse);
    });

    test('an arrival inside a Vacation shows nothing; a new visit after it '
        'shows the notification', () async {
      final storeId = await switchedOnStore();
      await vacationToday();

      await event(storeId, enter: true, atMinute: 0);
      expect(sink.shown, isEmpty, reason: 'the Vacation is running');

      final visits = await files.readVisits();
      expect(visits[storeId]?.inside, isTrue,
          reason: 'the visit is still recorded');
      expect(visits[storeId]?.notifiedThisVisit, isFalse,
          reason: 'and it is not marked as told');

      // Out, and back after the Vacation has ended: a new visit.
      await event(storeId, enter: false, atMinute: 5);
      await event(storeId, enter: true, atMinute: 400);
      expect(sink.shown, hasLength(1));
    });
  });
}
