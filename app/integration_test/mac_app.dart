/// Driving the real Mac app (issue #1439), for the tests beside this file.
///
/// The ones over the app start it through its own `main()` on a real Mac, with
/// no provider overrides and no mocks, and they write to the real Jeeves store.
/// So each test here refuses to run unless the store is named as disposable:
///
///     flutter test integration_test/<file> -d macos \
///       --dart-define=JEEVES_DISPOSABLE_STORE=true
library;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jeeves/main.dart' as app;
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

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

/// What the first launch leaves behind: a Capture left in the Inbox, one that
/// is clarified, and the Outcome it became, on Next and on today's plan.
const capture = 'Buy oat milk';
const clarifiedCapture = 'insurance thing';
const outcome = 'Car insurance renewed';

/// A test over the real app. It starts the app before [body] runs.
void testMacApp(
  String description,
  Future<void> Function(WidgetTester tester) body, {
  // The suite's 60 seconds is for headless tests.
  Duration timeout = const Duration(minutes: 5),
}) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    description,
    (tester) async {
      requireDisposableStore();
      // This binding leaves the keyboard to the platform, and no one is
      // typing on the runner.
      tester.binding.testTextInput.register();
      await allowProvisionalNotifications();
      await app.main();
      await body(tester);
    },
    timeout: Timeout(timeout),
  );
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
Future<void> waitFor(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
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
