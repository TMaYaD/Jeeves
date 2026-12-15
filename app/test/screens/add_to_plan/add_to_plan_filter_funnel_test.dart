/// Widget tests for the pinned filter funnel on "Add to Today's Plan"
/// (GitHub issue #1366).
///
/// The screen carries the title bar's pinned filter slot and the filter
/// sidebar that slot opens. The screen is mounted through the real router
/// over a real in-memory store, so the test sees the wiring the screen does
/// and not a hand-built stand-in.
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
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/screens/add_to_plan/add_to_plan_screen.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../../test_helpers.dart';

const _userId = 'local';
final _sessionStart = DateTime.utc(2026, 11, 16, 8, 0);

/// The funnel's filled and outlined glyphs, as the bar renders them.
final _filterFilled = find.byIcon(Icons.filter_alt);
final _filterOutlined = find.byIcon(Icons.filter_alt_outlined);

/// Bounded frames: long enough for the drawer's animation to finish, and for
/// a live Drift stream's first emission to land.
///
/// The emission arrives on the real event loop, so the queue is drained inside
/// `runAsync`; the frames are bounded, so a pending animation cannot spin the
/// wait for ever.
Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Waits for [finder] to match, on the real event loop.
///
/// Bounded, so a row that never arrives fails the test rather than hanging it.
Future<void> _untilFound(
  WidgetTester tester,
  Finder finder, {
  int rounds = 20,
}) async {
  for (var i = 0; i < rounds && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _insertOutcome(GtdDatabase db, String id, {String? title}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title ?? 'Outcome $id'),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await seedCurrentAction(db,
      outcomeId: id, text: 'work on $id', userId: _userId);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  ProviderContainer? container;
  late GoRouter router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    await _insertOutcome(db, 'a');
    await db.focusSessionDao
        .openSession(userId: _userId, taskIds: ['a'], now: _sessionStart);
  });

  tearDown(() async {
    router.dispose();
    await db.close();
  });

  /// Mounts the app and walks to "Add to Today's Plan".
  Future<void> openAddScreen(WidgetTester tester) async {
    container = ProviderContainer(
      overrides: [
        nowTimelineExtrasProvider.overrideWithValue(const NowTimelineExtras()),
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => _sessionStart),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
      ],
    );
    router = GoRouter(
      initialLocation: '/focus',
      routes: [
        GoRoute(path: '/focus', builder: (_, _) => const FocusScreen()),
        GoRoute(
            path: '/add-to-plan', builder: (_, _) => const AddToPlanScreen()),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _untilFound(tester, find.byType(FocusScreen));
    await _settle(tester);

    final context = tester.element(find.byType(FocusScreen));
    GoRouter.of(context).push('/add-to-plan');
    await _untilFound(tester, find.byType(AddToPlanScreen));
    await _settle(tester);
  }

  /// Unmounts the widget tree and disposes the container, in that order: the
  /// container holds the drift watchers, and the tear-down's database close
  /// waits for queries nobody will read.
  ///
  /// It runs in the test body's `finally` rather than in a tear-down, because
  /// a failed assertion must not skip it: the tear-down closes the database
  /// while the container still owns its drift subscriptions.
  Future<void> releaseApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      container?.dispose();
      await pumpEventQueue();
    });
  }

  testWidgets('the title bar carries the pinned filter, outlined while no '
      'filter is set', (tester) async {
    try {
      await openAddScreen(tester);

      expect(find.byKey(appTitleBarFilterKey), findsOneWidget);
      expect(find.byTooltip('Filter'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);
    } finally {
      await releaseApp(tester);
    }
  });

  testWidgets('the funnel opens the filter sidebar', (tester) async {
    try {
      await openAddScreen(tester);

      expect(find.byKey(const Key('filter_sidebar')), findsNothing);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await _settle(tester);

      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
    } finally {
      await releaseApp(tester);
    }
  });

  testWidgets('the funnel is filled while a filter is set, and outlined '
      'again once it is cleared', (tester) async {
    try {
      await openAddScreen(tester);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await _settle(tester);

      expect(container!.read(energyFilterProvider), contains('low'));
      expect(find.byTooltip('Filter (active)'), findsOneWidget);
      expect(_filterFilled, findsOneWidget);
      expect(_filterOutlined, findsNothing);

      await tester.tap(find.byKey(const Key('filter_sidebar_clear_all')));
      await _settle(tester);

      expect(container!.read(energyFilterProvider), isEmpty);
      expect(find.byTooltip('Filter'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);
    } finally {
      await releaseApp(tester);
    }
  });

  testWidgets('system back closes the open sidebar and keeps the screen',
      (tester) async {
    try {
      await openAddScreen(tester);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await _settle(tester);
      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);

      await tester.binding.handlePopRoute();
      await _settle(tester);

      expect(find.byKey(const Key('filter_sidebar')), findsNothing,
          reason: 'system back closes the open sidebar');
      expect(find.byType(AddToPlanScreen), findsOneWidget,
          reason: 'and the screen stays where it was');
    } finally {
      await releaseApp(tester);
    }
  });

  testWidgets('the leading back leaves the screen for Now', (tester) async {
    try {
      await openAddScreen(tester);

      // The way out is the shared back glyph, and it says what it does.
      expect(find.byTooltip('Cancel'), findsOneWidget);

      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);

      expect(find.byType(AddToPlanScreen), findsNothing);
      expect(find.byType(FocusScreen), findsOneWidget);
    } finally {
      await releaseApp(tester);
    }
  });
}
