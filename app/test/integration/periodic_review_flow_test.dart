/// End-to-end integration test for the Weekly Review wizard (#54).
///
/// Drives the wizard through every step via [PeriodicReviewNotifier] /
/// [PeriodicReviewSettingsNotifier], asserts on the durable side-effects
/// (completion timestamp, banner suppression), and verifies the secondary
/// scenarios listed in the issue plan (banner hidden within cadence; banner
/// hidden after dismissal).
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/periodic_review_settings_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/providers/system_trust_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

/// An Inbox item is a Capture with `clarified_at IS NULL` (ADR-0006).
Future<void> _insertInbox(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value('Inbox item $id'),
    userId: const Value('local'),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Weekly Review flow', () {
    late GtdDatabase db;
    late ProviderContainer c;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      c = createPeriodicReviewTestContainer(db);
    });

    tearDown(() async {
      c.dispose();
      await db.close();
    });

    testWidgets('intro reads the estimate as hours and minutes, never a raw '
        'minute count (#585)', (tester) async {
      // 105 inbox items × 2 minutes = 210 raw minutes.
      for (var i = 0; i < 105; i++) {
        await _insertInbox(db, 'i$i');
      }

      await tester.pumpWidget(ProviderScope(
        overrides: [
          ...pinAllOnOneScreen,
          databaseProvider.overrideWithValue(db),
          notificationServiceProvider
              .overrideWithValue(StubPeriodicReviewNotificationService()),
        ],
        child: const MaterialApp(home: PeriodicReviewScreen()),
      ));
      await settleWithRealAsync(tester);

      expect(find.textContaining('about 3h 30m'), findsOneWidget);
      expect(find.textContaining('minutes'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    test('happy path — banner due, complete wizard, banner dismissed',
        () async {
      await c.read(syncedPreferencesProvider.future);

      // 1. Pre-completion state: due (the first item is eight days old),
      // banner enabled.
      final eightDaysAgo = DateTime.now().subtract(const Duration(days: 8));
      await db.captureDao.insertCapture(CapturesCompanion(
        id: const Value('old'),
        title: const Value('Old capture'),
        userId: const Value('local'),
        createdAt: Value(eightDaysAgo),
        updatedAt: Value(eightDaysAgo),
      ));
      c.listen(neverReviewedBaselineProvider, (_, _) {});
      await c.read(neverReviewedBaselineProvider.future);
      expect(c.read(periodicReviewIsDueProvider), isTrue);
      expect(c.read(periodicReviewBannerEnabledProvider), isTrue);

      // 2. Walk every step in the wizard.
      await _insertInbox(db, 'i1');
      final notifier = c.read(periodicReviewProvider.notifier);

      await notifier.goToStep(PeriodicReviewNotifier.kStepInbox);
      // Single inbox item: skipping it past the cursor moves the wizard into
      // the Clarify Inbox's last page, which reports the sitting's tally.
      // The next advanceStep crosses out of Inbox. Empty steps (Waiting For,
      // Next, Someday/Maybe)
      // no longer auto-skip — they show an inline empty-state; the user
      // clicks Next to proceed. Walk each one manually.
      notifier.advanceInbox();
      await notifier.advanceStep(); // Inbox → Waiting For
      expect(c.read(periodicReviewProvider).currentStep,
          equals(PeriodicReviewNotifier.kStepWaitingFor));
      await notifier.advanceStep(); // Waiting For → Next
      expect(c.read(periodicReviewProvider).currentStep,
          equals(PeriodicReviewNotifier.kStepNext));
      await notifier.advanceStep(); // Next → Someday/Maybe
      expect(c.read(periodicReviewProvider).currentStep,
          equals(PeriodicReviewNotifier.kStepSomeMaybe));
      await notifier.advanceStep(); // Someday/Maybe → Summary
      expect(c.read(periodicReviewProvider).currentStep,
          equals(PeriodicReviewNotifier.kStepSummary));

      // 3. Tap "Done" → completeReview.
      await notifier.completeReview();

      // 4. The completion timestamp must be persisted via synced prefs.
      final last = c.read(periodicReviewLastCompletedProvider);
      expect(last, isNotNull);
      expect(c.read(periodicReviewIsDueProvider), isFalse);

      // 5. State has been reset so re-entering the wizard starts fresh.
      final post = c.read(periodicReviewProvider);
      expect(post.currentStep, equals(0));
      expect(post.inboxNav.isLoaded, isFalse);
    });

    test('banner hidden when completed within 7 days', () async {
      await c.read(syncedPreferencesProvider.future);
      final twoDaysAgo =
          DateTime.now().toUtc().subtract(const Duration(days: 2));
      await c
          .read(syncedPreferencesProvider.notifier)
          .set('periodic_review_last_completed_at', twoDaysAgo.toIso8601String());

      expect(c.read(periodicReviewIsDueProvider), isFalse);
    });

    // dismissBannerForToday integration test removed: banner dismiss is
    // now exercised end-to-end via NudgeBanner → NudgeActions.dismiss in
    // nudge_banner_test.dart, and the visibility predicate is covered by
    // nudge_provider_test.dart.

    test('empty inbox — snapshot loads on Step 0, step does not auto-skip',
        () async {
      await c.read(syncedPreferencesProvider.future);
      final notifier = c.read(periodicReviewProvider.notifier);

      await notifier.goToStep(PeriodicReviewNotifier.kStepInbox);
      final state = c.read(periodicReviewProvider);
      expect(state.inboxNav.isLoaded, isTrue);
      expect(state.inboxNav.isEmpty, isTrue);
      // Empty inbox no longer auto-skips. The step shows an inline empty-state
      // and waits for the user to tap Next.
      expect(state.currentStep, equals(PeriodicReviewNotifier.kStepInbox));
    });

    test('disjointness — person-tagged next action appears in Waiting For '
        'only, plain next action appears in Next only', () async {
      await c.read(syncedPreferencesProvider.future);
      final now = DateTime.now();

      // Person-tagged next action — should land in Waiting For only.
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('wf1'),
            title: const Value('Delegated task'),
            intent: const Value('next'),
            userId: const Value('local'),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('alice'),
        name: Value('Alice'),
        type: Value('person'),
        userId: Value('local'),
      ));
      await db.tagDao.assignTag('wf1', 'alice', 'local');

      // Plain next action with no person tag — should land in Next.
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('na1'),
            title: const Value('Plain next'),
            intent: const Value('next'),
            userId: const Value('local'),
            createdAt: Value(now.add(const Duration(seconds: 1))),
            updatedAt: Value(now.add(const Duration(seconds: 1))),
          ));

      // Project-tagged next action with NO person tag — must still appear in
      // Next (project-tag exclusion no longer applies).
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('na2'),
            title: const Value('Project task'),
            intent: const Value('next'),
            userId: const Value('local'),
            createdAt: Value(now.add(const Duration(seconds: 2))),
            updatedAt: Value(now.add(const Duration(seconds: 2))),
          ));
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('garage'),
        name: Value('Garage'),
        type: Value('project'),
        userId: Value('local'),
      ));
      await db.tagDao.assignTag('na2', 'garage', 'local');

      final notifier = c.read(periodicReviewProvider.notifier);
      await notifier.loadAllSnapshots();

      final state = c.read(periodicReviewProvider);
      expect(state.waitingForNav.isLoaded, isTrue);
      expect(state.nextNav.isLoaded, isTrue);
      final waitingIds =
          state.waitingForNav.items!.map((t) => t.id).toSet();
      final nextIds =
          state.nextNav.items!.map((t) => t.id).toSet();

      expect(waitingIds, equals({'wf1'}));
      expect(nextIds, equals({'na1', 'na2'}));
      // Disjointness invariant: no task surfaces in both snapshots.
      expect(waitingIds.intersection(nextIds), isEmpty);
    });

    test('empty Next step — snapshot loads, step does not auto-skip',
        () async {
      await c.read(syncedPreferencesProvider.future);
      final notifier = c.read(periodicReviewProvider.notifier);

      await notifier.goToStep(PeriodicReviewNotifier.kStepNext);
      final state = c.read(periodicReviewProvider);
      expect(state.nextNav.isLoaded, isTrue);
      expect(state.nextNav.isEmpty, isTrue);
      // Empty Next no longer auto-skips. The step shows an inline
      // empty-state and waits for the user to tap Next.
      expect(state.currentStep,
          equals(PeriodicReviewNotifier.kStepNext));
    });
  });
}
