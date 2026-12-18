/// Journey: a completed sitting teaches the ceremony what an item costs.
///
/// Four sittings synced from another device are not enough to change the
/// estimate — the defaults still apply. A fifth sitting, completed here,
/// teaches the app the user's own pace: the next intro estimates each
/// Outcome at what it really took.
library;

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/ceremony_sitting_pace.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _outcomeCount = 20;

void main() {
  setUpAll(configureSqliteForTests);
  late Directory storeDirectory;
  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;
  late DateTime now;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storeDirectory = await Directory.systemTemp.createTemp('ceremony-pace-');
    addTearDown(() => storeDirectory.delete(recursive: true));
    db = GtdDatabase(NativeDatabase(File('${storeDirectory.path}/review.sqlite')));
    addTearDown(db.close);
    now = DateTime.utc(2026, 1, 1, 9);
    container = ProviderContainer(
      overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubPeriodicReviewNotificationService()),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);
    await container.read(syncedPreferencesProvider.future);
    final base = DateTime.utc(2026, 1, 1);

    for (var index = 0; index < _outcomeCount; index++) {
      final createdAt = base.add(Duration(days: index));
      await db.into(db.todos).insert(TodosCompanion(
        id: Value('outcome-$index'),
        title: Value('Outcome $index'),
        userId: const Value('local'),
        intent: Value('next'),
        createdAt: Value(createdAt),
        updatedAt: Value(createdAt),
      ));
    }

    // Four sittings from another device, each handling five Outcomes in
    // five seconds. Not enough to change the estimate: the defaults hold
    // until the fifth qualifying sitting.
    final prefs = container.read(syncedPreferencesProvider.notifier);
    for (var index = 0; index < 4; index++) {
      await prefs.set(
        ceremonySittingPaceKey('synced-$index'),
        {
          'ceremony': 'weekly_review',
          'completed_at':
              base.add(Duration(days: 100 + index)).toIso8601String(),
          'capture_count': 0,
          'capture_foreground_ms': 0,
          'outcome_count': 5,
          'outcome_foreground_ms': 5 * 5000,
        },
      );
    }

    await container.read(periodicReviewProvider.notifier).loadAllSnapshots();

    router = GoRouter(initialLocation: '/review', routes: [
      GoRoute(path: '/review', builder: (_, _) => const PeriodicReviewScreen()),
      GoRoute(path: '/inbox', builder: (_, _) => const Scaffold(body: Text('Home'))),
    ]);
    addTearDown(router.dispose);
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);
  }

  /// The sitting's recorded pace, or null when nothing was recorded.
  CeremonySittingPace? recordedPace() {
    final prefs = container.read(syncedPreferencesProvider).asData!.value;
    for (final entry in prefs.entries) {
      if (!entry.key.startsWith(ceremonySittingPaceKeyPrefix)) continue;
      if (entry.key.contains('synced-')) continue;
      return CeremonySittingPace.fromStored(
        entry.key.substring(ceremonySittingPaceKeyPrefix.length),
        entry.value,
      );
    }
    return null;
  }

  testWidgets('four sittings are not enough; the fifth changes the '
      'estimate', (tester) async {
    await mount(tester);

    // The defaults still apply: 20 Outcomes at 30 seconds make 10 minutes.
    expect(find.textContaining('about 10m'), findsOneWidget);

    final notifier = container.read(periodicReviewProvider.notifier);
    await tester.runAsync(() => notifier.startSession());

    // Walk to the Outcomes.
    await tester.runAsync(() async {
      await notifier.advanceStep();
      await notifier.advanceStep();
    });

    // The first half of the Outcomes, five seconds each.
    await tester.runAsync(() async {
      for (var index = 0; index < _outcomeCount ~/ 2; index++) {
        now = now.add(const Duration(seconds: 5));
        notifier.advanceNext();
      }
    });

    // The app goes away in the middle of the Outcomes: that time is not
    // the user's pace.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    await tester.runAsync(() async {
      now = now.add(const Duration(minutes: 10));
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await settleWithRealAsync(tester);

    // The rest of the Outcomes, and on to the summary.
    await tester.runAsync(() async {
      for (var index = 0; index < _outcomeCount ~/ 2; index++) {
        now = now.add(const Duration(seconds: 5));
        notifier.advanceNext();
      }
      await notifier.advanceStep();
      await notifier.advanceStep();
    });
    await settleWithRealAsync(tester);

    final pace = recordedPace();
    expect(pace, isNotNull);
    expect(pace!.outcomeCount, _outcomeCount);
    // Only the on-screen time counts: the ten minutes with the app hidden
    // are not in the record, and the Captures bucket stays empty.
    expect(pace.outcomeForegroundMs, _outcomeCount * 5000);
    expect(pace.captureForegroundMs, 0);
    expect(pace.captureCount, 0);

    // The next sitting's intro estimates at the learned pace: 20 Outcomes
    // at five seconds make two minutes, which reads "about 5m".
    await tester.runAsync(() async {
      await notifier.finishSession();
      await notifier.loadAllSnapshots();
    });
    await settleWithRealAsync(tester);

    expect(find.textContaining('about 5m'), findsOneWidget);
    expect(find.textContaining('about 10m'), findsNothing);
  });
}
