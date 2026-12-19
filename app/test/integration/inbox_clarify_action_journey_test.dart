// Journey for the Inbox's Clarify action (#1232): while the Inbox holds a
// Capture, its title bar offers Clarify, which opens the same one-Capture-at-
// a-time flow the Inbox too full Banner opens — oldest first, with Skip and
// Done — and Done returns to the Inbox with the clarified Captures gone from
// it.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/inbox/clarify_inbox_flow_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_title_bar_test_helpers.dart';
import '../helpers/clarify_card.dart';
import '../helpers/periodic_review_test_helpers.dart';
import '../test_helpers.dart';

/// The Inbox title bar's Clarify action.
const _clarifyAction = Key('inbox_clarify_action');

/// The flow's footer buttons. The flow has no app-bar back arrow: Back and
/// Skip live in the footer, and the forward button reads Done.
final _skip = find.byKey(const Key('inbox_clarify_skip'));
final _done = find.byKey(const Key('inbox_clarify_next_step'));

/// Scrolls the routing bar into view and taps Next Action.
///
/// The card is a long lazy list, so a button that is not built cannot be
/// tapped; being built still is not enough to be tappable, so it is scrolled
/// fully into view first.
Future<void> _tapNextAction(WidgetTester tester) async {
  await tapClarifyCardButton(tester, 'Next Action');
  await _flush(tester);
}

/// Confirms the Next Action dialog the Capture card opens before it writes.
Future<void> _acceptNextActionDialog(WidgetTester tester) async {
  expect(find.text('Save'), findsOneWidget,
      reason: 'Next on a Capture opens the dialog before it writes anything');
  await tester.tap(find.text('Save'));
  await _flush(tester);
}

