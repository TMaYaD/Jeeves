// bundle: alone — sets the process's time zone, which nothing puts back.
/// Reminders on Windows, from the app's startup to the click (issue #1474).
///
/// The app is the real one over real in-memory stores. Only Windows underneath
/// it is stood in for: its toast store, and the runner's channel.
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
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/follow_up_notifications.dart';
import 'package:jeeves/services/habit_notification_response.dart';
import 'package:jeeves/services/habit_notifications.dart';
import 'package:jeeves/services/notification_background_entry_point.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
import 'package:jeeves/services/windows_toasts.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_action_center.dart';
import '../test_helpers.dart';

const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');
const MethodChannel _shellChannel = MethodChannel('jeeves/windows_shell');

const _userId = 'local';
const _dueOutcomeId = 'due-outcome';
const _followUpOutcomeId = 'follow-up-outcome';

/// The fixed ids of the Sprint-end and Break-end alerts.
const _sprintEndId = 2;
const _breakEndId = 3;

class _SignedOut extends AuthNotifier {
  @override
  Future<String?> build() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeActionCenter center;
  late Directory directory;
  late GtdDatabase db;
  late SyncDatabase syncDb;
  late ProviderContainer container;
  late String habitId;

  /// How often the window was asked to come forward.
  var broughtForward = 0;

  /// What this journey opened, so far as it got.
  ProviderContainer? openContainer;
  final openStores = <Future<void> Function()>[];

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  setUpAll(() {
    configureSqliteForTests();
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() {
    center = FakeActionCenter();
    broughtForward = 0;
    directory =
        Directory.systemTemp.createTempSync('jeeves_windows_reminders_');
    FlutterLocalNotificationsPlatform.instance = center;
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);
    messenger.setMockMethodCallHandler(_shellChannel, (call) async {
      if (call.method == 'bringToFront') broughtForward++;
      return call.method == 'notificationSetting' ? 0 : null;
    });
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_timezoneChannel, null);
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    messenger.setMockMethodCallHandler(_shellChannel, null);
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

  /// Draws on the test's clock, with a little real time between frames for
  /// work that does not run on it.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// One Outcome due in two days, one Waiting For item to follow up then, and
  /// one Habit with a clock time. The Rituals' reminders are on by default.
  Future<void> seed() async {
    final now = DateTime.now();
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

  /// Makes this device's stores, which outlive the app.
  Future<void> createStores(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    db = GtdDatabase(NativeDatabase.memory());
    syncDb = SyncDatabase(NativeDatabase.memory());
    openStores.addAll([db.close, syncDb.close]);
    await seed();
  }

  /// Starts the app as `main()` does, over the stores, and draws it. [clock],
  /// when given, is the time the app's providers read.
  Future<void> start(WidgetTester tester, {DateTime Function()? clock}) async {
    appRouter.go('/inbox');
    final LocalStoreVersions versions = (await tester.runAsync(() async {
      final read = await prepareStartup();
      // Startup does not wait for the press that started the app.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      return read;
    }))!;
    container = ProviderContainer(
      overrides: [
        localStoreVersionsProvider.overrideWith((ref) async => versions),
        databaseProvider.overrideWithValue(db),
        syncDatabaseProvider.overrideWith((ref) async => syncDb),
        domainStoreRebuildProvider.overrideWith((ref) async => 0),
        authTokenProvider.overrideWith(_SignedOut.new),
        nudgeNotificationDebounceProvider.overrideWithValue(Duration.zero),
        if (clock != null) clockProvider.overrideWithValue(clock),
      ],
    );
    openContainer = container;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: JeevesApp(storeVersions: versions),
    ));
    await settle(tester);
  }

  Future<void> launch(WidgetTester tester, {DateTime Function()? clock}) async {
    await createStores(tester);
    await start(tester, clock: clock);
  }

