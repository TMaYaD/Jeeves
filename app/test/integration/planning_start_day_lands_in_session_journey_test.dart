import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/system_trust_provider.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/hosted_capture.dart';
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

/// Row 19: with no session left open from an earlier day, tapping Start Day lands in the
/// session just planned. The "Close your current session first" page must never
/// show, not even for a frame, although the open-session stream now carries the
/// session this very performance opened.
///
/// The screen's open-session stream is the real database's, bridged out of the
/// fake clock (a live Drift `watch()` inside widget fake time hangs the run, see
/// docs/TESTING.md). A frame is pumped after every single real-async turn, so a
/// redraw can land between the session opening and Start Day navigating.
///
/// Start Day's transaction continues on fake-zone microtasks, which only a pump
/// flushes: the test therefore drains it before closing the database, even
/// when an expectation has already failed, or `db.close()` would wait forever.
///
/// A [GtdDatabase] built without an `opCapture` has no post-commit await, so
/// it cannot show the race this file also pins: the session row commits and
/// the open-session stream carries it before `startDay()` returns. The case
/// below therefore uses production's `HostedDomainOpCapture` with the sync
/// host's drain held open, which is the window the race lives in.
const _focusKey = Key('focus_route');
const _interstitial = 'Close your current session first';

/// The sync host's outbox drain, held open by the test.
///
/// Production's capture binding asks the host to drain after the commit, and
/// Start Day waits for that drain. Holding it open makes the window between
/// the committed session row and the finished Start Day deterministic instead
/// of timing-dependent.
class _HeldDrainer implements OutboxDrainer {
  Completer<void>? _held;

  /// Holds the next drain open. A drain asked for while no hold is in place
  /// returns at once.
  void hold() => _held = Completer<void>();

  /// Releases a held drain. Safe to call more than once.
  void release() {
    final held = _held;
    _held = null;
    if (held != null && !held.isCompleted) held.complete();
  }

