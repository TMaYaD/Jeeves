/// The ad-hoc Focus Mode journey (issue #1207): an Outcome's detail → Focus →
/// Done → a verdict, with **no FocusSession open**.
///
/// The journey runs on the real screens against a real in-memory database, so
/// every assertion is a statement about the rows the app reads: the Action,
/// the Outcome's completion, the TimeLog the engagement opened.
///
/// The bug this pins: with no FocusSession open, the Done flow read the
/// session's providers through `read(provider.future)`. Nobody watches those
/// providers without a session, so the read never resolved, the flow stopped
/// before `endFocus()`, and the Focus stayed live with no way to reach it —
/// every later Focus start was refused with "Another task is already in
/// focus".
///
/// The four session providers are overridden with `Stream.value` on purpose:
/// an un-listened single-subscription stream pauses exactly like the live
/// Drift watch does, so the test reproduces the hang rather than papering
/// over it.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show FlutterLocalNotificationsPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_settings.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/focus_settings_provider.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/active_focus_screen.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/widgets/next_action_dialog.dart';
import 'package:jeeves/widgets/person_tag_picker.dart';

import '../helpers/active_focus_harness.dart';
import '../helpers/app_title_bar_test_helpers.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _outcomeA = 'outcome-a';
const _outcomeB = 'outcome-b';

/// The one person the picker offers. Stubbed into the provider below, so the
/// picker never reaches a live Drift watch.
final _alice = Tag(id: 'alice', name: 'Alice', type: 'person', userId: _userId);

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// Fixed settings: the real sprint timer reads them once there is an
/// engagement, and the live notifier would open a synced-preferences watch
/// whose close timer outlives the test.
class _FixedFocusSettings extends FocusSettingsNotifier {
  @override
  FocusSettings build() => const FocusSettings();
}

/// A sprint timer that records what the screen asked of it.
///
/// The idle stub the shared harness uses says nothing about whether the
/// Sprint was stopped — it reads idle either way — so this one counts.
class _RecordingSprintTimer extends SprintTimerNotifier {
  int stopCount = 0;

  @override
  SprintTimerState build() => const SprintTimerState();

  @override
  Future<void> startSprint(Todo task) async {}

  @override
  Future<void> stopSprint() async {
    stopCount++;
  }
}

/// A sprint timer that can hold a Stop open.
///
/// The Done flow and the Stop flow both stop the Sprint. Holding every stop
/// after the first one lets a test overlap the two exits on purpose: the
/// Stop is under way while the Done is still running.
class _GatedSprintTimer extends _RecordingSprintTimer {
  /// When set, a stop after the first one waits for it.
  Completer<void>? gate;

  @override
  Future<void> stopSprint() async {
    await super.stopSprint();
    final gate = this.gate;
    if (gate != null && stopCount > 1) await gate.future;
  }
}

/// Lets the screens' real database reads and writes finish, then settles the
/// sheets' animations.
///
/// `pumpAndSettle` is not an option once Focus Mode is up: the sprint ring
/// runs a perpetual pulse animation, so it never settles.
Future<void> _settle(WidgetTester tester, [int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// An Outcome with a current Action — the state a Focus can start from.
Future<void> _seedOutcome(
  GtdDatabase db, {
  required String id,
  required String title,
}) async {
  final now = DateTime.now().toUtc();
  await db.todoDao.insertOutcome(
    id: id,
    title: title,
    userId: _userId,
    now: now,
  );
  await db.actionDao.setCurrentAction(
    id,
    'Do the thing',
    now: now,
  );
}

/// The app under test: the real Outcome detail, the real active-focus screen
/// and the focus list the screen falls back to.
///
/// The tree is taken down and the router disposed afterwards, so the live
/// Drift watches' close timers do not outlive the test.
Future<void> _withApp(
  WidgetTester tester,
  GtdDatabase db, {
  required String initialLocation,
  required Future<void> Function(ProviderContainer container, GoRouter router)
      body,
  // The app's clock. Passed by the tests that assert on a day counted from
  // today, so the app and the expectation share one reading.
  DateTime Function()? clock,
}) async {
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: '/task/:id',
        builder: (context, state) =>
            TaskDetailScreen(todoId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/focus/active',
        builder: (_, _) => const ActiveFocusScreen(),
      ),
      GoRoute(
        path: '/focus',
        builder: (_, _) => const Scaffold(body: Text('focus-home')),
      ),
    ],
  );

  ProviderContainer? container;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        if (clock != null) clockProvider.overrideWithValue(clock),
        focusSettingsProvider.overrideWith(_FixedFocusSettings.new),
        sprintTimerProvider.overrideWith(_GatedSprintTimer.new),
        // The session's plan and state. Stubbed as single-subscription
        // streams on purpose: un-listened, they pause exactly like the live
        // Drift watches do, which is the trap the Done flow fell into.
        activeSessionTasksProvider
            .overrideWith((_) => Stream.value(const <Todo>[])),
        activeSessionSettlementsProvider.overrideWith(
          (_) => Stream.value(const <String, SessionSettlement>{}),
        ),
        activeSessionBatchStateProvider.overrideWith(
          (_) => Stream.value(
            const <String, ({String? batchId, bool declined})>{},
          ),
        ),
        activeSessionPinnedStartsProvider
            .overrideWith((_) => Stream.value(const <String, DateTime>{})),
        // The person picker reads the people; stubbed so a live Drift watch
        // never reaches the widget test.
        personTagsProvider.overrideWith((_) => Stream.value([_alice])),
      ],
      child: Builder(
        builder: (context) {
          container = ProviderScope.containerOf(context, listen: false);
          return MaterialApp.router(routerConfig: router);
        },
      ),
    ),
  );
  try {
    await _settle(tester);
    await body(container!, router);
  } finally {
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
    router.dispose();
  }
}

