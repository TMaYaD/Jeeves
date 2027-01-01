// bundle: alone — sets the process's time zone, which nothing puts back.
/// The running Sprint at a glance on a computer (issue #1487).
///
/// The app is the real one over real in-memory stores. Only the Mac and Windows
/// underneath it are stood in for: the notification plugin and the runners'
/// channels.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/database/store_schema.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/active_focus_screen.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_action_center.dart';
import '../test_helpers.dart';

const MethodChannel _notificationsChannel =
    MethodChannel('dexterous.com/flutter/local_notifications');
const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');
const MethodChannel _shellChannel = MethodChannel('jeeves/windows_shell');
const MethodChannel _indicatorChannel =
    MethodChannel('jeeves/sprint_indicator');

const _userId = 'local';
const _outcomeId = 'report';
const _title = 'Write the report';

class _SignedOut extends AuthNotifier {
  @override
  Future<String?> build() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late GtdDatabase db;
  late SyncDatabase syncDb;
  late ProviderContainer container;

  /// What the runner was asked, in order.
  final calls = <MethodCall>[];

  /// How often the window was asked to come forward, on Windows.
  var broughtForward = 0;

  ProviderContainer? openContainer;
  final openStores = <Future<void> Function()>[];

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const desktops = TargetPlatformVariant(
      <TargetPlatform>{TargetPlatform.macOS, TargetPlatform.windows});

  setUpAll(() {
    configureSqliteForTests();
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() {
    calls.clear();
    broughtForward = 0;
    directory =
        Directory.systemTemp.createTempSync('jeeves_sprint_indicator_');
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);
    messenger.setMockMethodCallHandler(_notificationsChannel, (call) async {
      return switch (call.method) {
        'checkPermissions' => {'isEnabled': true},
        'requestPermissions' => true,
        'pendingNotificationRequests' ||
        'getActiveNotifications' =>
          <Object?>[],
        'getNotificationAppLaunchDetails' => {
            'notificationLaunchedApp': false
          },
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(_shellChannel, (call) async {
      if (call.method == 'bringToFront') broughtForward++;
      return call.method == 'notificationSetting' ? 0 : null;
    });
    messenger.setMockMethodCallHandler(_indicatorChannel, (call) async {
      calls.add(call);
      return null;
    });
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    for (final channel in [
      _timezoneChannel,
      _pathProviderChannel,
      _notificationsChannel,
      _shellChannel,
      _indicatorChannel,
    ]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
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

  Future<void> run(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    final done = action();
    await settle(tester);
    await done;
    await settle(tester);
  }

  /// Starts the app as `main()` does, over the stores, and draws it.
  Future<void> start(WidgetTester tester) async {
    FlutterLocalNotificationsPlatform.instance =
        defaultTargetPlatform == TargetPlatform.windows
            ? FakeActionCenter()
            : MacOSFlutterLocalNotificationsPlugin();
    appRouter.go('/inbox');
    final LocalStoreVersions versions = (await tester.runAsync(() async {
      final read = await prepareStartup();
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
      ],
    );
    openContainer = container;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: JeevesApp(storeVersions: versions),
    ));
    await settle(tester);
  }

  Future<void> launch(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    db = GtdDatabase(NativeDatabase.memory());
    syncDb = SyncDatabase(NativeDatabase.memory());
    openStores.addAll([db.close, syncDb.close]);
    await db.todoDao
        .insertOutcome(id: _outcomeId, title: _title, userId: _userId);
    await start(tester);
  }

  /// Takes the app down, leaving its stores.
  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    openContainer?.dispose();
    openContainer = null;
    await settle(tester);
  }

  void journey(
    String description,
    Future<void> Function(WidgetTester tester) body, {
    TestVariant<Object?> variant = desktops,
  }) {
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
    }, variant: variant);
  }

  Future<void> startSprint(WidgetTester tester) async {
    await run(tester,
        () => container.read(focusModeProvider.notifier).startFocus(_outcomeId));
    final outcome = (await db.todoDao.getTodo(_outcomeId))!;
    await run(
        tester,
        () => container
            .read(sprintTimerProvider.notifier)
            .startSprint(outcome));
  }

  /// Moves the record back, which is how the minutes pass here: the timer reads
  /// the real clock.
  Future<void> passMinutes(WidgetTester tester, int minutes) async {
    String earlier(String at) => DateTime.parse(at)
        .subtract(Duration(minutes: minutes))
        .toIso8601String();
    await run(tester, () async {
      for (final log in await db.select(db.timeLogs).get()) {
        await (db.update(db.timeLogs)..where((t) => t.id.equals(log.id)))
            .write(TimeLogsCompanion(
                startedAt: Value(earlier(log.startedAt))));
      }
      for (final sprint in await db.select(db.sprints).get()) {
        await (db.update(db.sprints)..where((t) => t.id.equals(sprint.id)))
            .write(SprintsCompanion(
                startedAt: Value(earlier(sprint.startedAt))));
      }
    });
  }

  /// The runner saying one of its two buttons was chosen.
  Future<void> choose(WidgetTester tester, String button) async {
    await messenger.handlePlatformMessage(
      _indicatorChannel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(button)),
      (_) {},
    );
    await settle(tester);
  }

  List<String> methods() => [for (final call in calls) call.method];

  Map<Object?, Object?> lastShown() => calls
      .lastWhere((call) => call.method == 'show')
      .arguments as Map<Object?, Object?>;

  /// Whether the runner shows the indicator now.
  bool showing() => calls.isNotEmpty && calls.last.method == 'show';

  String route() =>
      appRouter.routerDelegate.currentConfiguration.last.matchedLocation;

  int focusModePages() => appRouter
      .routerDelegate.currentConfiguration.matches
      .where((match) => match.matchedLocation == '/focus/active')
      .length;

  Future<void> expectStopped(WidgetTester tester) async {
    final sprints = (await tester.runAsync(db.sprintDao.getAllRecords))!;
    expect(sprints.single.storedEndedAtUtc, isNotNull);
    expect(await tester.runAsync(db.timeLogDao.getActiveLog), isNull);
    expect(showing(), isFalse);
    expect(find.byType(ActiveFocusScreen), findsNothing);
  }

  journey('a running Sprint shows its minutes, and changes once a minute',
      (tester) async {
    await launch(tester);
    expect(calls, isEmpty);

    await startSprint(tester);

    expect(methods(), ['show']);
    expect(lastShown()['shortText'], '20 min');
    expect(lastShown()['summary'], 'Sprint: 20 min left · $_title');
    expect(lastShown()['isBreak'], isFalse);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      expect(lastShown()['iconSizePixels'], 16);
      expect(lastShown()['icon'], hasLength(16 * 16 * 4));
    } else {
      expect(lastShown(), isNot(contains('icon')));
    }

    await settle(tester);
    await passMinutes(tester, 1);
    await settle(tester);

    expect(methods(), ['show', 'show']);
    expect(lastShown()['shortText'], '19 min');
  });

