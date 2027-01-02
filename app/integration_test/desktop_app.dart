/// Driving the real desktop app, for the Mac (issue #1439), Windows (issue
/// #1472) and Linux (issue #1465) tests beside this file.
///
/// The ones over the app start it through its own `main()` on a real machine,
/// with no provider overrides and no mocks, and they write to the real Jeeves
/// store. So each test here refuses to run unless the store is named as
/// disposable:
///
///     flutter test integration_test/<file> -d macos \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true
///     flutter test integration_test/<file> -d windows \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true
///     flutter test integration_test/<file> -d linux \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jeeves/main.dart' as app;
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/inbox/widgets/capture_list_item.dart';
import 'package:jeeves/screens/settings/settings_screen.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../test/live_server/app_journey.dart';

const bool _storeIsDisposable =
    bool.fromEnvironment('JEEVES_DISPOSABLE_STORE');

/// Fails the test unless the machine's Jeeves data may be thrown away.
void requireDisposableStore() {
  if (!_storeIsDisposable) {
    fail('This test writes to the real Jeeves store. Run it only where '
        'that store may be thrown away, with '
        '--dart-define=JEEVES_DISPOSABLE_STORE=true.');
  }
}

/// Lets this app notify without macOS asking anyone, so that no test depends
/// on the prompt. This provisional permission is not "enabled" to the plugin,
/// so the request's own answer is what is checked.
Future<void> allowProvisionalNotifications() async {
  final macOS = FlutterLocalNotificationsPlugin()
      .resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin>()!;
  final granted = await macOS.requestPermissions(
    alert: true,
    sound: true,
    provisional: true,
  );
  expect(granted, isTrue,
      reason: 'macOS refused the provisional permission request; its log '
          'says why');
}

/// Waits until [condition] holds: macOS takes and drops notifications in its
/// own time.
Future<void> waitUntil(
  Future<bool> Function() condition, {
  required String reason,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

/// What the first launch leaves behind: a Capture left in the Inbox, one that
/// is clarified, and the Outcome it became, on Next and on today's plan.
const capture = firstCapture;
const clarifiedCapture = firstClarifiedCapture;
const outcome = firstOutcome;

/// The time budget of every on-device desktop test, Mac and Windows. These
/// drive the real app at the pace of the operating system and a server, so the
/// suite's 60 seconds (`dart_test.yaml`) does not fit them. It is one number
/// for all of them: a test that outgrows it should do less work.
const Duration desktopTestBudget = Duration(minutes: 10);

/// The one way to declare an on-device desktop test.
void testOnDesktop(
  String description,
  Future<void> Function(WidgetTester tester) body,
) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(description, body, timeout: const Timeout(desktopTestBudget));
}

/// A test over the real app. It starts the app before [body] runs, and runs
/// [beforeStart] before that.
void testDesktopApp(
  String description,
  Future<void> Function(WidgetTester tester) body, {
  Future<void> Function()? beforeStart,
}) {
  testOnDesktop(description, (tester) async {
    requireDisposableStore();
    // This binding leaves the keyboard to the platform, and no one is
    // typing on the runner.
    tester.binding.testTextInput.register();
    await beforeStart?.call();
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      await allowProvisionalNotifications();
    }
    await app.main();
    await body(tester);
  });
}

