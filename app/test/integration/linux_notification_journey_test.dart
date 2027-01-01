// bundle: alone — sets the process's time zone, which nothing puts back.
/// Reminders on Linux, from the app's startup to the click (issue #1467).
///
/// The app is the real one over real in-memory stores, and it speaks D-Bus over
/// a real bus. Only the desktop's notification server is stood in for, and like
/// GNOME it answers a click only to the connection that showed the
/// notification.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/daos/habit_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/database/store_schema.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/sprint_indicator_host.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/follow_up_notifications.dart';
import 'package:jeeves/services/habit_notification_response.dart';
import 'package:jeeves/services/habit_notifications.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/running_app_notification_schedule.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_notification_server.dart';
import '../test_helpers.dart';

const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');

const _userId = 'local';
const _dueOutcomeId = 'due-outcome';
const _followUpOutcomeId = 'follow-up-outcome';

const _planningTitle = 'Time to plan your day';
const _shutdownTitle = 'Time to close out the day';
const _reviewTitle = 'Time for your Weekly Review';
const _sprintTitle = 'Sprint complete!';
const _breakTitle = 'Break over — back to it!';

class _SignedOut extends AuthNotifier {
  @override
  Future<String?> build() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestNotificationServer server;
  late Directory directory;
  late GtdDatabase db;
  late SyncDatabase syncDb;
  late ProviderContainer container;
  late String habitId;

  /// How far the clock the reminders read runs ahead of the machine's.
  var ahead = Duration.zero;
  DateTime clock() => DateTime.now().add(ahead);

  ProviderContainer? openContainer;
  final openStores = <Future<void> Function()>[];

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = NotificationService.instance;
  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  setUpAll(() {
    configureSqliteForTests();
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() {
    ahead = Duration.zero;
    directory = Directory.systemTemp.createTempSync('jeeves_linux_reminders_');
    FlutterLocalNotificationsPlatform.instance =
        LinuxFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_timezoneChannel, null);
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    try {
      directory.deleteSync(recursive: true);
    } on FileSystemException {
      // best-effort
    }
  });

  tearDownAll(() {
    final original = originalPlatform;
    if (original != null) {
      FlutterLocalNotificationsPlatform.instance = original;
    }
  });

  /// Draws on the test's clock, with a little real time between frames for the
  /// bus and the stores.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// One Outcome due in two days, one Waiting For item to follow up then, and
  /// one Habit with a clock time. The Rituals' reminders are on by default.
  Future<void> seed() async {
    final now = clock();
    final inTwoDays = DateTime(now.year, now.month, now.day + 2);
    await db.todoDao.insertOutcome(
        id: _dueOutcomeId,
        title: 'File the return',
        userId: _userId,
        dueDate: inTwoDays);

    final alice = await db.tagDao.createPersonTag('Alice', _userId);
    await db.todoDao.insertOutcome(
        id: _followUpOutcomeId, title: 'The signed lease', userId: _userId);
    await seedCurrentAction(db,
        outcomeId: _followUpOutcomeId, text: 'chase it', userId: _userId);
    await db.todoDao.applyRouting(_followUpOutcomeId,
        to: RoutingKind.waitingFor, personTagIds: {alice}, userId: _userId);
    await db.actionDao.setTimeContext('action-$_followUpOutcomeId',
        TimeContext.create(fromDate: inTwoDays));

    final today = now.toIso8601String().substring(0, 10);
    habitId = await db.habitDao.createHabit(
      userId: _userId,
      title: 'Stretch',
      today: today,
      now: now,
      firstCommitment: defaultNewHabitCommitment,
    );
    await db.habitDao.setAnchor(
      habitId: habitId,
      userId: _userId,
      today: today,
      now: now,
      kind: HabitAnchorKind.clockTime,
      clockTime: '07:00',
    );
  }

  /// Makes `clock()` read [time] from now on.
  void setClock(DateTime time) => ahead = time.difference(DateTime.now());

  /// Starts the app as `main()` does, and draws it. [reopen] keeps the stores
  /// of the last run.
  Future<void> launch(WidgetTester tester, {bool reopen = false}) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    if (!reopen) {
      db = GtdDatabase(NativeDatabase.memory());
      syncDb = SyncDatabase(NativeDatabase.memory());
      openStores.addAll([db.close, syncDb.close]);
      await seed();
    }
    appRouter.go('/inbox');

