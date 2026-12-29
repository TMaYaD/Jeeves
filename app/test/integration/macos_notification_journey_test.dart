// bundle: alone — sets the process's time zone, which nothing puts back.
/// Reminders on a Mac, from the app's startup to the click (issue #1441).
///
/// The app is the real one over real in-memory stores, and the notification
/// plugin is the real macOS one on a real method channel. Only Notification
/// Center underneath it is stood in for, and like macOS it keeps nothing from
/// an app it has not been told to allow.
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
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:jeeves/services/due_date_notifications.dart';
import 'package:jeeves/services/follow_up_notifications.dart';
import 'package:jeeves/services/habit_notification_response.dart';
import 'package:jeeves/services/habit_notifications.dart';
import 'package:jeeves/services/notification_background_entry_point.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

const MethodChannel _notificationsChannel =
    MethodChannel('dexterous.com/flutter/local_notifications');
const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');

const _userId = 'local';
const _dueOutcomeId = 'due-outcome';
const _followUpOutcomeId = 'follow-up-outcome';

/// The fixed ids of the Sprint-end and Break-end alerts.
const _sprintEndId = 2;
const _breakEndId = 3;

/// macOS Notification Center, as the plugin's channel sees it.
class _NotificationCenter {
  /// Whether macOS lets Jeeves notify.
  bool allowed = false;

  /// The permission request still waiting for the user's answer.
  Completer<bool>? prompt;

  /// Holds back the answer to the first permission read, when set.
  Completer<void>? firstReadHeld;

  /// What it holds, by notification id: the arguments it was scheduled with.
  final pending = <int, Map<Object?, Object?>>{};

  final calls = <MethodCall>[];

  /// The click that started the app, or null when nothing did.
  Map<String, Object?>? launchClick;

  int countOf(String method) =>
      calls.where((call) => call.method == method).length;

  List<String> get payloads =>
      [for (final held in pending.values) held['payload']! as String];

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'checkPermissions':
        final answer = {'isEnabled': allowed};
        if (countOf(call.method) == 1) await firstReadHeld?.future;
        return answer;
      case 'requestPermissions':
        if (allowed) return true;
        return (prompt ??= Completer<bool>()).future;
      case 'zonedSchedule':
        final arguments = call.arguments as Map<Object?, Object?>;
        if (allowed) pending[arguments['id']! as int] = arguments;
        return null;
      case 'cancel':
        pending.remove(call.arguments);
        return null;
      case 'pendingNotificationRequests':
        return [
          for (final held in pending.values)
            {
              'id': held['id'],
              'title': held['title'],
              'body': held['body'],
              'payload': held['payload'],
            },
        ];
      case 'getActiveNotifications':
        return <Object?>[];
      case 'getNotificationAppLaunchDetails':
        return {
          'notificationLaunchedApp': launchClick != null,
          if (launchClick != null) 'notificationResponse': launchClick,
        };
      default:
        return null;
    }
  }

  void userAllows() {
    allowed = true;
    prompt!.complete(true);
  }
}

class _SignedOut extends AuthNotifier {
  @override
  Future<String?> build() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _NotificationCenter center;
  late Directory directory;
  late GtdDatabase db;
  late SyncDatabase syncDb;
  late ProviderContainer container;
  late String habitId;

  /// What this journey's launch opened, so far as it got: the container first.
  ProviderContainer? openContainer;
  final openStores = <Future<void> Function()>[];

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

