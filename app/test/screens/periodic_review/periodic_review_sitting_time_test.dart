/// Widget tests for the Weekly Review's sitting clock: how long the review
/// was on screen.
///
/// A sitting's state outlives the screen — the user can leave and come back
/// to the same step — so the clock runs only while the review is on screen.
/// It stops when the screen goes away and when the app is hidden, and starts
/// again when either comes back.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';

import '../../helpers/settle.dart';
import '../../test_helpers.dart';
import '../../helpers/clarify_card.dart' show pinAllOnOneScreen;

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  /// The wall clock the sitting reads. Moved by hand to simulate time
  /// passing.
  late DateTime now;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    now = DateTime.utc(2026, 6, 29, 9);
    await db.into(db.todos).insert(TodosCompanion(
      id: const Value('outcome-1'),
      title: const Value('Outcome 1'),
      userId: const Value('local'),
      intent: const Value('next'),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
    container = ProviderContainer(
      overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    await container.read(syncedPreferencesProvider.future);
    router = GoRouter(
      initialLocation: '/periodic-review',
      routes: [
        GoRoute(
          path: '/periodic-review',
          builder: (_, _) => const PeriodicReviewScreen(),
        ),
        GoRoute(
          path: '/inbox',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
      ],
    );
  });

  tearDown(() async {
    router.dispose();
    container.dispose();
    await db.close();
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);
  }

  /// Taps a widget by key, letting the real event queue run so a database
  /// write behind the tap lands.
  Future<void> tapKey(WidgetTester tester, Key key) async {
    final finder = find.byKey(key);
    expect(finder, findsOneWidget);
    await tester.ensureVisible(finder);
    await tester.runAsync(() async {
      await tester.tap(finder);
      await pumpEventQueue();
    });
    await settleWithRealAsync(tester);
  }

  /// Taps a widget by its text, letting the real event queue run.
  Future<void> tapText(WidgetTester tester, String text) async {
    final finder = find.text(text);
    expect(finder, findsOneWidget);
    await tester.ensureVisible(finder);
    await tester.runAsync(() async {
      await tester.tap(finder);
      await pumpEventQueue();
    });
    await settleWithRealAsync(tester);
  }

  /// Starts the sitting by tapping the intro's proceed button.
  Future<void> startReview(WidgetTester tester) =>
      tapKey(tester, const Key('periodic_review_next_step'));

  /// Walks the wizard to the summary. Process Inbox and Waiting For are
  /// empty, so their footers offer the forward button straight away; the
  /// Next step holds one Outcome, which is kept.
  Future<void> reachSummary(WidgetTester tester) async {
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapText(tester, 'Still relevant');
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));
  }

  Duration sittingDuration() =>
      container.read(periodicReviewProvider).sittingDuration;

  testWidgets('the sitting counts the time it was on screen', (tester) async {
    await mount(tester);

    await startReview(tester);
    now = now.add(const Duration(minutes: 65));
    await reachSummary(tester);

    expect(sittingDuration(), const Duration(minutes: 65));

    // Time that passes after the summary does not count.
    now = now.add(const Duration(hours: 3));
    await tester.pumpAndSettle();
    expect(sittingDuration(), const Duration(minutes: 65));
  });

  testWidgets('leaving the screen stops the clock, coming back starts it',
      (tester) async {
    await mount(tester);
    await startReview(tester);

    now = now.add(const Duration(minutes: 10));
    // Leave the review for another route.
    router.go('/inbox');
    await settleWithRealAsync(tester);

    // Nine hours away. The clock is stopped, so none of it counts.
    now = now.add(const Duration(hours: 9));
    router.go('/periodic-review');
    await settleWithRealAsync(tester);

    now = now.add(const Duration(minutes: 5));
    await reachSummary(tester);

    expect(sittingDuration(), const Duration(minutes: 15));
  });

  testWidgets('hiding the app stops the clock, showing it starts it',
      (tester) async {
    await mount(tester);
    await startReview(tester);

    now = now.add(const Duration(minutes: 10));
    // Hide the app: inactive, then hidden. The order matters — the listener
    // asserts that each transition is a valid one.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();

    // Nine hours in the background. The clock is stopped, so none of it
    // counts.
    now = now.add(const Duration(hours: 9));
    // Show it again: inactive, then resumed.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    now = now.add(const Duration(minutes: 5));
    await reachSummary(tester);

    expect(sittingDuration(), const Duration(minutes: 15));
  });

  testWidgets('a sitting begun while the app is hidden counts no hidden time',
      (tester) async {
    await mount(tester);

    // The app goes away just as the sitting begins: the start tap lands and
    // the app is hidden before the sitting finishes its setup.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();

    await startReview(tester);

    // Nine hours in the background. The clock was never running, so none of
    // it counts.
    now = now.add(const Duration(hours: 9));
    // Show it again: inactive, then resumed.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    // The wizard's page transition froze while the app was hidden; let it
    // finish before the test taps its way to the summary.
    await settleWithRealAsync(tester);

    now = now.add(const Duration(minutes: 5));
    await reachSummary(tester);

    expect(sittingDuration(), const Duration(minutes: 5));
  });

  testWidgets('a second sitting starts from zero', (tester) async {
    await mount(tester);

    await startReview(tester);
    now = now.add(const Duration(minutes: 30));
    await reachSummary(tester);
    expect(sittingDuration(), const Duration(minutes: 30));

    // Done ends the sitting.
    await tapKey(tester, const Key('periodic_review_done'));

    // The next sitting measures itself from the start.
    router.go('/periodic-review');
    await settleWithRealAsync(tester);
    await startReview(tester);
    now = now.add(const Duration(minutes: 5));
    await reachSummary(tester);

    expect(sittingDuration(), const Duration(minutes: 5));
  });
}
