/// Journey: a Someday/Maybe Sublist is reviewed only when it is due (#1306).
///
/// A Sublist can be reviewed every few weeks, or never. The Weekly Review
/// holds a Sublist only when it is due: one reviewed every four weeks waits
/// three weeks out of four, and one never reviewed waits in no review at
/// all. Either way it stays browsable from the nav — a Sublist left out of
/// the review is a Sublist deferred, never lost.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_session_planning_settings.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/ceremony_item_costs_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/inbox_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/sublist_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/screens/someday_maybe/sublist_screen.dart';
import 'package:jeeves/screens/tag_management/tag_management_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart'
    show appTitleBarLeadingKey;
import 'package:jeeves/widgets/nudge_banner.dart' show nudgeSurfaceHeadProvider;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

/// The Sublist the user made, and the Outcomes filed under it.
const String _sublistId = 'sub-movies';
const String _sublistName = 'Movies to see';

class _MockAuthNotifier extends AuthNotifier {
  @override
  Future<String?> build() async => null; // no FlutterSecureStorage call
}

class _MockFocusSessionPlanningNotifier extends FocusSessionPlanningNotifier {
  @override
  Future<void> reEnterPlanning() async {}
}

class _MockFocusSessionPlanningSettingsNotifier
    extends FocusSessionPlanningSettingsNotifier {
  _MockFocusSessionPlanningSettingsNotifier(this._settings);
  final FocusSessionPlanningSettings _settings;

  @override
  FocusSessionPlanningSettings build() => _settings;
}

/// The sidebar's Label filter, held empty.
class _MockTagFilterNotifier extends TagFilterNotifier {
  @override
  Set<String> build() => {};
}