    final LocalStoreVersions versions = (await tester.runAsync(() async {
      server = reopen ? server : await TestNotificationServer.start();
      await service.configureLinux(busAddress: server.address, now: clock);
      return prepareStartup();
    }))!;
    container = ProviderContainer(
      overrides: [
        localStoreVersionsProvider.overrideWith((ref) async => versions),
        databaseProvider.overrideWithValue(db),
        syncDatabaseProvider.overrideWith((ref) async => syncDb),
        domainStoreRebuildProvider.overrideWith((ref) async => 0),
        authTokenProvider.overrideWith(_SignedOut.new),
        nudgeNotificationDebounceProvider.overrideWithValue(Duration.zero),
        clockProvider.overrideWithValue(clock),
        // Its Sprints are not to reach for the machine's own bus.
        sprintIndicatorSurfaceProvider.overrideWithValue(null),
      ],
    );
    openContainer = container;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: JeevesApp(storeVersions: versions),
    ));
    await settle(tester);
  }

  /// Takes the app down, and its reminders with it. [keepStores] leaves the
  /// stores for the next launch.
  Future<void> closeApp(WidgetTester tester, {bool keepStores = false}) async {
    await tester.pumpWidget(const SizedBox());
    openContainer?.dispose();
    openContainer = null;
    await settle(tester);
    await tester.runAsync(service.configureLinux);
    if (keepStores) return;
    final closed = Future.wait([for (final close in openStores) close()]);
    openStores.clear();
    await settle(tester);
    await closed;
  }

  void journey(
    String description,
    Future<void> Function(WidgetTester tester) body,
  ) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        await closeApp(tester);
        await tester.runAsync(server.close);
      }
    }, variant: linux);
  }

  Future<void> run(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    final done = action();
    await settle(tester);
    await done;
    await settle(tester);
  }

  HeldNotification pendingWhere(bool Function(String payload) matches) =>
      service.linuxPending
          .where((held) => matches(held.payload ?? ''))
          .reduce((a, b) => a.fireAt.isBefore(b.fireAt) ? a : b);

  bool isDueDate(String payload) =>
      outcomeIdFromNotificationPayload(payload) == _dueOutcomeId;
  bool isFollowUp(String payload) =>
      followUpOutcomeIdFromNotificationPayload(payload) == _followUpOutcomeId;
  bool isHabit(String payload) =>
      parseHabitNotificationPayload(payload) != null;
  bool isPlanning(String payload) =>
      parseRitualNotificationPayload(payload)?.ritual ==
      RitualId.dailyPlanning;

  /// Moves the clock to [time] and gives the schedule its next look at it.
  Future<void> advanceTo(WidgetTester tester, DateTime time) async {
    setClock(time.add(const Duration(seconds: 1)));
    // Second by second: the bus answers in real time, and the schedule gives
    // the desktop ten seconds.
    for (var second = 0; second < 31; second++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(seconds: 1));
    }
    await settle(tester);
  }

  /// Leaves whatever screen the last click opened. Leaving a Ritual withdraws
  /// its notifications, so this comes before the next one appears.
  Future<void> goHome(WidgetTester tester) async {
    appRouter.go('/inbox');
    await settle(tester);
  }

  List<TestNotification> onScreen(String title) =>
      [for (final shown in server.onScreen) if (shown.title == title) shown];

  String route() => appRouter.routerDelegate.currentConfiguration.uri.path;

  /// A click on the notification titled [title], or on one of its buttons.
  Future<void> click(
    WidgetTester tester,
    String title, {
    String? button,
  }) async {
    final id = onScreen(title).single.id;
    await tester.runAsync(() =>
        button == null ? server.click(id) : server.press(id, button));
    await settle(tester);
  }

  /// A Ritual notification fired a moment from now, for a Ritual that has
  /// none due.
  Future<void> fire(
    WidgetTester tester,
    RitualId ritual, {
    DateTime? edge,
    int snoozeMinutes = 10,
  }) async {
    final fireAt = clock().add(const Duration(seconds: 2));
    await run(
      tester,
      () => service.scheduleRitualNotification(
        id: 900 + ritual.index,
        ritual: ritual,
        fireAt: fireAt,
        payload: ritualNotificationPayload(ritual,
            edge: edge ?? fireAt,
            snoozeMinutes: snoozeMinutes,
            fireAt: fireAt,
            coveredUntil: fireAt.add(const Duration(days: 8))),
      ),
    );
    await advanceTo(tester, fireAt);
  }

  /// Hands clicks to the app as `main()` does, stamped with `clock`'s time:
  /// the callback `main()` registers reads the machine's clock.
  Future<void> stampClicksWithClock(WidgetTester tester) => run(
        tester,
        () => NotificationService.initialize(
          onNotificationResponse: (response) =>
              unawaited(handleNotificationResponse(
            response,
            service: service,
            navigate: appRouter.go,
            now: clock,
          )),
        ),
      );

  /// Tomorrow early, so that every reminder of the day is still to come.
  void startTomorrowMorning() {
    final now = DateTime.now();
    setClock(DateTime(now.year, now.month, now.day + 1, 1));
  }

  /// The due-date, follow-up, Habit and Daily Planning reminders, each with
  /// what it must show, in the order of their times.
  List<(HeldNotification, String, Set<String>)> everyKind() => [
        (pendingWhere(isDueDate), 'File the return', <String>{}),
        (pendingWhere(isFollowUp), 'The signed lease', <String>{}),
        (
          pendingWhere(isHabit),
          pendingWhere(isHabit).title,
          {
            for (final button in pendingWhere(isHabit).buttons) button.actionId
          }
        ),
        (
          pendingWhere(isPlanning),
          _planningTitle,
          {
            kNotificationActionOpen,
            kNotificationActionSnooze,
            kNotificationActionSkip
          }
        ),
      ]..sort((a, b) => a.$1.fireAt.compareTo(b.$1.fireAt));

  journey('each reminder appears at its time, and a click opens its screen',
      (tester) async {
    startTomorrowMorning();
    await launch(tester);
    expect(server.notifications, isEmpty);

    final opens = {
      'File the return': '/task/$_dueOutcomeId',
      'The signed lease': '/task/$_followUpOutcomeId',
      _planningTitle: ritualNotificationRoute(RitualId.dailyPlanning),
    };
    for (final (held, title, buttons) in everyKind()) {
      await goHome(tester);
      await advanceTo(tester, held.fireAt);
      expect(onScreen(title), hasLength(1), reason: title);
      expect(onScreen(title).single.buttons.keys.toSet(), buttons,
          reason: title);
      await click(tester, title);
      expect(route(), opens[title] ?? '/habits/$habitId', reason: title);
    }
  });

  journey('each button that opens a screen opens it', (tester) async {
    startTomorrowMorning();
    await launch(tester);

    for (final (ritual, title, button) in [
      (RitualId.dailyPlanning, _planningTitle, kNotificationActionOpen),
      (
        RitualId.eveningShutdown,
        _shutdownTitle,
        kShutdownNotificationActionOpen
      ),
      (RitualId.weeklyReview, _reviewTitle, kPeriodicReviewActionOpen),
    ]) {
      for (final press in [null, button]) {
        await goHome(tester);
        await fire(tester, ritual);
        await click(tester, title, button: press);
        expect(route(), ritualNotificationRoute(ritual),
            reason: '$title, ${press ?? 'a click'}');
      }
    }

    await goHome(tester);
    final habit = pendingWhere(isHabit);
    await advanceTo(tester, habit.fireAt);
    await click(tester, habit.title,
        button: kNotificationActionHabitStartFocus);
    expect(route(), '/habits/$habitId/focus');
  });

  journey('with the day already planned, no Daily Planning notification '
      'appears', (tester) async {
    startTomorrowMorning();
    await launch(tester);
    final planning = pendingWhere(isPlanning);

    await run(
      tester,
      () => db.focusSessionDao.openSession(
          userId: _userId, taskIds: [_dueOutcomeId], now: clock()),
    );
    await advanceTo(tester, planning.fireAt);

    expect(onScreen(_planningTitle), isEmpty);
  });

  journey('Snooze shows it again after the snooze time, and Skip today takes '
      'that firing back', (tester) async {
    final now = DateTime.now();
    setClock(DateTime(now.year, now.month, now.day + 1, 10));
    await launch(tester);
    await stampClicksWithClock(tester);
    final today = clock();
    final edge = DateTime(today.year, today.month, today.day);

    await fire(tester, RitualId.dailyPlanning, edge: edge, snoozeMinutes: 15);
    final pressedAt = clock();
    await click(tester, _planningTitle, button: kNotificationActionSnooze);

    final snoozeId = ritualSnoozeNotificationId(RitualId.dailyPlanning);
    final snoozed =
        service.linuxPending.singleWhere((held) => held.id == snoozeId);
    expect(
        snoozed.fireAt
            .difference(pressedAt.add(const Duration(minutes: 15)))
            .abs(),
        lessThan(const Duration(seconds: 30)));

    await advanceTo(tester, snoozed.fireAt);
    expect(onScreen(_planningTitle), hasLength(1));

    await click(tester, _planningTitle, button: kNotificationActionSkip);

    final left = [
      for (final held in service.linuxPending)
        if (parseRitualNotificationPayload(held.payload) case final parsed?
            when parsed.ritual == RitualId.dailyPlanning)
          parsed,
    ];
    expect(left.where((alarm) => alarm.edge!.isAtSameMomentAs(edge)), isEmpty);
    expect(left, isNotEmpty, reason: 'later days keep theirs');
  });

  journey('Check in records one Check-in', (tester) async {
    startTomorrowMorning();
    await launch(tester);
    final habit = pendingWhere(isHabit);
    await advanceTo(tester, habit.fireAt);

    await click(tester, habit.title, button: kNotificationActionHabitCheckIn);

    final checkIns = await db.select(db.habitCheckIns).get();
    expect(checkIns.map((checkIn) => checkIn.habitId), [habitId]);
  });

  for (final shownFirst in [false, true]) {
    journey(
        'completing the due Outcome removes its '
        '${shownFirst ? 'shown' : 'pending'} reminder', (tester) async {
      await launch(tester);
      if (shownFirst) {
        await advanceTo(tester, pendingWhere(isDueDate).fireAt);
        expect(onScreen('File the return'), hasLength(1));
      }

      await run(tester,
          () => db.todoDao.markDone(_dueOutcomeId));

      expect(service.linuxPending.map((held) => held.payload ?? '')
          .where(isDueDate), isEmpty);
      expect(onScreen('File the return'), isEmpty);
    });
  }

  Future<SprintTimerNotifier> startSprint(WidgetTester tester) async {
    await run(
      tester,
      () => container
          .read(focusModeProvider.notifier)
          .startFocus(_dueOutcomeId),
    );
    final outcome = (await db.todoDao.getTodo(_dueOutcomeId))!;
    final timer = container.read(sprintTimerProvider.notifier);
    await run(tester, () => timer.startSprint(outcome));
    return timer;
  }

  journey('a Sprint and a Break each show their end alert, and stopping '
      'takes it back', (tester) async {
    await launch(tester);
    final timer = await startSprint(tester);

    await advanceTo(tester, pendingWhere((p) => p == 'focus').fireAt);
    await click(tester, _sprintTitle);
    expect(route(), '/focus/active');

    // The Sprint timer reads the machine's clock.
    ahead = Duration.zero;
    await goHome(tester);
    await run(tester, timer.completeSprint);
    await advanceTo(tester, pendingWhere((p) => p == 'focus').fireAt);
    await click(tester, _breakTitle);
    expect(route(), '/focus/active');

    await run(tester, timer.stopSprint);
    expect(service.linuxPending.where((held) => held.payload == 'focus'),
        isEmpty);
    expect(onScreen(_sprintTitle), isEmpty);
    expect(onScreen(_breakTitle), isEmpty);
  });

  journey('stopping a Sprint early cancels its alert', (tester) async {
    await launch(tester);
    final timer = await startSprint(tester);
    final alert = pendingWhere((p) => p == 'focus');

    await run(tester, timer.stopSprint);
    await advanceTo(tester, alert.fireAt);

    expect(onScreen(_sprintTitle), isEmpty);
  });

  journey('a Sprint\'s alert appears after Jeeves was closed and opened '
      'again', (tester) async {
    await launch(tester);
    await startSprint(tester);
    final alert = pendingWhere((p) => p == 'focus');

    await closeApp(tester, keepStores: true);
    await launch(tester, reopen: true);
    await advanceTo(tester, alert.fireAt);

    expect(onScreen(_sprintTitle), hasLength(1));
  });

  journey('a reminder due while Jeeves was closed is not shown at the next '
      'start', (tester) async {
    startTomorrowMorning();
    await launch(tester);
    final planning = pendingWhere(isPlanning);
    await closeApp(tester, keepStores: true);

    setClock(planning.fireAt.add(const Duration(minutes: 5)));
    await launch(tester, reopen: true);
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);

    expect(onScreen(_planningTitle), isEmpty);
  });
}
