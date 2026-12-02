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
    return value.hasValue ? {for (final t in value.value!) t.id} : <String>{};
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
    // is what the session advances to.
    final sessionId = await db.focusSessionDao
        .openSession(userId: _userId, taskIds: [_outcomeA, _outcomeB]);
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
}
