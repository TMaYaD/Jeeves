// Journey for the live Focus Banner (issue #1210): while an Outcome is in
// Focus — ad hoc or in a FocusSession — its Banner holds the slot on every main
// view, ahead of Inbox too full and every Ritual Nudge. It cannot be swiped
// away, it leads back into Focus Mode, and it clears when the Focus ends. A
// Focus a restart left behind (only the open TimeLog survives) shows it too.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show FlutterLocalNotificationsPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/active_focus_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/active_focus_harness.dart';
import '../helpers/periodic_review_test_helpers.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _outcomeId = 'outcome-report';
const _outcomeTitle = 'Write the report';

/// Drains real database work a frame at a time: the Banner and the sprint
/// ring pulse forever, so `pumpAndSettle` never settles.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer c;
  var containerDisposed = false;

  /// Disposes the container once, whichever runs first: a test's own early
  /// disposal or the teardown registered when the container was made.
  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    c.dispose();
  }
  late DateTime startedAt;

  final liveFocusBanner = find.byKey(const Key('live_focus_banner_visible'));
  final tooFull = find.byKey(const Key('inbox_too_full_banner_visible'));
  final reviewBanner = find.byKey(const Key('periodic_review_banner_visible'));
  final backToIt = find.text('Back to it  →');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // Focus Mode refreshes a persistent notification through a static
    // singleton; a no-op platform makes that a no-op (see the harness).
    FlutterLocalNotificationsPlatform.instance = FakeNotificationsPlatform();
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(focusNotificationsChannel, (_) async => null);
    db = GtdDatabase(NativeDatabase.memory());
    final today = DateTime.now();
    startedAt = DateTime(today.year, today.month, today.day, 12);

    // More than 50 Captures, the oldest two months back: Inbox too full holds
    // the slot and the Weekly Review is due behind it.
    for (var i = 0; i < 51; i++) {
      final createdAt = startedAt.subtract(Duration(days: 60 - i));
      await db.captureDao.insertCapture(
        CapturesCompanion(
          id: Value('c$i'),
          title: Value('Capture $i'),
          userId: const Value(_userId),
          createdAt: Value(createdAt),
          updatedAt: Value(createdAt),
        ),
      );
    }
    final now = DateTime.now().toUtc();
    await db.todoDao.insertOutcome(
      id: _outcomeId,
      title: _outcomeTitle,
      userId: _userId,
      now: now,
    );
    await db.actionDao.setCurrentAction(_outcomeId, 'Draft it', now: now);

    c = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => startedAt),
        notificationServiceProvider.overrideWithValue(
          StubPeriodicReviewNotificationService(),
        ),
      ],
    );
    containerDisposed = false;
    // Registered before any awaited set-up, so a failure there still disposes
    // the container ahead of the database's close.
    addTearDown(disposeContainer);
    await c.read(syncedPreferencesProvider.future);
  });

  tearDown(() async {
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(focusNotificationsChannel, null);
    await db.close();
  });

  Future<void> pumpApp(WidgetTester tester, String location) async {
    // `appRouter` is the app's one global router, so where this file leaves
    // it is where the next file in the same process opens the app — and a
    // bundle runs many files in one process. The home route is put back when
    // the test ends, whatever happens to the test.
    addTearDown(() => appRouter.go('/inbox'));
    appRouter.go(location);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(routerConfig: appRouter),
      ),
    );
    await _flush(tester);
  }

  Future<void> tearDownApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      disposeContainer();
      await pumpEventQueue();
    });
  }

  testWidgets(
    'an ad-hoc Focus: its Banner leads Inbox too full on every main view, '
    'cannot be swiped away, leads back into Focus Mode, holds the Now '
    'screen, and clears when the Focus is stopped',
    (tester) async {
      await tester.runAsync(
        () => c.read(focusModeProvider.notifier).startFocus(_outcomeId),
      );
      try {
        await pumpApp(tester, '/next');
        expect(liveFocusBanner, findsOneWidget);
        expect(
          find.descendant(
            of: liveFocusBanner,
            matching: find.text(_outcomeTitle),
          ),
          findsOneWidget,
          reason: 'the Banner names the Outcome in Focus',
        );
        expect(tooFull, findsNothing);
        expect(reviewBanner, findsNothing);

        await tester.drag(liveFocusBanner, const Offset(-300, 0));
        await _flush(tester);
        expect(liveFocusBanner, findsOneWidget, reason: 'a swipe does nothing');

        appRouter.go('/inbox');
        await _flush(tester);
        expect(liveFocusBanner, findsOneWidget);
        expect(tooFull, findsNothing);

        // The Now screen carries it in the Today's Tasks empty state.
        appRouter.go('/focus');
        await _flush(tester);
        expect(liveFocusBanner, findsNothing, reason: 'Now carries no Banner');
        expect(find.byKey(const Key('nudge_empty_state')), findsOneWidget);
        expect(backToIt, findsOneWidget);

        // Back into Focus Mode from a main view, and out again to that view.
        appRouter.go('/next');
        await _flush(tester);
        await tester.tap(backToIt);
        await _flush(tester);
        expect(find.byType(ActiveFocusScreen), findsOneWidget);

        await tester.tap(find.byIcon(Icons.stop_rounded));
        await _flush(tester);
        expect(find.byType(ActiveFocusScreen), findsNothing);
        expect(
          appRouter.state.uri.path,
          '/next',
          reason: 'Stop returns to the view the Banner was on',
        );
        expect(c.read(focusModeProvider).activeTodoId, isNull);
        expect(liveFocusBanner, findsNothing);
        expect(
          tooFull,
          findsOneWidget,
          reason: 'the next nudge comes back in its usual order',
        );
      } finally {
        await tearDownApp(tester);
      }
    },
  );

  testWidgets(
    'a Focus a restart left behind: the open TimeLog alone shows the Banner, '
    'and its tap resumes Focus Mode',
    (tester) async {
      // Only the stint survives a restart: no in-memory Focus.
      await tester.runAsync(
        () => db.timeLogDao.openLog(
          taskId: _outcomeId,
          userId: _userId,
          now: DateTime.now(),
        ),
      );
      try {
        await pumpApp(tester, '/next');
        expect(c.read(focusModeProvider).activeTodoId, isNull);
        expect(liveFocusBanner, findsOneWidget);
        expect(tooFull, findsNothing);

        await tester.tap(backToIt);
        await _flush(tester);
        expect(find.byType(ActiveFocusScreen), findsOneWidget);
        expect(c.read(focusModeProvider).activeTodoId, _outcomeId);
      } finally {
        await tearDownApp(tester);
      }
    },
  );

  testWidgets('a Focus in an open FocusSession shows the Banner too', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await db.focusSessionDao.openSession(userId: _userId, taskIds: const []);
      await c.read(focusModeProvider.notifier).startFocus(_outcomeId);
    });
    try {
      await pumpApp(tester, '/next');
      expect(liveFocusBanner, findsOneWidget);
      expect(tooFull, findsNothing);
    } finally {
      await tearDownApp(tester);
    }
  });
}