  /// Takes the app down, leaving its stores and Windows' toasts.
  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    openContainer?.dispose();
    openContainer = null;
    await settle(tester);
  }

  /// One journey on Windows. Everything is taken down however it ends.
  void journey(
    String description,
    Future<void> Function(WidgetTester tester) body,
  ) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        await closeApp(tester);
        final closed = Future.wait([for (final close in openStores) close()]);
        openStores.clear();
        await settle(tester);
        await closed;
      }
    }, variant: windows);
  }

  String route() => appRouter.routerDelegate.currentConfiguration.uri.path;

  /// Windows handing the running app what was pressed.
  Future<void> press(WidgetTester tester, String text) async {
    center.press(text);
    await settle(tester);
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

  /// The id of the scheduled toast whose payload [matches].
  int scheduledId(bool Function(String payload) matches) => center
      .scheduled.entries
      .firstWhere((entry) => matches(entry.value.payload!))
      .key;

  List<String> payloads() =>
      [for (final toast in center.scheduled.values) toast.payload!];

  List<RitualNotificationPayload> ritualAlarms(RitualId ritual) => [
        for (final payload in payloads())
          if (parseRitualNotificationPayload(payload) case final parsed?
              when parsed.ritual == ritual)
            parsed,
      ];

  bool isDue(String payload) =>
      outcomeIdFromNotificationPayload(payload) == _dueOutcomeId;
  bool isFollowUp(String payload) =>
      followUpOutcomeIdFromNotificationPayload(payload) == _followUpOutcomeId;
  bool isHabit(String payload) =>
      parseHabitNotificationPayload(payload) != null;
  bool isPlanning(String payload) =>
      parseRitualNotificationPayload(payload)?.ritual == RitualId.dailyPlanning;

  /// A Ritual toast's payload, for a Ritual with none scheduled now.
  String payloadOf(RitualId ritual) {
    final fireAt = DateTime.now();
    return ritualNotificationPayload(ritual,
        edge: fireAt, snoozeMinutes: 10, fireAt: fireAt);
  }

  journey('after launch, each reminder is waiting in Windows', (tester) async {
    await launch(tester);

    expect(payloads().any(isDue), isTrue);
    expect(payloads().any(isFollowUp), isTrue);
    expect(payloads().any(isHabit), isTrue);
    expect(ritualAlarms(RitualId.dailyPlanning), isNotEmpty);
  });

  journey('a click and the Open button of each kind open its screen, in front',
      (tester) async {
    await launch(tester);
    final due = scheduledId(isDue);
    final followUp = scheduledId(isFollowUp);
    final habit = scheduledId(isHabit);
    final planning = scheduledId(isPlanning);
    String click(int id) => center.scheduled[id]!.payload!;
    String button(String actionId, [String payload = '']) =>
        windowsToastButtonArguments(actionId, payload);

    final presses = <(String text, String opens)>[
      (click(planning), ritualNotificationRoute(RitualId.dailyPlanning)),
      (
        center.buttonText(planning, 'Open'),
        ritualNotificationRoute(RitualId.dailyPlanning)
      ),
      (
        payloadOf(RitualId.eveningShutdown),
        ritualNotificationRoute(RitualId.eveningShutdown)
      ),
      (
        button(kShutdownNotificationActionOpen),
        ritualNotificationRoute(RitualId.eveningShutdown)
      ),
      (
        payloadOf(RitualId.weeklyReview),
        ritualNotificationRoute(RitualId.weeklyReview)
      ),
      (
        button(kPeriodicReviewActionOpen),
        ritualNotificationRoute(RitualId.weeklyReview)
      ),
      (click(due), '/task/$_dueOutcomeId'),
      (click(followUp), '/task/$_followUpOutcomeId'),
      (click(habit), '/habits/$habitId'),
      (
        button(kNotificationActionHabitStartFocus, click(habit)),
        '/habits/$habitId/focus'
      ),
    ];

    for (final (text, opens) in presses) {
      appRouter.go('/inbox');
      await settle(tester);
      broughtForward = 0;

      await press(tester, text);

      expect(route(), opens, reason: text);
      expect(broughtForward, 1, reason: text);
    }
  });

  journey('Snooze and Skip today, as main() wires them, leave the window be',
      (tester) async {
    await launch(tester);
    await run(
      tester,
      () => registerNotificationCallbacks(
          storeVersions: const LocalStoreVersions.absent()),
    );
    final planning = payloadOf(RitualId.dailyPlanning);
    appRouter.go('/inbox');
    await settle(tester);
    broughtForward = 0;

    await press(tester,
        windowsToastButtonArguments(kNotificationActionSnooze, planning));
    await press(tester,
        windowsToastButtonArguments(kNotificationActionSkip, planning));

    expect(route(), '/inbox');
    expect(broughtForward, 0);

    // The same wiring does come forward for a press that opens a screen.
    await press(tester,
        windowsToastButtonArguments(kNotificationActionOpen, ''));

    expect(route(), ritualNotificationRoute(RitualId.dailyPlanning));
    expect(broughtForward, 1);
  });

  journey('Snooze sets a toast at now plus the snooze time, and Skip today '
      'takes it back, both without coming forward', (tester) async {
    // Daily Planning is idle from the Evening Shutdown time, and a Snooze
    // ending then sets no alarm, so this journey runs at a fixed time of day.
    // Tomorrow's, because the plugin refuses a toast in the real past.
    final today = DateTime.now();
    final now = DateTime(today.year, today.month, today.day + 1, 10);
    await launch(tester, clock: () => now);
    // Presses are handled as `main()` handles them, stamped with this time.
    await NotificationService.initialize(
      onNotificationResponse: (response) =>
          unawaited(handleNotificationResponse(
        response,
        service: NotificationService.instance,
        navigate: appRouter.go,
        now: () => now,
      )),
      onBackgroundNotificationResponse: handleBackgroundNotificationResponse,
    );
    await run(
      tester,
      () => container
          .read(focusSessionPlanningSettingsProvider.notifier)
          .setDefaultSnoozeDuration(15),
    );
    await run(
      tester,
      () => container
          .read(focusSessionPlanningSettingsProvider.notifier)
          .setPlanningTime(const TimeOfDay(hour: 0, minute: 0)),
    );
    // The toast that fired at midnight today: a button is only there to press
    // on a toast that has been shown.
    final midnight = DateTime(now.year, now.month, now.day);
    final fired = ritualNotificationPayload(
      RitualId.dailyPlanning,
      edge: midnight,
      snoozeMinutes:
          ritualAlarms(RitualId.dailyPlanning).first.snoozeMinutes!,
      fireAt: midnight,
      coveredUntil: now.add(const Duration(days: 8)),
    );
    final snoozeId = ritualSnoozeNotificationId(RitualId.dailyPlanning);

    await press(tester,
        windowsToastButtonArguments(kNotificationActionSnooze, fired));

    final snoozed = parseRitualNotificationPayload(
        center.scheduled[snoozeId]!.payload)!;
    expect(
        snoozed.fireAt!
            .difference(now.add(const Duration(minutes: 15)))
            .abs(),
        lessThan(const Duration(seconds: 30)));

    await press(
        tester, windowsToastButtonArguments(kNotificationActionSkip, fired));

    expect(center.scheduled.keys, isNot(contains(snoozeId)));
    final skipped = parseRitualNotificationPayload(fired)!.edge!;
    expect(
      ritualAlarms(RitualId.dailyPlanning)
          .where((alarm) => alarm.edge!.isAtSameMomentAs(skipped)),
      isEmpty,
    );
    expect(ritualAlarms(RitualId.dailyPlanning), isNotEmpty,
        reason: 'later days keep theirs');
    expect(broughtForward, 0);
  });

  journey('a Check in that started the app records one Check-in',
      (tester) async {
    await launch(tester);
    final habit = scheduledId(isHabit);
    center.launchPress = center.buttonText(habit, 'Check in');
    await closeApp(tester);

    await start(tester);

    final checkIns = await db.select(db.habitCheckIns).get();
    expect(checkIns.map((checkIn) => checkIn.habitId), [habitId]);
    expect(broughtForward, 0);
  });

  for (final shown in [false, true]) {
    for (final restarted in [false, true]) {
      journey(
          'completing the due Outcome removes its '
          '${shown ? 'shown' : 'scheduled'} toast'
          '${restarted ? ' after a restart' : ''}', (tester) async {
        await launch(tester);
        final due = scheduledId(isDue);
        if (shown) center.deliver(due);
        if (restarted) {
          await closeApp(tester);
          await start(tester);
        }
        expect({...center.scheduled.keys, ...center.shown.keys},
            contains(due));

        await run(tester, () => db.todoDao.markDone(_dueOutcomeId));

        expect(center.scheduled.keys, isNot(contains(due)));
        expect(center.shown.keys, isNot(contains(due)));
      });
    }
  }

  journey('a Sprint and a Break set their end toasts, and stopping takes them '
      'back', (tester) async {
    await launch(tester);
    await run(
      tester,
      () => container
          .read(focusModeProvider.notifier)
          .startFocus(_dueOutcomeId),
    );
    final outcome = (await db.todoDao.getTodo(_dueOutcomeId))!;
    final timer = container.read(sprintTimerProvider.notifier);

    for (final (step, id, other) in [
      (() => timer.startSprint(outcome), _sprintEndId, _breakEndId),
      (timer.completeSprint, _breakEndId, _sprintEndId),
    ]) {
      await run(tester, step);
      expect(center.scheduled.keys, contains(id));
      expect(center.scheduled.keys, isNot(contains(other)));

      appRouter.go('/inbox');
      await settle(tester);
      await press(tester, center.scheduled[id]!.payload!);
      expect(route(), '/focus/active');
    }

    await run(tester, timer.stopSprint);
    expect(center.scheduled.keys, isNot(contains(_breakEndId)));
    expect(center.scheduled.keys, isNot(contains(_sprintEndId)));
  });
}
