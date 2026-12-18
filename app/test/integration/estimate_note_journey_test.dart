// bundle: alone — a dismissal the phone refused is remembered for the life of the process.
/// Journey: the Estimate note on Build Today's Plan (issue #1361).
///
/// The real Daily Planning screen on its last step, over a real in-memory
/// database seeded through the real DAOs. The clock is fixed, so the week
/// the note reads does not move while the journey runs.
///
/// The seed happens in `setUp`, never inside a test: a database written
/// while the tree is mounted races the streams the surface reads
/// (docs/TESTING.md).
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/current_location_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/estimate_note_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/screens/planning/steps/estimate_note.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/capacity_bar.dart';

import '../helpers/fake_location_source.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _userId = 'local';

/// The user is somewhere else: far outside every Place in this test.
const _elsewhere = (latitudeDegrees: 52.0, longitudeDegrees: 4.0);

/// The clock the journey runs on: Monday 14 December 2026, 09:30 local.
final _firstDay = DateTime(2026, 12, 14, 9, 30);

/// Pumps bounded frames: the step reads live Drift streams, so it needs
/// turns of its own to settle.
Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late FakeLocationSource location;

  /// The clock the journey runs on. It moves only in the test that reads the
  /// note on the next local day.
  var now = _firstDay;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    location = FakeLocationSource()..freshPoint = _elsewhere;
    now = _firstDay;
  });

  tearDown(() async {
    await location.dispose();
    await db.close();
  });

  /// [count] counted Outcomes in the last week, each with the same estimate
  /// and the same logged time.
  ///
  /// A counted Outcome is Done, estimated and timed, which is what the
  /// ledger counts.
  Future<void> seedWeek({
    required int count,
    required int estimateMinutes,
    required int loggedMinutes,
  }) async {
    for (var i = 0; i < count; i++) {
      final id = 'counted-$i';
      final doneAt = now.subtract(Duration(days: 1 + i));
      await db.todoDao.insertOutcome(
        id: id,
        title: 'Outcome $id',
        userId: _userId,
        timeEstimate: estimateMinutes,
        now: doneAt,
      );
      await db.timeLogDao.openLog(taskId: id, userId: _userId, now: doneAt);
      await db.timeLogDao.closeLog(
        taskId: id,
        now: doneAt.add(Duration(minutes: loggedMinutes)),
      );
      await db.todoDao.markDone(id, now: doneAt);
    }
  }

  Future<void> openBuildPlan(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      activeSessionProvider.overrideWith((_) => Stream.value(null)),
      locationSourceProvider.overrideWithValue(location),
      // The phone knows the user is elsewhere. A Place never hides an
      // Outcome.
      currentLocationProvider.overrideWith(
        () => FixedLocationNotifier(const LocationKnown(_elsewhere)),
      ),
    ]);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const FocusSessionPlanningScreen()),
      GoRoute(path: '/focus', builder: (_, _) => const SizedBox()),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    container.read(focusSessionPlanningProvider.notifier).goToStep(5);
    await _settle(tester);
  }

  /// Takes the app down, so the next open reads the note afresh.
  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    // The midnight timer must be gone before the test body ends.
    await tester.runAsync(() async => container.dispose());
    await tester.pump();
  }

  /// The note's reading, straight from the provider the step watches.
  Future<EstimateNoteReading?> reading(WidgetTester tester) async {
    final value = await tester.runAsync(
      () => container.read(estimateNoteProvider.future),
    );
    return value;
  }

  group('a week that ran over its estimates', () {
    // 90 minutes planned, 117 logged: 30 % longer.
    setUp(() => seedWeek(count: 3, estimateMinutes: 30, loggedMinutes: 39));

    testWidgets('the note says so, under the capacity summary', (
      tester,
    ) async {
      await openBuildPlan(tester);
      try {
        await pumpUntilFound(tester, find.byType(EstimateNoteView));
        expect(find.byType(EstimateNoteView), findsOneWidget);

        // The note's own words: the figure, then what it may mean.
        expect(
          find.text('Work took 30% longer than planned over the last 7 days. '
              "A little padding on today's figures may serve."),
          findsOneWidget,
        );
        final line1 = tester
            .widgetList<Text>(find.descendant(
              of: find.byType(EstimateNoteView),
              matching: find.byType(Text),
            ))
            .first
            .data;
        expect(estimateNoteShortLinePool, contains(line1));

        // Under the capacity bar and under the capacity summary.
        final noteTop = tester.getTopLeft(find.byType(EstimateNoteView)).dy;
        expect(
          noteTop,
          greaterThan(tester.getBottomLeft(find.byType(CapacityBar)).dy),
        );
        final noteTextTop = tester
            .getTopLeft(find
                .descendant(
                  of: find.byType(EstimateNoteView),
                  matching: find.byType(Text),
                )
                .first)
            .dy;
        expect(
          noteTextTop,
          greaterThan(
            tester.getBottomLeft(find.textContaining('planned of')).dy,
          ),
        );
      } finally {
        await closeApp(tester);
      }
    });
  });

  group('a week that ran under its estimates', () {
    // 90 minutes planned, 63 logged: 30 % less time.
    setUp(() => seedWeek(count: 3, estimateMinutes: 30, loggedMinutes: 21));

    testWidgets('the note says so', (tester) async {
      await openBuildPlan(tester);
      try {
        await pumpUntilFound(tester, find.byType(EstimateNoteView));
        expect(find.byType(EstimateNoteView), findsOneWidget);

        expect(
          find.text('Work took 30% less time than planned over the last 7 '
              'days. Today may hold more than the bar suggests.'),
          findsOneWidget,
        );
        final line1 = tester
            .widgetList<Text>(find.descendant(
              of: find.byType(EstimateNoteView),
              matching: find.byType(Text),
            ))
            .first
            .data;
        expect(estimateNoteLongLinePool, contains(line1));
      } finally {
        await closeApp(tester);
      }
    });
  });

  group('a week inside the bounds', () {
    // 90 minutes planned, 99 logged: 10 % longer, which is not a note.
    setUp(() => seedWeek(count: 3, estimateMinutes: 30, loggedMinutes: 33));

    testWidgets('there is no note', (tester) async {
      await openBuildPlan(tester);
      try {
        expect(await reading(tester), isNull);
        expect(find.byType(EstimateNoteView), findsNothing);
      } finally {
        await closeApp(tester);
      }
    });
  });

  group('a week of two Outcomes', () {
    // 60 minutes planned, 120 logged: twice as long, but two Outcomes are
    // a story about two Outcomes.
    setUp(() => seedWeek(count: 2, estimateMinutes: 30, loggedMinutes: 60));

    testWidgets('there is no note', (tester) async {
      await openBuildPlan(tester);
      try {
        expect(await reading(tester), isNull);
        expect(find.byType(EstimateNoteView), findsNothing);
      } finally {
        await closeApp(tester);
      }
    });
  });

  group('the note dismissed for the day', () {
    setUp(() => seedWeek(count: 3, estimateMinutes: 30, loggedMinutes: 39));

    testWidgets('a swipe hides the note for the day, and the next day '
        'brings it back', (tester) async {
      await openBuildPlan(tester);
      try {
        await pumpUntilFound(tester, find.byType(EstimateNoteView));
        expect(find.byType(EstimateNoteView), findsOneWidget);

        await tester.drag(find.byType(EstimateNoteView), const Offset(-600, 0));
        await settleWithRealAsync(tester);
        expect(find.byType(EstimateNoteView), findsNothing);

        // The dismissal is this device's, and it names the day.
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(estimateNoteDismissedOnKey), '2026-12-14');

        // The step opens again on the same day: the note stays away.
        await closeApp(tester);
        await openBuildPlan(tester);
        expect(await reading(tester), isNull);
        expect(find.byType(EstimateNoteView), findsNothing);

        // The next local day: the note is back.
        now = DateTime(2026, 12, 15, 0, 1);
        await closeApp(tester);
        await openBuildPlan(tester);
        await pumpUntilFound(tester, find.byType(EstimateNoteView));
        expect(find.byType(EstimateNoteView), findsOneWidget);
      } finally {
        await closeApp(tester);
      }
    });
  });
}