/// Lets the app work and draw for [duration]. `pumpAndSettle` cannot be used:
/// the app's live streams and animations never let it settle.
Future<void> letRun(
  WidgetTester tester, [
  Duration duration = const Duration(milliseconds: 600),
]) async {
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Waits until [finder] finds something.
Future<void> waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (finder.evaluate().isEmpty) {
    if (DateTime.now().isAfter(deadline)) fail('Never appeared: $finder');
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(tester.takeException(), isNull);
}

/// Waits until [finder] can be tapped, scrolling it into view, and taps it.
Future<void> tapWhenReady(WidgetTester tester, Finder finder) async {
  await waitFor(tester, finder);
  await tester.ensureVisible(finder);
  await letRun(tester);
  await waitFor(tester, finder.hitTestable());
  await tester.tap(finder);
  await letRun(tester);
  expect(tester.takeException(), isNull);
}

Future<void> tapKey(WidgetTester tester, String key) =>
    tapWhenReady(tester, find.byKey(Key(key)));

/// The title bar showing [title].
Finder titleBar(String title) => find.descendant(
      of: find.byType(AppTitleBar),
      matching: find.text(title),
    );

/// Opens the drawer and taps the row named [title].
Future<void> openFromDrawer(WidgetTester tester, String title) async {
  await tapWhenReady(tester, find.byTooltip('Open navigation menu'));
  await tapWhenReady(
    tester,
    find.descendant(
      of: find.byType(CustomDrawer),
      matching: find.widgetWithText(ListTile, title),
    ),
  );
  await waitFor(tester, titleBar(title));
}

/// Leaves a page that was pushed over the list, by its back button.
Future<void> goBack(WidgetTester tester) =>
    tapWhenReady(tester, find.byKey(appTitleBarLeadingKey).hitTestable());

/// The drawer rows that are places in the app.
const drawerPlaces = [
  'Inbox',
  'Now',
  'Next',
  'Time',
  'Places',
  'Waiting For',
  'Someday/Maybe',
  'Habits',
  'Statistics',
  'Done',
  'Trash',
];

/// Opens each of [drawerPlaces] from the drawer, with no exception.
Future<void> openEveryDrawerPlace(WidgetTester tester) async {
  for (final place in drawerPlaces) {
    await openFromDrawer(tester, place);
    await letRun(tester);
    expect(tester.takeException(), isNull, reason: place);
  }
}

/// Types [text] into the Inbox field.
Future<void> addCapture(WidgetTester tester, String text) async {
  final field = find.widgetWithText(TextField, "What's on your mind?");
  await waitFor(tester, field);
  await tester.enterText(field, text);
  await tapWhenReady(tester, find.text('Add'));
  // The field still holds [text] until the save ends, so only a row counts.
  await waitFor(
    tester,
    find.descendant(
      of: find.byType(CaptureListItem),
      matching: find.text(text),
    ),
  );
}

/// Clarifies the Capture [from] into the Outcome [into], one the user will do,
/// filed on Next.
Future<void> clarifyToNext(
  WidgetTester tester,
  String from,
  String into,
) async {
  await tapWhenReady(tester, find.text(from));
  await tapKey(tester, 'guided_s1_something');
  await waitFor(tester, find.byKey(const Key('guided_outcome_field')));
  await tester.enterText(
      find.byKey(const Key('guided_outcome_field')), into);
  await tapKey(tester, 'guided_continue');
  await tapKey(tester, 'guided_who_me');
  await tapKey(tester, 'guided_when_now');
  await tapKey(tester, 'guided_continue'); // Estimates, all optional.
  await tapKey(tester, 'guided_file_it');
  // The "filed" message closes by itself and leaves the user on the Inbox.
  await waitFor(tester, titleBar('Inbox'));
}

/// The way into Daily Planning from Now. Which one shows depends on the Nudge
/// the time of day puts there.
Future<void> _openDailyPlanning(WidgetTester tester) async {
  await openFromDrawer(tester, 'Now');
  await letRun(tester, const Duration(seconds: 2));
  final ways = [
    find.byKey(const Key('focus_plan_the_day')),
    find.text('Plan the Day'),
    find.byKey(const Key('nudge_empty_state_button')),
  ];
  final way = ways.firstWhere(
    (way) => way.evaluate().isNotEmpty,
    orElse: () => ways[1],
  );
  await tapWhenReady(tester, way);
}

/// Sets every remaining item of a list step aside, then moves on.
Future<void> _passListStep(WidgetTester tester, String title) async {
  await waitFor(tester, find.text(title));
  final skip = find.byKey(const Key('planning_skip'));
  // Until the step has loaded, its button is there but does nothing.
  await waitFor(
    tester,
    find.byWidgetPredicate(
      (widget) =>
          widget.key == const Key('planning_skip') ||
          (widget is FilledButton &&
              widget.key == const Key('planning_next_step') &&
              widget.onPressed != null),
    ),
  );
  while (skip.evaluate().isNotEmpty) {
    await tapWhenReady(tester, skip);
  }
  await tapKey(tester, 'planning_next_step');
}

/// Performs Daily Planning from Now, choosing the Outcome [chosen].
/// [atTimeCheck] looks at the Time Check step while it is on screen.
Future<void> planTheDay(
  WidgetTester tester,
  String chosen, {
  Future<void> Function()? atTimeCheck,
}) async {
  await _openDailyPlanning(tester);
  await tapKey(tester, 'planning_next_step'); // The introduction.
  await _passListStep(tester, 'Clarify Inbox');
  await _passListStep(tester, 'Review Tasks');
  await waitFor(tester, find.text('Energy Check'));
  await tapKey(tester, 'planning_next_step');
  await waitFor(tester, find.text('Time Check'));
  await atTimeCheck?.call();
  await tapKey(tester, 'planning_next_step');
  await waitFor(tester, find.text(chosen));
  await tapWhenReady(tester, find.byTooltip('Select for today'));
  await waitFor(tester, find.byTooltip('Remove from today'));
  await tapKey(tester, 'planning_next_step');
  await tapWhenReady(tester, find.text('Start Day'));
  await waitFor(tester, titleBar('Now'));
  await waitFor(tester, find.text(chosen));
}

/// Brings the Settings row [row] into view, wherever the list was left.
Future<void> scrollSettingsTo(WidgetTester tester, Finder row) async {
  final list = find
      .descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  await waitFor(tester, list);
  tester.state<ScrollableState>(list).position.jumpTo(0);
  await letRun(tester);
  await tester.scrollUntilVisible(row, 200, scrollable: list);
}

/// From Settings, so each import starts on a fresh screen.
Future<void> openImport(WidgetTester tester) async {
  final row = find.text('Import from Nirvana');
  await scrollSettingsTo(tester, row);
  await tapWhenReady(tester, row);
  await waitFor(tester, titleBar('Import from Nirvana'));
}

/// Leaves Settings, finds each imported title exactly once, and comes back.
///
/// The defaults are what the small JSON and CSV exports hold between them; a
/// journey that imports only one names its titles.
Future<void> expectImportedOnce(
  WidgetTester tester, {
  List<String> inbox = const ['Call the plumber', 'Ask about the passport'],
  List<String> next = const ['Buy a tap washer', 'Book the ferry'],
}) async {
  await goBack(tester);
  await openFromDrawer(tester, 'Inbox');
  for (final title in inbox) {
    await waitFor(tester, find.text(title));
    expect(find.text(title), findsOneWidget);
  }
  await openFromDrawer(tester, 'Next');
  for (final title in next) {
    await waitFor(tester, find.text(title));
    expect(find.text(title), findsOneWidget);
  }
  await openFromDrawer(tester, 'Settings');
}

/// Fails unless the app really cannot reach the network.
Future<void> expectOffline() => expectLater(
      Socket.connect('1.1.1.1', 443, timeout: const Duration(seconds: 5))
          .then((socket) => socket.destroy()),
      throwsA(isA<SocketException>()),
      reason: 'the app can reach the network, so this run proves nothing about '
          'using it offline',
    );

/// Scrolls Settings from top to bottom: none of [absent] ever appears, and
/// every one of [present] does, which shows the whole list was looked at.
Future<void> _scrollThroughSettings(
  WidgetTester tester, {
  required List<String> absent,
  required List<String> present,
}) async {
  final list = find
      .descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  await waitFor(tester, list);
  final position = tester.state<ScrollableState>(list).position;
  position.jumpTo(0);
  final seen = <String>{};
  while (true) {
    await letRun(tester);
    for (final key in absent) {
      expect(find.byKey(Key(key)), findsNothing, reason: key);
    }
    seen.addAll(
        present.where((key) => find.byKey(Key(key)).evaluate().isNotEmpty));
    if (position.pixels >= position.maxScrollExtent) break;
    final next = position.pixels + position.viewportDimension / 2;
    position.jumpTo(next.clamp(0, position.maxScrollExtent));
  }
  expect(seen, present.toSet());
  expect(tester.takeException(), isNull);
}

/// From Settings, opens Places and starts a new Place: the point can only be
/// typed. Leaves without saving, back on Settings.
Future<void> _startAPlace(WidgetTester tester) async {
  await scrollSettingsTo(
      tester, find.byKey(const Key('manage_places_tile')));
  await tapKey(tester, 'manage_places_tile');
  await waitFor(tester, titleBar('Places'));
  await tapKey(tester, 'place_management_add');
  final coordinates = find.byKey(const Key('place_point_coordinates'));
  await waitFor(tester, coordinates);
  await letRun(tester, const Duration(seconds: 1));
  for (final key in [
    'place_point_use_here',
    'place_point_address',
    'place_arrival_switch',
  ]) {
    expect(find.byKey(Key(key)), findsNothing, reason: key);
  }
  Navigator.of(tester.element(coordinates)).pop();
  await letRun(tester);
  await goBack(tester);
}

/// Starting on Settings, fails if a control only Android has is offered there,
/// on a new Place or on the sign-in screen.
Future<void> expectNoAndroidOnlyControls(WidgetTester tester) async {
  await _scrollThroughSettings(
    tester,
    absent: [
      'folder_sync_tile',
      'calendar_timeline_toggle',
    ],
    present: [
      'device_name_tile',
      'sign_in_to_sync_tile',
      'vault_folder_tile',
      'manage_places_tile',
    ],
  );

  await _startAPlace(tester);

  await scrollSettingsTo(
      tester, find.byKey(const Key('sign_in_to_sync_tile')));
  await tapKey(tester, 'sign_in_to_sync_tile');
  await waitFor(tester, find.text("Don't have an account? Create one"));
  expect(find.byKey(const Key('connect_wallet_button')), findsNothing);
  expect(tester.takeException(), isNull);
}
