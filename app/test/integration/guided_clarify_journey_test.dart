/// Journeys: clarifying a Capture one question at a time (#1186).
///
/// The real screens over an in-memory store, with the layout setting left at
/// its default. Live Drift streams run, so the tests pump bounded frames
/// instead of `pumpAndSettle` (docs/TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_layout.dart';
import 'package:jeeves/providers/clarify_layout_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/clarify_card.dart';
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

  Future<void> openApp(WidgetTester tester, String location) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appRouter.go(location);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: appRouter),
      ),
    );
    await _settle(tester);
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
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

  /// Answers S1–S5 for a Me → Yes Outcome, up to S9.
  Future<void> answerUpToEstimates(WidgetTester tester, String outcome) async {
    await tapKey(tester, 'guided_s1_something');
    await typeKey(tester, 'guided_outcome_field', outcome);
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_who_me');
    await tapKey(tester, 'guided_when_now');
  }

  testWidgets('Daily Planning: Me → Yes → Next', (tester) async {
    await seedCapture('c1', 'insurance thing');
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

    expect(find.byType(GuidedClarify), findsOneWidget);
    expect(find.byType(ClarifyCard), findsNothing);

    await answerUpToEstimates(tester, 'Car insurance renewed');
    await tapKey(tester, 'guided_continue'); // S9
    await tapKey(tester, 'guided_file_it');
    await dismissFiled(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'Car insurance renewed');
    expect(outcome.intent, 'next');
    expect(
      (await db.actionDao.getCurrentAction(outcome.id))!.actionText,
      'Car insurance renewed',
    );
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
    // The step moved on: the one Capture is done.
    expect(find.byKey(const Key('clarify_last_page_headline')), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('Inbox row: Someone else → Who → follow-up → Waiting For',
      (tester) async {
    await seedCapture('c1', 'quote from Sam');
    final sam = await db.tagDao.createPersonTag('Sam', _userId);
    await openApp(tester, '/inbox');
    await tester.tap(find.text('quote from Sam'));
    await _settle(tester);

    expect(find.byType(GuidedClarify), findsOneWidget);
    await tapKey(tester, 'guided_s1_something');
    await typeKey(tester, 'guided_outcome_field', 'Quote received');
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_who_someone_else');
    await tester.tap(find.text('Sam'));
    await tester.pump();
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_follow_up_Tomorrow');
    await tapKey(tester, 'guided_file_it');
    await dismissFiled(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'Quote received');
    final tags = await db.select(db.todoTags).get();
    expect(tags.map((t) => t.tagId), [sam]);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);

    await closeApp(tester);
  });

  testWidgets(
      'Inbox row: a Person deleted while Who? is open is dropped, and the '
      'Capture files to the Person still chosen', (tester) async {
    await seedCapture('c1', 'quote from Sam');
    final sam = await db.tagDao.createPersonTag('Sam', _userId);
    final bob = await db.tagDao.createPersonTag('Bob', _userId);
    await openApp(tester, '/inbox');
    await tester.tap(find.text('quote from Sam'));
    await _settle(tester);

    await tapKey(tester, 'guided_s1_something');
    await typeKey(tester, 'guided_outcome_field', 'Quote received');
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_who_someone_else');
    await tester.tap(find.text('Sam'));
    await tester.pump();

    // Sam's Person row goes while the question is open — deleted here, merged
    // or folded away by sync on a real device.
    await tester.runAsync(() => db.tagDao.deleteTag(sam));
    await _settle(tester);

    await tester.tap(find.text('Bob'));
    await tester.pump();
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_follow_up_Tomorrow');
    await tapKey(tester, 'guided_file_it');
    await dismissFiled(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'Quote received');
    final tags = await db.select(db.todoTags).get();
    expect(tags.map((t) => t.tagId), [bob]);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);

    await closeApp(tester);
  });

  testWidgets("Inbox flow: It's not worth keeping → Discard", (tester) async {
    await seedCapture('c1', 'old receipt');
    await openApp(tester, '/inbox/clarify');
    expect(find.byType(GuidedClarify), findsOneWidget);

    await tapKey(tester, 'guided_s1_discard');
    expect(find.text('Capture discarded'), findsOneWidget);
    await dismissFiled(tester);

    expect(await db.select(db.todos).get(), isEmpty);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);

    await closeApp(tester);
  });

  testWidgets('Back on S2 returns to S1 on the Inbox flow and the Inbox row',
      (tester) async {
    await seedCapture('c1', 'old receipt');
    for (final location in ['/inbox/clarify', '/inbox/c1/clarify']) {
      await openApp(tester, location);
      await tapKey(tester, 'guided_s1_something');
      expect(find.text("What's the expected outcome?"), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.text('Is there something to do about this?'), findsOneWidget,
          reason: 'Back from S2 on $location returns to S1');
    }
    await closeApp(tester);
  });

  testWidgets('the setting switches the layout without a restart',
      (tester) async {
    await seedCapture('c1', 'old receipt');
    await openApp(tester, '/inbox/c1/clarify');
    expect(find.byType(GuidedClarify), findsOneWidget);
    expect(find.byType(ClarifyCard), findsNothing);

    await tester.runAsync(
      () => container
          .read(clarifyLayoutProvider.notifier)
          .setLayout(ClarifyLayout.allOnOneScreen),
    );
    await _settle(tester);
    expect(find.byType(ClarifyCard), findsOneWidget);
    expect(find.byType(GuidedClarify), findsNothing);

    await tester.runAsync(
      () => container
          .read(clarifyLayoutProvider.notifier)
          .setLayout(ClarifyLayout.guided),
    );
    await _settle(tester);
    expect(find.byType(GuidedClarify), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('"All on one screen" shows the single-screen card on the Inbox '
      'flow too', (tester) async {
    await seedCapture('c1', 'old receipt');
    await tester.runAsync(
      () => container
          .read(clarifyLayoutProvider.notifier)
          .setLayout(ClarifyLayout.allOnOneScreen),
    );
    await openApp(tester, '/inbox/clarify');
    expect(find.byType(ClarifyCard), findsOneWidget);
    expect(find.byType(GuidedClarify), findsNothing);
    await closeApp(tester);
  });
}