  setUpAll(() {
    configureSqliteForTests();
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() {
    center = _NotificationCenter();
    directory = Directory.systemTemp.createTempSync('jeeves_mac_reminders_');
    FlutterLocalNotificationsPlatform.instance =
        MacOSFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(_notificationsChannel, center.handle);
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_notificationsChannel, null);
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

  /// Starts the app as `main()` does, and draws it. [clock], when given, is
  /// the time the app's providers read.
  Future<void> launch(WidgetTester tester, {DateTime Function()? clock}) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    db = GtdDatabase(NativeDatabase.memory());
    syncDb = SyncDatabase(NativeDatabase.memory());
    openStores.addAll([db.close, syncDb.close]);
    await seed();
    appRouter.go('/inbox');

    final LocalStoreVersions versions = (await tester.runAsync(() async {
      final read = await prepareStartup();
      // Startup does not wait for the click that started the app.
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

  /// Takes the app down inside the test body, so its timers go with it. Copes
  /// with a launch that failed part way.
  Future<void> quit(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    openContainer?.dispose();
    openContainer = null;
    await settle(tester);
    final closed = Future.wait([for (final close in openStores) close()]);
    openStores.clear();
    await settle(tester);
    await closed;
  }

  /// One journey on a Mac. The app is taken down however it ends.
  void journey(
    String description,
    Future<void> Function(WidgetTester tester) body,
  ) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        await quit(tester);
      }
    }, variant: mac);
  }

  /// macOS handing the running app a click on a notification, or on one of
  /// its buttons.
  Future<void> click(
    WidgetTester tester,
    String payload, {
    String? button,
  }) async {
    await messenger.handlePlatformMessage(
      _notificationsChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('didReceiveNotificationResponse', {
          'notificationId': 1,
          'actionId': button,
          'input': null,
          'payload': payload,
          'notificationResponseType': (button == null
                  ? NotificationResponseType.selectedNotification
                  : NotificationResponseType.selectedNotificationAction)
              .index,
        }),
      ),
      (_) {},
    );
    await settle(tester);
  }

  String route() => appRouter.routerDelegate.currentConfiguration.uri.path;

  Future<void> run(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    final done = action();
    await settle(tester);
    await done;
    await settle(tester);
  }

  List<RitualNotificationPayload> ritualAlarms(RitualId ritual) => [
        for (final payload in center.payloads)
          if (parseRitualNotificationPayload(payload) case final parsed?
              when parsed.ritual == ritual)
            parsed,
      ];

  /// Hands clicks to the app as `main()` does, stamped with [clock]'s time:
  /// the callback `main()` registers reads the machine's clock.
  Future<void> stampClicksWith(DateTime Function() clock) =>
      NotificationService.initialize(
        onNotificationResponse: (response) =>
            unawaited(handleNotificationResponse(
          response,
          service: NotificationService.instance,
          navigate: appRouter.go,
          now: clock,
        )),
        onBackgroundNotificationResponse: handleBackgroundNotificationResponse,
      );

  /// Makes Daily Planning due from midnight today, and returns the payload of
  /// the notification that fired then, with the snooze time the scheduler put
  /// on the alarms it planned. A button is only there to press on a
  /// notification that has fired.
  Future<String> firedPlanningNotification(
    WidgetTester tester,
    DateTime now,
  ) async {
    await run(
      tester,
      () => container
          .read(focusSessionPlanningSettingsProvider.notifier)
          .setPlanningTime(const TimeOfDay(hour: 0, minute: 0)),
    );
    final midnight = DateTime(now.year, now.month, now.day);
    return ritualNotificationPayload(
      RitualId.dailyPlanning,
      edge: midnight,
      snoozeMinutes:
          ritualAlarms(RitualId.dailyPlanning).first.snoozeMinutes!,
      fireAt: midnight,
      coveredUntil: now.add(const Duration(days: 8)),
    );
  }

  String pendingPayload(bool Function(String payload) matches) =>
      center.payloads.firstWhere(matches);

  /// A Ritual notification's payload, for a Ritual with none pending now.
  String payloadOf(RitualId ritual) {
    final fireAt = DateTime.now();
    return ritualNotificationPayload(ritual,
        edge: fireAt, snoozeMinutes: 10, fireAt: fireAt);
  }

  void expectEveryKindPending() {
    expect(center.payloads.map(outcomeIdFromNotificationPayload),
        contains(_dueOutcomeId));
    expect(center.payloads.map(followUpOutcomeIdFromNotificationPayload),
        contains(_followUpOutcomeId));
    expect(
        center.payloads.map(parseHabitNotificationPayload).nonNulls,
        isNotEmpty);
    expect(ritualAlarms(RitualId.dailyPlanning), isNotEmpty);
  }

  journey('startup asks nothing, and the first screen draws while the '
      'permission request is unanswered', (tester) async {
    await tester.runAsync(prepareStartup);
    expect(center.countOf('requestPermissions'), 0);

    await launch(tester);

    expect(find.byType(InboxScreen), findsOneWidget);
    expect(center.countOf('requestPermissions'), 1);
    expect(center.prompt!.isCompleted, isFalse);
  });