void main() {
  setUpAll(configureSqliteForTests);

  late Directory storeDirectory;
  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;
  var now = DateTime.utc(2026, 12, 14, 12);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storeDirectory =
        await Directory.systemTemp.createTemp('sublist-frequency-');
    db =
        GtdDatabase(NativeDatabase(File('${storeDirectory.path}/review.sqlite')));
    container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider
          .overrideWithValue(StubPeriodicReviewNotificationService()),
      clockProvider.overrideWithValue(() => now),
      authTokenProvider.overrideWith(() => _MockAuthNotifier()),
      inboxItemsProvider.overrideWith((_) => Stream.value([])),
      nextProvider.overrideWith((_) => Stream.value([])),
      waitingForProvider.overrideWith((_) => Stream.value([])),
      somedayMaybeProvider.overrideWith((_) => Stream.value([])),
      projectTagsProvider.overrideWith((_) => Stream.value([])),
      contextTagsProvider.overrideWith((_) => Stream.value([])),
      contextTagsWithCountProvider.overrideWith((_) => Stream.value([])),
      focusSessionPlanningSelectedTasksProvider.overrideWith(
        (_) => Stream.value([]),
      ),
      focusSessionPlanningProvider.overrideWith(
        () => _MockFocusSessionPlanningNotifier(),
      ),
      focusSessionPlanningSettingsProvider.overrideWith(
        () => _MockFocusSessionPlanningSettingsNotifier(
          const FocusSessionPlanningSettings(bannerEnabled: false),
        ),
      ),
      activeSessionProvider.overrideWith((_) => Stream.value(null)),
      activeSessionTasksProvider.overrideWith((_) => Stream.value([])),
      nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
      nudgeSurfaceHeadProvider.overrideWith((ref) => null),
      tagFilterProvider.overrideWith(() => _MockTagFilterNotifier()),
    ]);
    await container.read(syncedPreferencesProvider.future);

    // The Sublist, two Outcomes under it, and one Outcome in the default
    // Someday/Maybe list.
    await db.tagDao.upsertTag(TagsCompanion(
      id: const Value(_sublistId),
      name: const Value(_sublistName),
      type: const Value('sublist'),
      userId: const Value('local'),
    ));
    await db.into(db.todos).insert(TodosCompanion(
      id: const Value('sail'),
      title: const Value('Learn to sail'),
      userId: const Value('local'),
      intent: const Value('maybe'),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
    for (final movie in ['The Godfather', 'Rear Window']) {
      final id = 'movie-${movie.replaceAll(' ', '-')}';
      await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(movie),
        userId: const Value('local'),
        intent: const Value('maybe'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
      await db.tagDao.setSublistOfOutcome(id, 'local', _sublistId);
    }

    router = GoRouter(initialLocation: '/manage/sublists', routes: [
      // The Weekly Review and the tag management sit outside the shell, the
      // way the app's own router has them; the nav's screens sit inside it.
      GoRoute(
        path: '/review',
        builder: (_, _) => const PeriodicReviewScreen(),
      ),
      GoRoute(
        path: '/manage/sublists',
        builder: (_, _) =>
            const TagManagementScreen(kind: TagManagementKind.sublists),
      ),
      ShellRoute(
        builder: (context, state, child) => AppShell(child: child),
        routes: [
          GoRoute(
            path: '/sublists/:id',
            builder: (_, state) =>
                SublistScreen(sublistTagId: state.pathParameters['id']!),
          ),
          GoRoute(
            path: '/inbox',
            builder: (_, _) => const Scaffold(body: Text('Inbox')),
          ),
        ],
      ),
    ]);
  });

  tearDown(() async {
    router.dispose();
    container.dispose();
    await db.close();
    await storeDirectory.delete(recursive: true);
  });

  /// The step's forward button, once the screen has put it there.
  Future<Finder> nextStepButton(WidgetTester tester) async {
    for (var attempt = 0; attempt < 20; attempt++) {
      final button = find.byKey(const Key('periodic_review_next_step'));
      if (button.evaluate().isNotEmpty) return button;
      await settleWithRealAsync(tester);
    }
    return find.byKey(const Key('periodic_review_next_step'));
  }

  /// Starts the sitting from the intro.
  Future<void> startSitting(WidgetTester tester) async {
    await tester.tap(await nextStepButton(tester));
    for (var attempt = 0; attempt < 60; attempt++) {
      await settleWithRealAsync(tester);
      if (container.read(periodicReviewProvider).sessionStarted) return;
    }
    fail('the sitting did not start');
  }

  /// Crosses to the next step of the wizard.
  Future<void> crossToNextStep(WidgetTester tester) async {
    final before = container.read(periodicReviewProvider).currentStep;
    await tester.tap(await nextStepButton(tester));
    for (var attempt = 0; attempt < 60; attempt++) {
      await settleWithRealAsync(tester);
      if (container.read(periodicReviewProvider).currentStep != before) return;
    }
    fail('the review did not cross on from step $before');
  }

  /// Walks the Someday/Maybe step past the Outcome it shows, and returns the
  /// titles the step held, in the order it held them.
  Future<List<String>> walkSomedayStep(WidgetTester tester) async {
    final titles = <String>[];
    for (var attempt = 0; attempt < 60; attempt++) {
      final nav = container.read(periodicReviewProvider).somedayNav;
      if (!nav.isLoaded || nav.index >= nav.length) break;
      final current = nav.current!;
      // Wait for the card to catch up with the cursor.
      for (var wait = 0; wait < 20; wait++) {
        if (find.text(current.title).evaluate().isNotEmpty) break;
        await settleWithRealAsync(tester);
      }
      titles.add(current.title);
      final skip = find.byKey(const Key('periodic_review_skip'));
      if (skip.evaluate().isEmpty) {
        await settleWithRealAsync(tester);
        continue;
      }
      await tester.tap(skip);
      await settleWithRealAsync(tester);
    }
    return titles;
  }

  /// Runs a whole Weekly Review, from the intro to the Summary, and returns
  /// the titles the Someday/Maybe step held.
  Future<List<String>> runWeeklyReview(WidgetTester tester) async {
    router.go('/review');
    await settleWithRealAsync(tester);

    // Start the sitting: "Everything" is the budget chosen by default.
    await startSitting(tester);
    // The Inbox, Waiting For and Next steps are empty: walk past them.
    while (container.read(periodicReviewProvider).currentStep !=
        PeriodicReviewNotifier.kStepSomeMaybe) {
      await crossToNextStep(tester);
    }

    final titles = await walkSomedayStep(tester);

    // The Summary.
    await crossToNextStep(tester);
    return titles;
  }

  /// What the review estimates the sitting costs: the items it holds.
  Duration estimate() {
    final state = container.read(periodicReviewProvider);
    return state.itemsCostAt(container.read(ceremonyItemCostsProvider));
  }

  /// Ends the review from the Summary, and says so if it could not.
  ///
  /// The Summary finishes its work over several real-async turns, so the
  /// button is waited out: the Summary is gone once the review has left.
  Future<void> completeReview(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('periodic_review_done')));
    for (var attempt = 0; attempt < 20; attempt++) {
      await settleWithRealAsync(tester);
      if (find.textContaining("Couldn't complete the review").evaluate().isNotEmpty) {
        break;
      }
      if (find.byKey(const Key('periodic_review_done')).evaluate().isEmpty) break;
    }
    final error = find.textContaining("Couldn't complete the review");
    if (error.evaluate().isNotEmpty) {
      debugPrint('COMPLETE ERROR: ${tester.widget<Text>(error).data}');
    }
    expect(error, findsNothing, reason: 'the review completed');
  }

  testWidgets('a Sublist is reviewed only when it is due, and stays '
      'browsable all the same', (tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);

    // --- Settings: the Sublist is reviewed every four weeks. ---
    await tester.tap(find.byKey(const Key('tag_management_row_$_sublistId')));
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(const Key('tag_review_frequency')));
    await settleWithRealAsync(tester);
    await tester.tap(find.text('Every N weeks'));
    await settleWithRealAsync(tester);
    await tester.enterText(
        find.byKey(const Key('sublist_review_weeks_field')), '4');
    await settleWithRealAsync(tester);
    await tester.tap(find.text('Save'));
    await settleWithRealAsync(tester);
    expect(find.text('Reviewed every 4 weeks'), findsOneWidget);

    // --- Week 0: the Sublist has never been reviewed, so it is due. ---
    final week0 = await runWeeklyReview(tester);
    expect(week0, ['Learn to sail', 'The Godfather', 'Rear Window'],
        reason: 'the review holds the default list and the Sublist');
    expect(find.text('3 skipped'), findsOneWidget,
        reason: 'the Summary counts the three Outcomes the step held');
    expect(find.textContaining('3 items'), findsOneWidget);

    // Done: the review is complete, so the Sublist is stamped.
    await completeReview(tester);
    expect(
        sublistLastReviewedAtUtc(
            container.read(syncedPreferencesProvider).value!, _sublistId),
        isNotNull,
        reason: 'the review held the Sublist, so it is stamped');

    // --- Week 1: the Sublist is not due yet. ---
    now = now.add(const Duration(days: 7));
    final week1 = await runWeeklyReview(tester);
    expect(week1, ['Learn to sail'],
        reason: 'the Sublist waits three weeks out of four');
    expect(estimate(), const Duration(seconds: 30),
        reason: 'the estimate leaves the two movies out');
    expect(find.text('1 skipped'), findsOneWidget,
        reason: 'the movies are not counted as skipped either');
    expect(find.textContaining('1 item'), findsOneWidget);
    await completeReview(tester);

    // --- Day 27: still not due. ---
    now = now.add(const Duration(days: 20));
    final day27 = await runWeeklyReview(tester);
    expect(day27, ['Learn to sail']);
    await completeReview(tester);

    // --- Day 28: the Sublist is due again. ---
    now = now.add(const Duration(days: 1));
    final day28 = await runWeeklyReview(tester);
    expect(day28, ['Learn to sail', 'The Godfather', 'Rear Window']);
    await completeReview(tester);

    // --- Never: the Sublist waits in no review at all. ---
    router.go('/manage/sublists');
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(const Key('tag_management_row_$_sublistId')));
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(const Key('tag_review_frequency')));
    await settleWithRealAsync(tester);
    await tester.tap(find.text('Never'));
    await settleWithRealAsync(tester);
    await tester.tap(find.text('Save'));
    await settleWithRealAsync(tester);
    expect(find.text('Never reviewed. Browse only.'), findsOneWidget);

    // Day 56 is four weeks after the day-28 review: the Sublist would be due
    // if it were still reviewed every four weeks.
    now = now.add(const Duration(days: 28));
    final never = await runWeeklyReview(tester);
    expect(never, ['Learn to sail'],
        reason: 'a Sublist never reviewed waits in no review');
    await completeReview(tester);

    // --- The nav still lists the Sublist, and its Outcomes are still there. ---
    router.go('/inbox');
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await settleWithRealAsync(tester);
    await tester.drag(find.byType(Drawer), const Offset(0, -300));
    await settleWithRealAsync(tester);
    expect(find.text(_sublistName), findsOneWidget);

    await tester.tap(find.text(_sublistName));
    await settleWithRealAsync(tester);
    expect(find.text('The Godfather'), findsOneWidget);
    expect(find.text('Rear Window'), findsOneWidget);
  });
}