  @override
  Future<void> drain() async {
    final held = _held;
    if (held == null) return;
    await held.future;
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  /// Mounts the real planning route (reached from [initialLocation]) over a
  /// real database, runs [body], then tears everything down with the shared
  /// test budget: the Start Day transaction is drained first, so closing the
  /// database cannot wait on it.
  Future<void> withHarness(
    WidgetTester tester, {
    required String initialLocation,
    _HeldDrainer? drainer,
    required Future<void> Function(
            GoRouter router,
            Future<void> Function() turn,
            FocusSession? Function() latestOpenSession)
        body,
  }) async {
    SharedPreferences.setMockInitialValues({});

    /// The store, built the way production builds it once a sync host exists:
    /// the capture binding that asks the host to drain after the commit.
    GtdDatabase buildStore() {
      final held = drainer;
      if (held == null) return GtdDatabase(NativeDatabase.memory());
      final capture = HostedDomainOpCapture(
        clock: HlcClock(memberIdHex: '0' * 32, nowMs: () => 0),
      )..attach(held);
      return GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    }

    final db = buildStore();
    final openSessions = StreamController<FocusSession?>();
    FocusSession? latestOpenSession;
    StreamSubscription<FocusSession?>? bridge;
    await tester.runAsync(() async {
      bridge = db.focusSessionDao.watchActiveSession().listen((session) {
        latestOpenSession = session;
        openSessions.add(session);
      });
    });
    final container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider
          .overrideWithValue(StubPeriodicReviewNotificationService()),
      activeSessionProvider.overrideWith((_) => openSessions.stream),
      // The draft resets to the intro step, whose counts are a live Drift read.
      focusSessionPlanningIntroCountsProvider
          .overrideWith((ref) async => (inboxCount: 0, reviewCount: 0)),
      // The Now screen's banner shows Daily Planning; what puts it there is
      // pinned by the banner row tests.
      inboxTooFullProvider.overrideWith((ref) => false),
      nudgeQueueProvider
          .overrideWith((ref) => const <RitualId>[RitualId.dailyPlanning]),
      nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
    ]);
    final router = GoRouter(initialLocation: initialLocation, routes: [
      GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: NudgeBanner())),
      GoRoute(
          path: '/focus-session-planning',
          builder: (_, _) => const FocusSessionPlanningScreen()),
      GoRoute(
          path: '/focus', builder: (_, _) => const SizedBox(key: _focusKey)),
    ]);

    /// One real-async turn, then one frame.
    Future<void> turn() async {
      await tester.runAsync(() => pumpEventQueue(times: 1));
      await tester.pump();
    }

    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ));
      await body(router, turn, () => latestOpenSession);
    } finally {
      // A held drain must never outlive the test: the teardown below waits on
      // the store, which waits on the drain.
      drainer?.release();
      for (var i = 0; i < 60; i++) {
        await turn();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        container.dispose();
        await pumpEventQueue();
        await bridge?.cancel();
        unawaited(openSessions.close());
        await db.close();
      });
      router.dispose();
    }
  }

  /// Checks every frame until the Now route shows: the interstitial must
  /// never appear.
  Future<void> landOnFocus(
      WidgetTester tester, Future<void> Function() turn) async {
    for (var i = 0; i < 300; i++) {
      await turn();
      expect(find.text(_interstitial), findsNothing,
          reason: 'frame after real-async turn $i');
      if (find.byKey(_focusKey).evaluate().isNotEmpty) break;
    }
    expect(find.byKey(_focusKey), findsOneWidget);
  }

  /// Taps Start Day on the last step and checks every frame until the Now
  /// route shows: the interstitial must never appear.
  Future<void> startDayAndLand(
      WidgetTester tester, Future<void> Function() turn) async {
    await tester.tap(find.text('Start Day'));
    await landOnFocus(tester, turn);
  }

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

  testWidgets('row 19: banner, Daily Planning, Start Day lands in the new '
      'session, with no "session is open" page in any frame', (tester) async {
    await withHarness(tester,
        initialLocation: '/',
        body: (router, turn, latestOpenSession) async {
      expect(find.byKey(const Key('planning_banner_visible')), findsOneWidget);
      await tester.tap(find.byKey(const Key('planning_banner_visible')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      containerOf(tester)
          .read(focusSessionPlanningProvider.notifier)
          .goToStep(6);
      await settleWithRealAsync(tester);
      expect(find.text('Start Day'), findsOneWidget);
      await startDayAndLand(tester, turn);
    });
  });

  testWidgets('row 19 (frame by frame): Start Day on the planning route',
      (tester) async {
    await withHarness(tester,
        initialLocation: '/focus-session-planning',
        body: (router, turn, latestOpenSession) async {
      containerOf(tester)
          .read(focusSessionPlanningProvider.notifier)
          .goToStep(6);
      await settleWithRealAsync(tester);
      expect(find.text('Start Day'), findsOneWidget);
      await startDayAndLand(tester, turn);
    });
  });

  testWidgets('re-entering planning after Start Day, while that '
      'session is open, meets the Shutdown-first page', (tester) async {
    await withHarness(tester,
        initialLocation: '/focus-session-planning',
        body: (router, turn, latestOpenSession) async {
      containerOf(tester)
          .read(focusSessionPlanningProvider.notifier)
          .goToStep(6);
      await settleWithRealAsync(tester);
      await startDayAndLand(tester, turn);

      router.go('/focus-session-planning');
      for (var i = 0; i < 20; i++) {
        await turn();
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(_interstitial, skipOffstage: false), findsOneWidget,
          reason: 'on screen: ${tester.widgetList<Text>(find.byType(Text, skipOffstage: false)).map((t) => t.data).toList()}, '
              'planning route mounted: ${find.byType(FocusSessionPlanningScreen).evaluate().isNotEmpty}, '
              'started session id: ${containerOf(tester).read(focusSessionPlanningProvider).startedSessionId}');
    });
  });

  testWidgets('Start Day while the sync host is still draining never shows '
      'the session-open page', (tester) async {
    final drainer = _HeldDrainer();
    await withHarness(tester,
        initialLocation: '/focus-session-planning',
        drainer: drainer,
        body: (router, turn, latestOpenSession) async {
      containerOf(tester)
          .read(focusSessionPlanningProvider.notifier)
          .goToStep(6);
      await settleWithRealAsync(tester);
      expect(find.text('Start Day'), findsOneWidget);

      // The sync host's drain is held open: the session row commits and the
      // open-session stream carries it, but Start Day has not returned yet.
      drainer.hold();
      await tester.tap(find.text('Start Day'));
      await tester.pump();

      var arrived = false;
      for (var i = 0; i < 300 && !arrived; i++) {
        await turn();
        arrived = latestOpenSession() != null;
      }
      expect(arrived, isTrue,
          reason: 'the open-session stream must carry the new session while '
              'the drain is held, or this case proves nothing');

      for (var i = 0; i < 20; i++) {
        await turn();
        expect(find.text(_interstitial), findsNothing,
            reason: 'frame after real-async turn $i, while the drain is held');
        expect(find.byKey(_focusKey), findsNothing,
            reason: 'the day must not start while the drain is held');
      }

      drainer.release();
      await landOnFocus(tester, turn);
    });
  });

  testWidgets('Start Day tapped twice, while the first start is still '
      'opening its session, never shows the session-open page',
      (tester) async {
    final drainer = _HeldDrainer();
    await withHarness(tester,
        initialLocation: '/focus-session-planning',
        drainer: drainer,
        body: (router, turn, latestOpenSession) async {
      containerOf(tester)
          .read(focusSessionPlanningProvider.notifier)
          .goToStep(6);
      await settleWithRealAsync(tester);
      expect(find.text('Start Day'), findsOneWidget);

      // The sync host's drain is held open: the session row commits and the
      // open-session stream carries it, but Start Day has not returned yet.
      drainer.hold();
      await tester.tap(find.text('Start Day'));
      await tester.pump();

      // The second tap, in the window between the first tap and the first
      // session's row committing. The gate sees no open session yet, so the
      // day is still on screen and the tap lands.
      //
      // A second start takes the first start's allowance away: it publishes
      // its own session id, and its own open then fails (a session is already
      // open) and clears the allowance. The gate would then hold an open
      // session and no matching allowance, and would show the session-open
      // page for the session the first tap opened (#1302).
      expect(find.text('Start Day'), findsOneWidget);
      await tester.tap(find.text('Start Day'));
      await tester.pump();

      var arrived = false;
      for (var i = 0; i < 300 && !arrived; i++) {
        await turn();
        arrived = latestOpenSession() != null;
      }
      expect(arrived, isTrue,
          reason: 'the open-session stream must carry the new session while '
              'the drain is held, or this case proves nothing');

      for (var i = 0; i < 20; i++) {
        await turn();
        expect(find.text(_interstitial), findsNothing,
            reason: 'frame after real-async turn $i, after the second tap');
        expect(find.byKey(_focusKey), findsNothing,
            reason: 'the day must not start while the drain is held');
      }

      drainer.release();
      await landOnFocus(tester, turn);
    });
  });
}