/// Drains real database work without waiting for animations to settle, or
/// advancing the boundary timer's fake clock.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
  }
  // Lets a route transition finish and fires the zero-duration drift timer a
  // disposed route's providers leave behind; far short of any Nudge boundary.
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer c;
  late DateTime startedAt;
  DateTime Function()? advancingClock;
  var containerDisposed = false;

  /// Disposes the container once, whichever path gets there first.
  ///
  /// The normal path disposes it inside the test body, before Flutter checks
  /// for pending timers. The fallback path disposes it after the body, which
  /// is too late for that check but still releases the container's listeners.
  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    c.dispose();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    // Noon of the real local day: the journeys advance hours and days, so a
    // start near midnight would cross a day boundary the assertions don't expect.
    final today = DateTime.now();
    startedAt = DateTime(today.year, today.month, today.day, 12);
    advancingClock = null;
    c = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => advancingClock?.call() ?? startedAt),
      notificationServiceProvider
          .overrideWithValue(StubPeriodicReviewNotificationService()),
    ]);
    containerDisposed = false;
    // The test body disposes the container, but the body never runs if the
    // await below throws, and it never reaches its own try if seeding throws.
    // This is the fallback for those paths.
    addTearDown(disposeContainer);
    await c.read(syncedPreferencesProvider.future);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertCapture(String id, DateTime createdAt) =>
      db.captureDao.insertCapture(CapturesCompanion(
        id: Value(id),
        title: Value('Capture $id'),
        userId: const Value('local'),
        createdAt: Value(createdAt),
        updatedAt: Value(createdAt),
      ));

  /// Three Captures a few minutes apart, all before the journey's clock, with
  /// `c00` the oldest.
  ///
  /// Inserted newest first, so the order the flow walks can only come from
  /// the creation time.
  Future<void> seedThreeCaptures() async {
    await insertCapture('c02', startedAt.subtract(const Duration(minutes: 10)));
    await insertCapture('c01', startedAt.subtract(const Duration(minutes: 20)));
    await insertCapture('c00', startedAt.subtract(const Duration(minutes: 30)));
  }

  /// Mounts the app on the Inbox with a clock that follows the test's fake
  /// time, so only elapsed time (never a provider override) moves the Nudge.
  Future<void> pumpApp(WidgetTester tester) async {
    final clockStart = tester.binding.clock.now();
    final initialNow = startedAt;
    advancingClock =
        () => initialNow.add(tester.binding.clock.now().difference(clockStart));
    appRouter.go('/inbox');
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(routerConfig: appRouter),
    ));
    await _flush(tester);
  }

  Future<void> tearDownApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    // Flutter checks pending timers before tearDown. Cancel the boundary
    // timer now, but let Drift subscription cleanup finish in real async.
    await tester.runAsync(() async {
      disposeContainer();
      await pumpEventQueue();
    });
    // The last pump moves the clock, so the zero-duration timer Drift
    // schedules when the last listener cancels can fire.
    await tester.pump(const Duration(milliseconds: 10));
  }

  /// Taps the Inbox's Clarify action.
  ///
  /// Not `tapBarAction`: it ends in `pumpAndSettle`, and the Nudge Banner on
  /// the Inbox pulses for ever.
  Future<void> tapClarifyAction(WidgetTester tester) async {
    final action = await findBarAction(tester, _clarifyAction);
    await tester.tap(action);
    await _flush(tester);
  }

  /// Routes the current Capture to Next Action.
  Future<void> clarifyCurrent(WidgetTester tester) async {
    await _tapNextAction(tester);
    await _acceptNextActionDialog(tester);
  }

  testWidgets(
      'the Inbox title bar offers Clarify while the Inbox holds Captures, and '
      'the flow walks them oldest first and leaves them clarified',
      (tester) async {
    await seedThreeCaptures();
    try {
      await pumpApp(tester);

      // The badge and the action share one condition, so they come and go
      // together.
      expect(
        find.descendant(
          of: find.byKey(appTitleBarBadgeKey),
          matching: find.text('3'),
        ),
        findsOneWidget,
      );
      expect(await findBarAction(tester, _clarifyAction), findsOneWidget);

      await tapClarifyAction(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsOneWidget);
      expect(find.text('Capture c00'), findsOneWidget,
          reason: 'the oldest Capture comes first');
      expect(find.text('0 of 3 clarified'), findsOneWidget);

      await clarifyCurrent(tester);
      expect(find.text('Capture c01'), findsOneWidget);
      expect(find.text('1 of 3 clarified'), findsOneWidget);

      // Skip sets the rest of the sitting aside; they stay in the Inbox.
      await tester.tap(_skip);
      await _flush(tester);
      expect(find.text('1 clarified · 2 skipped'), findsOneWidget);

      await tester.tap(_done);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsNothing);
      expect(appRouter.routeInformationProvider.value.uri.path, '/inbox');
      expect(
        find.descendant(
          of: find.byKey(appTitleBarBadgeKey),
          matching: find.text('2'),
        ),
        findsOneWidget,
        reason: 'the clarified Capture left the Inbox; the skipped ones did not',
      );
      expect(find.text('Capture c00'), findsNothing);
      expect(find.text('Capture c01'), findsOneWidget);
      expect(find.text('Capture c02'), findsOneWidget);

      // The next sitting starts at the oldest Capture still in the Inbox.
      await tapClarifyAction(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsOneWidget);
      expect(find.text('Capture c01'), findsOneWidget);
      expect(find.text('0 of 2 clarified'), findsOneWidget);

      await clarifyCurrent(tester);
      expect(find.text('Capture c02'), findsOneWidget);
      await clarifyCurrent(tester);
      expect(find.text('2 clarified'), findsOneWidget);

      await tester.tap(_done);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsNothing);
      expect(appRouter.routeInformationProvider.value.uri.path, '/inbox');
      expect(find.byKey(appTitleBarBadgeKey), findsNothing);
      expect(find.byKey(_clarifyAction), findsNothing,
          reason: 'an empty Inbox offers nothing to clarify');
      // An action pushed into the ⋮ menu is not built until the menu opens, so
      // "finds nothing" alone would also pass for an action that exists. With
      // no ⋮ button there is no menu to hide it in.
      expect(find.byKey(appTitleBarOverflowKey), findsNothing);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'a Capture deleted while the user has it open offers Continue to the '
      'next one, and counts as neither clarified nor skipped',
      (tester) async {
    await seedThreeCaptures();
    try {
      await pumpApp(tester);
      await tapClarifyAction(tester);

      // Clarify the oldest, so the walk stands on the second Capture.
      await clarifyCurrent(tester);
      expect(find.text('Capture c01'), findsOneWidget);
      expect(find.text('1 of 3 clarified'), findsOneWidget);

      // The Capture on screen is deleted while the user has it open.
      await tester.runAsync(() async {
        await (db.delete(db.captures)..where((c) => c.id.equals('c01'))).go();
      });
      await _flush(tester);

      expect(
        find.byKey(const Key('clarify_subject_missing')),
        findsOneWidget,
        reason: 'the Capture on screen is gone from the Inbox',
      );

      // Continue moves on to the next Capture instead of stranding the walk:
      // Skip would set the rest of the sitting aside.
      await tester.tap(find.byKey(const Key('clarify_missing_continue')));
      await _flush(tester);

      expect(find.text('Capture c02'), findsOneWidget);
      expect(find.text('1 of 3 clarified'), findsOneWidget);

      await clarifyCurrent(tester);

      // The deleted Capture counts as neither clarified nor skipped, so the
      // sitting reports two clarified and nothing set aside.
      expect(find.text('2 clarified'), findsOneWidget);
      expect(find.text('2 clarified · 1 skipped'), findsNothing);
    } finally {
      await tearDownApp(tester);
    }
  });
}
