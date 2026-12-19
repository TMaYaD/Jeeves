// Journey for Inbox too full and the Now screen: with more than 50 Captures the
// untinted Banner sits ahead of a due Weekly Review and cannot be swiped away;
// its button opens the over-full Inbox's clarify flow — the shared Clarify
// Inbox step, one Capture at a time, oldest first; at 50 it is gone and the
// Weekly Review shows. The Now screen carries the nudge in its empty state,
// never a Banner.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/inbox/clarify_inbox_flow_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/clarify_card.dart';
import '../helpers/periodic_review_test_helpers.dart';
import '../test_helpers.dart';

// The banner pulses indefinitely; drain real database work without waiting
// for animations to settle, or advancing the boundary timer's fake clock.
/// Scrolls the routing bar into view and taps Next Action.
///
/// The card grew a field — the Place chip (#1078) — so on the test surface
/// the routing button is no longer built until the lazy list is scrolled to
/// it. Being built still is not enough to be tappable, so it is scrolled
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

/// The flow's footer buttons. The flow has no app-bar back arrow: Back and
/// Skip live in the footer, and the forward button reads Done.
final _skip = find.byKey(const Key('inbox_clarify_skip'));
final _back = find.byKey(const Key('inbox_clarify_back'));
final _done = find.byKey(const Key('inbox_clarify_next_step'));

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer c;
  late DateTime startedAt;
  DateTime Function()? advancingClock;

  final tooFull = find.byKey(const Key('inbox_too_full_banner_visible'));
  final reviewBanner =
      find.byKey(const Key('periodic_review_banner_visible'));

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
      c.dispose();
      await pumpEventQueue();
    });
    // The last pump moves the clock, so the zero-duration timer Drift
    // schedules when the last listener cancels can fire.
    await tester.pump(const Duration(milliseconds: 10));
  }

  /// 51 Captures created a day apart, oldest `c00`, so the review is due too.
  Future<void> seedFiftyOneCaptures() async {
    for (var i = 0; i < 51; i++) {
      await insertCapture(
          'c${i.toString().padLeft(2, '0')}',
          startedAt.subtract(Duration(days: 60 - i)));
    }
  }

  /// Opens the flow from the Banner on the Now screen.
  Future<void> openFlow(WidgetTester tester) async {
    await tester.tap(find.text('At once  →'));
    await _flush(tester);
  }

  /// Routes the current Capture to Next Action.
  Future<void> clarifyCurrent(WidgetTester tester) async {
    await _tapNextAction(tester);
    await _acceptNextActionDialog(tester);
  }

  testWidgets(
      '51 Captures: the Banner leads the Weekly Review, a swipe does nothing, '
      'and At once opens the clarify flow on the oldest Capture',
      (tester) async {
    await seedFiftyOneCaptures();
    try {
      await pumpApp(tester);
      expect(tooFull, findsOneWidget);
      expect(reviewBanner, findsNothing);
      expect(find.byIcon(Icons.close), findsNothing);

      await tester.drag(tooFull, const Offset(-300, 0));
      await _flush(tester);
      expect(tooFull, findsOneWidget, reason: 'a swipe does nothing');

      appRouter.go('/next');
      await _flush(tester);
      expect(tooFull, findsOneWidget);

      await openFlow(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsOneWidget);
      expect(find.text('Capture c00'), findsOneWidget,
          reason: 'the oldest Capture comes first');
      expect(find.text('0 of 51 clarified'), findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'the Now screen shows no Banner: the empty state carries the nudge and '
      'the sun action opens Daily Planning', (tester) async {
    // 51 Captures: Inbox too full is the head, so the Now screen carries it
    // in its empty state instead of a Banner, and the sun action steps in.
    await seedFiftyOneCaptures();
    try {
      await pumpApp(tester);
      appRouter.go('/focus');
      await _flush(tester);
      expect(tooFull, findsNothing);
      expect(reviewBanner, findsNothing);
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
      expect(find.byKey(const Key('focus_plan_the_day')), findsOneWidget);

      await tester.tap(find.byKey(const Key('focus_plan_the_day')));
      await _flush(tester);
      expect(
          appRouter.routeInformationProvider.value.uri.path,
          '/focus-session-planning');
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'Back and Skip return to the page the Banner was tapped on, and Back '
      'after a verdict returns to the earlier Capture', (tester) async {
    await seedFiftyOneCaptures();
    try {
      await pumpApp(tester);
      appRouter.go('/next');
      await _flush(tester);

      // Back before any verdict leaves the flow.
      await openFlow(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsOneWidget);
      await tester.tap(_back);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsNothing);
      expect(appRouter.routeInformationProvider.value.uri.path, '/next');

      // Skip before any verdict ends the walk; Done leaves.
      await openFlow(tester);
      await tester.tap(_skip);
      await _flush(tester);
      expect(find.text('0 clarified · 51 skipped'), findsOneWidget);
      await tester.tap(_done);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsNothing);
      expect(appRouter.routeInformationProvider.value.uri.path, '/next');

      // After a verdict the flow sits on the next Capture; Back retreats to
      // the one before it rather than leaving.
      await openFlow(tester);
      await clarifyCurrent(tester);
      expect(find.text('Capture c01'), findsOneWidget);
      await tester.tap(_back);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsOneWidget);
      expect(find.text('Capture c00'), findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      '51 Captures: one clarified, then Skip sets the rest aside, and Done '
      'returns to the page the Banner was tapped on', (tester) async {
    await seedFiftyOneCaptures();
    try {
      await pumpApp(tester);
      appRouter.go('/next');
      await _flush(tester);
      await openFlow(tester);

      await clarifyCurrent(tester);
      expect(find.text('1 of 51 clarified'), findsOneWidget);
      expect(find.text('Capture c01'), findsOneWidget);

      await tester.tap(_skip);
      await _flush(tester);
      expect(find.text('1 clarified · 50 skipped'), findsOneWidget);

      await tester.tap(_done);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsNothing);
      expect(appRouter.routeInformationProvider.value.uri.path, '/next');

      final remaining = await tester.runAsync(
          () => db.captureDao.watchInbox().first);
      expect(remaining, hasLength(50));
      // The Inbox is at 50: Inbox too full is gone and the Weekly Review takes
      // the slot.
      expect(tooFull, findsNothing);
      expect(reviewBanner, findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'a Skip before any verdict sets the whole Inbox aside, and the next '
      'sitting starts at the same oldest Capture', (tester) async {
    await seedFiftyOneCaptures();
    try {
      await pumpApp(tester);
      appRouter.go('/next');
      await _flush(tester);

      await openFlow(tester);
      await tester.tap(_skip);
      await _flush(tester);
      expect(find.text('0 clarified · 51 skipped'), findsOneWidget);
      await tester.tap(_done);
      await _flush(tester);
      expect(appRouter.routeInformationProvider.value.uri.path, '/next');

      // Nothing was clarified, so the Banner is still there.
      expect(tooFull, findsOneWidget);

      await openFlow(tester);
      expect(find.text('Capture c00'), findsOneWidget,
          reason: 'the set-aside Captures come back, oldest first');
      expect(find.text('0 of 51 clarified'), findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'finishing every Capture empties the Inbox and returns to the page '
      'the Banner was tapped on', (tester) async {
    await seedFiftyOneCaptures();
    try {
      await pumpApp(tester);
      appRouter.go('/next');
      await _flush(tester);
      await openFlow(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsOneWidget);

      for (var i = 0; i < 51; i++) {
        final id = 'c${i.toString().padLeft(2, '0')}';
        expect(find.text('Capture $id'), findsOneWidget,
            reason: 'oldest first, one at a time');
        await clarifyCurrent(tester);
      }

      // The walk is over: the last page reports the sitting, and there is
      // nothing set aside to reassure about.
      expect(find.byKey(const Key('clarify_last_page_remaining')),
          findsNothing);
      expect(find.text('51 clarified'), findsOneWidget);

      final remaining = await tester.runAsync(
          () => db.captureDao.watchInbox().first);
      expect(remaining, isEmpty);

      await tester.tap(_done);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsNothing);
      expect(appRouter.routeInformationProvider.value.uri.path, '/next');
      expect(tooFull, findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'Daily Planning at the head of the Now screen: the empty-state button '
      'opens Daily Planning', (tester) async {
    // One recent Capture: Inbox is far under 50 and no Weekly Review is due,
    // so Daily Planning (past its anchor, no session yet) is the head.
    await insertCapture('c00', startedAt);
    try {
      await pumpApp(tester);
      appRouter.go('/focus');
      await _flush(tester);
      expect(tooFull, findsNothing);
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);

      await tester.tap(find.byKey(const Key('nudge_empty_state_button')));
      await _flush(tester);
      expect(appRouter.routeInformationProvider.value.uri.path,
          '/focus-session-planning');
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('with no head, the Now screen keeps Plan the Day',
      (tester) async {
    try {
      await pumpApp(tester);
      appRouter.go('/focus');
      await _flush(tester);
      expect(find.byKey(const Key('nudge_empty_state')), findsNothing);
      expect(find.text('Plan the Day'), findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'an open session with an empty Plan and 51 Captures: no Banner, the '
      'Inbox button leads the empty state and End Session stays',
      (tester) async {
    await seedFiftyOneCaptures();
    await db.focusSessionDao.openSession(userId: 'local', taskIds: []);
    c.dispose();
    c = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => startedAt),
      notificationServiceProvider
          .overrideWithValue(StubPeriodicReviewNotificationService()),
      nudgeBoundaryTickProvider.overrideWithValue(0),
    ]);
    await c.read(syncedPreferencesProvider.future);
    try {
      await pumpApp(tester);
      appRouter.go('/focus');
      await _flush(tester);
      expect(tooFull, findsNothing);
      expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
      expect(find.text('End Session'), findsOneWidget);

      await tester.tap(find.byKey(const Key('nudge_empty_state_button')));
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsOneWidget);
      expect(find.text('Capture c00'), findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets(
      'overlapping Banner taps open one flow, and one Back returns to the '
      'page the Banner was tapped on', (tester) async {
    await seedFiftyOneCaptures();
    try {
      await pumpApp(tester);
      appRouter.go('/next');
      await _flush(tester);

      // Two taps one frame apart. The second lands on the flow the first
      // opened — the Banner is covered by then — so there is one sitting.
      final button = find.text('At once  →');
      final centre = tester.getCenter(button);
      await tester.tapAt(centre);
      await tester.pump();
      await tester.tapAt(centre);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsOneWidget);

      await tester.tap(_back);
      await _flush(tester);
      expect(find.byType(ClarifyInboxFlowScreen), findsNothing,
          reason: 'one Back restores the origin');
      expect(appRouter.routeInformationProvider.value.uri.path, '/next');
    } finally {
      await tearDownApp(tester);
    }
  });
}
