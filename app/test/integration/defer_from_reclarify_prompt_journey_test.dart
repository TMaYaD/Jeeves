/// The Defer journey (issue #1234), end to end over a real store.
///
/// Two ways out of the re-clarify prompt's **Defer**:
///
/// - **Someday/Maybe** — the old behaviour, exactly: the Outcome's Intent
///   becomes `maybe` and it goes to the Someday/Maybe list.
/// - **Set a Time context** — the Outcome's next Action carries a time, the
///   Outcome stays on Next, and it is hidden from the Next List and Up Next
///   until that time opens.
///
/// The journey runs on the real screens (the real router, the real Focus Mode,
/// the real re-clarify prompt) against a real in-memory database, so every
/// assertion is a statement about the rows the app reads.
///
/// The clock is fixed: Monday 23 November 2026, so the time the user picks —
/// Thursday — is a day away, and moving the clock to Thursday is what brings
/// the Outcome back.
@TestOn('!browser')
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show FlutterLocalNotificationsPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/focus_settings_provider.dart';
import 'package:jeeves/models/focus_settings.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/services/notification_service.dart';

import '../helpers/active_focus_harness.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _outcomeA = 'outcome-a';
const _outcomeB = 'outcome-b';
const _titleA = 'Write the report';
const _titleB = 'Ship the release';
const _queuedAction = 'Send the draft to Trixy';

/// Monday 23 November 2026.
final _monday = DateTime(2026, 11, 23, 9);

/// Thursday 26 November 2026.
final _thursday = DateTime(2026, 11, 26, 9);

/// Fixed settings: the real sprint timer reads them once there is an
/// engagement, and the live notifier would open a synced-preferences watch
/// whose close timer outlives the test.
class _FixedFocusSettings extends FocusSettingsNotifier {
  @override
  FocusSettings build() => const FocusSettings();
}

/// A sprint timer that does nothing: the screen's Sprint is not what this
/// journey is about, and the real one starts a notification and a TimeLog.
class _IdleSprintTimer extends SprintTimerNotifier {
  @override
  SprintTimerState build() => const SprintTimerState();

  @override
  Future<void> startSprint(Todo task) async {}

  @override
  Future<void> stopSprint() async {}
}

/// Drains real database work a frame at a time: the Focus screen's sprint ring
/// pulses forever, so `pumpAndSettle` never settles.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 1));
}