  journey('allowing notifications sets every reminder again, without the '
      'app being resumed', (tester) async {
    await launch(tester);
    expect(center.countOf('zonedSchedule'), greaterThan(0));
    expect(center.pending, isEmpty);

    center.userAllows();
    await settle(tester);

    expectEveryKindPending();
  });

  journey('a permission read that answers late cannot hide the grant',
      (tester) async {
    center.firstReadHeld = Completer<void>();
    await launch(tester);
    expect(center.countOf('requestPermissions'), 0,
        reason: 'no prompt until the earlier read has answered');

    center.firstReadHeld!.complete();
    await settle(tester);
    center.userAllows();
    await settle(tester);

    expectEveryKindPending();
  });

  journey('with notifications already allowed, nothing is set twice',
      (tester) async {
    center.allowed = true;
    await launch(tester);

    expectEveryKindPending();
    expect(container.read(nudgeNotificationResumeTickProvider), 0);
    final scheduledIds = [
      for (final call in center.calls)
        if (call.method == 'zonedSchedule')
          if (parseRitualNotificationPayload(
                  (call.arguments as Map)['payload'] as String?) ==
              null)
            (call.arguments as Map)['id'],
    ];
    expect(scheduledIds.toSet().length, scheduledIds.length);
  });

  journey('each click opens its screen', (tester) async {
    center.allowed = true;
    await launch(tester);

    final dueDate = pendingPayload(
        (p) => outcomeIdFromNotificationPayload(p) == _dueOutcomeId);
    final followUp = pendingPayload((p) =>
        followUpOutcomeIdFromNotificationPayload(p) == _followUpOutcomeId);
    final habit =
        pendingPayload((p) => parseHabitNotificationPayload(p) != null);
    final planning = pendingPayload(
        (p) => parseRitualNotificationPayload(p)?.ritual ==
            RitualId.dailyPlanning);
    final clicks = <(String payload, String? button, String opens)>[
      (planning, null, ritualNotificationRoute(RitualId.dailyPlanning)),
      (
        planning,
        kNotificationActionOpen,
        ritualNotificationRoute(RitualId.dailyPlanning)
      ),
      (
        payloadOf(RitualId.eveningShutdown),
        kShutdownNotificationActionOpen,
        ritualNotificationRoute(RitualId.eveningShutdown)
      ),
      (
        payloadOf(RitualId.weeklyReview),
        kPeriodicReviewActionOpen,
        ritualNotificationRoute(RitualId.weeklyReview)
      ),
      (dueDate, null, '/task/$_dueOutcomeId'),
      (followUp, null, '/task/$_followUpOutcomeId'),
      (habit, null, '/habits/$habitId'),
      (habit, kNotificationActionHabitStartFocus, '/habits/$habitId/focus'),
    ];

    for (final (payload, button, opens) in clicks) {
      appRouter.go('/inbox');
      await settle(tester);
      await click(tester, payload, button: button);
      expect(route(), opens, reason: '${button ?? 'a click'} on $payload');
    }
  });

  journey('Snooze sets an alarm at now plus the snooze time, and Skip '
      'today takes it back', (tester) async {
    // Daily Planning is idle from the Evening Shutdown time, and a Snooze
    // ending then sets no alarm, so this journey runs at a fixed time of day.
    // Tomorrow's, because the plugin refuses an alarm in the real past.
    final today = DateTime.now();
    final before = DateTime(today.year, today.month, today.day + 1, 10);
    center.allowed = true;
    await launch(tester, clock: () => before);
    await stampClicksWith(() => before);
    await run(
      tester,
      () => container
          .read(focusSessionPlanningSettingsProvider.notifier)
          .setDefaultSnoozeDuration(15),
    );
    final fired = await firedPlanningNotification(tester, before);
    final snoozeId = ritualSnoozeNotificationId(RitualId.dailyPlanning);

    await click(tester, fired, button: kNotificationActionSnooze);

    final snoozed = parseRitualNotificationPayload(
        center.pending[snoozeId]!['payload']! as String)!;
    expect(
        snoozed.fireAt!
            .difference(before.add(const Duration(minutes: 15)))
            .abs(),
        lessThan(const Duration(seconds: 30)));

    await click(tester, fired, button: kNotificationActionSkip);

    expect(center.pending.keys, isNot(contains(snoozeId)));
    final skipped = parseRitualNotificationPayload(fired)!.edge!;
    expect(
      ritualAlarms(RitualId.dailyPlanning)
          .where((alarm) => alarm.edge!.isAtSameMomentAs(skipped)),
      isEmpty,
    );
    expect(ritualAlarms(RitualId.dailyPlanning), isNotEmpty,
        reason: 'later days keep theirs');
  });