  journey('the Break shows, and Stop in the app removes it with no Break on '
      'the way', (tester) async {
    await launch(tester);
    await startSprint(tester);
    final timer = container.read(sprintTimerProvider.notifier);

    await run(tester, timer.completeSprint);

    expect(lastShown()['isBreak'], isTrue);
    expect(lastShown()['summary'], startsWith('Break: '));

    // Back to a Sprint, so that its Stop is the one that reads for a moment as
    // a Break.
    await run(tester, timer.skipBreak);
    expect(lastShown()['isBreak'], isFalse);
    calls.clear();

    await run(tester, () async {
      await timer.stopSprint();
      await container.read(focusModeProvider.notifier).endFocus();
    });

    expect(methods(), ['hide']);
  });

  for (final onFocusMode in [true, false]) {
    journey(
        'Stop on the indicator ends the Sprint and its time, with '
        '${onFocusMode ? 'Focus Mode' : 'another screen'} open',
        (tester) async {
      await launch(tester);
      await startSprint(tester);
      unawaited(appRouter.push('/focus/active'));
      await settle(tester);
      if (!onFocusMode) {
        unawaited(appRouter.push('/inbox'));
        await settle(tester);
      }
      broughtForward = 0;

      await choose(tester, 'stop');

      expect(broughtForward, 0, reason: 'Stop leaves the window be');
      if (!onFocusMode) {
        expect(route(), '/inbox');
        appRouter.pop();
        await settle(tester);
      }
      await expectStopped(tester);
    });
  }

  journey('after a restart the indicator is back, Open stays on Focus Mode and '
      'Stop closes the time', (tester) async {
    await launch(tester);
    await startSprint(tester);
    await closeApp(tester);
    calls.clear();

    await start(tester);

    expect(showing(), isTrue);
    expect(container.read(focusModeProvider).activeTodoId, isNull);
    broughtForward = 0;

    await choose(tester, 'open');

    expect(route(), '/focus/active');
    expect(find.byType(ActiveFocusScreen), findsOneWidget);
    expect(container.read(focusModeProvider).activeTodoId, _outcomeId);
    expect(broughtForward,
        defaultTargetPlatform == TargetPlatform.windows ? 1 : 0);

    await choose(tester, 'stop');

    await expectStopped(tester);
    expect(route(), '/inbox');
  });

  journey('after a restart Stop on the indicator closes the time, with no Open '
      'first', (tester) async {
    await launch(tester);
    await startSprint(tester);
    await closeApp(tester);
    calls.clear();
    await start(tester);

    await choose(tester, 'stop');

    await expectStopped(tester);
  });

  journey('Open while on Focus Mode adds no second page', (tester) async {
    await launch(tester);
    await startSprint(tester);

    await choose(tester, 'open');
    await choose(tester, 'open');

    expect(focusModePages(), 1);
  });

  journey('on Android the channel is never called', (tester) async {
    await launch(tester);
    await startSprint(tester);
    await run(
        tester, container.read(sprintTimerProvider.notifier).stopSprint);

    expect(calls, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