/// The ids a stream provider currently holds, read with a listener open so the
/// stream keeps running (docs/TESTING.md § Frontend).
///
/// [done] is the content the caller waits for — a **positive** condition, as
/// in "the list holds this Outcome". When it is given and never arrives, the
/// read fails: a list that never loaded has no ids, and an absence check on an
/// empty list passes without ever having looked at anything.
Future<Set<String>> _idsOf(
  ProviderContainer c,
  StreamProvider<List<Todo>> provider, {
  bool Function(Set<String> ids)? done,
}) async {
  final sub = c.listen(provider, (_, _) {});
  try {
    for (var i = 0; i < 200; i++) {
      final value = sub.read();
      if (value.hasValue) {
        final ids = {for (final t in value.value!) t.id};
        // A stream provider keeps its last value, so "has a value" is not
        // "has the value we are waiting for": wait for the content.
        if (done == null || done(ids)) return ids;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final value = sub.read();
    if (value.hasValue) {
      final ids = {for (final t in value.value!) t.id};
      if (done == null || done(ids)) return ids;
    }
    if (done != null) {
      fail('The list did not reach the awaited content before the timeout.');
    }
    return <String>{};
  } finally {
    sub.close();
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer c;
  var containerDisposed = false;

  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    c.dispose();
  }

  late DateTime clock;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // Focus Mode refreshes a persistent notification through a static
    // singleton; a no-op platform makes that a no-op (see the harness).
    FlutterLocalNotificationsPlatform.instance = FakeNotificationsPlatform();
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(focusNotificationsChannel, (_) async => null);
    db = GtdDatabase(NativeDatabase.memory());
    clock = _monday;

    final now = DateTime.now().toUtc();
    await db.todoDao.insertOutcome(
      id: _outcomeA,
      title: _titleA,
      userId: _userId,
      now: now,
    );
    await db.actionDao.setCurrentAction(_outcomeA, 'Draft the report', now: now);
    await db.todoDao.insertOutcome(
      id: _outcomeB,
      title: _titleB,
      userId: _userId,
      now: now,
    );
    await db.actionDao.setCurrentAction(_outcomeB, 'Cut the release', now: now);
    // The queue the Defer path offers, with one entry so its head is the
    // thing the user picks.
    await db.actionDao.addPlannedAction(_outcomeA, _queuedAction, now: now);

    // A Focus session with both Outcomes, the first one current: the second
    // is what the session advances to. It starts on the journey's Monday, so
    // the day Evening Shutdown closes is pinned too.
    final sessionId = await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [_outcomeA, _outcomeB],
      now: _monday,
    );
    await db.focusSessionDao
        .setCurrentTask(sessionId: sessionId, taskId: _outcomeA);

    c = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWith((ref) => () => clock),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        focusSettingsProvider.overrideWith(_FixedFocusSettings.new),
        sprintTimerProvider.overrideWith(_IdleSprintTimer.new),
      ],
    );
    containerDisposed = false;
    addTearDown(disposeContainer);
    await c.read(syncedPreferencesProvider.future);
  });

  tearDown(() async {
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(focusNotificationsChannel, null);
    await db.close();
  });

  Future<void> pumpApp(WidgetTester tester) async {
    appRouter.go('/focus/active');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(routerConfig: appRouter),
      ),
    );
    await _flush(tester);
  }

  Future<void> tearDownApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      disposeContainer();
      await pumpEventQueue();
    });
    // Disposing the container cancels the Drift streams it was watching, and
    // that leaves a pending timer: let it run before the test ends.
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Focus the first Outcome and press Done, which floats the re-clarify
  /// prompt.
  Future<void> startFocusAndTapDone(WidgetTester tester) async {
    await tester.runAsync(
      () => c.read(focusModeProvider.notifier).startFocus(_outcomeA),
    );
    await pumpApp(tester);
    expect(find.widgetWithText(FilledButton, 'Done'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await _flush(tester);
    expect(find.text('Defer'), findsOneWidget);
  }

  /// Gives the queued Action a named window open only on [weekday] — the
  /// shape "More to do…" promotes.
  Future<void> giveQueuedWindow(int weekday) async {
    final windowId = await db.timeWindowDao.createTimeWindow(
      name: 'Office hours',
      hours: {weekday: (startMinute: 16 * 60, endMinute: 20 * 60)},
      userId: _userId,
    );
    final planned = await db.actionDao.getPlannedActions(_outcomeA);
    await db.actionDao.setTimeWindow(planned.single.id, windowId);
  }

  /// Advances the clock across several frames.
  ///
  /// A SnackBar from the Focus screen, a sheet on its way out and the route
  /// transition all sit over the ritual's footer, and a tap under any of them
  /// lands on nothing. Six seconds clears the SnackBar's own timeout, the
  /// sheet's dismissal and the route's transition.
  Future<void> settleOverlays(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  /// Opens Evening Shutdown on the ordinary path.
  Future<void> openShutdown(WidgetTester tester) async {
    await settleOverlays(tester);
    appRouter.go('/shutdown');
    await _flush(tester);
    await settleOverlays(tester);
  }

  /// Taps inside the shutdown ritual, draining the real database work a frame
  /// at a time: `pumpAndSettle` never settles while a Focus screen's sprint
  /// ring is on screen.
  ///
  /// No scrolling: the wizard's Next button lives in the footer's fixed slot,
  /// not in a scrollable.
  Future<void> tapInShutdown(WidgetTester tester, Finder finder) async {
    await settleOverlays(tester);
    await tester.tap(finder);
    await _flush(tester);
  }

  /// Answers "No" on the "Did you work on anything else today?" question.
  /// Nothing else was worked on, so the ritual goes on to Close Day.
  Future<void> answerNoOnTheQuestion(WidgetTester tester) async {
    final no = find.byKey(const Key('anything_else_step_no'));
    expect(no, findsOneWidget,
        reason: 'the question stands between Resolve Unfinished and Close Day');
    await tapInShutdown(tester, no);
  }

  testWidgets(
    'Defer → Set a Time context: the next Action carries the time, the '
    'Outcome stays on Next but is hidden until the time opens, and the '
    'session advances to the other Outcome',
    (tester) async {
      try {
        await startFocusAndTapDone(tester);

        // Defer → Set a Time context.
        await tester.tap(find.text('Defer'));
        await _flush(tester);
        await tester.tap(find.byKey(const Key('defer_chooser_time_context')));
        await _flush(tester);

        // The next-action dialog offers the queue, its head first.
        expect(find.text(_queuedAction), findsOneWidget);
        await tester.tap(find.text(_queuedAction));
        await _flush(tester);

        // The time sheet: Thursday, by weekday chip — the date picker reads
        // the real clock, which is not this journey's clock.
        await tester.tap(find.byKey(const Key('time_context_day_4')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('time_context_save')));
        await _flush(tester);

        // The old Action is done; the picked one is current, carrying the time.
        final current = await db.actionDao.getCurrentAction(_outcomeA);
        expect(current?.actionText, _queuedAction);
        expect(current?.timeContext, '{"days":[4]}');
        final history = await db.actionDao.getTerminatedActions(_outcomeA);
        expect(
          history.map((e) => e.action.role),
          contains('done'),
          reason: 'the Action the user finished is done',
        );

        // The Outcome stays on Next.
        final row = await db.todoDao.getTodo(_outcomeA);
        expect(row?.intent, 'next');
        expect(row?.doneAt, isNull);

        // It is Settled for the session: the user has answered for it.
        expect(
          await db.focusSessionDao.getActiveSessionSettlements(),
          {_outcomeA: SessionSettlement.next},
        );

        // The session advances: the other Outcome is next up.
        expect(find.text('Done! Next up: $_titleB'), findsOneWidget);

        // Until Thursday it is off the Next List and off Up Next. The read
        // waits for the other Outcome to appear, so the list is loaded before
        // the absence is read.
        final nextIds = await tester.runAsync(
          () => _idsOf(c, nextProvider,
              done: (ids) => ids.contains(_outcomeB)),
        );
        expect(nextIds, isNot(contains(_outcomeA)));
        final upNextIds = await tester.runAsync(
          () => _idsOf(c, nextForFocusSessionPlanningProvider,
              done: (ids) => ids.contains(_outcomeB)),
        );
        expect(upNextIds, isNot(contains(_outcomeA)));

        // On Thursday its time opens and it is back.
        clock = _thursday;
        c.invalidate(timeContextBoundaryTickProvider);
        final backIds = await tester.runAsync(
          () => _idsOf(c, nextProvider, done: (ids) => ids.contains(_outcomeA)),
        );
        expect(backIds, contains(_outcomeA));
      } finally {
        await tearDownApp(tester);
      }
    },
  );

  testWidgets(
    'Defer → Someday/Maybe: the Outcome goes to Someday/Maybe and the session '
    'advances to the other Outcome',
    (tester) async {
      try {
        await startFocusAndTapDone(tester);

        await tester.tap(find.text('Defer'));
        await _flush(tester);
        await tester.tap(find.byKey(const Key('defer_chooser_someday')));
        await _flush(tester);

        final row = await db.todoDao.getTodo(_outcomeA);
        expect(row?.intent, 'maybe');
        expect(row?.doneAt, isNull);

        // It is on the Someday/Maybe list.
        final someday = await tester.runAsync(() => _idsOf(c, somedayMaybeProvider));
        expect(someday, contains(_outcomeA));

        // And it is Settled for the session.
        expect(
          await db.focusSessionDao.getActiveSessionSettlements(),
          {_outcomeA: SessionSettlement.someday},
        );

        // The session advances: the other Outcome is next up.
        expect(find.text('Done! Next up: $_titleB'), findsOneWidget);
      } finally {
        await tearDownApp(tester);
      }
    },
  );

  testWidgets(
    'Defer → Set a Time context: Evening Shutdown names the work that is left '
    'out until its time opens, and Close Day leaves it out of the next plan',
    (tester) async {
      try {
        await startFocusAndTapDone(tester);

        // Defer → Set a Time context → the queued Action → Thursday.
        await tester.tap(find.text('Defer'));
        await _flush(tester);
        await tester.tap(find.byKey(const Key('defer_chooser_time_context')));
        await _flush(tester);
        await tester.tap(find.text(_queuedAction));
        await _flush(tester);
        await tester.tap(find.byKey(const Key('time_context_day_4')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('time_context_save')));
        await _flush(tester);

        // Evening Shutdown, on the ordinary path: the next plan is for
        // Tuesday, and the work's time opens on Thursday.
        await openShutdown(tester);

        // The summary says which work is left out until its time opens, so the
        // Disposition that leaves it out is not a surprise.
        expect(
            find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsOneWidget);
        expect(find.textContaining('MORE WORK LATER'), findsNothing);
        expect(
          find.text('These stay on Next and are left out of your next plan.'),
          findsOneWidget,
        );

        // The other Outcome is still open, so the Resolve step asks about it.
        await tapInShutdown(tester, find.byKey(const Key('shutdown_next_step')));
        expect(find.text('Roll Over to Tomorrow'), findsOneWidget);
        await tapInShutdown(tester, find.text('Roll Over to Tomorrow'));

        // The "anything else" question stands between Resolve Unfinished and
        // Close Day: nothing else was worked on, so it is answered with "No".
        await answerNoOnTheQuestion(tester);

        // Close Day: the button fades in after the moon-rise animation.
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.text('Close Day'));
        await _flush(tester);

        // The session is closed, and the deferred work is not carried over:
        // it stays on Next, out of the next plan.
        expect(
            await tester.runAsync(() => db.focusSessionDao.getActiveSession()),
            isNull,
            reason: 'the ritual committed');
        final rolledOver = await tester.runAsync(
            () => db.focusSessionDao.getLastClosedSessionRolloverTaskIds());
        expect(rolledOver, isNot(contains(_outcomeA)),
            reason: 'its time does not open on the day the next plan is for');
        expect(rolledOver, contains(_outcomeB));
      } finally {
        await tearDownApp(tester);
      }
    },
  );

  testWidgets(
    'Defer → Set a Time context: a time that opens on the next plan\'s day '
    'carries the work over',
    (tester) async {
      try {
        await startFocusAndTapDone(tester);

        // Defer → Set a Time context → the queued Action → Tuesday.
        await tester.tap(find.text('Defer'));
        await _flush(tester);
        await tester.tap(find.byKey(const Key('defer_chooser_time_context')));
        await _flush(tester);
        await tester.tap(find.text(_queuedAction));
        await _flush(tester);
        await tester.tap(find.byKey(const Key('time_context_day_2')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('time_context_save')));
        await _flush(tester);

        // The next plan is for Tuesday, and the time opens on Tuesday.
        await openShutdown(tester);

        expect(find.textContaining('MORE WORK LATER'), findsOneWidget);
        expect(
            find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsNothing);

        await tapInShutdown(tester, find.byKey(const Key('shutdown_next_step')));
        await tapInShutdown(tester, find.text('Roll Over to Tomorrow'));
        // The "anything else" question stands between Resolve Unfinished and
        // Close Day: nothing else was worked on, so it is answered with "No".
        await answerNoOnTheQuestion(tester);
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.text('Close Day'));
        await _flush(tester);

        final rolledOver = await tester.runAsync(
            () => db.focusSessionDao.getLastClosedSessionRolloverTaskIds());
        expect(rolledOver, contains(_outcomeA),
            reason: 'the time opens on the day the next plan is for');
      } finally {
        await tearDownApp(tester);
      }
    },
  );

  testWidgets(
    'More to do… with a named window: the work carries over when the window '
    'opens on the next plan\'s day, and is left out when it does not',
    (tester) async {
      try {
        // The queued Action already carries a window that opens only on
        // Tuesday — the day after the plan this Evening Shutdown closes.
        await tester.runAsync(() => giveQueuedWindow(DateTime.tuesday));

        await startFocusAndTapDone(tester);

        await tester.tap(find.text('More to do…'));
        await _flush(tester);
        await tester.tap(find.text(_queuedAction));
        await _flush(tester);

        // The promoted Action is current, and it carries the window.
        final current = await db.actionDao.getCurrentAction(_outcomeA);
        expect(current?.actionText, _queuedAction);
        expect(current?.timeWindowId, isNotNull);

        await openShutdown(tester);

        // Tuesday opens, so the work carries over to the next session.
        expect(find.textContaining('MORE WORK LATER'), findsOneWidget);
        expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsNothing);

        await tapInShutdown(tester, find.byKey(const Key('shutdown_next_step')));
        await tapInShutdown(tester, find.text('Roll Over to Tomorrow'));
        // The "anything else" question stands between Resolve Unfinished and
        // Close Day: nothing else was worked on, so it is answered with "No".
        await answerNoOnTheQuestion(tester);
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.text('Close Day'));
        await _flush(tester);

        final rolledOver = await tester.runAsync(
            () => db.focusSessionDao.getLastClosedSessionRolloverTaskIds());
        expect(rolledOver, contains(_outcomeA),
            reason: 'the window opens on the day the next plan is for');
      } finally {
        await tearDownApp(tester);
      }
    },
  );

  testWidgets(
    'More to do… with a window that opens later: the work is left out of the '
    'next plan',
    (tester) async {
      try {
        // The window opens only on Wednesday, so it does not open on the
        // Tuesday the next plan is for.
        await tester.runAsync(() => giveQueuedWindow(DateTime.wednesday));

        await startFocusAndTapDone(tester);

        await tester.tap(find.text('More to do…'));
        await _flush(tester);
        await tester.tap(find.text(_queuedAction));
        await _flush(tester);

        await openShutdown(tester);

        expect(
            find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsOneWidget);
        expect(find.textContaining('MORE WORK LATER'), findsNothing);

        await tapInShutdown(tester, find.byKey(const Key('shutdown_next_step')));
        await tapInShutdown(tester, find.text('Roll Over to Tomorrow'));
        // The "anything else" question stands between Resolve Unfinished and
        // Close Day: nothing else was worked on, so it is answered with "No".
        await answerNoOnTheQuestion(tester);
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.text('Close Day'));
        await _flush(tester);

        final rolledOver = await tester.runAsync(
            () => db.focusSessionDao.getLastClosedSessionRolloverTaskIds());
        expect(rolledOver, isNot(contains(_outcomeA)),
            reason: 'the window does not open on the day the next plan is for');
      } finally {
        await tearDownApp(tester);
      }
    },
  );
}