  journey('Check in records the Check-in', (tester) async {
    center.allowed = true;
    await launch(tester);
    final payload =
        pendingPayload((p) => parseHabitNotificationPayload(p) != null);

    await click(tester, payload, button: kNotificationActionHabitCheckIn);

    final checkIns = await db.select(db.habitCheckIns).get();
    expect(checkIns.map((checkIn) => checkIn.habitId), [habitId]);
  });

  journey('a Snooze that started the app sets its alarm', (tester) async {
    center
      ..allowed = true
      ..launchClick = {
        'notificationId': 1,
        'actionId': kNotificationActionSnooze,
        'payload': payloadOf(RitualId.dailyPlanning),
        'notificationResponseType':
            NotificationResponseType.selectedNotificationAction.index,
      };

    final before = DateTime.now();
    await launch(tester);

    final set = center.calls
        .where((call) => call.method == 'zonedSchedule')
        .map((call) => call.arguments as Map)
        .firstWhere((arguments) =>
            arguments['id'] ==
            ritualSnoozeNotificationId(RitualId.dailyPlanning));
    final snoozed =
        parseRitualNotificationPayload(set['payload'] as String)!;
    expect(
        snoozed.fireAt!
            .difference(before.add(const Duration(minutes: 10)))
            .abs(),
        lessThan(const Duration(seconds: 30)));
  });

  journey('a click that started the app opens its screen', (tester) async {
    center
      ..allowed = true
      ..launchClick = {
        'notificationId': 1,
        'payload': dueDateNotificationPayload(_dueOutcomeId),
        'notificationResponseType':
            NotificationResponseType.selectedNotification.index,
      };

    await launch(tester);

    expect(route(), '/task/$_dueOutcomeId');
  });

  journey('a Sprint and a Break set their end alerts, and stopping takes '
      'them back', (tester) async {
    center.allowed = true;
    await launch(tester);
    await run(
      tester,
      () => container
          .read(focusModeProvider.notifier)
          .startFocus(_dueOutcomeId),
    );
    final outcome = (await db.todoDao.getTodo(_dueOutcomeId))!;
    final timer = container.read(sprintTimerProvider.notifier);

    await run(tester, () => timer.startSprint(outcome));
    expect(center.pending.keys, contains(_sprintEndId));
    await click(tester, center.pending[_sprintEndId]!['payload']! as String);
    expect(route(), '/focus/active');

    await run(tester, timer.completeSprint);
    expect(center.pending.keys, contains(_breakEndId));
    expect(center.pending.keys, isNot(contains(_sprintEndId)));

    await run(tester, timer.stopSprint);
    expect(center.pending.keys, isNot(contains(_breakEndId)));
    expect(center.pending.keys, isNot(contains(_sprintEndId)));

  });

  /// Starts Focus and a Sprint on a Mac that has not yet allowed
  /// notifications.
  Future<SprintTimerNotifier> startUnallowedSprint(WidgetTester tester) async {
    await launch(tester);
    await run(
      tester,
      () => container
          .read(focusModeProvider.notifier)
          .startFocus(_dueOutcomeId),
    );
    final outcome = (await db.todoDao.getTodo(_dueOutcomeId))!;
    final timer = container.read(sprintTimerProvider.notifier);
    await run(tester, () => timer.startSprint(outcome));
    expect(center.pending.keys, isNot(contains(_sprintEndId)));
    return timer;
  }

  journey('a Sprint started before notifications were allowed gets its end '
      'alert when they are', (tester) async {
    await startUnallowedSprint(tester);

    center.userAllows();
    await settle(tester);

    expect(center.pending.keys, contains(_sprintEndId));
  });

  journey('a Break started before notifications were allowed gets its end '
      'alert when they are', (tester) async {
    final timer = await startUnallowedSprint(tester);
    await run(tester, timer.completeSprint);

    center.userAllows();
    await settle(tester);

    expect(center.pending.keys, contains(_breakEndId));
    expect(center.pending.keys, isNot(contains(_sprintEndId)));
  });
}
