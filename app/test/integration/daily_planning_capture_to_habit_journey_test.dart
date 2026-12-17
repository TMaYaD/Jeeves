/// Journey: Make it a Habit from a Capture inside Daily Planning (#1065).
///
/// The real Daily Planning screen on its Clarify Inbox step, over a real
/// in-memory database. Live Drift streams run, so the test pumps bounded
/// frames instead of `pumpAndSettle` (docs/TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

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

  /// The container is disposed once, whether the test or the teardown does it.
  var containerDisposed = false;

  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    container.dispose();
  }

  Future<void> seedCapture(
    String id,
    String title, {
    String? notes,
    DateTime? createdAt,
  }) async {
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: Value(id),
        title: Value(title),
        notes: Value(notes),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(createdAt ?? now),
        updatedAt: Value(createdAt ?? now),
      ),
    );
  }

  /// The Capture the journey makes a Habit from, with an Area and a Label
  /// hint.
  Future<void> seedStretch() async {
    await seedCapture(
      'c1',
      'Stretch every morning',
      notes: 'Hips and back',
      createdAt: now.subtract(const Duration(minutes: 1)),
    );
    final area = await db.tagDao.findOrCreateTag('Health', 'area', _userId);
    final label = await db.tagDao.findOrCreateTag('home', 'context', _userId);
    await db.captureDao.assignTagHint('c1', area, _userId);
    await db.captureDao.assignTagHint('c1', label, _userId);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    containerDisposed = false;
    container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      activeSessionProvider.overrideWith((_) => Stream.value(null)),
    ]);
    // Registered right after the container exists, so it is disposed even if
    // the preference initialisation below throws.
    addTearDown(disposeContainer);
    await container.read(syncedPreferencesProvider.future);
  });

  tearDown(() async => db.close());

  /// Opens Daily Planning on the Clarify Inbox step with the snapshot loaded.
  Future<void> openClarifyInbox(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(
          path: '/', builder: (_, _) => const FocusSessionPlanningScreen()),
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
    // Step 0 is the intro; the Clarify Inbox is step 1.
    await tester.runAsync(() async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.advanceStep();
      await notifier.loadInboxSnapshot();
    });
    await _settle(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    disposeContainer();
    await tester.pump(const Duration(milliseconds: 10));
  }

  Future<void> tapMakeItAHabit(WidgetTester tester) async {
    for (var i = 0; i < 15 &&
        find.text('Make it a Habit').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Make it a Habit'), findsOneWidget);
    await tester.ensureVisible(find.text('Make it a Habit'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Make it a Habit'));
    await _settle(tester);
  }

  String sheetText(WidgetTester tester, String key) => tester
      .widget<TextField>(find.byKey(Key(key)))
      .controller!
      .text;

  /// The title the clarify card currently holds, read from its controller:
  /// the card's title is an editable field, not a `Text`.
  ///
  /// The card is a list, so the title field is only built while it is on
  /// screen. The card has been scrolled down to reach the Habit button, so
  /// the list is scrolled back up before the field is read.
  Future<String> cardTitle(WidgetTester tester) async {
    if (find.byKey(const Key('clarify_title')).evaluate().isEmpty) {
      await tester.dragUntilVisible(
        find.byKey(const Key('clarify_title')),
        find.byType(Scrollable).first,
        const Offset(0, 200),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    return tester
        .widget<TextField>(find.byKey(const Key('clarify_title')))
        .controller!
        .text;
  }

  /// The last page has finished loading and shows its headline.
  ///
  /// The absence of the card's controls also holds while the page is still on
  /// its loading spinner, so the completed state is asserted directly: the
  /// last page shows its headline only once the counts have arrived. The
  /// headline is found by its key, so this does not depend on its wording.
  void expectLastPageShown(WidgetTester tester) {
    expect(find.byIcon(Icons.inbox_outlined), findsOneWidget);
    expect(find.byKey(const Key('clarify_last_page_headline')), findsOneWidget,
        reason: 'the last page shows its headline');
  }

  testWidgets('1-1: confirming makes the Habit and shows the next Capture',
      (tester) async {
    // The snapshot lists the Inbox oldest first, so the Capture made into a
    // Habit must be the oldest one to be the first one on screen.
    await seedCapture('c2', 'Call Bob');
    await seedStretch();
    await openClarifyInbox(tester);
    try {
      await tapMakeItAHabit(tester);

      // The sheet opens over the wizard, prefilled with the Capture.
      expect(sheetText(tester, 'make_habit_title'), 'Stretch every morning');
      expect(sheetText(tester, 'make_habit_notes'), 'Hips and back');
      expect(find.byType(FocusSessionPlanningScreen), findsOneWidget,
          reason: 'the wizard stays where it is underneath the sheet');

      // Repeat → chosen weekdays, Monday.
      await tester.tap(find.byKey(const Key('make_habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_chosen_weekdays')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('weekday_1')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('make_habit_confirm')));
      await _settle(tester, 12);

      final result = await tester.runAsync(() async {
        final habits = await db.select(db.habits).get();
        return (
          habits: habits,
          tags: habits.isEmpty
              ? <Tag>[]
              : await db.habitDao.tagsFor(habits.single.id),
          commitments: await db.select(db.habitCommitments).get(),
          todos: await db.select(db.todos).get(),
          capture: await db.captureDao.getCapture('c1'),
        );
      });
      final r = result!;
      expect(r.habits, hasLength(1));
      expect(r.habits.single.title, 'Stretch every morning');
      expect(r.habits.single.notes, 'Hips and back');
      expect(r.tags.map((t) => t.name).toSet(), {'Health', 'home'});
      expect(r.commitments, hasLength(1));
      expect(
        r.commitments.single.repeatKind,
        HabitRepeatKind.chosenWeekdays.storedValue,
      );
      expect(r.todos, isEmpty, reason: 'no Outcome is created');
      expect(r.capture!.clarifiedAt, isNotNull);

      // The wizard moved on to the next Capture.
      expect(await cardTitle(tester), 'Call Bob');
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('a start date in Make it a Habit reaches the commitment', (
    tester,
  ) async {
    await seedStretch();
    await openClarifyInbox(tester);
    try {
      await tapMakeItAHabit(tester);

      await tester.tap(find.byKey(const Key('make_habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_times_per_week')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('repeat_count')), '3');
      await tester.pump();
      await tester.tap(find.byKey(const Key('repeat_starts_on')));
      await _settle(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(DatePickerDialog),
          matching: find.text('20'),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('OK'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('make_habit_confirm')));
      await _settle(tester, 12);

      final commitments = await tester.runAsync(
        () => db.select(db.habitCommitments).get(),
      );
      expect(commitments, hasLength(1));
      expect(
        commitments!.single.repeatKind,
        HabitRepeatKind.timesPerWeek.storedValue,
      );
      expect(commitments.single.startsOn, '2026-12-20');
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('n-m: confirming ends the walk on the last page',
      (tester) async {
    await seedStretch();
    await tester.runAsync(
      () => container
          .read(clarifyModeProvider.notifier)
          .setMode(ClarifyMode.nToM),
    );
    await openClarifyInbox(tester);
    try {
      await tapMakeItAHabit(tester);

      expect(sheetText(tester, 'make_habit_title'), 'Stretch every morning');

      await tester.tap(find.byKey(const Key('make_habit_confirm')));
      await _settle(tester, 12);

      final result = await tester.runAsync(() async => (
            habits: await db.select(db.habits).get(),
            capture: await db.captureDao.getCapture('c1'),
          ));
      expect(result!.habits, hasLength(1));
      expect(result.capture!.clarifiedAt, isNotNull);

      // One Capture in the snapshot, now clarified: the last page.
      expect(find.text('Make it a Habit'), findsNothing);
      expect(find.byKey(const Key('clarify_last_page_remaining')),
          findsNothing);
      expectLastPageShown(tester);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('Cancel and system back write nothing and keep the Capture',
      (tester) async {
    await seedCapture('c2', 'Call Bob');
    await seedStretch();
    await openClarifyInbox(tester);
    try {
      await tapMakeItAHabit(tester);
      await tester.tap(find.byKey(const Key('make_habit_cancel')));
      await _settle(tester);

      var result = await tester.runAsync(() async => (
            habits: await db.select(db.habits).get(),
            capture: await db.captureDao.getCapture('c1'),
          ));
      expect(result!.habits, isEmpty);
      expect(result.capture!.clarifiedAt, isNull);
      expect(await cardTitle(tester), 'Stretch every morning',
          reason: 'the Capture stays on the card');

      await tapMakeItAHabit(tester);
      await tester.binding.handlePopRoute();
      await _settle(tester);

      result = await tester.runAsync(() async => (
            habits: await db.select(db.habits).get(),
            capture: await db.captureDao.getCapture('c1'),
          ));
      expect(result!.habits, isEmpty);
      expect(result.capture!.clarifiedAt, isNull);
      expect(await cardTitle(tester), 'Stretch every morning');
    } finally {
      await closeApp(tester);
    }
  });
}
