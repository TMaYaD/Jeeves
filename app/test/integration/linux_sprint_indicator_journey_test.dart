// bundle: alone — sets the process's time zone, which nothing puts back.
/// The running Sprint in a Linux desktop's tray (issue #1487).
///
/// The app is the real one over real in-memory stores, and it speaks D-Bus over
/// a real bus. Only the desktop's tray and notification server are stood in
/// for.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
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
import 'package:jeeves/providers/sprint_indicator_host.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/active_focus_screen.dart';
import 'package:jeeves/services/linux_sprint_indicator.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_notification_server.dart';
import '../helpers/test_status_notifier_host.dart';
import '../test_helpers.dart';

const MethodChannel _timezoneChannel = MethodChannel('flutter_timezone');
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');
const MethodChannel _shellChannel = MethodChannel('jeeves/linux_shell');

const _userId = 'local';
const _outcomeId = 'report';
const _title = 'Write the report';

class _SignedOut extends AuthNotifier {
  @override
  Future<String?> build() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestNotificationServer server;
  late TestStatusNotifierHost tray;
  late Directory directory;
  late GtdDatabase db;
  late SyncDatabase syncDb;
  late ProviderContainer container;

  /// The tokens the window was asked to come forward with.
  final broughtForward = <Object?>[];

  ProviderContainer? openContainer;
  final openStores = <Future<void> Function()>[];

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = NotificationService.instance;
  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  setUpAll(() async {
    configureSqliteForTests();
    // The test font draws every digit as the same box.
    final font = File('assets/fonts/Manrope-VariableFont_wght.ttf')
        .readAsBytesSync();
    await (FontLoader('Manrope')
          ..addFont(Future.value(ByteData.sublistView(font))))
        .load();
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  setUp(() {
    broughtForward.clear();
    directory = Directory.systemTemp.createTempSync('jeeves_linux_indicator_');
    FlutterLocalNotificationsPlatform.instance =
        LinuxFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(
        _timezoneChannel, (call) async => 'UTC');
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => directory.path);
    messenger.setMockMethodCallHandler(_shellChannel, (call) async {
      if (call.method == 'bringToFront') broughtForward.add(call.arguments);
      return null;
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

  /// Draws on the test's clock, with a little real time between frames for the
  /// bus and the stores.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)));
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

  /// Reads from the tray while the app, in the test's clock, answers.
  Future<T> read<T>(WidgetTester tester, Future<T> Function() question) async {
    T? answer;
    var answered = false;
    await tester.runAsync(() async {
      unawaited(question().then((value) {
        answer = value;
        answered = true;
      }));
    });
    for (var i = 0; i < 200 && !answered; i++) {
      await settle(tester);
    }
    expect(answered, isTrue, reason: 'the tray got no answer');
    return answer as T;
  }

  /// Does something on the tray, and lets the app act on it.
  Future<void> press(
      WidgetTester tester, Future<void> Function() action) async {
    await read(tester, () async {
      await action();
      return true;
    });
    await settle(tester);
  }

  /// Starts the app as `main()` does, over the stores, and draws it, showing
  /// the indicator on the bus at [busAddress].
  Future<void> start(WidgetTester tester, {String? busAddress}) async {
    appRouter.go('/inbox');
    final LocalStoreVersions versions = (await tester.runAsync(() async {
      await service.configureLinux(busAddress: server.address);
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
        sprintIndicatorSurfaceProvider.overrideWithValue(
            LinuxSprintIndicatorSurface(
                busAddress: busAddress ?? server.address)),
      ],
    );
    openContainer = container;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: JeevesApp(storeVersions: versions),
    ));
    await settle(tester);
  }

  Future<void> launch(WidgetTester tester,
      {bool watching = true, String? busAddress}) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      server = await TestNotificationServer.start();
      tray = await TestStatusNotifierHost.connect(
          address: server.address, watching: watching);
    });
    db = GtdDatabase(NativeDatabase.memory());
    syncDb = SyncDatabase(NativeDatabase.memory());
    openStores.addAll([db.close, syncDb.close]);
    await db.todoDao
        .insertOutcome(id: _outcomeId, title: _title, userId: _userId);
    await start(tester, busAddress: busAddress);
  }

  /// Takes the app down, leaving its stores.
  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    openContainer?.dispose();
    openContainer = null;
    await settle(tester);
    await tester.runAsync(service.configureLinux);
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
        final closed = Future.wait([for (final close in openStores) close()]);
        openStores.clear();
        await settle(tester);
        await closed;
        await tester.runAsync(() async {
          await tray.close();
          await server.close();
        });
      }
    }, variant: linux);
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

  Future<String> title(WidgetTester tester) => read(tester, tray.title);

  Future<bool> showing(WidgetTester tester) => read(tester, tray.hasItem);

  String route() =>
      appRouter.routerDelegate.currentConfiguration.last.matchedLocation;

  Future<void> expectStopped(WidgetTester tester) async {
    final sprints = (await tester.runAsync(db.sprintDao.getAllRecords))!;
    expect(sprints.single.storedEndedAtUtc, isNotNull);
    expect(await tester.runAsync(db.timeLogDao.getActiveLog), isNull);
    expect(await showing(tester), isFalse);
    expect(find.byType(ActiveFocusScreen), findsNothing);
  }

  journey('a running Sprint is in the tray with its minutes and menu',
      (tester) async {
    await launch(tester);
    expect(await showing(tester), isFalse);

    await startSprint(tester);

    expect(await showing(tester), isTrue);
    expect(await title(tester), 'Sprint: 20 min left · $_title');
    final menu = await read(tester, tray.menu);
    expect([for (final entry in menu) entry.label],
        ['Sprint: 20 min left · $_title', '', 'Open Focus Mode', 'Stop']);
    expect(menu.first.enabled, isFalse);
    expect(menu[1].type, 'separator');
    final pixmaps = await read(tester, tray.pixmaps);
    expect([for (final pixmap in pixmaps) pixmap.width], [24, 48]);
    // The middle of the top edge: alpha first, then the Sprint's blue.
    expect(pixmaps.first.bytes.sublist(12 * 4 + 24 * 4, 12 * 4 + 24 * 4 + 4),
        [0xFF, 0x25, 0x63, 0xEB]);
    final properties = await read(tester, tray.properties);
    expect(properties['IconName']!.asString(), isEmpty);

    tray.signals.clear();
    await passMinutes(tester, 1);
    await settle(tester);

    expect(await title(tester), 'Sprint: 19 min left · $_title');
    expect((await read(tester, tray.pixmaps)).first.bytes,
        isNot(pixmaps.first.bytes));
    expect(tray.signals,
        containsAll(['NewIcon', 'NewTitle', 'NewToolTip',
            'ItemsPropertiesUpdated']));
    expect(tray.signals.where((name) => name == 'NewTitle'), hasLength(1));
  });

  journey('the Break shows, and Stop in the app removes it', (tester) async {
    await launch(tester);
    await startSprint(tester);
    await run(
        tester, container.read(sprintTimerProvider.notifier).completeSprint);

    expect(await title(tester), startsWith('Break: '));

    await run(tester, () async {
      await container.read(sprintTimerProvider.notifier).stopSprint();
      await container.read(focusModeProvider.notifier).endFocus();
    });

    expect(await showing(tester), isFalse);
  });

  for (final onFocusMode in [true, false]) {
    journey(
        'Stop in the tray ends the Sprint and its time, with '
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

      await press(tester, () => tray.choose('Stop'));

      expect(broughtForward, isEmpty, reason: 'Stop leaves the window be');
      if (!onFocusMode) {
        appRouter.pop();
        await settle(tester);
      }
      await expectStopped(tester);
    });
  }

  journey('after a restart the icon is back, Open stays on Focus Mode and Stop '
      'closes the time', (tester) async {
    await launch(tester);
    await startSprint(tester);
    await closeApp(tester);
    expect(await showing(tester), isFalse);

    await start(tester);

    expect(await showing(tester), isTrue);

    await press(tester, () => tray.choose('Open Focus Mode'));

    expect(route(), '/focus/active');
    expect(find.byType(ActiveFocusScreen), findsOneWidget);
    expect(broughtForward, [null]);

    await press(tester, () => tray.choose('Stop'));

    await expectStopped(tester);
  });

  journey('a click on the icon opens Focus Mode with the desktop\'s token',
      (tester) async {
    await launch(tester);
    await startSprint(tester);

    await press(tester, () => tray.activate(token: 'wayland-token'));

    expect(route(), '/focus/active');
    expect(broughtForward, ['wayland-token']);

    // A token is good once.
    await press(tester, () => tray.activate());

    expect(broughtForward, ['wayland-token', null]);
  });

  journey('a tray that starts late still gets the icon', (tester) async {
    await launch(tester, watching: false);
    await startSprint(tester);
    expect(await showing(tester), isFalse);

    await press(tester, tray.startWatching);

    expect(await showing(tester), isTrue);
    expect(await title(tester), 'Sprint: 20 min left · $_title');
  });

  journey('with no tray, a Sprint runs and stops as ever', (tester) async {
    await launch(tester, watching: false);
    await startSprint(tester);

    await run(
        tester, container.read(sprintTimerProvider.notifier).stopSprint);

    expect(tester.takeException(), isNull);
  });

  journey('with no session bus, a Sprint runs and stops as ever',
      (tester) async {
    await launch(tester,
        busAddress: 'unix:path=${directory.path}/no-such-bus');
    await startSprint(tester);

    await run(
        tester, container.read(sprintTimerProvider.notifier).stopSprint);

    expect(tester.takeException(), isNull);
  });
}
