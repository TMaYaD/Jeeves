/// Journey: the Weekly Review costs each item by what it asks (#1200).
///
/// A Capture asks for a clarification, an Outcome for a quick look. The
/// intro adds those costs up, and a short session is filled from the top of
/// the rank order by the same costs — so a 40-minute session, two Sprints of
/// the default length, holds the ten Captures and the forty oldest Outcomes.
library;

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

const _captureCount = 10;
const _outcomeCount = 100;

void main() {
  setUpAll(configureSqliteForTests);
  late Directory storeDirectory;
  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  // Real storage setup must run outside testWidgets' FakeAsync zone.
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storeDirectory = await Directory.systemTemp.createTemp('weekly-review-cost-');
    db = GtdDatabase(NativeDatabase(File('${storeDirectory.path}/review.sqlite')));
    container = createPeriodicReviewTestContainer(db);
    await container.read(syncedPreferencesProvider.future);
    final base = DateTime.utc(2026, 1, 1);

    for (var index = 0; index < _captureCount; index++) {
      final createdAt = base.add(Duration(days: index));
      await db.captureDao.insertCapture(CapturesCompanion(
        id: Value('capture-$index'),
        title: Value('Capture $index'),
        userId: const Value('local'),
        createdAt: Value(createdAt),
        updatedAt: Value(createdAt),
      ));
    }
    for (var index = 0; index < _outcomeCount; index++) {
      final createdAt = base.add(Duration(days: index));
      await db.into(db.todos).insert(TodosCompanion(
        id: Value('outcome-$index'),
        title: Value('Outcome $index'),
        userId: const Value('local'),
        intent: Value(index.isEven ? 'next' : 'maybe'),
        createdAt: Value(createdAt),
        updatedAt: Value(createdAt),
      ));
    }
    await container.read(periodicReviewProvider.notifier).loadAllSnapshots();
    router = GoRouter(initialLocation: '/review', routes: [
      GoRoute(path: '/review', builder: (_, _) => const PeriodicReviewScreen()),
      GoRoute(path: '/inbox', builder: (_, _) => const Scaffold(body: Text('Home'))),
    ]);
  });

  tearDown(() async {
    router.dispose();
    container.dispose();
    await db.close();
    await storeDirectory.delete(recursive: true);
  });

  testWidgets('the intro costs a Capture more than an Outcome, and a '
      '40-minute session holds both', (tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);

    // 10 Captures at 2 minutes and 100 Outcomes at 30 seconds make 70 minutes.
    expect(find.textContaining('about 1h 10m'), findsOneWidget);
    expect(find.text('Everything (1h 10m)'), findsOneWidget);

    await tester.ensureVisible(find.text('40m'));
    await tester.runAsync(() async {
      await tester.tap(find.text('40m'));
      await pumpEventQueue();
    });
    await settleWithRealAsync(tester);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('periodic_review_next_step')));
      await pumpEventQueue();
    });
    await settleWithRealAsync(tester);

    final selected = container.read(periodicReviewProvider);
    expect(selected.isFinalSession, isFalse);
    expect(selected.inboxNav.items,
        [for (var index = 0; index < _captureCount; index++) 'capture-$index']);
    // The forty oldest Outcomes: twenty in Next, twenty in Someday/Maybe.
    expect(selected.nextNav.items!.map((t) => t.id).toList(),
        [for (var index = 0; index < 40; index += 2) 'outcome-$index']);
    expect(selected.somedayNav.items!.map((t) => t.id).toList(),
        [for (var index = 1; index < 40; index += 2) 'outcome-$index']);
  });
}
