/// Journeys: doing a two-minute Capture on the spot, with the two-minute
/// timer (#1383).
///
/// The real screens over an in-memory store. Live Drift streams run, so the
/// tests pump bounded frames instead of `pumpAndSettle` (docs/TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify.dart';

import '../test_helpers.dart';

const _userId = 'local';

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  final now = DateTime(2026, 12, 7, 9);
  var containerDisposed = false;

  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    container.dispose();
  }

  Future<void> seedCapture(String id, String title) async {
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: Value(id),
        title: Value(title),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(now.subtract(const Duration(minutes: 5))),
        updatedAt: Value(now),
      ),
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    containerDisposed = false;
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      activeSessionProvider.overrideWith((_) => Stream.value(null)),
    ]);
    addTearDown(disposeContainer);
    await container.read(syncedPreferencesProvider.future);
  });

  tearDown(() async => db.close());

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    disposeContainer();
    await tester.pump(const Duration(milliseconds: 10));
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await _settle(tester, 3);
  }

  /// Taps the option with this label inside the picker of this type.
  Future<void> tapIn(WidgetTester tester, Type picker, String label) async {
    await tester.tap(
      find.descendant(of: find.byType(picker), matching: find.text(label)),
    );
    await _settle(tester, 3);
  }

  Future<void> typeKey(WidgetTester tester, String key, String text) async {
    await tester.enterText(find.byKey(Key(key)), text);
    await tester.pump();
  }

  /// Closes the filed message at once, as a tap would.
  Future<void> dismissFiled(WidgetTester tester) async {
    expect(find.byKey(const Key('guided_filed_screen')), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
  }

  /// Answers S1–S9 for a Me → Yes Outcome with a 2m estimate, and starts the
  /// two-minute timer.
  Future<void> answerToTimer(WidgetTester tester, String outcome) async {
    await tapKey(tester, 'guided_s1_something');
    await typeKey(tester, 'guided_outcome_field', outcome);
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_who_me');
    await tapKey(tester, 'guided_when_now');
    await tapIn(tester, ClarifyEstimatePicker, '2m');
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_two_minute_start');
  }

  /// Opens the Daily Planning ritual on its Clarify Inbox step.
  Future<void> openPlanning(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const FocusSessionPlanningScreen()),
      GoRoute(path: '/focus', builder: (_, _) => const SizedBox()),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _settle(tester);
    await tester.runAsync(() async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.advanceStep();
      await notifier.loadInboxSnapshot();
    });
    await _settle(tester);
  }

  /// Opens the Weekly Review on its Process Inbox step.
  Future<void> openWeeklyReview(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: PeriodicReviewScreen()),
      ),
    );
    await _settle(tester);
    await tester.runAsync(() async {
      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.goToStep(PeriodicReviewNotifier.kStepInbox);
      await notifier.loadInboxSnapshot();
    });
    await _settle(tester);
  }

  /// Opens the Inbox's own clarify flow.
  Future<void> openInboxFlow(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appRouter.go('/inbox/clarify');
    // `appRouter` is the app's one global router, so where this file leaves
    // it is where the next file in the same process starts — and a bundle
    // runs many files in one process (`test/bundle/test_file.dart` puts back
    // only what it knows about). A file that mounts the app afterwards would
    // open on this flow instead of the home route. So the home route is put
    // back when the test ends, whatever happens to the test.
    addTearDown(() => appRouter.go('/inbox'));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: appRouter),
      ),
    );
    await _settle(tester);
  }

  testWidgets('Daily Planning: the timer files the Capture as Already done',
      (tester) async {
    await seedCapture('c1', 'insurance thing');
    await openPlanning(tester);
    expect(find.byType(GuidedClarify), findsOneWidget);

    await answerToTimer(tester, 'Car insurance renewed');
    await tapKey(tester, 'guided_two_minute_done');
    await dismissFiled(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'Car insurance renewed');
    expect(outcome.doneAt, isNotNull);
    expect(outcome.timeEstimate, 2);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
    // The clock records nothing: no time was logged and no Sprint was made.
    expect(await db.select(db.timeLogs).get(), isEmpty);
    expect(await db.select(db.sprints).get(), isEmpty);
    // The step moved on: the one Capture is done.
    expect(find.byKey(const Key('clarify_last_page_headline')), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('Inbox flow: stopping the timer files the Capture to Next',
      (tester) async {
    await seedCapture('c1', 'insurance thing');
    await openInboxFlow(tester);
    expect(find.byType(GuidedClarify), findsOneWidget);

    await answerToTimer(tester, 'Car insurance renewed');
    await tapKey(tester, 'guided_two_minute_stop');
    await tapKey(tester, 'guided_file_it');
    await dismissFiled(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'Car insurance renewed');
    expect(outcome.intent, 'next');
    expect(outcome.doneAt, isNull);
    final action = (await db.actionDao.getCurrentAction(outcome.id))!;
    expect(action.timeEstimate, 2);
    expect(await db.select(db.timeLogs).get(), isEmpty);
    expect(await db.select(db.sprints).get(), isEmpty);

    await closeApp(tester);
  });

  testWidgets('Daily Planning: the footer steps aside for the timer',
      (tester) async {
    await seedCapture('c1', 'insurance thing');
    await openPlanning(tester);
    expect(find.byKey(const Key('planning_footer_slot')), findsOneWidget);

    await answerToTimer(tester, 'Car insurance renewed');
    expect(find.byKey(const Key('planning_footer_slot')), findsNothing);

    await tapKey(tester, 'guided_two_minute_stop');
    expect(find.byKey(const Key('planning_footer_slot')), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('Weekly Review: the footer steps aside for the timer',
      (tester) async {
    await seedCapture('c1', 'insurance thing');
    await openWeeklyReview(tester);
    expect(find.byType(GuidedClarify), findsOneWidget);
    expect(find.byKey(const Key('periodic_review_footer_slot')), findsOneWidget);

    await answerToTimer(tester, 'Car insurance renewed');
    expect(
      find.byKey(const Key('periodic_review_footer_slot')),
      findsNothing,
    );

    await tapKey(tester, 'guided_two_minute_stop');
    expect(find.byKey(const Key('periodic_review_footer_slot')), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('Inbox flow: the footer steps aside for the timer',
      (tester) async {
    await seedCapture('c1', 'insurance thing');
    await openInboxFlow(tester);
    expect(find.byKey(const Key('inbox_clarify_footer_slot')), findsOneWidget);

    await answerToTimer(tester, 'Car insurance renewed');
    expect(find.byKey(const Key('inbox_clarify_footer_slot')), findsNothing);

    await tapKey(tester, 'guided_two_minute_stop');
    expect(find.byKey(const Key('inbox_clarify_footer_slot')), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a low day and a high step get no offer on Daily Planning',
      (tester) async {
    await seedCapture('c1', 'insurance thing');
    await openPlanning(tester);
    // The day's energy has been checked and it is low.
    await tester.runAsync(() async {
      container
          .read(focusSessionPlanningProvider.notifier)
          .setEnergyLevel('low');
    });
    await _settle(tester);

    await tapKey(tester, 'guided_s1_something');
    await typeKey(tester, 'guided_outcome_field', 'Car insurance renewed');
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_who_me');
    await tapKey(tester, 'guided_when_now');
    await tapIn(tester, ClarifyEstimatePicker, '2m');
    await tapIn(tester, ClarifyEnergyPicker, 'High');
    await tapKey(tester, 'guided_continue');
    expect(find.byKey(const Key('guided_two_minute_start')), findsNothing);
    expect(find.text('Anything to add?'), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('the Inbox flow has no day energy, so the same answers get '
      'the offer', (tester) async {
    await seedCapture('c1', 'insurance thing');
    await openInboxFlow(tester);

    await tapKey(tester, 'guided_s1_something');
    await typeKey(tester, 'guided_outcome_field', 'Car insurance renewed');
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_who_me');
    await tapKey(tester, 'guided_when_now');
    await tapIn(tester, ClarifyEstimatePicker, '2m');
    await tapIn(tester, ClarifyEnergyPicker, 'High');
    await tapKey(tester, 'guided_continue');
    expect(find.byKey(const Key('guided_two_minute_start')), findsOneWidget);

    await closeApp(tester);
  });
}