/// Starts Focus Mode from the Outcome's detail screen.
Future<void> _startFocus(WidgetTester tester) async {
  final startFocus =
      await findBarAction(tester, const Key('task_detail_start_focus'));
  await tester.tap(startFocus);
  await _settle(tester);
}

/// Taps Done on the active-focus screen and waits for the re-clarify prompt.
Future<void> _tapDone(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Done'));
  await _settle(tester);
}

/// The engagement's open TimeLog rows.
Future<List<TimeLog>> _openTimeLogs(GtdDatabase db) async {
  final logs = await db.select(db.timeLogs).get();
  return logs.where((l) => l.endedAt == null).toList();
}

void main() {
  setUpAll(configureSqliteForTests);

  group('Ad-hoc Focus Mode — Done ends the engagement (#1207)', () {
    late GtdDatabase db;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      // The focus screen refreshes a persistent notification through a static
      // singleton, so a no-op platform is registered — see the shared harness.
      FlutterLocalNotificationsPlatform.instance = FakeNotificationsPlatform();
      TestWidgetsFlutterBinding.ensureInitialized()
          .defaultBinaryMessenger
          .setMockMethodCallHandler(
              focusNotificationsChannel, (_) async => null);
      db = _openInMemory();
    });

    tearDown(() async {
      TestWidgetsFlutterBinding.ensureInitialized()
          .defaultBinaryMessenger
          .setMockMethodCallHandler(focusNotificationsChannel, null);
      await db.close();
    });

    testWidgets(
        'Outcome achieved ends the engagement, and the next Outcome can be '
        'engaged straight after', (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');
      await _seedOutcome(db, id: _outcomeB, title: 'Ship the release');

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          // The detail screen is up, with the Outcome live and engageable.
          expect(find.text('Write the report'), findsWidgets);

          await _startFocus(tester);
          expect(find.widgetWithText(FilledButton, 'Done'), findsOneWidget);

          await _tapDone(tester);
          expect(find.text('Outcome achieved'), findsOneWidget);

          await tester.tap(find.text('Outcome achieved'));
          await _settle(tester);

          // The Outcome is achieved.
          final achieved = await db.todoDao.getTodo(_outcomeA);
          expect(achieved?.doneAt, isNotNull);

          // The engagement is over: no Focus, no Sprint, no open TimeLog.
          expect(container.read(focusModeProvider).activeTodoId, isNull);
          expect(container.read(sprintTimerProvider).isActive, isFalse);
          expect(
            (container.read(sprintTimerProvider.notifier)
                    as _RecordingSprintTimer)
                .stopCount,
            1,
            reason: 'Done stops the Sprint it started',
          );
          expect(await _openTimeLogs(db), isEmpty,
              reason: 'the ad-hoc TimeLog is closed with the engagement');

          // And the user is back where they started: the Outcome's detail.
          expect(find.text('focus-home'), findsNothing);
          expect(find.byIcon(Icons.stop_rounded), findsNothing,
              reason: 'Focus Mode is left, not left on screen');
          expect(find.text('Write the report'), findsWidgets);
          expect(find.byKey(const Key('task_detail_start_focus')), findsNothing,
              reason: 'the Outcome is done, so it cannot be engaged again');

          // And the next Outcome can be engaged: no "already in focus"
          // conflict.
          router.push('/task/$_outcomeB');
          await _settle(tester);
          await _startFocus(tester);
          expect(
            find.text(
                'Another task is already in focus — finish or stop it first.'),
            findsNothing,
          );
          expect(container.read(focusModeProvider).activeTodoId, _outcomeB);
        },
      );
    });

    testWidgets('More to do… ends the engagement', (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          await _startFocus(tester);
          await _tapDone(tester);

          await tester.tap(find.text('More to do…'));
          await _settle(tester);
          await tester.enterText(
            find.descendant(
              of: find.byType(NextActionDialog),
              matching: find.byType(TextField),
            ),
            'Write the summary',
          );
          await tester.tap(find.text('Save'));
          await _settle(tester);

          // The Outcome is not achieved — the user said there is more to do.
          expect((await db.todoDao.getTodo(_outcomeA))?.doneAt, isNull);
          // The engagement is still over.
          expect(container.read(focusModeProvider).activeTodoId, isNull);
          expect(await _openTimeLogs(db), isEmpty);
        },
      );
    });

    testWidgets('Waiting on someone… ends the engagement', (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('alice'),
        name: const Value('Alice'),
        type: const Value('person'),
        userId: const Value(_userId),
      ));

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          await _startFocus(tester);
          await _tapDone(tester);

          await tester.tap(find.text('Waiting on someone…'));
          await _settle(tester);
          await tester.tap(find.text('Alice'));
          await _settle(tester);
          await tester.tap(find.descendant(
            of: find.byType(PersonTagPickerSheet),
            matching: find.widgetWithText(FilledButton, 'Done'),
          ));
          await _settle(tester);

          expect(container.read(focusModeProvider).activeTodoId, isNull);
          expect(await _openTimeLogs(db), isEmpty);
        },
      );
    });

    testWidgets(
        'Done on a due Follow-up, then "Waiting on someone…" with no new '
        'date, leaves the wait on Waiting For only', (tester) async {
      final now = DateTime(2026, 11, 23, 12);
      final day = DateTime(now.year, now.month, now.day);
      await _seedOutcome(db, id: _outcomeA, title: 'Contract from Alice');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('alice'),
        name: const Value('Alice'),
        type: const Value('person'),
        userId: const Value(_userId),
      ));
      await db.todoDao.setPersonTagsForTodo(_outcomeA, {'alice'}, _userId);

      // The wait's Follow-up is due today, so it is on Next as well as on
      // Waiting For before the user touches it.
      final current = await db.actionDao.getCurrentAction(_outcomeA);
      await db.actionDao.setTimeContext(
        current!.id,
        TimeContext.create(fromDate: day)!,
      );
      await tester.runAsync(() async {
        expect(
          (await db.todoDao.watchNext(followUpDay: day).first)
              .map((t) => t.id),
          contains(_outcomeA),
        );
        expect(
          (await db.todoDao.watchPersonTagged().first).map((t) => t.id),
          contains(_outcomeA),
        );
      });

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        clock: () => now,
        body: (container, router) async {
          await _startFocus(tester);
          await _tapDone(tester);

          await tester.tap(find.text('Waiting on someone…'));
          await _settle(tester);
          // Alice is already the one the Outcome waits on, so the picker
          // opens with her picked.
          await tester.tap(find.descendant(
            of: find.byType(PersonTagPickerSheet),
            matching: find.widgetWithText(FilledButton, 'Done'),
          ));
          await _settle(tester);

          expect(container.read(focusModeProvider).activeTodoId, isNull);
          expect(await _openTimeLogs(db), isEmpty);

          // The Follow-up went with the Action the user completed, and no
          // new date was set: the wait is on Waiting For only again.
          await tester.runAsync(() async {
            expect(
              (await db.todoDao.watchNext(followUpDay: day).first)
                  .map((t) => t.id),
              isNot(contains(_outcomeA)),
            );
            expect(
              (await db.todoDao.watchPersonTagged().first).map((t) => t.id),
              contains(_outcomeA),
            );
          });
        },
      );
    });

    testWidgets('Defer \u2192 Someday/Maybe ends the engagement', (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          await _startFocus(tester);
          await _tapDone(tester);

          await tester.tap(find.text('Defer'));
          await _settle(tester);
          await tester.tap(find.byKey(const Key('defer_chooser_someday')));
          await _settle(tester);

          expect(container.read(focusModeProvider).activeTodoId, isNull);
          expect(await _openTimeLogs(db), isEmpty);
        },
      );
    });

    testWidgets('dismissing the prompt ends the engagement', (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          await _startFocus(tester);
          await _tapDone(tester);

          // The barrier dismisses the prompt: no verdict, no write.
          await tester.tapAt(const Offset(10, 10));
          await _settle(tester);

          expect(container.read(focusModeProvider).activeTodoId, isNull);
          expect(await _openTimeLogs(db), isEmpty);
        },
      );
    });
  });

  group('Ad-hoc Focus Mode — leaving Focus Mode (#1207)', () {
    late GtdDatabase db;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      FlutterLocalNotificationsPlatform.instance = FakeNotificationsPlatform();
      TestWidgetsFlutterBinding.ensureInitialized()
          .defaultBinaryMessenger
          .setMockMethodCallHandler(
              focusNotificationsChannel, (_) async => null);
      db = _openInMemory();
    });

    tearDown(() async {
      TestWidgetsFlutterBinding.ensureInitialized()
          .defaultBinaryMessenger
          .setMockMethodCallHandler(focusNotificationsChannel, null);
      await db.close();
    });

    testWidgets('Stop returns to the Outcome detail and ends the engagement',
        (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          await _startFocus(tester);
          await tester.tap(find.byIcon(Icons.stop_rounded));
          await _settle(tester);

          expect(find.text('focus-home'), findsNothing);
          expect(find.text('Write the report'), findsWidgets);
          expect(container.read(focusModeProvider).activeTodoId, isNull);
          expect(await _openTimeLogs(db), isEmpty);
        },
      );
    });

    testWidgets('a double Stop tap leaves the Outcome detail alone',
        (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          await _startFocus(tester);

          // Two taps with no frame in between: the second reaches the screen
          // while the first Stop is still stopping the Sprint.
          final stop = find.byIcon(Icons.stop_rounded);
          await tester.tap(stop);
          await tester.tap(stop);
          await _settle(tester);

          // The screen that opened Focus Mode is still there: the exit ran
          // once, so the second tap did not pop the Outcome's detail as well.
          expect(find.text('Write the report'), findsWidgets);
          expect(find.text('focus-home'), findsNothing);
        },
      );
    });

    testWidgets(
        'a Stop tapped while Done is running does not dismiss the prompt',
        (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          final timer =
              container.read(sprintTimerProvider.notifier) as _GatedSprintTimer;

          await _startFocus(tester);

          // Done starts. The Stop that follows is held at the Sprint, so the
          // two exits overlap: the Stop is under way while the Done is still
          // running.
          await tester.tap(find.widgetWithText(FilledButton, 'Done'));
          timer.gate = Completer();
          await tester.tap(find.byIcon(Icons.stop_rounded));
          await _settle(tester);

          // The re-clarify prompt is up: the Stop did not take the exit over.
          expect(find.text('Outcome achieved'), findsOneWidget);

          // Let the Stop finish.
          timer.gate!.complete();
          await _settle(tester);

          // The prompt is still up, and the Focus screen is still under it.
          // A Stop that ran while the prompt was open used to pop the
          // prompt — the top route, not the Focus route — and leave the
          // Focus screen on its loading view with the engagement already
          // gone.
          expect(find.text('Outcome achieved'), findsOneWidget);
          expect(find.byIcon(Icons.stop_rounded), findsOneWidget,
              reason: 'the Focus screen is still there, under the prompt');

          // The engagement ends with the Done.
          await tester.tap(find.text('Outcome achieved'));
          await _settle(tester);

          expect(container.read(focusModeProvider).activeTodoId, isNull);
          expect(await _openTimeLogs(db), isEmpty);
          expect(find.byIcon(Icons.stop_rounded), findsNothing);
          expect(find.text('focus-home'), findsNothing);
          expect(find.text('Write the report'), findsWidgets);
        },
      );
    });

    testWidgets("the bar's back arrow returns to the Outcome detail",
        (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');

      await _withApp(
        tester,
        db,
        initialLocation: '/task/$_outcomeA',
        body: (container, router) async {
          await _startFocus(tester);
          await tester.tap(find.byKey(appTitleBarLeadingKey));
          await _settle(tester);

          expect(find.text('focus-home'), findsNothing);
          expect(find.text('Write the report'), findsWidgets);
        },
      );
    });

    // The regression check for the other end of the journey: Focus Mode
    // opened from the focus list (standing in for Now's Start button) comes
    // back to the focus list.
    testWidgets('Focus Mode opened from the focus list returns to the list',
        (tester) async {
      await _seedOutcome(db, id: _outcomeA, title: 'Write the report');

      await _withApp(
        tester,
        db,
        initialLocation: '/focus',
        body: (container, router) async {
          // Now's Start button: the engagement opens, then Focus Mode is
          // pushed on top of the list.
          await tester.runAsync(
            () =>
                container.read(focusModeProvider.notifier).startFocus(_outcomeA),
          );
          router.push('/focus/active');
          await _settle(tester);
          expect(find.widgetWithText(FilledButton, 'Done'), findsOneWidget);

          await tester.tap(find.byIcon(Icons.stop_rounded));
          await _settle(tester);

          expect(find.text('focus-home'), findsOneWidget);
        },
      );
    });
  });
}
