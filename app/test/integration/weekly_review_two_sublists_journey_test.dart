/// Journey: an Outcome left in two Sublists is named with both (#1403).
///
/// Two Devices can file one Outcome under different Sublists, and the repair
/// that leaves it in one takes a sync to run. Until it does, the Weekly Review
/// shows the Outcome once and names both Sublists, not one picked at random.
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
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/inbox_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/nudge_banner.dart' show nudgeSurfaceHeadProvider;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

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
        await Directory.systemTemp.createTemp('two-sublists-');
    db =
        GtdDatabase(NativeDatabase(File('${storeDirectory.path}/review.sqlite')));
    container = ProviderContainer(overrides: [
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

    // Two Sublists, and one Outcome linked to both: the state sync leaves
    // while a repair is pending.
    for (final (id, name) in [('sub-books', 'Books'), ('sub-trips', 'Trips')]) {
      await db.tagDao.upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: const Value('sublist'),
        userId: const Value('local'),
      ));
    }
    await container
        .read(syncedPreferencesProvider.notifier)
        .set(kSublistOrderPrefKey, ['sub-books', 'sub-trips']);
    await db.into(db.todos).insert(TodosCompanion(
      id: const Value('atlas'),
      title: const Value('Read the atlas'),
      userId: const Value('local'),
      intent: const Value('maybe'),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
    await db.tagDao.assignTag('atlas', 'sub-books', 'local');
    await db.tagDao.assignTag('atlas', 'sub-trips', 'local');

    router = GoRouter(initialLocation: '/review', routes: [
      GoRoute(
        path: '/review',
        builder: (_, _) => const PeriodicReviewScreen(),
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
  /// titles the step held, in the order it held them. [listNameShown] collects
  /// the text of each card's rendered list-name row, keyed by Outcome id.
  Future<List<String>> walkSomedayStep(
    WidgetTester tester,
    Map<String, String> listNameShown,
  ) async {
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
      final row = find.byKey(Key('someday-list-name_${current.id}'));
      final text = find.descendant(of: row, matching: find.byType(Text));
      if (text.evaluate().isNotEmpty) {
        listNameShown[current.id] = tester.widget<Text>(text.first).data ?? '';
      }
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

  testWidgets('an Outcome in two Sublists appears once, naming both',
      (tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);
    await startSitting(tester);
    while (container.read(periodicReviewProvider).currentStep !=
        PeriodicReviewNotifier.kStepSomeMaybe) {
      await crossToNextStep(tester);
    }

    final listNameShown = <String, String>{};
    final titles = await walkSomedayStep(tester, listNameShown);

    expect(titles, ['Read the atlas'], reason: 'the Outcome is shown once');
    expect(listNameShown['atlas'], 'Books, Trips',
        reason: 'the card names both Sublists');
  });
}
