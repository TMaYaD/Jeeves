/// Journey: the Statistics page and the Estimates card (issue #51).
///
/// The real drawer, the real Statistics page and the real ledger, over a real
/// in-memory database seeded through the real DAOs. The clock is fixed, so
/// the periods do not move under the test.
///
/// The seed happens in `setUp`, never inside a test: a database written while
/// the tree is mounted races the streams the surface reads (TESTING.md).
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Intent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/current_location_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/statistics/estimates_screen.dart';
import 'package:jeeves/screens/statistics/statistics_screen.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../helpers/fake_location_source.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The clock the journey runs on: noon on a fixed day, so the periods are the
/// same every time the test runs.
final _now = DateTime.utc(2026, 12, 12, 12);

/// The user is somewhere else: far outside every Place in this test.
const _elsewhere = (latitudeDegrees: 52.0, longitudeDegrees: 4.0);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;
  late FakeLocationSource location;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    location = FakeLocationSource()..freshPoint = _elsewhere;
  });

  tearDown(() async {
    router.dispose();
    await location.dispose();
    await db.close();
  });

  /// An Outcome that counts: Done, estimated and timed.
  Future<void> seedCounted(
    String id, {
    required Duration ago,
    required int estimateMinutes,
    required int loggedMinutes,
  }) async {
    final doneAt = _now.subtract(ago);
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

  /// The ledger the journey reads: three counted Outcomes in the last week,
  /// one more in the last month, and two that do not count.
  Future<void> seedLedger() async {
    await seedCounted(
      'a',
      ago: const Duration(days: 1),
      estimateMinutes: 30,
      loggedMinutes: 45,
    );
    await seedCounted(
      'b',
      ago: const Duration(days: 2),
      estimateMinutes: 30,
      loggedMinutes: 45,
    );
    await seedCounted(
      'c',
      ago: const Duration(days: 3),
      estimateMinutes: 40,
      loggedMinutes: 40,
    );
    await seedCounted(
      'd',
      ago: const Duration(days: 15),
      estimateMinutes: 30,
      loggedMinutes: 36,
    );

    // Trashed: done, estimated and timed, but in the bin.
    await seedCounted(
      'trashed',
      ago: const Duration(days: 2),
      estimateMinutes: 60,
      loggedMinutes: 60,
    );
    await db.todoDao.setIntent('trashed', Intent.trash, now: _now);

    // Done and estimated, but never timed.
    await db.todoDao.insertOutcome(
      id: 'untimed',
      title: 'Outcome untimed',
      userId: _userId,
      timeEstimate: 60,
      now: _now.subtract(const Duration(days: 2)),
    );
    await db.todoDao.markDone(
      'untimed',
      now: _now.subtract(const Duration(days: 2)),
    );
  }

  Future<void> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => _now),
        locationSourceProvider.overrideWithValue(location),
        currentLocationProvider.overrideWith(
          () => FixedLocationNotifier(const LocationKnown(_elsewhere)),
        ),
        // The Nudge banner pulses for as long as it is on screen, so a queue
        // with a rite in it never lets the tree settle. This journey is
        // about the ledger, so the queue stays empty.
        nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
      ],
    );
    router = GoRouter(
      initialLocation: '/focus',
      routes: [
        ShellRoute(
          builder: (_, _, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/focus',
              builder: (_, _) => const Scaffold(body: Text('Focus body')),
            ),
            GoRoute(
              path: StatisticsScreen.routePath,
              builder: (_, _) => const StatisticsScreen(),
            ),
          ],
        ),
        GoRoute(
          path: EstimatesScreen.routePath,
          builder: (_, _) => const EstimatesScreen(),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await settleWithRealAsync(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    container.dispose();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
  }

  /// Opens the drawer and taps Statistics.
  Future<void> openStatistics(WidgetTester tester) async {
    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Statistics'));
    await settleWithRealAsync(tester);
  }

  group('with counted Outcomes', () {
    setUp(seedLedger);

    testWidgets('the drawer opens Statistics, which shows the ledger', (
      tester,
    ) async {
      await openApp(tester);
      try {
        await openStatistics(tester);

        // The week: 100 minutes planned, 130 logged.
        await pumpUntilFound(tester, find.text('30% longer'));
        expect(
          find.text('30% longer'),
          findsNWidgets(2),
          reason: 'the headline and the seven-day line carry the same figure',
        );
        // The month holds the fourth Outcome as well.
        expect(find.text('28% longer'), findsOneWidget);
        expect(find.text('Last 7 days'), findsOneWidget);
        expect(find.text('Last 30 days'), findsOneWidget);
      } finally {
        await closeApp(tester);
      }
    });

    testWidgets('the Outcomes that do not count change nothing', (
      tester,
    ) async {
      await openApp(tester);
      try {
        await openStatistics(tester);

        await pumpUntilFound(tester, find.text('30% longer'));
        // A trashed Outcome and an untimed one are not in the figures: the
        // week still reads 100 planned against 130 logged.
        expect(find.text('30% longer'), findsNWidgets(2));
        expect(find.text('28% longer'), findsOneWidget);
      } finally {
        await closeApp(tester);
      }
    });

    testWidgets('the widget opens the Estimates page, which swaps periods', (
      tester,
    ) async {
      await openApp(tester);
      try {
        await openStatistics(tester);
        await pumpUntilFound(tester, find.text('30% longer'));

        await tester.tap(find.text('ESTIMATES'));
        await settleWithRealAsync(tester);

        // The page opens on the last seven days.
        expect(find.text('LAST 7 DAYS · 3 OUTCOMES'), findsOneWidget);
        expect(find.text('Outcome a'), findsOneWidget);
        expect(find.text('Outcome d'), findsNothing);

        // The last thirty days hold the fourth Outcome as well.
        await tester.tap(find.text('LAST 30 DAYS'));
        await tester.pumpAndSettle();
        expect(find.text('LAST 30 DAYS · 4 OUTCOMES'), findsOneWidget);
        expect(find.text('Outcome d'), findsOneWidget);

        // The way back returns to Statistics.
        await tester.tap(find.byKey(appTitleBarLeadingKey));
        await settleWithRealAsync(tester);
        expect(find.text('ESTIMATES'), findsOneWidget);
        expect(find.text('30% longer'), findsNWidgets(2));
      } finally {
        await closeApp(tester);
      }
    });
  });

  group('with an empty store', () {
    testWidgets('the widget and the page say so, and Now is one tap away', (
      tester,
    ) async {
      await openApp(tester);
      try {
        await openStatistics(tester);

        // The card's Jeeves pair: a line from the pool and the guidance.
        await pumpUntilFound(tester, find.textContaining('sir.'));
        expect(find.textContaining('sir.'), findsOneWidget);
        expect(
          find.text(
            'Time a Done Outcome in Focus, or log it at Evening Shutdown, '
            'and I shall start the ledger.',
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('ESTIMATES'));
        await settleWithRealAsync(tester);

        // The page's own pair.
        expect(find.text('Go to Now'), findsOneWidget);
        expect(
          find.text(
            'Give an Outcome an estimate, then time it in Focus or log it at '
            'Evening Shutdown, and mark it Done. I shall set what it took '
            'beside what you expected.',
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('Go to Now'));
        await settleWithRealAsync(tester);
        expect(find.text('Focus body'), findsOneWidget);
      } finally {
        await closeApp(tester);
      }
    });
  });
}
